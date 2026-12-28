package kuraokami

import "base:intrinsics"
import "core:encoding/base64"
import "core:fmt"
import "core:simd"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:time"
import "core:unicode"
import "core:unicode/utf8"

// Color encoding (25 bits, so it packs into a Cell): 0xRRGGBB, or bit 24 set = special:
// palette index in the low byte (PAL), or with bit 8 also set the default color (DEF: bit 0 = 0 fg, 1 bg).
// Test DEF first: a default color also has the PAL bit.
PAL :: u32(1 << 24)
DEF :: u32(1 << 24 | 1 << 8)
DEF_FG :: DEF | 0
DEF_BG :: DEF | 1

// Cell.ch values >= CLUSTER_BASE index Term.clusters (grapheme clusters: combining marks, ZWJ emoji, flags).
CLUSTER_BASE :: rune(0x110000)

Attr :: enum u8 {
	Bold,
	Dim,
	Italic,
	Underline,
	Blink,
	Inverse,
	Hidden,
	Strike,
}
Attrs :: bit_set[Attr;u8]

// 12 bytes, not 16: the scrollback is memory-bandwidth bound. Three u32 bit_fields (integer-backed
// fields compile to plain shifts and masks). Use c.ch, c.fg, c.bg, c.wide directly; the attributes are a
// raw byte (a bit_set cannot be a bit_field member): attrs() reads them, attr_bits is the storage;
// the 14-bit link id spans two words: cell_link() / set_link().
Cell :: struct {
	using _a: bit_field u32 {
		ch:        rune | 22, // code point, or CLUSTER_BASE + cluster index (< 65536)
		wide:      u8   | 2, // 0 normal, 1 wide head, 2 wide tail, 3 spacer left when a wide char wrapped
		attr_bits: u8   | 8, // Attrs
	},
	using _b: bit_field u32 {
		fg:      u32 | 25,
		link_hi: u16 | 7,
	},
	using _c: bit_field u32 {
		bg:      u32 | 25,
		link_lo: u16 | 7,
	},
}
#assert(size_of(Cell) == 12)

MAX_LINKS :: 1 << 14 // Link ids (0 = none)

Underline_Style :: enum u8 {None, Single, Double, Curly, Dotted, Dashed} // the values of SGR 4:n

// What does not fit into a cell and few cells have: the target of an OSC 8 link, and an underline that is
// not a plain one in the text color. Cells hold the index into Term.links.
Link :: struct {
	uri:      string, // "" = no link, only the underline
	ul_color: u32, // DEF_FG = the text color
	ul:       Underline_Style,
}

attrs :: #force_inline proc "contextless" (c: Cell) -> Attrs {return transmute(Attrs)c.attr_bits}
attr_mask :: #force_inline proc "contextless" (a: Attrs) -> u8 {return transmute(u8)a}
cell_link :: #force_inline proc "contextless" (c: Cell) -> u16 {return c.link_hi << 7 | c.link_lo}
set_link :: #force_inline proc "contextless" (c: ^Cell, id: u16) {c.link_hi, c.link_lo = id >> 7, id & 0x7f}

mk_cell :: #force_inline proc "contextless" (ch: rune, fg, bg: u32) -> (c: Cell) {
	c.ch, c.fg, c.bg = ch, fg, bg
	return
}

BLANK :: Cell{_a = {ch = ' '}, _b = {fg = DEF_FG}, _c = {bg = DEF_BG}}

Line :: struct {
	cells:   []Cell,
	pack:    []u8, // the line in compressed form (then cells is nil), see scrollback_pack.odin
	wrapped: bool, // continues on the next line (soft wrap) - drives reflow and copy
}

// Ring of lines; screen row y lives at index count-rows+y.
Ring :: struct {
	buf:   []Line,
	head:  int,
	count: int,
	repack: bool, // a packed line was read (and so expanded) again
}

// (head + i) % len without the division (20-40 cycles, on every cell write): head < len and i is
// almost always < len, so this is one predictable compare.
ring_idx :: #force_inline proc(r: ^Ring, i: int) -> int {
	idx, n := r.head + i, len(r.buf)
	for idx >= n do idx -= n
	return idx
}

ring_ln :: #force_inline proc(r: ^Ring, i: int) -> ^Line {
	l := &r.buf[ring_idx(r, i)]
	if l.pack != nil {
		line_unpack(l)
		r.repack = true
	}
	return l
}

ring_line :: #force_inline proc(r: ^Ring, i: int) -> []Cell {
	return ring_ln(r, i).cells
}

new_line :: proc(cols: int) -> Line {
	l := Line {
		cells = cells_alloc(cols),
	}
	for &c in l.cells do c = BLANK
	return l
}

ring_make :: proc(cap_, cols, rows: int) -> Ring {
	r := Ring {
		buf = make([]Line, max(cap_, rows)),
	}
	for i in 0 ..< rows do r.buf[i] = new_line(cols)
	r.count = rows
	return r
}

ring_free :: proc(r: ^Ring) {
	for l in r.buf {cells_free(l.cells); delete(l.pack)}
	delete(r.buf)
}

Parse_State :: enum u8 {
	Ground,
	Esc,
	Esc_Inter,
	Csi,
	Osc,
	Osc_Esc,
	Str,
	Str_Esc,
}

Saved :: struct {
	x, y:    int,
	pen:     Cell,
	origin:  bool,
	charset: bool,
	ul:       Underline_Style,
	ul_color: u32,
}

Term :: struct {
	mu:                                                                                                         sync.Mutex,
	cols,
	rows:                                                                                                 int,
	primary,
	alt:                                                                                               Ring,
	use_alt:                                                                                                    bool,
	scrollback:                                                                                                 int,
	cx,
	cy:                                                                                                     int,
	wrap_pending:                                                                                               bool,
	pen:                                                                                                        Cell,
	ul:                                                                                                         Underline_Style, // of the pen, with the Underline attribute
	ul_color:                                                                                                   u32,
	saved,
	saved_alt:                                                                                           Saved,
	top,
	bot:                                                                                                   int,
	tabs:                                                                                                       []bool,
	// modes
	app_cursor,
	app_keypad,
	bracketed,
	focus_events,
	mouse_sgr,
	autowrap,
	origin,
	insert,
	reverse,
	sync_output: bool,
	graphemes:   bool, // mode 2027: grapheme clusters by the book, emoji are always two cells wide
	sync_since:  time.Tick, // mode 2026 is honored for at most 1 s (a program that dies mid-frame must not freeze the pane)
	cursor_hidden:                                                                                              bool,
	alt_scroll:                                                                                                 bool,
	mouse_mode:                                                                                                 int, // 0, 1000, 1002, 1003
	cursor_shape:                                                                                               int, // 0/1/2 block, 3/4 underline, 5/6 bar
	charset_g0_line:                                                                                            bool,
	last_char:                                                                                                  rune,
	// kitty keyboard protocol: flag stacks for main/alt screens
	kb_stack:                                                                                                   [2][16]u8,
	kb_depth:                                                                                                   [2]int,
	// grapheme clusters
	clusters:                                                                                                   [dynamic]string,
	cluster_ids:                                                                                                map[string]rune,
	// view
	view_off:                                                                                                   int, // lines scrolled back
	total_pushed:                                                                                               i64, // lines ever pushed off the top of primary (absolute line base)
	// Deferred blanking (see flush_pending): row pend-1 of the screen holds real cells only in [0, pend_w);
	// the rest is stale and becomes pend_blank when flushed. pend == 0: nothing pending. Never set outside term_feed.
	ul_fancy: bool, // ul or ul_color is more than a plain underline
	pend, pend_w: int,
	pend_blank: Cell,
	dirty:                                                                                                      bool,
	// parser
	state:                                                                                                      Parse_State,
	params:                                                                                                     [32]int,
	sub:                                                                                                        [32]bool, // param i was introduced with ':'
	nparams:                                                                                                    int,
	priv:                                                                                                       u8,
	inter:                                                                                                      u8,
	strbuf:                                                                                                     [dynamic]u8,
	str_overflow:                                                                                               bool, // sequence exceeded its cap: discard instead of executing
	str_kind:                                                                                                   u8, // 'P' DCS, '_' APC, '^' PM, 'X' SOS
	utf8buf:                                                                                                    [4]u8,
	utf8len,
	utf8need:                                                                                          int,
	// metadata (read by UI thread under mu)
	title:                                                                                                      string,
	title_changed:                                                                                              bool,
	cwd:                                                                                                        string,
	clipboard_set:                                                                                              string,
	cursors:                                                                                                    map[u32]u8, // extra cursors: cursor_key -> shape 1 2 3 29
	cursors_fg, cursors_bg:                                                                                     Cursor_Color,
	unseen, vis_notify:                                                                                         bool, // nobody can see the pane; it wants to know (mode 2033)
	contexts:                                                                                                   [dynamic]Context, // OSC 3008, outermost first
	container:                                                                                                  string, // command into the container of OWN_CONTEXT (container.odin)
	typed:                                                                                                      string, // sent once the shell reads its first line: earlier it would be echoed twice
	paste_mime:                                                                                                 bool, // mode 5522
	paste_pw:                                                                                                   string, // one-time password of the last paste (UI thread)
	paste_primary:                                                                                              bool,
	clip_write:                                                                                                 ^Clip_Write, // being received
	clip_reqs:                                                                                                  [dynamic]Clip_Request,
	note_parts, notes:                                                                                          [dynamic]^Note, // OSC 99: incomplete, ready
	clipboard_pending:                                                                                          bool,
	bell:                                                                                                       bool,
	notify:                                                                                                     [dynamic]string,
	links:                                                                                                      [dynamic]Link,
	link_ids:                                                                                                   map[Link]u16,
	cur_link:                                                                                                   u16, // id for uri + ul + ul_color
	uris:                                                                                                       map[string]string, // owns the link targets; equal ones share a string
	cur_uri:                                                                                                    string, // OSC 8, owned by links
	marks:                                                                                                      [dynamic]Mark, // one per shell prompt, oldest first (OSC 133)
	folds:                                                                                                      [dynamic][2]i64, // lines the view leaves out (fold.odin)
	regions:                                                                                                    [dynamic]Region, // OSC 2254 (scroll_region.odin)
	token_id:                                                                                                   string, // OSC 5524 request waiting for its answer (activation.odin)
	pressed:                                                                                                    f64, // when the user last pressed something in it; UI thread
	region_busy:                                                                                                bool, // a region is moving its own rows
	sel_stale:                                                                                                  bool, // text moved under the selection (UI thread drops it)
	progress:                                                                                                   Progress, // OSC 9;4
	color_notify:                                                                                               bool, // mode 2031: tell the program when the theme turns light or dark
	pack_pos:                                                                                                   i64, // lines before this one have been through compression
	cmd_start:                                                                                                  time.Tick, // OSC 133;C
	cmd_end, bell_at:                                                                                           time.Tick, // for shaders
	cmd_status:                                                                                                 int,
	size_notify:                                                                                                bool, // mode 2048: tell the program when the size changes
	size_told:                                                                                                  [4]int, // the last report
	ime_off:                                                                                                    bool, // mode 737769 reset: keys go to the program, not to the input method
	modes_saved:                                                                                                map[int]bool, // CSI ? Pm s
	dnd:                                                                                                        ^Dnd, // OSC 72, made when a program uses it
	pointers:                                                                                                   [2][POINTER_STACK]u8, // OSC 22, main and alternate screen: index into POINTERS + 1, 0 = the usual shape
	pointer_depth:                                                                                              [2]int,
	cmd_running:                                                                                                bool,
	cmd_done:                                                                                                   Cmd_Done, // set on OSC 133;D, consumed by the UI thread
	agent:           Agent, // AI coding agent running in this pane (agent.odin)
	program:         bool, // runs a given command, not the shell
	pane_id:         int, // stable id for `kuraokami ctl`
	palette:                                                                                                    [256]u32,
	fg_color,
	bg_color,
	cursor_color:                                                                           u32,
	// graphics
	cell_w,
	cell_h:                                                                                             int,
	gfx:                                                                                                        Graphics,
	// io
	pty:                                                                                                        Pty,
	exited:                                                                                                     bool,
	closing:                                                                                                    bool, // atomic: pane closed, the reader must stop touching the fd
	rec:          ^Recording, // writing down what the program prints
	trig_on:      bool, // lines above trig_at were checked for triggers
	trig_at:      i64,
	trig_last:    string, // latest notification of a trigger, and when
	trig_time:    f64,
	refs:                                                                                                       i32, // atomic: UI + reader + writer threads; the last one to let go frees the Term
	wq:                                                                                                         [dynamic]u8, // pending input for the PTY (pty_queue.odin)
	wmu:                                                                                                        sync.Mutex,
	wcond:                                                                                                      sync.Cond,
	reply:                                                                                                      [dynamic]u8,
}

palette_reset :: proc(t: ^Term) {
	for i in 0 ..< 16 do t.palette[i] = cfg.palette[i]
	lv := [6]u32{0, 95, 135, 175, 215, 255}
	for i in 0 ..< 216 {
		t.palette[16 + i] = lv[i / 36] << 16 | lv[(i / 6) % 6] << 8 | lv[i % 6]
	}
	for i in 0 ..< 24 {
		g := u32(8 + i * 10)
		t.palette[232 + i] = g << 16 | g << 8 | g
	}
	t.fg_color, t.bg_color, t.cursor_color = cfg.fg, cfg.bg, cfg.cursor
}

term_init :: proc(t: ^Term, cols, rows: int) {
	t.cols, t.rows = cols, rows
	t.scrollback = cfg.scrollback
	t.primary = ring_make(rows + t.scrollback, cols, rows)
	t.alt = ring_make(rows, cols, rows)
	t.pen = BLANK
	t.ul_color = DEF_FG
	t.saved.pen, t.saved.ul_color, t.saved_alt.pen, t.saved_alt.ul_color = BLANK, DEF_FG, BLANK, DEF_FG
	t.top, t.bot = 0, rows - 1
	t.autowrap = true
	t.alt_scroll = true
	t.tabs = make([]bool, cols)
	for i := 0; i < cols; i += 8 do t.tabs[i] = true
	append(&t.links, Link{})
	palette_reset(t)
	t.dirty = true
}

term_destroy :: proc(t: ^Term) {
	defer {ring_free(&t.primary); ring_free(&t.alt)}
	delete(t.tabs)
	delete(t.strbuf)
	delete(t.title)
	delete(t.cwd)
	delete(t.clipboard_set)
	delete(t.agent.name)
	delete(t.agent.detail)
	for s in t.uris do delete(s)
	delete(t.uris)
	delete(t.links)
	delete(t.link_ids)
	delete(t.modes_saved)
	dnd_free(t)
	for s in t.clusters do delete(s)
	delete(t.clusters)
	delete(t.cluster_ids)
	for m in t.marks do delete(m.cmd)
	delete(t.marks)
	delete(t.folds)
	regions_clear(t)
	delete(t.regions)
	delete(t.token_id)
	delete(t.reply)
	delete(t.wq)
	for m in t.notify do delete(m)
	delete(t.notify)
	delete(t.trig_last)
	record_stop(t)
	delete(t.cursors)
	for c in t.contexts do delete(c.id)
	delete(t.contexts)
	delete(t.container)
	delete(t.typed)
	delete(t.paste_pw)
	clip_write_free(t.clip_write)
	for r in t.clip_reqs do clip_request_free(r)
	delete(t.clip_reqs)
	for n in t.note_parts do note_free(n)
	delete(t.note_parts)
	for n in t.notes do note_free(n)
	delete(t.notes)
	gfx_destroy(&t.gfx)
}

screen :: #force_inline proc(t: ^Term) -> ^Ring {
	return &t.alt if t.use_alt else &t.primary
}

row :: #force_inline proc(t: ^Term, y: int) -> []Cell {
	r := screen(t)
	return ring_line(r, r.count - t.rows + y)
}

row_ln :: #force_inline proc(t: ^Term, y: int) -> ^Line {
	r := screen(t)
	return ring_ln(r, r.count - t.rows + y)
}

blank_cell :: #force_inline proc(t: ^Term) -> Cell {
	// Erased cells take the current background (BCE), like xterm.
	return mk_cell(' ', t.pen.fg, t.pen.bg)
}

// A new line at the bottom (scroll) or one erased with EL 2 at column 0 is usually overwritten from the left
// right away. Instead of blanking all of it and then writing text over the blanks (two passes over memory
// that is not in cache: the scrollback ring is larger than L2), it is marked pending: printable ASCII runs
// written at the pending edge extend [0, pend_w), and everything else first blanks the rest of the row.
// term_feed flushes before returning, so nothing outside the parser ever sees a pending row.
flush_pending :: #force_inline proc(t: ^Term) {
	if t.pend != 0 do flush_pending_slow(t)
}

flush_pending_slow :: proc(t: ^Term) {
	l := row(t, t.pend - 1)
	if t.pend_w < len(l) do fill_cells(l[t.pend_w:], t.pend_blank)
	t.pend = 0
}

// About to write at the cursor: if that is the pending row at or past the written edge, blank only the gap
// before the cursor and keep the row pending (the caller writes from cx and moves pend_w past what it wrote).
// Cells from cx on are stale then, so they hold no wide halves to clean up. Otherwise flush.
pend_reach :: #force_inline proc(t: ^Term) -> bool {
	if t.pend == t.cy + 1 && t.cx >= t.pend_w {
		if t.cx > t.pend_w do fill_cells(row(t, t.cy)[t.pend_w:t.cx], t.pend_blank)
		t.pend_w = t.cx
		return true
	}
	flush_pending(t)
	return false
}

set_pending :: proc(t: ^Term, y: int) {
	flush_pending(t)
	row_ln(t, y).wrapped = false
	t.pend, t.pend_w, t.pend_blank = y + 1, 0, blank_cell(t)
}

clear_cells :: proc(t: ^Term, l: []Cell) {
	fill_cells(l, blank_cell(t))
}

// After cells were shifted or erased in the middle of a row, a wide character may have lost one half
// (ICH pushing a tail off the edge, DCH or ECH starting on a tail). Blank any orphaned half, so the
// renderer, selection and reflow never meet a head without its tail or a tail without its head.
fix_wide :: proc(t: ^Term, l: []Cell) {
	for x in 0 ..< len(l) {
		switch l[x].wide {
		case 1: if x + 1 >= len(l) || l[x + 1].wide != 2 do l[x] = blank_cell(t)
		case 2: if x == 0 || l[x - 1].wide != 1 do l[x] = blank_cell(t)
		}
	}
}

clear_row :: proc(t: ^Term, y: int) {
	ln := row_ln(t, y)
	clear_cells(t, ln.cells)
	ln.wrapped = false
}

// Rotate screen rows [a,b] up by one inside the ring: row a moves to b and is cleared.
rotate_up :: proc(t: ^Term, r: ^Ring, base, a, b: int) {
	first := ring_ln(r, base + a)^
	for y in a ..< b do ring_ln(r, base + y)^ = ring_ln(r, base + y + 1)^
	ring_ln(r, base + b)^ = first
	clear_cells(t, first.cells)
	ring_ln(r, base + b).wrapped = false
}

// The other way: row b moves to a and is cleared.
rotate_down :: proc(t: ^Term, r: ^Ring, base, a, b: int) {
	last := ring_ln(r, base + b)^
	for y := b; y > a; y -= 1 do ring_ln(r, base + y)^ = ring_ln(r, base + y - 1)^
	ring_ln(r, base + a)^ = last
	clear_cells(t, last.cells)
	ring_ln(r, base + a).wrapped = false
}

// Rows a..b of the screen are about to move without the lines keeping their numbers.
rows_moving :: proc(t: ^Term, a, b: int) {
	folds_open_from(t, t.total_pushed + i64(a))
	if len(t.regions) > 0 do regions_moved(t, a, b)
}

// Scroll region [top,bot] up by n lines. Full-screen scrolls on primary feed scrollback.
scroll_up :: proc(t: ^Term, n: int) {
	n := min(n, t.bot - t.top + 1)
	r := screen(t)
	flush_pending(t)
	if !t.use_alt && t.top == 0 && t.bot == t.rows - 1 {
		for k in 0 ..< n {
			if r.count < len(r.buf) {
				ln := ring_ln(r, r.count) // may hold a line dropped by "clear scrollback"
				if len(ln.cells) != t.cols {
					cells_free(ln.cells)
					ln.cells = cells_alloc(t.cols)
				}
				if k < n - 1 do clear_cells(t, ln.cells)
				ln.wrapped = false
				r.count += 1
			} else {
				old := &r.buf[r.head]
				r.head = (r.head + 1) % len(r.buf)
				if old.pack != nil {
					delete(old.pack)
					old.pack = nil
					old.cells = cells_alloc(t.cols)
				}
				if k < n - 1 do clear_cells(t, old.cells)
				old.wrapped = false
			}
			t.total_pushed += 1
			if t.view_off > 0 do t.view_off = min(t.view_off + 1, r.count - t.rows)
		}
		if n > 0 do set_pending(t, t.rows - 1) // the new bottom line: blanked lazily
		if len(t.regions) > 0 do regions_moved(t, 0, t.rows - 1, n)
		return
	}
	rows_moving(t, t.top, t.bot)
	base := r.count - t.rows
	for _ in 0 ..< n do rotate_up(t, r, base, t.top, t.bot)
	gfx_shift_rows(t, t.top, t.bot, -n)
}

scroll_down :: proc(t: ^Term, n: int) {
	flush_pending(t)
	n := min(n, t.bot - t.top + 1)
	r := screen(t)
	rows_moving(t, t.top, t.bot)
	for _ in 0 ..< n do rotate_down(t, r, r.count - t.rows, t.top, t.bot)
	gfx_shift_rows(t, t.top, t.bot, n)
}

linefeed :: proc(t: ^Term) {
	if t.cy == t.bot do scroll_up(t, 1)
	else if t.cy < t.rows - 1 do t.cy += 1
}

// ---------- resize & reflow ----------

is_blank :: #force_inline proc(c: Cell) -> bool {
	return c.ch == ' ' && c.bg == DEF_BG && c.attr_bits == 0 && cell_link(c) == 0
}

// Rewrap every logical line of the primary screen to the new width, tracking the cursor.
// line_map (optional, len r.count): receives the new ring index of each old line (-1 if dropped),
// so anchors such as images and prompt marks can follow their text.
reflow :: proc(
	t: ^Term,
	r: ^Ring,
	cols, rows, cap_: int,
	line_map: []int = nil,
) -> (
	Ring,
	int,
	int,
) {
	ci := r.count - t.rows + t.cy
	out := make([dynamic]Line)
	defer delete(out)
	cells := make([dynamic]Cell)
	defer delete(cells)
	cur_row, cur_col := -1, 0
	i := 0
	for i < r.count {
		j := i
		for j < r.count - 1 && ring_ln(r, j).wrapped do j += 1
		out_first := len(out)
		clear(&cells)
		cur_off := -1
		for k in i ..= j {
			if k == ci do cur_off = len(cells) + t.cx
			append(&cells, ..ring_line(r, k))
		}
		n := len(cells)
		for n > 0 && is_blank(cells[n - 1]) do n -= 1
		if cur_off >= 0 do n = max(n, min(cur_off + 1, len(cells)))
		pos := 0
		for {
			ln := new_line(cols)
			x := 0
			for pos < n && x < cols {
				c := cells[pos]
				if c.wide >= 2 {pos += 1; continue} 	// orphan tail or wrap spacer
				if c.wide == 1 {
					if x == cols - 1 do break // wide char moves to the next row
					ln.cells[x] = c
					if pos + 1 < len(cells) do ln.cells[x + 1] = cells[pos + 1]
					if pos == cur_off ||
					   pos + 1 ==
						   cur_off {cur_row, cur_col = len(out), x + (1 if pos + 1 == cur_off else 0)}
					x += 2
					pos += 2
					continue
				}
				ln.cells[x] = c
				if pos == cur_off {cur_row, cur_col = len(out), x}
				x += 1
				pos += 1
			}
			ln.wrapped = pos < n
			append(&out, ln)
			if pos >= n do break
		}
		if cur_off >= 0 && cur_row < 0 {cur_row, cur_col = len(out) - 1, min(cur_off, cols - 1)}
		if line_map != nil do for k in i ..= j do line_map[k] = out_first + min(k - i, len(out) - out_first - 1)
		i = j + 1
	}
	if cur_row < 0 do cur_row = len(out) - 1
	// Keep non-blank lines below the cursor (at most a screenful); trailing blank lines are dropped
	// so growing content uses the empty space instead of pushing history into scrollback.
	last := cur_row
	for k in cur_row + 1 ..< len(out) {
		for cl in out[k].cells do if !is_blank(cl) {last = k; break}
	}
	keep := min(len(out), last + 1, cur_row + rows)
	for k in keep ..< len(out) do cells_free(out[k].cells)
	resize(&out, keep)
	for len(out) < rows do append(&out, new_line(cols))
	start := max(0, len(out) - cap_)
	if line_map != nil do for &m in line_map do m = m - start if m >= start && m < len(out) else -1
	for k in 0 ..< start do cells_free(out[k].cells)
	nr := Ring {
		buf = make([]Line, max(cap_, rows)),
	}
	for k in start ..< len(out) {
		nr.buf[nr.count] = out[k]
		nr.count += 1
	}
	cy := (cur_row - start) - (nr.count - rows)
	return nr, clamp(cy, 0, rows - 1), clamp(cur_col, 0, cols - 1)
}

// Non-reflowing resize (alt screen): keeps lines up to the cursor, truncates/pads columns.
ring_resize :: proc(t: ^Term, r: ^Ring, cap_, cols, rows, cy: int) -> (Ring, int) {
	oldrows := t.rows
	through := r.count - oldrows + cy + 1
	after := min(oldrows - cy - 1, max(0, rows - (cy + 1)))
	n := through + after
	start := max(0, n - cap_)
	nr := Ring {
		buf = make([]Line, max(cap_, rows)),
	}
	for i in start ..< n {
		src := ring_line(r, i)
		dst := new_line(cols)
		for x in 0 ..< min(cols, len(src)) do dst.cells[x] = src[x]
		if cols < len(src) && dst.cells[cols - 1].wide == 1 do dst.cells[cols - 1] = BLANK
		nr.buf[nr.count] = dst
		nr.count += 1
	}
	for nr.count < rows {
		nr.buf[nr.count] = new_line(cols)
		nr.count += 1
	}
	cur_idx := through - 1 - start
	new_cy := cur_idx - (nr.count - rows)
	return nr, clamp(new_cy, 0, rows - 1)
}

term_resize :: proc(t: ^Term, cols, rows: int) {
	if cols == t.cols && rows == t.rows do return
	cols, rows := max(cols, 2), max(rows, 1)
	if t.rec != nil do record_event(t.rec, "r", transmute([]u8)fmt.tprintf("%dx%d", cols, rows))
	if cols != t.cols do t.trig_on = false // lines get new numbers
	regions_clear(t)
	old_sb := t.primary.count - t.rows
	np: Ring
	pcy, pcx: int
	old_base := t.total_pushed - i64(old_sb) // absolute line number of ring index 0
	line_map := make([]int, t.primary.count, context.temp_allocator)
	if t.use_alt {
		// Reflow primary using the saved cursor.
		scx, scy := t.cx, t.cy
		t.cx, t.cy = min(t.saved.x, t.cols - 1), min(t.saved.y, t.rows - 1)
		np, pcy, pcx = reflow(t, &t.primary, cols, rows, rows + t.scrollback, line_map)
		t.cx, t.cy = scx, scy
	} else {
		np, pcy, pcx = reflow(t, &t.primary, cols, rows, rows + t.scrollback, line_map)
	}
	na, acy := ring_resize(t, &t.alt, rows, cols, rows, t.cy if t.use_alt else 0)
	t.total_pushed += i64((np.count - rows) - old_sb)
	remap_anchors(t, line_map, old_base, t.total_pushed - i64(np.count - rows))
	ring_free(&t.primary)
	ring_free(&t.alt)
	t.primary, t.alt = np, na
	if t.use_alt {
		t.cy = acy
		t.cx = min(t.cx, cols - 1)
		t.saved.y, t.saved.x = pcy, pcx
	} else {
		t.cy, t.cx = pcy, pcx
	}
	t.cols, t.rows = cols, rows
	t.top, t.bot = 0, rows - 1
	t.wrap_pending = false
	t.view_off = 0
	delete(t.tabs)
	t.tabs = make([]bool, cols)
	for i := 0; i < cols; i += 8 do t.tabs[i] = true
	folds_update(t)
	t.dirty = true
}

// ---------- writing characters ----------

DEC_LINE := [32]rune {
	'◆',
	'▒',
	'␉',
	'␌',
	'␍',
	'␊',
	'°',
	'±',
	'␤',
	'␋',
	'┘',
	'┐',
	'┌',
	'└',
	'┼',
	'⎺',
	'⎻',
	'─',
	'⎼',
	'⎽',
	'├',
	'┤',
	'┴',
	'┬',
	'│',
	'≤',
	'≥',
	'π',
	'≠',
	'£',
	'·',
	' ',
}

ZWJ :: rune(0x200D)

is_ri :: #force_inline proc(r: rune) -> bool {return r >= 0x1F1E6 && r <= 0x1F1FF}

// Text of a cell (single rune or grapheme cluster). Caller holds t.mu.
cell_text :: proc(t: ^Term, ch: rune, buf: ^[4]u8) -> string {
	if ch >= CLUSTER_BASE {
		id := int(ch - CLUSTER_BASE)
		return t.clusters[id] if id < len(t.clusters) else ""
	}
	b, n := utf8.encode_rune(ch)
	buf^ = b
	return string(buf[:n])
}

cluster_append :: proc(t: ^Term, c: ^Cell, r: rune) {
	if len(t.clusters) >= 65536 do return // shortcut: cap distinct clusters; beyond that extra marks are dropped
	buf: [4]u8
	s := strings.concatenate(
		{cell_text(t, c.ch, &buf), string(utf8.runes_to_string({r}, context.temp_allocator))},
		context.temp_allocator,
	)
	if id, ok := t.cluster_ids[s]; ok {c.ch = id; return}
	owned := strings.clone(s)
	id := CLUSTER_BASE + rune(len(t.clusters))
	append(&t.clusters, owned)
	t.cluster_ids[owned] = id
	c.ch = id
}

// Previous written cell (head of a wide char) or nil.
prev_cell :: proc(t: ^Term) -> ^Cell {
	x := t.cx if t.wrap_pending else t.cx - 1
	if x < 0 do return nil
	l := row(t, t.cy)
	if l[x].wide == 2 && x > 0 do x -= 1
	return &l[x]
}

last_rune :: proc(t: ^Term, ch: rune) -> (r: rune, count: int) {
	if ch < CLUSTER_BASE do return ch, 1
	buf: [4]u8
	s := cell_text(t, ch, &buf)
	for x in s {r = x; count += 1}
	return
}

// Fast path for printable ASCII (the bulk of output): no width lookup, no grapheme joining.
put_ascii :: proc(t: ^Term, b: u8) {
	if t.charset_g0_line || t.insert {put_char(t, rune(b)); return}
	if t.wrap_pending && t.autowrap {
		row_ln(t, t.cy).wrapped = true
		t.cx = 0
		linefeed(t)
	}
	t.wrap_pending = false
	fresh := pend_reach(t) // a single character (a space after SGR) keeps the row pending too
	l := row(t, t.cy)
	c := &l[t.cx]
	if fresh do t.pend_w += 1
	else if c.wide != 0 {put_char(t, rune(b)); return} 	// overwriting part of a wide char: slow path cleans up
	c^ = t.pen
	c.ch = rune(b)
	set_link(c, t.cur_link)
	t.last_char = rune(b)
	if t.cx + 1 >= t.cols do t.wrap_pending = true
	else do t.cx += 1
}

// A run of printable ASCII: one row lookup per row and a tight store loop instead of put_ascii per byte.
// Wrap transitions, autowrap off, insert mode, DEC line drawing and wide cells keep the per-byte path.
put_ascii_run :: proc(t: ^Term, s: []u8) {
	s := s
	if len(s) == 1 || t.charset_g0_line || t.insert || !t.autowrap {for b in s do put_ascii(t, b); return}
	outer: for len(s) > 0 {
		if t.wrap_pending {
			// put_ascii's wrap (autowrap is on here), then keep going in this loop: the new line is often pending
			row_ln(t, t.cy).wrapped = true
			t.cx, t.wrap_pending = 0, false
			linefeed(t)
		}
		l := row(t, t.cy)
		n := min(len(s), t.cols - t.cx)
		span := l[t.cx:t.cx + n]
		if pend_reach(t) {
			t.pend_w += n // what is under the span is stale: no wide halves to fix
		} else {
			for c in span do if c.wide != 0 {put_ascii(t, s[0]); s = s[1:]; continue outer}
		}
		c := t.pen
		set_link(&c, t.cur_link)
		#no_bounds_check for &dst, i in span {c.ch = rune(s[i]); dst = c} // i < n <= len(s)
		t.last_char = rune(s[n - 1])
		if t.cx + n >= t.cols {t.cx = t.cols - 1; t.wrap_pending = true} else do t.cx += n
		s = s[n:]
	}
}

// A run of ordinary 2- and 3-byte characters (CJK, kana, symbols), decoded inline and stored directly.
// Returns where it stopped: at anything put_char must handle (zero-width and joining characters, a
// cluster in the previous cell, wide halves to clean up, the row edge, 4-byte or invalid UTF-8).
put_utf8_run :: proc(t: ^Term, data: []u8, start: int) -> int {
	if t.insert || !t.autowrap || t.wrap_pending {flush_pending(t); return start}
	// On the pending row everything from the cursor on is stale: skip the wide-half checks there.
	if t.graphemes {flush_pending(t); return utf8_run(t, data, start, t.cols, true)}
	if !pend_reach(t) do return utf8_run(t, data, start, t.cols, false)
	end := utf8_run(t, data, start, t.cx, false)
	t.pend_w = max(t.pend_w, t.cx + 1 if t.wrap_pending else t.cx)
	return end
}

// Cells at check_to and after are not checked for wide halves (stale cells of a pending row).
// The cursor lives in locals: stores to the row could alias t, so t.cx would be reloaded per character.
// Printable ASCII between the characters (spaces, English words) stays in this loop too.
@(private = "file")
// No bounds checks inside: every data index is tested against len(data) and every cell index against
// cols (= len(l), checked on entry) before use. The fuzzer runs this with checks on.
utf8_run :: proc(t: ^Term, data: []u8, start, check_to: int, $GRAPHEMES: bool) -> int #no_bounds_check {
	l := row(t, t.cy)
	cx, cols := t.cx, t.cols
	if len(l) != cols || cx < 0 || cx >= cols || start < 0 do return start
	if cx > 0 {
		px := cx - 1
		if l[px].wide == 2 && px > 0 do px -= 1
		if l[px].ch >= CLUSTER_BASE do return start // may end in ZWJ: the next character could join it
		when GRAPHEMES do if may_join(l[px].ch) do return start
	}
	ascii_ok := !t.charset_g0_line // DEC line drawing remaps ASCII: leave that to put_ascii
	c := t.pen
	set_link(&c, t.cur_link)
	i := start
	last := t.last_char
	wrap := false
	loop: for i < len(data) {
		b0 := data[i]
		r: rune
		n: int
		switch {
		case b0 >= 0x20 && b0 < 0x7f:
			if !ascii_ok do break loop
			r, n = rune(b0), 1
		case b0 >= 0xC2 && b0 <= 0xDF:
			if i + 1 >= len(data) || data[i + 1] & 0xC0 != 0x80 do break loop
			r, n = rune(b0 & 0x1F) << 6 | rune(data[i + 1] & 0x3F), 2
		case b0 >= 0xE0 && b0 <= 0xEF:
			if i + 2 >= len(data) do break loop
			b1, b2 := data[i + 1], data[i + 2]
			if b1 & 0xC0 != 0x80 || b2 & 0xC0 != 0x80 do break loop
			r, n = rune(b0 & 0x0F) << 12 | rune(b1 & 0x3F) << 6 | rune(b2 & 0x3F), 3
			if r < 0x800 || (r >= 0xD800 && r <= 0xDFFF) do break loop // overlong / surrogate
		case:
			break loop
		}
		w := rune_width(r)
		if w == 0 || cx + w > cols do break loop
		when GRAPHEMES do if may_join(r) do break loop
		if cx < check_to && (l[cx].wide != 0 || (w == 2 && l[cx + 1].wide != 0)) do break loop
		c.ch = r
		c.wide = 1 if w == 2 else 0
		l[cx] = c
		if w == 2 {
			c.wide, c.ch = 2, 0
			l[cx + 1] = c
		}
		last = r
		i += n
		if cx + w >= cols {
			cx = cols - 1
			wrap = true
			break loop
		}
		cx += w
	}
	t.cx, t.last_char = cx, last
	if wrap do t.wrap_pending = true
	return i
}

// First index from i whose byte is not printable ASCII (0x20..0x7e), 16 bytes per step (SSE2 / NEON).
ascii_run_end :: proc(data: []u8, i: int) -> int #no_bounds_check { // loads only where i + 16 <= len(data)
	if i < 0 do return i
	i := i
	for i + 16 <= len(data) {
		v := intrinsics.unaligned_load((^simd.u8x16)(&data[i]))
		bad := simd.lanes_ge(v - 0x20, 0x5f) // wrapping subtract: one unsigned compare checks both ends
		if m := transmute(u16)simd.extract_msbs(bad); m != 0 do return i + int(intrinsics.count_trailing_zeros(m))
		i += 16
	}
	for i < len(data) && data[i] >= 0x20 && data[i] < 0x7f do i += 1
	return i
}

put_char :: proc(t: ^Term, ch: rune) {
	flush_pending(t)
	ch := ch
	if t.charset_g0_line && ch >= 0x5f && ch <= 0x7e do ch = DEC_LINE[ch - 0x5f]
	w := rune_width(ch)
	// Grapheme joining: combining marks, ZWJ sequences, and regional-indicator pairs (flags).
	if p := prev_cell(t); p != nil && p.ch != ' ' && p.ch != 0 {
		if t.graphemes {
			if joins(t, p.ch, ch) {
				wider := p.wide == 0 && makes_wide(t, p.ch, ch)
				cluster_append(t, p, ch)
				if wider do widen_prev(t)
				return
			}
		} else {
			lr, cnt := last_rune(t, p.ch)
			if w == 0 || lr == ZWJ || (is_ri(ch) && is_ri(lr) && cnt == 1) {
				cluster_append(t, p, ch)
				return
			}
		}
	}
	if w == 0 do return
	put_cell(t, ch, w)
}

// ---------- mode 2027: grapheme clusters ----------

// Could this character belong to the one before it, or keep the next one, although it is not of width 0? Too many
// is fine, they only take the slow path. Not in here: Latin, symbols, CJK, Hangul syllables, halfwidth forms.
may_join :: #force_inline proc(r: rune) -> bool {
	return r >= 0x300 && !(r >= 0x2010 && r < 0x2CEF) && !(r >= 0x2E80 && r < 0x302A) && !(r >= 0x3030 && r < 0xA4D0) && !(r >= 0xAC00 && r < 0xD7A4) && !(r >= 0xFF00 && r < 0xFF9E)
}

// Does r continue the cluster that ends in the cell with prev (UAX #29)?
joins :: proc(t: ^Term, prev, r: rune) -> bool {
	buf: [4]u8
	s := cell_text(t, prev, &buf)
	if len(s) > 256 do return false // shortcut: no real character is that long, and every step reads all of it
	// Extend, ZWJ and SpacingMark (with the two vowels that are not marks by category) always do
	if r == ZWJ || unicode.is_gcb_extend_class(r) || unicode.is_spacing_mark(r) || r == 0x0E33 || r == 0x0EB3 do return true
	next, n := utf8.encode_rune(r)
	count, _, _ := utf8.grapheme_count(strings.concatenate({s, string(next[:n])}, context.temp_allocator))
	return count == 1
}

// Emoji take two cells: those made of a narrow character by VS16 or a skin tone, and ZWJ sequences. A halfwidth
// kana with its sound mark keeps the two cells it has everywhere else.
makes_wide :: proc(t: ^Term, prev, r: rune) -> bool {
	if r == 0xFF9E || r == 0xFF9F do return true
	buf: [4]u8
	first, _ := utf8_first(cell_text(t, prev, &buf))
	pictograph := unicode.is_emoji_extended_pictographic(first)
	if r == 0xFE0F do return pictograph || (first >= '0' && first <= '9') || first == '#' || first == '*'
	return pictograph && (unicode.is_emoji_modifier(r) || unicode.is_emoji_extended_pictographic(r))
}

// The narrow character before the cursor becomes a wide one: takes it back and writes it again, so what is to its
// right, the end of the line and insert mode are treated like for any wide character.
widen_prev :: proc(t: ^Term) {
	x := t.cx if t.wrap_pending else t.cx - 1
	if t.cols < 2 || (x == t.cols - 1 && !t.autowrap) do return
	l := row(t, t.cy)
	c, pen, link, last := l[x], t.pen, t.cur_link, t.last_char
	if t.insert {
		copy(l[x:], l[x + 1:])
		l[t.cols - 1] = blank_cell(t)
	}
	t.cx, t.wrap_pending = x, false
	t.pen, t.cur_link = c, cell_link(c)
	put_cell(t, c.ch, 2)
	t.pen, t.cur_link, t.last_char = pen, link, last
}

// Writes a character or cluster of width w at the cursor and moves it on.
put_cell :: proc(t: ^Term, ch: rune, w: int) {
	if w == 2 && t.cols < 2 do return // a one-column screen has no room for a wide character, even after wrapping
	if t.wrap_pending && t.autowrap {
		row_ln(t, t.cy).wrapped = true
		t.cx = 0
		linefeed(t)
	}
	t.wrap_pending = false
	if w == 2 && t.cx == t.cols - 1 {
		if t.autowrap {
			sp := blank_cell(t)
			sp.wide = 3
			el := row(t, t.cy)
			if el[t.cx].wide == 2 && t.cx > 0 do el[t.cx - 1] = blank_cell(t) // the spacer lands on a tail
			el[t.cx] = sp
			row_ln(t, t.cy).wrapped = true
			t.cx = 0
			linefeed(t)
		} else do return
	}
	l := row(t, t.cy)
	if t.insert {
		copy(l[t.cx + w:], l[t.cx:len(l) - w]) // l[cx] is now a stale copy: fix_wide below repairs the seams
	} else {
		// Overwriting half of a wide char clears the other half.
		if l[t.cx].wide == 2 && t.cx > 0 do l[t.cx - 1] = blank_cell(t)
		if l[t.cx].wide == 1 && t.cx + 1 < t.cols do l[t.cx + 1] = blank_cell(t)
	}
	c := t.pen
	c.ch = ch
	set_link(&c, t.cur_link)
	c.wide = 1 if w == 2 else 0
	l[t.cx] = c
	if w == 2 {
		if t.cx + 2 < t.cols && l[t.cx + 2].wide == 2 do l[t.cx + 2] = blank_cell(t)
		c.wide = 2
		c.ch = 0
		l[t.cx + 1] = c
	}
	if t.insert do fix_wide(t, l) // the cell split at the cursor, or a tail pushed off the right edge
	t.last_char = ch
	if t.cx + w >= t.cols {
		t.cx = t.cols - 1
		t.wrap_pending = true
	} else do t.cx += w
}

// ---------- parser ----------

PARAM_MAX :: 99999 // counts: a program asking for more must not keep the parser busy
PARAM_MAX_PRIVATE :: 9999999 // mode numbers

// CSI parameter bytes (digits and ';') from data[j:] into t.params; returns where they stop.
csi_params :: #force_inline proc(t: ^Term, data: []u8, j: int) -> int #no_bounds_check { // j < len(data); 1 <= nparams <= len(params)
	if j < 0 do return j
	j := j
	for j < len(data) {
		c := data[j]
		if c >= '0' && c <= '9' {
			if t.nparams == 0 do t.nparams = 1
			p := &t.params[t.nparams - 1]
			p^ = min(p^ * 10 + int(c - '0'), PARAM_MAX if t.priv != '?' else PARAM_MAX_PRIVATE)
		} else if c == ';' {
			if t.nparams == 0 do t.nparams = 1
			if t.nparams < len(t.params) {t.params[t.nparams] = 0; t.sub[t.nparams] = false; t.nparams += 1}
		} else do break
		j += 1
	}
	return j
}

term_feed :: proc(t: ^Term, data: []u8) {
	defer flush_pending(t) // readers outside the parser (renderer, search, resize) never see a pending row
	for i := 0; i < len(data); i += 1 {
		b := data[i]
		switch t.state {
		case .Ground:
			if t.utf8need == 0 && b >= 0x20 && b < 0x7f {
				end := ascii_run_end(data, i + 1)
				put_ascii_run(t, data[i:end])
				i = end - 1
				continue
			}
			// No flush here: C0 controls only move the cursor, and every path below that touches cells flushes
			// itself (put_char, put_ascii, put_utf8_run via pend_reach, esc_dispatch and csi_dispatch but SGR).
			// A plain CSI (ESC [ digits ; final, no private marker or intermediate) whole in this chunk: parse and
			// dispatch it here instead of stepping the state machine through Esc and Csi byte by byte. Colored
			// text (SGR) and TUI redraws (CUP, EL) are mostly these. Anything else takes the state machine.
			if b == 0x1b && t.utf8need == 0 && i + 2 < len(data) && data[i + 1] == '[' {
				begin_seq(t)
				j := csi_params(t, data, i + 2)
				if j < len(data) && data[j] >= 0x40 && data[j] <= 0x7e {
					csi_dispatch(t, data[j])
					i = j
					continue
				}
				// not plain: control(0x1b) below starts the sequence over and the state machine reads it again
			}
			if t.utf8need == 0 && b >= 0xC2 {
				if end := put_utf8_run(t, data, i); end > i {
					i = end - 1
					continue
				}
				// Whole sequence in this chunk: decode at once. Split or invalid sequences use the byte state machine.
				if r, n := utf8.decode_rune(data[i:]); n > 1 {
					put_char(t, r)
					i += n - 1
					continue
				}
			}
			if t.utf8need > 0 {
				if b & 0xC0 == 0x80 {
					t.utf8buf[t.utf8len] = b
					t.utf8len += 1
					if t.utf8len == t.utf8need {
						r, _ := utf8.decode_rune(t.utf8buf[:t.utf8len])
						t.utf8need = 0
						put_char(t, r)
					}
					continue
				}
				t.utf8need = 0
				put_char(t, utf8.RUNE_ERROR)
			}
			if b < 0x20 || b == 0x7f do control(t, b)
			else if b < 0x80 do put_ascii(t, b)
			else {
				need := 2 if b & 0xE0 == 0xC0 else 3 if b & 0xF0 == 0xE0 else 4 if b & 0xF8 == 0xF0 else 0
				if need == 0 {put_char(t, utf8.RUNE_ERROR); continue}
				t.utf8buf[0] = b
				t.utf8len, t.utf8need = 1, need
			}
		case .Esc:
			esc_dispatch(t, b)
		case .Esc_Inter:
			if b >= 0x20 && b < 0x30 {t.inter = b; continue}
			if t.inter == '(' do t.charset_g0_line = b == '0'
			else if t.inter == '#' && b == '8' {
				rows_moving(t, 0, t.rows - 1)
				for y in 0 ..< t.rows do for &c in row(t, y) do c = mk_cell('E', DEF_FG, DEF_BG)
			}
			t.state = .Ground
		case .Csi:
			// Parameter bytes in a tight loop (SGR-heavy output is mostly digits and semicolons).
			if t.priv == '>' && b < 0x40 && len(t.strbuf) < 1 << 16 do append(&t.strbuf, b) // extra cursors: more than fits in params
			else if b >= '0' && b <= ';' && b != ':' {
				i = csi_params(t, data, i) - 1
				continue
			}
			switch b {
			case '0' ..= '9':
				if t.nparams == 0 do t.nparams = 1
				p := &t.params[t.nparams - 1]
				p^ = min(p^ * 10 + int(b - '0'), PARAM_MAX if t.priv != '?' else PARAM_MAX_PRIVATE)
			case ';', ':':
				if t.nparams == 0 do t.nparams = 1
				if t.nparams < len(t.params) {
					t.params[t.nparams] = 0
					t.sub[t.nparams] = b == ':'
					t.nparams += 1
				}
			case '<', '=', '>', '?':
				t.priv = b
				if b == '>' do clear(&t.strbuf)
			case 0x20 ..= 0x2f:
				t.inter = b
			case 0x40 ..= 0x7e:
				csi_dispatch(t, b)
				t.state = .Ground
			case 0x18, 0x1a:
				t.state = .Ground
			case 0x1b:
				t.state = .Esc
			case:
				if b < 0x20 do control(t, b)
			}
		case .Osc:
			if b ==
			   0x07 {osc_dispatch(t); t.state = .Ground} else if b == 0x1b do t.state = .Osc_Esc
			else do str_push(t, b, MAX_OSC)
		case .Osc_Esc:
			osc_dispatch(t)
			t.state = .Ground
			if b != '\\' {t.state = .Esc; esc_dispatch(t, b)}
		case .Str:
			if b == 0x1b do t.state = .Str_Esc
			else if b == 0x07 && t.str_kind != 'P' {str_dispatch(t); t.state = .Ground} else do str_push(t, b, MAX_STR)
		case .Str_Esc:
			if b == '\\' {str_dispatch(t); t.state = .Ground} else {
				str_push(t, 0x1b, MAX_STR)
				str_push(t, b, MAX_STR)
				t.state = .Str
			}
		}
	}
	if t.agent.name != "" do t.agent.last_output = time.tick_now()
	if len(t.folds) > 0 do folds_guard(t)
	t.dirty = true
}

begin_seq :: proc(t: ^Term) {
	// Only slots below nparams are ever written, so clearing those restores all-zero (not 288 bytes per CSI).
	for k in 0 ..< t.nparams {t.params[k] = 0; t.sub[k] = false}
	t.nparams = 0
	t.priv = 0
	t.inter = 0
}

control :: proc(t: ^Term, b: u8) {
	switch b {
	case 0x07:
		t.bell = true
		t.bell_at = time.tick_now()
		agent_attention(t)
	case 0x08:
		if t.cx > 0 {t.cx -= 1}
		t.wrap_pending = false
	case 0x09:
		t.cx = min(t.cx + 1, t.cols - 1)
		for t.cx < t.cols - 1 && !t.tabs[t.cx] do t.cx += 1
	case 0x0a, 0x0b, 0x0c:
		linefeed(t)
		t.wrap_pending = false
	case 0x0d:
		t.cx = 0
		t.wrap_pending = false
	case 0x0e, 0x0f:
	case 0x1b:
		begin_seq(t)
		t.state = .Esc
	}
}

esc_dispatch :: proc(t: ^Term, b: u8) {
	if b != '[' do flush_pending(t)
	t.state = .Ground
	switch b {
	case '[':
		begin_seq(t)
		t.state = .Csi
	case ']':
		clear(&t.strbuf)
		t.str_overflow = false
		t.state = .Osc
	case 'P', '_', '^', 'X':
		clear(&t.strbuf)
		t.str_overflow = false
		t.str_kind = b
		t.state = .Str
	case '(', ')', '*', '+', '#', '%', ' ':
		t.inter = b
		t.state = .Esc_Inter
	case '7':
		save_cursor(t)
	case '8':
		restore_cursor(t)
	case 'D':
		linefeed(t)
	case 'E':
		t.cx = 0; linefeed(t)
	case 'H':
		t.tabs[t.cx] = true
	case 'M':
		if t.cy == t.top do scroll_down(t, 1)
		else if t.cy > 0 do t.cy -= 1
	case 'c':
		full_reset(t)
	case '=':
		t.app_keypad = true
	case '>':
		t.app_keypad = false
	case '\\':
	}
}

full_reset :: proc(t: ^Term) {
	regions_clear(t)
	if t.use_alt do set_alt(t, false, false)
	folds_open_from(t, t.total_pushed)
	t.pen = BLANK
	t.cur_uri = ""
	ul_set(t, .None, DEF_FG)
	t.progress, t.color_notify = {}, false
	cursors_clear(t)
	t.cursors_fg, t.cursors_bg, t.vis_notify, t.paste_mime = {}, {}, false, false
	t.size_notify, t.graphemes, t.pointer_depth, t.ime_off = false, false, {}, false
	clear(&t.modes_saved)
	dnd_reset(t)
	t.cx, t.cy = 0, 0
	t.top, t.bot = 0, t.rows - 1
	t.app_cursor, t.app_keypad, t.bracketed, t.focus_events, t.mouse_sgr =
		false, false, false, false, false
	t.origin, t.insert, t.reverse, t.cursor_hidden = false, false, false, false
	t.autowrap = true
	t.mouse_mode = 0
	t.charset_g0_line = false
	t.cursor_shape = 0
	t.kb_depth = {}
	palette_reset(t)
	for y in 0 ..< t.rows do clear_row(t, y)
	gfx_clear_placements(&t.gfx)
}

save_cursor :: proc(t: ^Term) {
	s := &t.saved_alt if t.use_alt else &t.saved
	s^ = Saved{t.cx, t.cy, t.pen, t.origin, t.charset_g0_line, t.ul, t.ul_color}
}

restore_cursor :: proc(t: ^Term) {
	s := &t.saved_alt if t.use_alt else &t.saved
	t.cx, t.cy = min(s.x, t.cols - 1), min(s.y, t.rows - 1)
	t.pen, t.origin, t.charset_g0_line = s.pen, s.origin, s.charset
	ul_set(t, s.ul, s.ul_color)
	t.wrap_pending = false
}

set_alt :: proc(t: ^Term, on: bool, clear_it: bool) {
	if on == t.use_alt do return
	regions_clear(t)
	t.use_alt = on
	t.view_off = 0
	cursors_clear(t)
	if on && clear_it {
		gfx_clear_visible(&t.gfx, screen_top_abs(t), t.rows) // images, like the text, belong to the previous program
		for y in 0 ..< t.rows {
			for &c in row(t, y) do c = BLANK
			row_ln(t, y).wrapped = false
		}
	}
	t.dirty = true
}

param :: #force_inline proc(t: ^Term, i: int, def: int) -> int {
	if i >= t.nparams || t.params[i] == 0 do return def
	return t.params[i]
}

move_to :: proc(t: ^Term, x, y: int) {
	miny, maxy := 0, t.rows - 1
	yy := y
	if t.origin {
		miny, maxy = t.top, t.bot
		yy += t.top
	}
	t.cx = clamp(x, 0, t.cols - 1)
	t.cy = clamp(yy, miny, maxy)
	t.wrap_pending = false
}

reply :: proc(t: ^Term, s: string) {
	append(&t.reply, s)
}

// Current kitty keyboard flags for the active screen.
kb_flags :: proc(t: ^Term) -> u8 {
	s := 1 if t.use_alt else 0
	return t.kb_stack[s][t.kb_depth[s] - 1] if t.kb_depth[s] > 0 else 0
}

KB_SUPPORTED :: u8(1 | 2 | 8 | 16) // disambiguate, event types, all keys as escapes, associated text

kb_csi :: proc(t: ^Term, b: u8) {
	s := 1 if t.use_alt else 0
	st := &t.kb_stack[s]
	d := &t.kb_depth[s]
	switch t.priv {
	case '?':
		reply(t, fmt.tprintf("\x1b[?%du", kb_flags(t)))
	case '>':
		f := u8(param(t, 0, 0)) & KB_SUPPORTED
		if d^ == len(st) {copy(st[:], st[1:]); d^ -= 1}
		st[d^] = f
		d^ += 1
	case '<':
		d^ = max(0, d^ - param(t, 0, 1))
	case '=':
		f := u8(param(t, 0, 0)) & KB_SUPPORTED
		mode := param(t, 1, 1)
		if d^ == 0 {st[0] = 0; d^ = 1}
		cur := &st[d^ - 1]
		switch mode {
		case 1:
			cur^ = f
		case 2:
			cur^ |= f
		case 3:
			cur^ &~= f
		}
	}
}

csi_dispatch :: proc(t: ^Term, b: u8) {
	if b != 'm' do flush_pending(t) // SGR touches no cells
	p0 := param(t, 0, 1)
	if b == 'u' && t.priv != 0 {kb_csi(t, b); return}
	if t.priv == '?' {
		switch b {
		case 'h', 'l':
			for i in 0 ..< max(t.nparams, 1) do set_mode_private(t, t.params[i], b == 'h')
		case 'p':
			if t.inter == '$' {
				on, known := mode_private(t, t.params[0])
				reply(t, fmt.tprintf("\x1b[?%d;%d$y", t.params[0], 0 if !known else 1 if on else 2))
			}
		case 's': // XTSAVE and XTRESTORE
			for m in t.params[:t.nparams] do if on, known := mode_private(t, m); known do t.modes_saved[m] = on
		case 'r':
			// Off first: of the mouse modes only one can be on, and switching off another one ends it.
			for want in ([2]bool{false, true}) do for m in t.params[:t.nparams] do if on, saved := t.modes_saved[m]; saved && on == want {
				if now, _ := mode_private(t, m); now != on do set_mode_private(t, m, on)
			}
		case 'n':
			if t.params[0] == 996 do reply(t, color_scheme_report(t)) // "are you light or dark?"
			if t.params[0] == 998 do reply(t, visibility_report(t))
		}
		return
	}
	if t.priv == '>' {
		if t.inter == ' ' && b == 'q' {
			cursors_command(t, strings.trim_right_space(string(t.strbuf[:])))
			return
		}
		switch b {
		case 'c':
			reply(t, "\x1b[>1;10;0c")
		case 'q':
			reply(t, "\x1bP>|kuraokami " + VERSION + "\x1b\\")
		}
		return
	}
	if t.inter == ' ' && b == 'q' {
		t.cursor_shape = param(t, 0, 0)
		return
	}
	switch b {
	case '@':
		l := row(t, t.cy)
		n := min(p0, t.cols - t.cx)
		copy(l[t.cx + n:], l[t.cx:t.cols - n])
		clear_cells(t, l[t.cx:t.cx + n])
		fix_wide(t, l)
	case 'A':
		move_to(t, t.cx, t.cy - p0 - (t.top if t.origin else 0))
	case 'B', 'e':
		move_to(t, t.cx, t.cy + p0 - (t.top if t.origin else 0))
	case 'C', 'a':
		move_to(t, t.cx + p0, t.cy - (t.top if t.origin else 0))
	case 'D':
		move_to(t, t.cx - p0, t.cy - (t.top if t.origin else 0))
	case 'E':
		move_to(t, 0, t.cy + p0 - (t.top if t.origin else 0))
	case 'F':
		move_to(t, 0, t.cy - p0 - (t.top if t.origin else 0))
	case 'G', '`':
		move_to(t, p0 - 1, t.cy - (t.top if t.origin else 0))
	case 'H', 'f':
		move_to(t, param(t, 1, 1) - 1, p0 - 1)
	case 'I':
		for _ in 0 ..< p0 {
			t.cx = min(t.cx + 1, t.cols - 1)
			for t.cx < t.cols - 1 && !t.tabs[t.cx] do t.cx += 1
		}
	case 'J':
		if v := param(t, 0, 0); v == 2 || v == 3 || v == 22 {
			cursors_clear(t)
			for &r in t.regions do region_reset(t, &r)
		}
		if v := param(t, 0, 0); v < 3 do folds_open_from(t, t.total_pushed + i64(t.cy if v == 0 else 0))
		switch param(t, 0, 0) {
		case 0:
			if t.cx == 0 && t.cy == 0 do marks_cleared(t)
			clear_cells(t, row(t, t.cy)[t.cx:])
			fix_wide(t, row(t, t.cy))
			row_ln(t, t.cy).wrapped = false
			for y in t.cy + 1 ..< t.rows do clear_row(t, y)
		case 1:
			for y in 0 ..< t.cy do clear_row(t, y)
			clear_cells(t, row(t, t.cy)[:t.cx + 1])
			fix_wide(t, row(t, t.cy))
		case 2:
			marks_cleared(t)
			for y in 0 ..< t.rows do clear_row(t, y)
			// History must not soft-wrap into the cleared screen (reflow would join them).
			if r := screen(t); r.count > t.rows do ring_ln(r, r.count - t.rows - 1).wrapped = false
			gfx_clear_visible(&t.gfx, screen_top_abs(t), t.rows)
		case 3:
			if !t.use_alt {
				r := &t.primary
				keep := t.rows
				r.head = (r.head + r.count - keep) % len(r.buf)
				r.count = keep
				t.view_off = 0
			}
		}
	case 'K':
		l := row(t, t.cy)
		switch param(t, 0, 0) {
		case 0:
			clear_cells(t, l[t.cx:]); row_ln(t, t.cy).wrapped = false
			fix_wide(t, l)
		case 1:
			clear_cells(t, l[:t.cx + 1])
			fix_wide(t, l)
		case 2:
			if t.cx == 0 do set_pending(t, t.cy) // text usually follows from the left
			else do clear_row(t, t.cy)
		}
	case 'L', 'M':
		if t.cy >= t.top && t.cy <= t.bot {
			otop := t.top
			t.top = t.cy
			if b == 'L' do scroll_down(t, p0)
			else do scroll_up_region(t, p0)
			t.top = otop
			t.cx = 0
		}
	case 'P':
		l := row(t, t.cy)
		n := min(p0, t.cols - t.cx)
		copy(l[t.cx:], l[t.cx + n:])
		clear_cells(t, l[t.cols - n:])
		fix_wide(t, l)
	case 'S':
		scroll_up_region(t, p0)
	case 'T':
		scroll_down(t, p0)
	case 'X':
		l := row(t, t.cy)
		clear_cells(t, l[t.cx:min(t.cx + p0, t.cols)])
		fix_wide(t, l)
	case 'Z':
		for _ in 0 ..< p0 {
			if t.cx > 0 do t.cx -= 1
			for t.cx > 0 && !t.tabs[t.cx] do t.cx -= 1
		}
	case 'b':
		if t.last_char != 0 do for _ in 0 ..< min(p0, 65535) do put_char(t, t.last_char)
	case 'c':
		if t.priv == 0 do reply(t, "\x1b[?62;4;22c")
	case 'd':
		move_to(t, t.cx, p0 - 1)
	case 'g':
		switch param(t, 0, 0) {
		case 0:
			t.tabs[t.cx] = false
		case 3:
			for &s in t.tabs do s = false
		}
	case 'h', 'l':
		for i in 0 ..< max(t.nparams, 1) do if t.params[i] == 4 do t.insert = b == 'h'
	case 'm':
		sgr(t)
	case 'n':
		switch param(t, 0, 0) {
		case 5:
			reply(t, "\x1b[0n")
		case 6:
			reply(t, fmt.tprintf("\x1b[%d;%dR", t.cy + 1 - (t.top if t.origin else 0), t.cx + 1))
		}
	case 'r':
		top, bot := param(t, 0, 1) - 1, param(t, 1, t.rows) - 1
		if top < bot && bot < t.rows {
			t.top, t.bot = top, bot
			move_to(t, 0, 0)
		}
	case 's':
		save_cursor(t)
	case 'u':
		restore_cursor(t)
	case 't':
		switch param(t, 0, 0) {
		case 14:
			reply(t, fmt.tprintf("\x1b[4;%d;%dt", t.rows * t.cell_h, t.cols * t.cell_w))
		case 16:
			reply(t, fmt.tprintf("\x1b[6;%d;%dt", t.cell_h, t.cell_w))
		case 18:
			reply(t, fmt.tprintf("\x1b[8;%d;%dt", t.rows, t.cols))
		}
	}
}

scroll_up_region :: proc(t: ^Term, n: int) {
	flush_pending(t)
	// CSI S / DL must not feed scrollback even when the region is the full screen.
	if !t.use_alt && t.top == 0 && t.bot == t.rows - 1 {
		rows_moving(t, 0, t.rows - 1)
		r := screen(t)
		base := r.count - t.rows
		for _ in 0 ..< min(n, t.rows) do rotate_up(t, r, base, 0, t.rows - 1)
		gfx_shift_rows(t, 0, t.rows - 1, -min(n, t.rows))
		return
	}
	scroll_up(t, n)
}

mode_private :: proc(t: ^Term, m: int) -> (on, known: bool) {
	switch m {
	case 1: return t.app_cursor, true
	case 5: return t.reverse, true
	case 6: return t.origin, true
	case 7: return t.autowrap, true
	case 25: return !t.cursor_hidden, true
	case 1000, 1002, 1003: return t.mouse_mode == m, true
	case 1004: return t.focus_events, true
	case 1006: return t.mouse_sgr, true
	case 1007: return t.alt_scroll, true
	case 47, 1047, 1049: return t.use_alt, true
	case 2004: return t.bracketed, true
	case 2026: return t.sync_output, true
	case 2027: return t.graphemes, true
	case 2031: return t.color_notify, true
	case 2033: return t.vis_notify, true
	case 2048: return t.size_notify, true
	case 5522: return t.paste_mime, true
	case 737769: return !t.ime_off, true
	}
	return
}

set_mode_private :: proc(t: ^Term, m: int, on: bool) {
	switch m {
	case 1:
		t.app_cursor = on
	case 5:
		t.reverse = on
	case 6:
		t.origin = on
		move_to(t, 0, 0)
	case 7:
		t.autowrap = on
	case 25:
		t.cursor_hidden = !on
	case 47, 1047:
		set_alt(t, on, on)
	case 1049:
		if on {save_cursor(t); set_alt(t, true, true)} else {set_alt(t, false, false); restore_cursor(t)}
	case 1000, 1002, 1003:
		t.mouse_mode = m if on else 0
	case 1004:
		t.focus_events = on
	case 1006:
		t.mouse_sgr = on
	case 1007:
		t.alt_scroll = on
	case 2004:
		t.bracketed = on
		if on && t.typed != "" {reply(t, t.typed); delete(t.typed); t.typed = ""}
	case 737769:
		t.ime_off = !on
	case 2027:
		t.graphemes = on
	case 2031:
		t.color_notify = on
	case 2033:
		t.vis_notify = on
		if on do reply(t, visibility_report(t))
	case 2048:
		t.size_notify = on
		if on do reply(t, size_report(t))
	case 5522:
		t.paste_mime = on
	case 2026:
		t.sync_output = on
		if on do t.sync_since = time.tick_now()
	}
}

sgr_color :: proc(t: ^Term, i: ^int) -> (u32, bool) {
	if i^ + 1 >= t.nparams do return 0, false
	switch t.params[i^ + 1] {
	case 5:
		if i^ + 2 >= t.nparams do return 0, false
		c := PAL | u32(t.params[i^ + 2] & 0xff)
		i^ += 2
		return c, true
	case 2:
		// Both 38;2;r;g;b and 38:2::r:g:b (colorspace slot) forms.
		off := 2
		if t.sub[i^ + 2] && i^ + 5 < t.nparams && t.sub[i^ + 5] do off = 3
		if i^ + off + 2 >= t.nparams do return 0, false
		r, g, b :=
			u32(t.params[i^ + off] & 0xff),
			u32(t.params[i^ + off + 1] & 0xff),
			u32(t.params[i^ + off + 2] & 0xff)
		i^ += off + 2
		return r << 16 | g << 8 | b, true
	}
	return 0, false
}

// Id for the current link target and underline. Only called when one of them changes or is not plain.
link_update :: proc(t: ^Term) {
	l := Link{t.cur_uri, DEF_FG, .None}
	if .Underline in attrs(t.pen) && (t.ul > .Single || t.ul_color != DEF_FG) do l.ul, l.ul_color = max(t.ul, .Single), t.ul_color
	if l == (Link{"", DEF_FG, .None}) {t.cur_link = 0; return}
	if id, ok := t.link_ids[l]; ok {t.cur_link = id; return}
	// Ids are never reused. Half of them stay reserved for links, so a program that prints a rainbow of
	// underline colors only loses the colors (its underlines become plain ones).
	if len(t.links) >= (MAX_LINKS / 2 if l.uri == "" else MAX_LINKS) {t.cur_link = 0; return}
	append(&t.links, l)
	t.cur_link = u16(len(t.links) - 1)
	t.link_ids[l] = t.cur_link
}

// After the attribute bits: the style only matters where text is underlined.
ul_set :: proc(t: ^Term, style: Underline_Style, color: u32) {
	t.ul, t.ul_color = style, color
	t.ul_fancy = style > .Single || color != DEF_FG
	link_update(t)
}

sgr :: proc(t: ^Term) {
	if t.nparams == 0 {
		t.pen.fg, t.pen.bg, t.pen.attr_bits = DEF_FG, DEF_BG, 0
		if t.ul_fancy do ul_set(t, .None, DEF_FG)
		return
	}
	for i := 0; i < t.nparams; i += 1 {
		p := t.params[i]
		switch p {
		case 0:
			t.pen.fg, t.pen.bg, t.pen.attr_bits = DEF_FG, DEF_BG, 0
			if t.ul_fancy do ul_set(t, .None, DEF_FG)
		case 1:
			t.pen.attr_bits |= attr_mask({.Bold})
		case 2:
			t.pen.attr_bits |= attr_mask({.Dim})
		case 3:
			t.pen.attr_bits |= attr_mask({.Italic})
		case 4:
			if i + 1 < t.nparams && t.sub[i + 1] {
				if t.params[i + 1] == 0 do t.pen.attr_bits &~= attr_mask({.Underline})
				else do t.pen.attr_bits |= attr_mask({.Underline})
				ul_set(t, Underline_Style(t.params[i + 1]) if t.params[i + 1] <= int(max(Underline_Style)) else .Single, t.ul_color)
				i += 1
			} else {
				t.pen.attr_bits |= attr_mask({.Underline})
				if t.ul_fancy do ul_set(t, .Single, t.ul_color)
			}
		case 5, 6:
			t.pen.attr_bits |= attr_mask({.Blink})
		case 7:
			t.pen.attr_bits |= attr_mask({.Inverse})
		case 8:
			t.pen.attr_bits |= attr_mask({.Hidden})
		case 9:
			t.pen.attr_bits |= attr_mask({.Strike})
		case 21:
			t.pen.attr_bits |= attr_mask({.Underline})
			ul_set(t, .Double, t.ul_color)
		case 22:
			t.pen.attr_bits &~= attr_mask({.Bold, .Dim})
		case 23:
			t.pen.attr_bits &~= attr_mask({.Italic})
		case 24:
			t.pen.attr_bits &~= attr_mask({.Underline})
			if t.ul_fancy do ul_set(t, .None, t.ul_color)
		case 25:
			t.pen.attr_bits &~= attr_mask({.Blink})
		case 27:
			t.pen.attr_bits &~= attr_mask({.Inverse})
		case 28:
			t.pen.attr_bits &~= attr_mask({.Hidden})
		case 29:
			t.pen.attr_bits &~= attr_mask({.Strike})
		case 30 ..= 37:
			t.pen.fg = PAL | u32(p - 30)
		case 38:
			if c, ok := sgr_color(t, &i); ok do t.pen.fg = c
		case 39:
			t.pen.fg = DEF_FG
		case 40 ..= 47:
			t.pen.bg = PAL | u32(p - 40)
		case 48:
			if c, ok := sgr_color(t, &i); ok do t.pen.bg = c
		case 49:
			t.pen.bg = DEF_BG
		case 58:
			if c, ok := sgr_color(t, &i); ok do ul_set(t, t.ul, c)
		case 59:
			if t.ul_fancy do ul_set(t, t.ul, DEF_FG)
		case 90 ..= 97:
			t.pen.fg = PAL | u32(p - 90 + 8)
		case 100 ..= 107:
			t.pen.bg = PAL | u32(p - 100 + 8)
		}
	}
}

parse_color_spec :: proc(s: string) -> (u32, bool) {
	if strings.has_prefix(s, "#") && len(s) == 7 {
		v, ok := strconv.parse_uint(s[1:], 16)
		return u32(v), ok
	}
	if strings.has_prefix(s, "rgb:") {
		parts := strings.split(s[4:], "/", context.temp_allocator)
		if len(parts) != 3 do return 0, false
		out: u32
		for p in parts {
			v, ok := strconv.parse_uint(p, 16)
			if !ok || len(p) == 0 || len(p) > 4 do return 0, false
			bits := uint(len(p) * 4)
			out = out << 8 | u32(v * 255 / ((1 << bits) - 1))
		}
		return out, true
	}
	return 0, false
}

color_reply :: proc(t: ^Term, code: int, c: u32) {
	r, g, b := (c >> 16) & 0xff, (c >> 8) & 0xff, c & 0xff
	reply(t, fmt.tprintf("\x1b]%d;rgb:%02x%02x/%02x%02x/%02x%02x\x1b\\", code, r, r, g, g, b, b))
}

osc_dispatch :: proc(t: ^Term) {
	if t.str_overflow do return
	s := string(t.strbuf[:])
	semi := strings.index_byte(s, ';')
	code_s := s if semi < 0 else s[:semi]
	rest := "" if semi < 0 else s[semi + 1:]
	code, ok := strconv.parse_int(code_s)
	if !ok do return
	switch code {
	case 0, 2:
		delete(t.title)
		t.title = strings.clone(rest)
		t.title_changed = true
		// kuraokami's shell integration sets the title to the command line right after 133;C.
		if m := last_mark(t); m != nil && t.cmd_running && m.cmd == "" && m.out >= 0 && m.end < 0 {
			m.cmd = strings.clone(clip_bytes(rest, 200))
			context_on_command(t, m.cmd)
		}
		agent_on_title(t)
	case 4:
		parts := strings.split(rest, ";", context.temp_allocator)
		for i := 0; i + 1 < len(parts); i += 2 {
			idx, ok1 := strconv.parse_int(parts[i])
			if !ok1 || idx < 0 || idx > 255 do continue
			if parts[i + 1] == "?" {
				c := t.palette[idx]
				r, g, b := (c >> 16) & 0xff, (c >> 8) & 0xff, c & 0xff
				reply(
					t,
					fmt.tprintf(
						"\x1b]4;%d;rgb:%02x%02x/%02x%02x/%02x%02x\x1b\\",
						idx,
						r,
						r,
						g,
						g,
						b,
						b,
					),
				)
			} else if c, ok2 := parse_color_spec(parts[i + 1]); ok2 do t.palette[idx] = c
		}
	case 7:
		p := rest
		if strings.has_prefix(p, "file://") {
			p = p[7:]
			if i := strings.index_byte(p, '/'); i >= 0 {
				if !own_host(p[:i]) do return // the far end of an ssh: not a directory of this machine
				p = p[i:]
			}
		}
		set_cwd(t, percent_decode(p))
	case 8:
		i := strings.index_byte(rest, ';')
		uri := "" if i < 0 else rest[i + 1:]
		if uri == "" || len(uri) > 4096 do t.cur_uri = ""
		else if own, have := t.uris[uri]; have do t.cur_uri = own // ls --hyperlink repeats them
		else if len(t.links) >= MAX_LINKS do t.cur_uri = ""
		else {
			t.cur_uri = strings.clone(uri)
			t.uris[t.cur_uri] = t.cur_uri
		}
		link_update(t)
	case 9:
		if conemu_command(t, rest) do return // 9;4 (progress) and its relatives are not notifications
		if len(t.notify) < 4 do append(&t.notify, strings.clone(rest[:min(len(rest), 512)]))
		agent_attention(t)
	case 777:
		if strings.has_prefix(rest, "notify;") && len(t.notify) < 4 do append(&t.notify, strings.clone(rest[7:min(len(rest), 519)]))
		agent_attention(t)
	case 22:
		pointer_command(t, rest)
	case 72:
		dnd_command(t, rest)
	case 7700:
		agent_explicit(t, rest) // kuraokami agent protocol: OSC 7700 ; state [; detail]
	case 10, 11, 12:
		target := [3]^u32{&t.fg_color, &t.bg_color, &t.cursor_color}
		p := target[code - 10]
		if rest == "?" do color_reply(t, code, p^)
		else if c, ok2 := parse_color_spec(rest); ok2 do p^ = c
	case 2254:
		region_command(t, rest)
	case 5524:
		activation_command(t, rest)
	case 99:
		note_command(t, rest)
	case 3008:
		context_command(t, rest)
	case 5522:
		clipboard_command(t, rest)
	case 52:
		i := strings.index_byte(rest, ';')
		if i < 0 do return
		data := rest[i + 1:]
		if data == "?" do return // reading the clipboard from apps is refused (privacy)
		dec, err := base64.decode(data)
		if err == nil {
			delete(t.clipboard_set)
			t.clipboard_set = string(dec)
			t.clipboard_pending = true
		}
	case 104:
		if rest == "" {
			for i in 0 ..< 16 do t.palette[i] = cfg.palette[i]
		} else {
			for part in strings.split(rest, ";", context.temp_allocator) {
				if idx, ok1 := strconv.parse_int(part); ok1 && idx >= 0 && idx < 16 do t.palette[idx] = cfg.palette[idx]
			}
		}
	case 110:
		t.fg_color = cfg.fg
	case 111:
		t.bg_color = cfg.bg
	case 112:
		t.cursor_color = cfg.cursor
	case 133:
		if strings.has_prefix(rest, "A") {
			mark_prompt(t)
			t.progress = {} // whatever was running is over
			// A prompt means no full-screen program runs: undo what a crashed one left on (clicks would
			// type escape codes into the shell, the cursor would stay hidden). Modes shells set themselves
			// after the prompt (bracketed paste, cursor keys, focus, kitty keyboard) are left alone.
			if !t.use_alt {
				t.mouse_mode, t.cursor_hidden, t.size_notify, t.pointer_depth[0], t.ime_off = 0, false, false, 0, false
				dnd_reset(t)
			}
		} else if strings.has_prefix(rest, "C") {
			agent_on_command_start(t)
			t.cmd_start = time.tick_now()
			t.cmd_running = true
			if m := last_mark(t); m != nil && m.out < 0 && !t.use_alt do m.out = t.total_pushed + i64(t.cy) + (1 if t.cx > 0 else 0)
		} else if strings.has_prefix(rest, "D") && t.cmd_running {
			// OSC 133;D;<status>: remember the finished command for the completion notification.
			t.cmd_running = false
			status := 0
			if i := strings.index_byte(rest, ';'); i >= 0 do status, _ = strconv.parse_int(rest[i + 1:])
			t.cmd_end, t.cmd_status = time.tick_now(), status
			t.cmd_done = {time.duration_seconds(time.tick_since(t.cmd_start)), status, true}
			if m := last_mark(t); m != nil && m.out >= 0 && m.end < 0 && !t.use_alt {
				m.end = max(m.out, t.total_pushed + i64(t.cy) + (1 if t.cx > 0 else 0))
				m.status, m.secs = status, t.cmd_done.seconds
			}
			agent_on_command_end(t)
		}
	}
}

percent_decode :: proc(s: string) -> string {
	b := strings.builder_make()
	for i := 0; i < len(s); i += 1 {
		if s[i] == '%' && i + 2 < len(s) {
			if v, ok := strconv.parse_uint(s[i + 1:i + 3], 16); ok {
				strings.write_byte(&b, u8(v))
				i += 2
				continue
			}
		}
		strings.write_byte(&b, s[i])
	}
	return strings.to_string(b)
}

str_dispatch :: proc(t: ^Term) {
	s := t.strbuf[:]
	if t.str_overflow do s = nil
	if len(s) > 0 do switch t.str_kind {
	case '_':
		if len(s) > 0 && s[0] == 'G' do kitty_command(t, s[1:])
	case 'P':
		i := 0
		for i < len(s) && ((s[i] >= '0' && s[i] <= '9') || s[i] == ';') do i += 1
		if i < len(s) && s[i] == 'q' do sixel_decode(t, s[i + 1:])
		else if i + 1 < len(s) && s[i] == '+' && s[i + 1] == 'q' do xtgettcap(t, string(s[i + 2:]))
		else if i + 1 < len(s) && s[i] == '$' && s[i + 1] == 'q' do reply(t, "\x1bP0$r\x1b\\")
	}
	clear(&t.strbuf)
	if cap(t.strbuf) > 1 << 22 {
		delete(t.strbuf)
		t.strbuf = {}
	}
}

// ---------- queries used by the UI ----------

// Line at visible row y with view offset `off` (y may be -1 for smooth scrolling); nil if none.
view_line_at :: proc(t: ^Term, off, y: int) -> []Cell {
	v := view_of(t, off)
	if i := v.start + y; i < 0 || i >= v.total do return nil
	return ring_line(screen(t), int(view_line_no(v, y) - v.first))
}

view_line :: proc(t: ^Term, y: int) -> []Cell {return view_line_at(t, t.view_off, y)}

// Absolute line number for visible row y.
view_abs_at :: proc(t: ^Term, off, y: int) -> i64 {return view_line_no(view_of(t, off), y)}
view_abs :: proc(t: ^Term, y: int) -> i64 {return view_abs_at(t, t.view_off, y)}

abs_ln :: proc(t: ^Term, abs: i64) -> ^Line {
	r := screen(t)
	if t.use_alt {
		y := int(abs + 1 << 40)
		if y < 0 || y >= t.rows do return nil
		return row_ln(t, y)
	}
	base := t.total_pushed - i64(r.count - t.rows)
	i := abs - base
	if i < 0 || i >= i64(r.count) do return nil
	return ring_ln(r, int(i))
}

abs_line :: proc(t: ^Term, abs: i64) -> ([]Cell, bool) {
	ln := abs_ln(t, abs)
	if ln == nil do return nil, false
	return ln.cells, true
}

// Absolute row of the top of the visible screen (the alternate screen has its own base, see cursor_abs).
screen_top_abs :: proc(t: ^Term) -> i64 {
	return t.total_pushed if !t.use_alt else -(1 << 40)
}

first_abs :: proc(t: ^Term) -> i64 {
	if t.use_alt do return -(1 << 40)
	return t.total_pushed - i64(t.primary.count - t.rows)
}

scroll_view :: proc(t: ^Term, delta: int) {
	if t.use_alt do return
	t.view_off = clamp(t.view_off + delta, 0, view_max(t))
	t.dirty = true
}

resolve :: proc(t: ^Term, c: u32, is_fg: bool) -> u32 {
	if c & DEF == DEF do return t.fg_color if c & 1 == 0 else t.bg_color
	if c & PAL != 0 do return t.palette[c & 0xff]
	return c
}

// ---------- search ----------

// Case-insensitive matches of needle in a line; returns [start,end] cell ranges.
line_matches :: proc(t: ^Term, l: []Cell, needle: []rune, out: ^[dynamic][2]int) {
	if len(needle) == 0 do return
	for x in 0 ..< len(l) {
		if l[x].wide == 2 do continue
		k, cx := 0, x
		for k < len(needle) && cx < len(l) {
			c := l[cx]
			if c.wide == 2 {cx += 1; continue}
			r := c.ch
			if r >= CLUSTER_BASE {r, _ = last_rune(t, r)}
			if unicode.to_lower(r) != needle[k] do break
			k += 1
			cx += 1
		}
		if k == len(needle) do append(out, [2]int{x, cx - 1})
	}
}

// Next match strictly before (dir<0) or after (dir>0) position `from` = {abs, col}.
search :: proc(t: ^Term, needle: []rune, from: [2]i64, dir: int) -> ([2]i64, bool) {
	ms := make([dynamic][2]int, context.temp_allocator)
	last := t.total_pushed + i64(t.rows) - 1 if !t.use_alt else i64(t.rows - 1) - 1 << 40
	lo := first_abs(t)
	for ln := clamp(from[0], lo, last); ln >= lo && ln <= last; ln += i64(dir) {
		l, ok := abs_line(t, ln)
		if !ok do continue
		clear(&ms)
		line_matches(t, l, needle, &ms)
		if dir < 0 {
			for i := len(ms) - 1; i >= 0; i -= 1 {
				if ln < from[0] || i64(ms[i][0]) < from[1] do return {ln, i64(ms[i][0])}, true
			}
		} else {
			for m in ms {
				if ln > from[0] || i64(m[0]) > from[1] do return {ln, i64(m[0])}, true
			}
		}
	}
	return {}, false
}

// Caps for string sequences: an unterminated OSC/DCS/APC (e.g. `cat /dev/urandom`) must not grow forever.
MAX_OSC :: 1 << 20 // 1 MiB: titles, colors, OSC 52 clipboard
MAX_STR :: 64 << 20 // 64 MiB: sixel images, kitty graphics chunks

str_push :: #force_inline proc(t: ^Term, b: u8, limit: int) {
	if len(t.strbuf) >= limit {t.str_overflow = true; return}
	append(&t.strbuf, b)
}

Cmd_Done :: struct {
	seconds: f64,
	status:  int,
	pending: bool,
}

// After a reflow, move primary-screen anchors (images, prompt marks) with the lines they belong to.
remap_anchors :: proc(t: ^Term, line_map: []int, old_base, new_base: i64) {
	remap :: proc(line_map: []int, old_base, new_base, abs: i64) -> (i64, bool) {
		i := abs - old_base
		if i < 0 || i >= i64(len(line_map)) || line_map[i] < 0 do return 0, false
		return new_base + i64(line_map[i]), true
	}
	g := &t.gfx
	for i := len(g.placements) - 1; i >= 0; i -= 1 {
		p := &g.placements[i]
		if p.parent != 0 || p.abs_row < -(1 << 39) do continue // follows its parent; alt-screen placement: not reflowed
		if a, ok := remap(line_map, old_base, new_base, p.abs_row); ok do p.abs_row = a
		else do unordered_remove(&g.placements, i)
	}
	gfx_prune(g)
	n := 0
	for m in t.marks {
		m := m
		ok: bool
		if m.prompt, ok = remap(line_map, old_base, new_base, m.prompt); !ok {delete(m.cmd); continue}
		// The line after the output may be past the last one that was kept: follow the line before it.
		for p in ([2]^i64{&m.out, &m.end}) do if p^ > 0 {
			a, ok2 := remap(line_map, old_base, new_base, p^)
			if !ok2 {
				a, ok2 = remap(line_map, old_base, new_base, p^ - 1)
				a += 1
			}
			p^ = a if ok2 else -1
		}
		t.marks[n] = m
		n += 1
	}
	resize(&t.marks, n)
}

// The directory a program reported (OSC 7, OSC 9;9). Takes over `dir`.
set_cwd :: proc(t: ^Term, dir: string) {
	when ODIN_OS == .Windows {
		defer delete(dir)
		p := local_dir(dir)
		if p == "" do return
		delete(t.cwd)
		t.cwd = strings.clone(p)
	} else {
		delete(t.cwd)
		t.cwd = dir
	}
}
