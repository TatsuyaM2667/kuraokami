package kuraokami

import "core:fmt"
import "core:math/rand"
import "core:strings"
import "core:testing"

// ---------- folding ----------

// A finished command with n lines of output, then the next prompt.
@(private = "file")
run :: proc(t: ^Term, name: string, n: int) {
	feed(t, fmt.tprintf("\x1b]133;A\x07$ %s\r\n\x1b]133;C\x07", name))
	for i in 0 ..< n do feed(t, fmt.tprintf("%s%d\r\n", name, i))
	feed(t, "\x1b]133;D;0\x07")
}

@(private = "file")
view_text :: proc(t: ^Term) -> string {
	b := strings.builder_make(context.temp_allocator)
	for y in 0 ..< t.rows {
		if view_line_at(t, t.view_off, y) != nil do strings.write_string(&b, row_string(t, view_abs(t, y)))
		strings.write_byte(&b, '|')
	}
	return strings.to_string(b)
}

view_check :: proc(tt: ^testing.T, t: ^Term, log := "", loc := #caller_location) -> bool {
	for off in ([3]int{0, t.view_off, view_max(t)}) {
		v := view_of(t, off)
		for y in 0 ..< min(t.rows, v.total - v.start) {
			abs := view_line_no(v, y)
			back, shown := view_y(v, abs)
			if back != i64(y) || !shown || abs_ln(t, abs) == nil {
				testing.expectf(tt, false, "row %d at %d: line %d, row %d, shown %v, folds %v", y, off, abs, back, shown, t.folds, loc = loc)
				return false
			}
		}
	}
	y := cursor_row(t)
	return testing.expectf(tt, y >= 0 && y < t.rows, "cursor in row %d of %d: line %d+%d, folds %v, after %s", y, t.rows, t.total_pushed, t.cy, t.folds, log, loc = loc)
}

@(test)
test_fold :: proc(tt: ^testing.T) {
	t := mk(20, 6)
	defer {term_destroy(t); free(t)}
	run(t, "a", 2)
	run(t, "b", 10)
	run(t, "c", 1)
	feed(t, "\x1b]133;A\x07$ ")
	testing.expect_value(tt, view_text(t), "b7|b8|b9|$ c|c0|$|")
	testing.expect(tt, fold_toggle_at(t, t.marks[1].prompt))
	testing.expect_value(tt, view_text(t), "a0|a1|$ b|$ c|c0|$|")
	testing.expect_value(tt, cursor_row(t), 5)
	col, text := fold_label(t, t.marks[1])
	testing.expect_value(tt, text, " … 10 行 ")
	testing.expect_value(tt, col, 4)
	view_check(tt, t)
	scroll_view(t, 1 << 30)
	testing.expect_value(tt, view_text(t), "$ a|a0|a1|$ b|$ c|c0|")
	scroll_to(t, t.marks[2].prompt, 0)
	testing.expect_value(tt, t.view_off, 0) // as far as it goes
	// the text is all there: search, copy and reflow do not know about folds
	_, a, b, ok := output_before(t, t.marks[2].prompt)
	testing.expect(tt, ok && strings.has_prefix(lines_text(t, Selection{active = true, a = {a, 0}, b = {b, 19}}), "b0\nb1\n"))
	term_resize(t, 10, 5)
	testing.expect_value(tt, view_text(t), "a1|$ b|$ c|c0|$|")
	view_check(tt, t)
	// everything folded: the few lines left start at the top
	for &m in t.marks do m.folded = true
	folds_update(t)
	testing.expect_value(tt, len(t.folds), 3) // the prompt being typed at has no output
	testing.expect_value(tt, view_text(t), "$ a|$ b|$ c|$||")
	testing.expect_value(tt, cursor_row(t), 3)
	testing.expect_value(tt, view_max(t), 0)
	feed(t, "x\r\ny\r\nz\r\n")
	testing.expect_value(tt, view_text(t), "$ c|$ x|y|z||")
	view_check(tt, t)
	fold_reveal(t, t.marks[1].out + 3)
	testing.expect_value(tt, len(t.folds), 2)
	// a program that goes back up into a fold opens it
	testing.expect(tt, t.marks[2].folded)
	feed(t, "\x1b[H\x1b[J")
	testing.expect(tt, len(t.folds) <= 1)
	view_check(tt, t)
}

@(test)
test_fold_opens_when_drawn_on :: proc(tt: ^testing.T) {
	for how in ([?]string{"\x1b[2J", "\x1b[1;1H", "\x1b[3S", "\x1b[2;1H\x1b[M\x1b[5;1H", "\x1bM\x1bM\x1bM\x1bM\x1bM\x1bM", "\x1bc", "\x1b#8"}) {
		t := mk(20, 6)
		defer {term_destroy(t); free(t)}
		run(t, "a", 3)
		feed(t, "\x1b]133;A\x07$ ")
		fold_toggle_at(t, t.marks[0].prompt)
		testing.expect_value(tt, view_text(t), "$ a|$|||||")
		feed(t, "x")
		testing.expect_value(tt, len(t.folds), 1)
		if how == "\x1b[1;1H" do feed(t, "\x1b[2;1H")
		else do feed(t, how)
		testing.expectf(tt, len(t.folds) == 0, "still folded after %q", how)
	}
}

// ---------- scroll regions ----------

@(private = "file")
region_ask :: proc(t: ^Term, cmd: string) -> string {
	clear(&t.reply)
	feed(t, fmt.tprintf("\x1b]2254;%s\x1b\\", cmd))
	return strings.trim_suffix(strings.trim_prefix(string(t.reply[:]), "\x1b]2254;"), "\x1b\\")
}

@(private = "file")
screen_text :: proc(t: ^Term) -> string {
	b := strings.builder_make(context.temp_allocator)
	for y in 0 ..< t.rows do fmt.sbprintf(&b, "%s|", row_string(t, screen_top_abs(t) + i64(y)))
	return strings.to_string(b)
}

@(test)
test_region_commands :: proc(tt: ^testing.T) {
	t := mk(20, 6)
	defer {term_destroy(t); free(t)}
	cases := [?][2]string {
		{"a=q", "a=q:n=4"},
		{"a=q:i=0", "a=q:n=4"},
		{"a=q:i=7", "a=q:i=7"},
		{"a=q:e=d:o=h:k=3", "a=q:e=d:k=3"}, // no horizontal regions
		{"a=q:e=d:x=1:p=1:P=40", "a=q:e=d:p=1:P=40"},
		{"a=q:e=s:P=0", "a=q:e=s:P=0"},
		{"a=q:e=s:d=0:Z=4", "a=q:e=s"},
		{"a=q:e=z", "a=q"},
		{"a=d:i=1:y=2:h=3", ""},
		{"a=q:i=1", "a=q:i=1:P=0:r=0:b=0:f=0"},
		{"a=d:i=2:y=4", ""}, // overlaps 1
		{"a=q:i=2", "a=q:i=2"},
		{"a=d:i=1:y=2:h=9", ""}, // does not fit: 1 stays
		{"a=d:i=1:P=30", ""}, // not a whole row
		{"a=d:i=1:u=30", ""}, // unknown key
		{"a=q:i=1", "a=q:i=1:P=0:r=0:b=0:f=0"},
		{"a=s:i=1:d=7", ""},
		{"a=q:i=1", "a=q:i=1:P=7:r=13:b=1:f=0"},
		{"a=s:i=1:d=-8", ""},
		{"a=q:i=1", "a=q:i=1:P=-1:r=-19:b=0:f=1"},
		{"a=s:i=1:P=60", ""},
		{"a=q:i=1", "a=q:i=1:P=60:r=0:b=1:f=0"},
		{"a=d:i=1:y=3:h=2:P=-40:k=9", ""},
		{"a=q:i=1", "a=q:i=1:P=-40:r=0:b=0:f=0"},
		{"a=r:i=1", ""},
		{"a=q:i=1", "a=q:i=1"},
	}
	for q in cases do testing.expect_value(tt, region_ask(t, q[0]), q[1])
}

@(test)
test_region_scroll :: proc(tt: ^testing.T) {
	t := mk(20, 6)
	defer {term_destroy(t); free(t)}
	fill :: proc(t: ^Term) {for i in 0 ..< 6 do feed(t, fmt.tprintf("\x1b[%d;1H.%d%d%d%d%d.", i + 1, i, i, i, i, i))}
	fill(t)
	region_ask(t, "a=d:i=1:x=3:y=2:w=3:h=3:k=2")
	region_ask(t, "a=s:i=1:d=30") // two rows, drawn 10 px lower
	testing.expect_value(tt, screen_text(t), ".00000.|.13331.|.2   2.|.3   3.|.44444.|.55555.|")
	testing.expect_value(tt, t.regions[0].off, 10)
	testing.expect_value(tt, region_row(t, 3, 2, 45), 1) // the pointer is on the row drawn there
	testing.expect_value(tt, region_row(t, 0, 2, 45), 2)
	region_ask(t, "a=s:i=1:d=-30") // the kept rows come back
	testing.expect_value(tt, screen_text(t), ".00000.|.11111.|.22222.|.33333.|.44444.|.55555.|")
	region_ask(t, "a=s:i=1:d=60")
	region_ask(t, "a=s:i=1:d=-60") // the first of three was one too many
	testing.expect_value(tt, screen_text(t), ".00000.|.1   1.|.22222.|.33333.|.44444.|.55555.|")
	// other scrolling below the region keeps the position, and an absolute scroll restores the offset
	fill(t)
	region_ask(t, "a=s:i=1:P=5")
	testing.expect_value(tt, t.regions[0].off, 15)
	feed(t, "\x1b[2;4r\x1b[S\x1b[r")
	testing.expect_value(tt, region_ask(t, "a=q:i=1"), "a=q:i=1:P=5:r=0:b=0:f=0")
	region_ask(t, "a=s:i=1:P=5")
	testing.expect_value(tt, region_ask(t, "a=q:i=1"), "a=q:i=1:P=5:r=15:b=0:f=0")
	// wide characters across the edge go, others stay
	feed(t, "\x1b[3;2H漢漢漢")
	region_ask(t, "a=s:i=1:d=40")
	testing.expect(tt, fuzz_check(tt, t, "region"))
	feed(t, "\x1b[?1049h")
	testing.expect_value(tt, len(t.regions), 0)
}

@(test)
test_region_scrollback :: proc(tt: ^testing.T) {
	t := mk(8, 5)
	defer {term_destroy(t); free(t)}
	feed(t, "old\r\n1\r\n2\r\n3\r\nfoot\x1b[S")
	feed(t, "\x1b[H\x1b[J1\r\n2\r\n3\r\n4\r\nfoot")
	region_ask(t, "a=d:i=1:h=4")
	region_ask(t, "a=s:i=1:d=45")
	testing.expect_value(tt, screen_text(t), "4||||foot|")
	testing.expect_value(tt, t.total_pushed, 3)
	testing.expect_value(tt, row_string(t, 0), "1")
	testing.expect_value(tt, region_ask(t, "a=q:i=1"), "a=q:i=1:P=45:r=15:b=3:f=0")
	region_ask(t, "a=s:i=1:P=0")
	testing.expect_value(tt, screen_text(t), "1|2|3|4|foot|")
	testing.expect_value(tt, t.total_pushed, 0)
	region_ask(t, "a=s:i=1:d=-20") // nothing left to take back
	testing.expect_value(tt, screen_text(t), "|1|2|3|foot|")
	testing.expect_value(tt, region_ask(t, "a=q:i=1"), "a=q:i=1:P=-20:r=0:b=0:f=1")
	feed(t, "\x1b[5;1H\n") // a line feed at the bottom scrolls the region along
	testing.expect_value(tt, region_ask(t, "a=q:i=1"), "a=q:i=1:P=0:r=0:b=1:f=0")
	region_ask(t, "a=d:i=1:h=4:p=1")
	region_ask(t, "a=s:i=1:d=40")
	testing.expect_value(tt, t.total_pushed, 1)
}

// The program computes the rows that moved in on its own (code of the protocol); both sides must agree.
@(test)
test_region_offsets :: proc(tt: ^testing.T) {
	t := mk(10, 6)
	defer {term_destroy(t); free(t)}
	region_ask(t, "a=d:i=1:y=2:h=4:k=4")
	ceil :: proc(a, b: int) -> int {return (a + b - 1) / b if a > 0 else -(-a / b)}
	r, first, pos := 0, 0, 0
	for _ in 0 ..< 3000 {
		d := rand.int_max(90) - 45
		m, n := r - d, 0
		if d > 0 {if m < 0 do n = ceil(-m, 20)} else if m > 0 do n = -ceil(m, 20)
		r, first, pos = m + n * 20, first + n, pos + d
		region_ask(t, fmt.tprintf("a=s:i=1:d=%d", d) if d == 0 || rand.int_max(2) == 0 else fmt.tprintf("a=s:i=1:P=%d", pos))
		if !testing.expect_value(tt, t.regions[0].off, r) do return
		for y in 0 ..< 4 do if row := first + y; n > 0 && y >= 4 - n || n < 0 && y < -n do feed(t, fmt.tprintf("\x1b[%d;1H%-10d", y + 2, row))
		if abs(first) > 8 do for y in 0 ..< 4 { // all of it has been drawn by now
			if !testing.expect_value(tt, row_string(t, i64(y + 1)), fmt.tprint(first + y)) do return
		}
		free_all(context.temp_allocator)
	}
}

// Images move with the region, are cut off by it, and go when they are far enough out.
@(test)
test_region_images :: proc(tt: ^testing.T) {
	t := mk(20, 8)
	defer {term_destroy(t); free(t)}
	px := strings.repeat("A", 40 * 4 * 4 / 3 + 3, context.temp_allocator)
	feed(t, fmt.tprintf("\x1b[4;3H\x1b_Ga=T,i=3,f=32,s=10,v=4,c=2,r=2,q=2;%s\x1b\\", px[:216]))
	if !testing.expect_value(tt, len(t.gfx.placements), 1) do return
	p := &t.gfx.placements[0]
	region_ask(t, "a=d:i=1:x=2:y=3:w=10:h=4")
	at := p.abs_row
	region_ask(t, "a=s:i=1:d=25")
	testing.expect_value(tt, p.abs_row, at - 2)
	testing.expect_value(tt, region_owner(t, t.regions[:], p.abs_row, p.col, p^), 1)
	region_ask(t, "a=s:i=1:d=-25")
	testing.expect_value(tt, p.abs_row, at)
	region_ask(t, "a=s:i=1:d=100")
	testing.expect_value(tt, len(t.gfx.placements), 0)
}

// Random folds and regions between random output: the view stays consistent, the screen too.
@(test)
test_fuzz_view :: proc(tt: ^testing.T) {
	for _ in 0 ..< max(FUZZ_CASES / 10, 60) {
		t := mk(4 + rand.int_max(20), 1 + rand.int_max(8))
		t.scrollback = 20
		term_resize(t, t.cols + 1, t.rows)
		log := strings.builder_make(context.temp_allocator)
		for _ in 0 ..< 40 {
			s := ""
			op := rand.int_max(6)
			fmt.sbprintf(&log, "%d ", op)
			switch op {
			case 0: run(t, "漢b", rand.int_max(12))
			case 1: if len(t.marks) > 0 do fold_toggle_at(t, t.marks[rand.int_max(len(t.marks))].prompt)
			case 2: s = fmt.tprintf("\x1b]2254;a=d:i=%d:x=%d:y=%d:w=%d:h=%d:k=%d:p=%d\x07", 1 + rand.int_max(3), 1 + rand.int_max(4), 1 + rand.int_max(3), rand.int_max(6), rand.int_max(5), 1 + rand.int_max(3), rand.int_max(2))
			case 3: s = fmt.tprintf("\x1b]2254;a=s:i=%d:%s=%d\x07", 1 + rand.int_max(3), fuzz_pick({"d", "P"}), rand.int_max(300) - 150 if rand.int_max(9) > 0 else 2147483647)
			case 4: scroll_view(t, rand.int_max(30) - 10)
			case 5: s = fuzz_pick({"\x1b[S", "\x1b[2J", "\x1b[3J", "\r\n\n\n\n", "\x1b[2;1H", "\x1b[H漢字漢字", "\x1b[L", "\x1b[M", "\x1b[?1049h", "\x1b[?1049l", "\x1bc", "\x1b[2;3r", "\x1b[r", "\x1bM", "\x1b[J", "\x1b]2254;a=r\x07"})
			}
			feed(t, s)
			if rand.int_max(12) == 0 do term_resize(t, 4 + rand.int_max(20), 1 + rand.int_max(8))
			if rand.int_max(6) == 0 {t.pack_pos = 0; for term_pack(t, 100) {}}
			fmt.sbprintf(&log, "%q ", s)
			s2 := Snap{cols = t.cols, rows = t.rows, top = screen_top_abs(t)}
			s2 = snap_take(t, Draw_Opts{view_vis = f32(t.view_off)})
			_ = regions_snap(t, &s2)
			if !fuzz_check(tt, t, strings.to_string(log)) || !view_check(tt, t, strings.to_string(log)) do return
			clear(&t.reply)
		}
		term_destroy(t)
		free(t)
		free_all(context.temp_allocator)
	}
}
