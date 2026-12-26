package kuraokami

import "core:sync"

// Compressed scrollback. A line of 120 columns takes 1440 bytes as cells, mostly blanks and repeated colors.
// When a pane has been quiet for a moment, lines far above the screen are stored as runs of equal style
// with variable-length characters (about 1 byte per ASCII letter). ring_ln expands a line again when
// anything reads it, so the rest of the program never sees the packed form. Output is never slowed down:
// nothing is packed while a program is printing.

PACK_AFTER :: 2 // seconds without output
PACK_KEEP :: 500 // lines right above the view that stay as cells
PACK_STEP :: 4000 // lines per turn: how long the lock is held

// cells (u16), then runs: flags (bit 0: style follows, bits 1-2: wide), count, [attributes, fg word, bg word],
// characters as LEB128. The blank end of the line is left out. nil: this line does not fit the format.
cells_pack :: proc(l: []Cell, buf: ^[dynamic]u8) -> []u8 {
	if len(l) > 0xffff do return nil
	n := len(l)
	for n > 0 && l[n - 1] == BLANK do n -= 1
	clear(buf)
	append(buf, u8(len(l)), u8(len(l) >> 8))
	style :: proc(c: Cell) -> [3]u32 {return {u32(c.attr_bits), u32(c._b), u32(c._c)}}
	plain := style(BLANK)
	for x := 0; x < n; {
		first := l[x]
		st := style(first)
		if first.wide == 2 do return nil // a tail without its head
		flags := first.wide << 1
		if st != plain do flags |= 1
		append(buf, flags, 0)
		count := len(buf) - 1
		if st != plain {
			append(buf, first.attr_bits)
			for w in st[1:] do append(buf, u8(w), u8(w >> 8), u8(w >> 16), u8(w >> 24))
		}
		k := 0
		for x < n && k < 255 && l[x].wide == first.wide && style(l[x]) == st {
			if first.wide == 1 {
				tail := first
				tail.wide, tail.ch = 2, 0
				if x + 1 >= len(l) || l[x + 1] != tail do return nil
			}
			v := u32(l[x].ch)
			for v >= 0x80 {append(buf, u8(v) | 0x80); v >>= 7}
			append(buf, u8(v))
			x += 2 if first.wide == 1 else 1
			k += 1
		}
		buf[count] = u8(k)
	}
	out := make([]u8, len(buf))
	copy(out, buf[:])
	return out
}

cells_unpack :: proc(p: []u8) -> []Cell {
	l := cells_alloc(int(p[0]) | int(p[1]) << 8)
	fill_cells(l, BLANK)
	x := 0
	for i := 2; i < len(p); {
		flags, k := p[i], int(p[i + 1])
		i += 2
		c := BLANK
		if flags & 1 != 0 {
			c.attr_bits = p[i]
			c._b = transmute(type_of(c._b))(u32(p[i + 1]) | u32(p[i + 2]) << 8 | u32(p[i + 3]) << 16 | u32(p[i + 4]) << 24)
			c._c = transmute(type_of(c._c))(u32(p[i + 5]) | u32(p[i + 6]) << 8 | u32(p[i + 7]) << 16 | u32(p[i + 8]) << 24)
			i += 9
		}
		c.wide = flags >> 1
		for _ in 0 ..< k {
			v: u32
			for s := uint(0); ; s += 7 {
				b := p[i]
				i += 1
				v |= u32(b & 0x7f) << s
				if b < 0x80 do break
			}
			c.ch = rune(v)
			l[x] = c
			x += 1
			if c.wide == 1 {
				tail := c
				tail.wide, tail.ch = 2, 0
				l[x] = tail
				x += 1
			}
		}
	}
	return l
}

line_unpack :: proc(l: ^Line) {
	l.cells = cells_unpack(l.pack)
	delete(l.pack)
	l.pack = nil
}

// Lines from here on are in view or close to it.
@(private = "file")
pack_end :: proc(t: ^Term) -> i64 {
	top := t.total_pushed - i64(t.view_off) if t.use_alt || len(t.folds) == 0 else view_abs(t, 0)
	return top - PACK_KEEP
}

// Packs up to `budget` lines that are far enough above the view. Returns whether more are left. Caller holds t.mu.
term_pack :: proc(t: ^Term, budget: int) -> bool {
	r := &t.primary
	first := t.total_pushed - i64(r.count - t.rows)
	if r.repack do t.pack_pos, r.repack = first, false
	t.pack_pos = max(t.pack_pos, first)
	hi := pack_end(t)
	buf := make([dynamic]u8, context.temp_allocator)
	left := budget
	for ; t.pack_pos < hi && left > 0; t.pack_pos += 1 {
		l := &r.buf[ring_idx(r, int(t.pack_pos - first))]
		left -= 1
		if l.pack != nil do continue
		p := cells_pack(l.cells, &buf)
		if p == nil do continue
		cells_free(l.cells)
		l.cells, l.pack = nil, p
	}
	return t.pack_pos < hi
}

// Reader thread, before it blocks on the program: once that has been quiet for a while, pack.
// shortcut: lines unpacked by looking at them (a search) stay so until the program prints again.
pack_when_quiet :: proc(t: ^Term) {
	sync.mutex_lock(&t.mu)
	todo := t.primary.repack || t.pack_pos < pack_end(t)
	sync.mutex_unlock(&t.mu)
	if !todo do return
	wait := i32(PACK_AFTER * 1000)
	for !pty_wait(t, wait) {
		sync.mutex_lock(&t.mu)
		more := term_pack(t, PACK_STEP)
		sync.mutex_unlock(&t.mu)
		free_all(context.temp_allocator)
		if !more do return
		wait = 0
	}
}
