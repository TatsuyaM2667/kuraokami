package kuraokami

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"

// Smooth scroll regions (kitty 1.0, OSC 2254): a program names a rectangle of the screen and moves it by
// pixels. The cells move by whole rows; the rest of the way is an offset the renderer adds. Rows that move
// out are kept on both sides, for the row that is half visible and for scrolling back.
// shortcut: only vertical regions (a feature query says so); horizontal ones need the same with columns.

MAX_REGIONS :: 4

Region :: struct {
	id:            int,
	x, y, w, h:    int, // cells
	keep:          int, // k: rows kept on each side
	private:       bool, // p=1: never into the scrollback
	off:           int, // pixels the rows are drawn lower, less than a cell either way
	pos, row:      i64, // pixels scrolled; row of the content in the first row of the rectangle
	back:          int, // rows that went into the scrollback and can be taken from it again
	before, after: [dynamic][]Cell, // rows above and below, the nearest one last
}

@(private = "file")
POS_MAX :: i64(max(i32))

// Full width, from the top of the main screen: rows move into the scrollback like with any other scroll.
region_feeds :: proc(t: ^Term, r: ^Region) -> bool {return !r.private && !t.use_alt && r.x == 0 && r.y == 0 && r.w == t.cols}

@(private = "file")
rows_free :: proc(rows: ^[dynamic][]Cell) {
	for l in rows do delete(l)
	clear(rows)
}

@(private = "file")
row_push :: proc(rows: ^[dynamic][]Cell, cells: []Cell, keep: int) {
	if len(rows) >= keep {
		delete(rows[0])
		ordered_remove(rows, 0)
	}
	l := make([]Cell, len(cells))
	copy(l, cells)
	append(rows, l)
}

@(private = "file")
row_pop :: proc(t: ^Term, rows: ^[dynamic][]Cell, cells: []Cell) {
	if len(rows) == 0 {clear_cells(t, cells); return}
	l := pop(rows)
	copy(cells, l)
	delete(l)
}

// Whether an image moves with the region: inside its columns, and in its rows or moved with it before.
region_has :: proc(t: ^Term, r: ^Region, p: Placement) -> bool {
	if p.col < r.x || p.col + p.cols > r.x + r.w do return false
	y := p.abs_row - screen_top_abs(t)
	return p.region == r.id || (y + i64(p.rows) > i64(r.y) && y < i64(r.y + r.h))
}

// Drops the images of the region that reach beyond `margin` rows around it: entirely, or with `cut` in part.
// shortcut: a partly visible image goes as a whole where the protocol clips it; placements have no source rectangle.
@(private = "file")
region_prune :: proc(t: ^Term, r: ^Region, before, after: int, cut: bool) {
	g := &t.gfx
	n := len(g.placements)
	top := screen_top_abs(t)
	lo, hi := top + i64(r.y - before), top + i64(r.y + r.h + after)
	for i := n - 1; i >= 0; i -= 1 {
		p := g.placements[i]
		if p.parent != 0 || p.region != r.id do continue
		end := p.abs_row + i64(p.rows)
		if end <= lo || p.abs_row >= hi || (cut && (p.abs_row < lo || end > hi)) do unordered_remove(&g.placements, i)
	}
	if len(g.placements) != n do gfx_prune(g)
}

// The rows around the region no longer belong to it.
region_reset :: proc(t: ^Term, r: ^Region) {
	rows_free(&r.before)
	rows_free(&r.after)
	r.off = 0
	region_prune(t, r, IN_SCROLLBACK if region_feeds(t, r) else 0, 0, true)
}

@(private = "file")
IN_SCROLLBACK :: 1 << 30 // rows above the region

region_remove :: proc(t: ^Term, i: int) {
	r := &t.regions[i]
	region_reset(t, r)
	for &p in t.gfx.placements do if p.region == r.id do p.region = 0
	delete(r.before)
	delete(r.after)
	ordered_remove(&t.regions, i)
	t.dirty = true
}

regions_clear :: proc(t: ^Term) {
	for len(t.regions) > 0 do region_remove(t, len(t.regions) - 1)
}

// Rows a..b of the screen moved by n lines without the region; `pushed`: up into the scrollback.
regions_moved :: proc(t: ^Term, a, b: int, pushed := 0) {
	if t.region_busy do return
	for &r in t.regions {
		if r.y > b || r.y + r.h <= a do continue
		if pushed > 0 && region_feeds(t, &r) { 	// as if the region had been scrolled by whole rows
			r.back += pushed
			r.pos, r.row = min(r.pos + i64(pushed * t.cell_h), POS_MAX), r.row + i64(pushed)
			rows_free(&r.after)
			r.off = max(r.off, 0)
		} else do region_reset(t, &r)
	}
}

// Moves the cells of the region by n rows, up when positive.
@(private = "file")
region_shift :: proc(t: ^Term, r: ^Region, n: int) {
	if n == 0 do return
	flush_pending(t)
	t.region_busy, t.sel_stale = true, true
	defer t.region_busy = false
	feeds := region_feeds(t, r)
	folds_open_from(t, t.total_pushed + i64(r.y) - (i64(abs(n)) if feeds else 0))
	top := screen_top_abs(t)
	for &p in t.gfx.placements do if p.parent == 0 && region_has(t, r, p) do p.region = r.id
	s := screen(t)
	x0, x1, bottom := r.x, r.x + r.w, r.y + r.h - 1
	for y in max(r.y - 1, 0) ..= bottom {
		row_ln(t, y).wrapped = false
		if y < r.y do continue
		l := row(t, y) // a wide character across the edge cannot come along
		if l[x0].wide == 2 do l[x0 - 1], l[x0] = blank_cell(t), blank_cell(t)
		if l[x1 - 1].wide == 1 do l[x1 - 1], l[x1] = blank_cell(t), blank_cell(t)
	}
	// More steps than this change nothing: everything on the screen and beside it is blank by then.
	steps := min(abs(n), r.h + r.keep + (min(r.back, s.count - t.rows) if feeds && n < 0 else 0))
	for _ in 0 ..< steps {
		base := s.count - t.rows
		switch {
		case feeds && n > 0:
			otop, obot := t.top, t.bot
			t.top, t.bot = 0, t.rows - 1
			scroll_up(t, 1)
			flush_pending(t)
			t.top, t.bot = otop, obot
			rotate_down(t, s, s.count - t.rows, bottom, t.rows - 1) // what is below the region stays
			row_pop(t, &r.after, row(t, bottom))
			r.back += 1
		case feeds:
			row_push(&r.after, row(t, bottom), r.keep)
			if r.back > 0 && base > 0 {
				rotate_up(t, s, base, bottom, t.rows - 1)
				s.count -= 1
				t.total_pushed -= 1
				t.pack_pos = min(t.pack_pos, t.total_pushed)
				t.view_off = max(t.view_off - 1, 0)
				r.back -= 1
				row_ln(t, 0).wrapped = false
			} else {
				rotate_down(t, s, base, 0, bottom)
				r.back = 0
			}
		case n > 0:
			row_push(&r.before, row(t, r.y)[x0:x1], r.keep)
			for y in r.y ..< bottom do copy(row(t, y)[x0:x1], row(t, y + 1)[x0:x1])
			row_pop(t, &r.after, row(t, bottom)[x0:x1])
		case:
			row_push(&r.after, row(t, bottom)[x0:x1], r.keep)
			for y := bottom; y > r.y; y -= 1 do copy(row(t, y)[x0:x1], row(t, y - 1)[x0:x1])
			row_pop(t, &r.before, row(t, r.y)[x0:x1])
		}
	}
	moved := screen_top_abs(t) - top // lines that went into the scrollback took their images along
	for &p in t.gfx.placements do if p.parent == 0 {
		if p.region == r.id do p.abs_row += moved - i64(n)
		else if p.abs_row >= top do p.abs_row += moved
	}
	region_prune(t, r, IN_SCROLLBACK if feeds else len(r.before), len(r.after), false)
	t.dirty = true
}

@(private = "file")
region_scroll :: proc(t: ^Term, r: ^Region, d: i64) {
	asked := d
	d := clamp(r.pos + d, -POS_MAX, POS_MAX) - r.pos
	if d == 0 && asked != 0 do return // at the end of the range
	h, m := i64(t.cell_h), i64(r.off) - d
	n := i64(0)
	if d > 0 && m < 0 do n = div_ceil(-m, h)
	else if d <= 0 && m > 0 do n = -div_ceil(m, h) // d = 0 too: programs compute the same
	r.off = int(m + n * h)
	r.pos, r.row = r.pos + d, r.row + n
	region_shift(t, r, int(n))
}

@(private = "file")
region_scroll_to :: proc(t: ^Term, r: ^Region, pos: i64) {
	h := i64(t.cell_h)
	lo, hi := math.floor_div(pos, h), div_ceil(pos, h)
	to := hi if pos > r.pos || (pos == r.pos && r.row >= hi) else lo
	n := to - r.row
	r.off, r.pos, r.row = int(to * h - pos), pos, to
	region_shift(t, r, int(n))
}

@(private = "file")
div_ceil :: proc(a, b: i64) -> i64 {return -math.floor_div(-a, b)}

// OSC 2254 ; key=value : key=value ... Caller holds t.mu.
region_command :: proc(t: ^Term, s: string) {
	action, dir, asked := u8(0), u8('v'), u8(0)
	v: [128]i64
	has: [128]bool
	v['x'], v['y'], v['k'] = 1, 1, 1
	strange := false // unknown keys end every command but a query
	rest := s
	for kv in strings.split_iterator(&rest, ":") {
		if len(kv) < 3 || kv[1] != '=' || kv[0] >= 128 do return
		key, val := kv[0], kv[2:]
		has[key] = true
		switch key {
		case 'a', 'o', 'e':
			if len(val) != 1 do return
			switch key {
			case 'a': action = val[0]
			case 'o': dir = val[0]
			case 'e': asked = val[0]
			}
		case 'i', 'x', 'y', 'w', 'h', 'k', 'p', 'd', 'P':
			n, ok := strconv.parse_i64_of_base(val, 10)
			if !ok || abs(n) > POS_MAX do return
			v[key] = n
		case:
			strange = true
		}
	}
	if (dir != 'v' && dir != 'h') || v['i'] < 0 || v['x'] < 1 || v['y'] < 1 || v['k'] < 1 || v['w'] < 0 || v['h'] < 0 || (v['p'] != 0 && v['p'] != 1) do return
	if strange && action != 'q' do return
	found := -1
	for r, i in t.regions do if r.id == int(v['i']) do found = i
	switch action {
	case 'd':
		if v['i'] == 0 || dir == 'h' || t.cell_h <= 0 do return
		r := Region{id = int(v['i']), x = int(v['x']) - 1, y = int(v['y']) - 1, w = int(v['w']), h = int(v['h']), private = v['p'] == 1, pos = v['P']}
		if r.w == 0 do r.w = t.cols - r.x
		if r.h == 0 do r.h = t.rows - r.y
		if r.w <= 0 || r.h <= 0 || r.x + r.w > t.cols || r.y + r.h > t.rows || r.pos % i64(t.cell_h) != 0 do return
		for o, i in t.regions do if i != found && r.x < o.x + o.w && o.x < r.x + r.w && r.y < o.y + o.h && o.y < r.y + r.h do return
		if found < 0 && len(t.regions) >= MAX_REGIONS do return
		r.keep, r.row = min(int(v['k']), r.h), r.pos / i64(t.cell_h)
		if found >= 0 do region_remove(t, found)
		if !t.use_alt do folds_open_from(t, t.total_pushed) // rows of the view are rows of the screen again
		append(&t.regions, r)
		t.dirty = true
	case 's':
		if found < 0 do return
		if has['P'] do region_scroll_to(t, &t.regions[found], v['P'])
		else do region_scroll(t, &t.regions[found], v['d'])
		t.dirty = true
	case 'r':
		if !has['i'] do regions_clear(t)
		else if found >= 0 do region_remove(t, found)
	case 'q':
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "\x1b]2254;a=q")
		switch {
		case has['e']:
			Key :: struct {key: u8, usual: i64}
			keys: []Key
			switch asked {
			case 'd': keys = {{'x', 1}, {'y', 1}, {'w', 0}, {'h', 0}, {'k', 1}, {'p', 0}, {'P', 0}}
			case 's': keys = {{'d', 0}, {'P', min(i64)}}
			case 'r', 'q':
			case: asked = 0
			}
			if asked != 0 do fmt.sbprintf(&b, ":e=%c", asked)
			for k in keys do if has[k.key] && v[k.key] != k.usual do fmt.sbprintf(&b, ":%c=%d", k.key, v[k.key])
		case v['i'] > 0:
			fmt.sbprintf(&b, ":i=%d", v['i'])
			if found >= 0 {
				r := &t.regions[found]
				before := min(r.back, t.primary.count - t.rows) if region_feeds(t, r) else len(r.before)
				fmt.sbprintf(&b, ":P=%d:r=%d:b=%d:f=%d", r.pos, r.off, before, len(r.after))
			}
		case:
			fmt.sbprintf(&b, ":n=%d", MAX_REGIONS)
		}
		strings.write_string(&b, "\x1b\\")
		reply(t, strings.to_string(b))
	}
}

// Whether the view shows the rows of the screen where the program has them.
@(private = "file")
regions_shown :: proc(t: ^Term) -> bool {
	return t.view_off == 0 && (t.use_alt || len(t.folds) == 0 || t.folds[len(t.folds) - 1][1] <= t.total_pushed)
}

// The region a cell of the screen is in, if it is drawn there.
region_at :: proc(t: ^Term, x, y: int) -> ^Region {
	if regions_shown(t) do for &r in t.regions do if x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h do return &r
	return nil
}

// Row of the cell drawn at pixel py of the grid, when cell (x, y) is where it would be without regions.
region_row :: proc(t: ^Term, x, y, py: int) -> int {
	r := region_at(t, x, y)
	return clamp(math.floor_div(py - r.off, max(t.cell_h, 1)), r.y, r.y + r.h - 1) if r != nil else y
}

// ---------- drawing ----------

// Nothing to draw, not even a background: the first loop of the renderer skips tails of wide characters.
@(private = "file")
HOLE :: Cell{_a = {wide = 2}}

// The regions that are between two rows, as pictures of their own: drawn moved and cut off at their edges,
// with the kept row that is half visible. The picture of the pane gets holes there. Caller holds t.mu.
regions_snap :: proc(t: ^Term, s: ^Snap) -> []Snap {
	if len(t.regions) == 0 || s.vis != 0 || !regions_shown(t) do return nil
	shifted := make([dynamic]Region, context.temp_allocator)
	for &r in t.regions {
		alone := r.off != 0
		for p in t.gfx.placements { // an image that reaches beyond the region is cut off at its edge
			if alone do break
			y := int(p.abs_row - s.top)
			alone = p.parent == 0 && (y < r.y || y + p.rows > r.y + r.h) && region_has(t, &r, p)
		}
		if alone do append(&shifted, r)
	}
	s.shifted = shifted[:]
	out := make([]Snap, len(shifted), context.temp_allocator)
	for &r, k in shifted {
		edge: []Cell
		if r.off < 0 {if len(r.after) > 0 do edge = r.after[len(r.after) - 1]
		} else if region_feeds(t, &r) {if r.back > 0 do edge, _ = abs_line(t, s.top - 1)
		} else if r.off > 0 && len(r.before) > 0 do edge = r.before[len(r.before) - 1]
		snap_names(t, s, edge)
		p := &out[k]
		n := r.h + 1
		lines, abs, hl := make([][]Cell, n, context.temp_allocator), make([]i64, n, context.temp_allocator), make([][]u8, n, context.temp_allocator)
		y0 := r.y - (1 if r.off > 0 else 0)
		for i in 0 ..< n {
			y := y0 + i
			l := make([]Cell, s.cols, context.temp_allocator)
			for &c in l do c = HOLE
			lines[i], abs[i] = l, min(i64)
			if y < r.y || y >= r.y + r.h {copy(l[r.x:r.x + r.w], edge); continue}
			from := s.lines[y][r.x:r.x + r.w]
			copy(l[r.x:], from)
			for &c in from do c = HOLE
			abs[i], hl[i] = s.abs[y], s.hl[y]
		}
		p^ = s^
		p.lines, p.abs, p.hl, p.y0, p.part = lines, abs, hl, y0, k + 1
		p.frac = f32(r.off) / f32(max(t.cell_h, 1))
		p.cursor_here = s.cx >= r.x && s.cx < r.x + r.w && s.cy >= r.y && s.cy < r.y + r.h
	}
	for &p in out {
		p.clusters, p.links = s.clusters, s.links // a map may have grown since
		if p.cursor_here do s.cursor_here = false
	}
	return out
}

// The picture an image belongs to: 0 or 1 + index in `shifted`.
// shortcut: an image placed relative to another one goes by its own place, not by that of the first image in the chain.
region_owner :: proc(t: ^Term, shifted: []Region, row: i64, col: int, p: Placement) -> int {
	p := p
	p.abs_row, p.col = row, col
	for &r, k in shifted do if region_has(t, &r, p) do return k + 1
	return 0
}
