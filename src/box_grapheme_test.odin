package kuraokami

import "core:slice"
import "core:testing"

@(test)
test_box_drawing :: proc(tt: ^testing.T) {
	column :: proc(px: []u8, w, x: int) -> []u8 {
		out := make([]u8, len(px) / w, context.temp_allocator)
		for &v, y in out do v = px[y * w + x]
		return out
	}
	for size in ([?][2]int{{2, 4}, {5, 9}, {9, 19}, {10, 21}, {19, 40}, {40, 81}}) {
		w, h := size.x, size.y
		if w >= 5 {
			// Lines of the same weight meet at the same pixels, whichever two characters are next to each other.
			edges: [4][4][]u8 // side, weight
			for arms, i in BOX_ARMS do if arms != 0 {
				px := box_render(rune(0x2500 + i), w, h)
				for side in 0 ..< 4 {
					edge := column(px, w, 0 if side == 0 else w - 1) if side < 2 else px[:w] if side == 2 else px[(h - 1) * w:]
					weight := arms >> uint(side * 2) & 3
					known := &edges[side][weight]
					if known^ == nil do known^ = edge
					testing.expectf(tt, slice.equal(known^, edge), "U+%04X side %d at %dx%d", 0x2500 + i, side, w, h)
				}
			}
			for weight in 0 ..< 4 {
				testing.expect(tt, slice.equal(edges[0][weight], edges[1][weight]) && slice.equal(edges[2][weight], edges[3][weight]))
				testing.expect(tt, slice.contains(edges[0][weight], 255) == (weight != 0))
			}
			// arcs go on where straight lines end
			arc := box_render('╭', w, h)
			testing.expect(tt, slice.equal(column(arc, w, w - 1), edges[1][1]) && slice.equal(arc[(h - 1) * w:], edges[3][1]))
		}
		// Halves and quadrants fill the cell together, without covering a pixel twice.
		for parts in ([?]string{"▀▄", "▌▐", "▘▝▖▗", "▞▚", "▙▝", "▛▗", "▜▖", "▟▘"}) {
			sum := make([]int, w * h, context.temp_allocator)
			for r in parts do for v, i in box_render(r, w, h) do sum[i] += int(v)
			testing.expectf(tt, slice.all_of(sum, 255), "%s at %dx%d", parts, w, h)
		}
		testing.expect(tt, slice.all_of(box_render('█', w, h), 255) && slice.all_of(box_render('▒', w, h), 127))
	}
	art :: proc(r: rune, w, h: int) -> string {
		px := box_render(r, w, h)
		out := make([dynamic]u8, context.temp_allocator)
		for y in 0 ..< h {
			for x in 0 ..< w do append(&out, '#' if px[y * w + x] > 127 else '.')
			append(&out, '\n')
		}
		return string(out[:])
	}
	testing.expect_value(tt, art('╬', 5, 5), ".#.#.\n##.##\n.....\n##.##\n.#.#.\n")
	testing.expect_value(tt, art('╠', 5, 5), ".#.#.\n.#.##\n.#...\n.#.##\n.#.#.\n")
	testing.expect_value(tt, art('╔', 5, 5), ".....\n.####\n.#...\n.#.##\n.#.#.\n")
	testing.expect_value(tt, art('╪', 5, 5), "..#..\n#####\n..#..\n#####\n..#..\n")
	testing.expect_value(tt, art('╤', 5, 5), ".....\n#####\n.....\n#####\n..#..\n")
	testing.expect_value(tt, art('╟', 5, 5), ".#.#.\n.#.#.\n.#.##\n.#.#.\n.#.#.\n")
	testing.expect_value(tt, art('╓', 5, 5), ".....\n.....\n.####\n.#.#.\n.#.#.\n")
	testing.expect_value(tt, art('┍', 6, 6), "......\n......\n..####\n..####\n..#...\n..#...\n")
	testing.expect_value(tt, art('⣿', 6, 12), "##.##.\n##.##.\n......\n##.##.\n##.##.\n......\n##.##.\n##.##.\n......\n##.##.\n##.##.\n......\n")
}

@(test)
test_mode_2027 :: proc(tt: ^testing.T) {
	Case :: struct {text: string, off, on: int} // the column of the cursor after it
	for c in ([?]Case {
		{"❤\uFE0F", 1, 2}, {"☕\uFE0E", 2, 2}, {"1\uFE0F\u20E3", 1, 2}, {"a\uFE0F", 1, 1},
		{"👨\u200D👩\u200D👧", 2, 2}, {"❤\uFE0F\u200D🔥", 1, 2}, {"☝🏽", 1, 2}, {"👍🏽", 2, 2},
		{"a\u200Dé", 1, 2}, {"🇯🇵🇫🇷", 4, 4}, {"e\u0301", 1, 1}, {"漢字", 4, 4}, {"ｶﾞｷ", 3, 3},
		{"\u0915\u093F", 2, 1}, {"\u0915\u094D\u0937", 3, 1}, {"\U0001F3F4\U000E0067\U000E007F", 4, 2}, {"\u1112\u1161\u11AB", 4, 2},
	}) {
		for on in ([?]bool{false, true}) {
			for whole in ([?]bool{false, true}) { // in one piece, and byte by byte
				t := mk(12, 2)
				defer {term_destroy(t); free(t)}
				if on do feed(t, "\x1b[?2027h")
				if whole do feed(t, c.text)
				else do for i in 0 ..< len(c.text) do feed(t, c.text[i:i + 1])
				testing.expectf(tt, t.cx == (c.on if on else c.off), "%q on=%v whole=%v: column %d", c.text, on, whole, t.cx)
				testing.expect_value(tt, line_text(t, 0), c.text)
			}
		}
	}
	t := mk(4, 3)
	defer {term_destroy(t); free(t)}
	feed(t, "\x1b[?2027$p\x1b[?2027h\x1b[?2027$p")
	testing.expect_value(tt, string(t.reply[:]), "\x1b[?2027;2$y\x1b[?2027;1$y")
	// at the right edge the emoji moves to the next line, in its own color
	feed(t, "abc\x1b[31m❤\x1b[m\uFE0Fx")
	testing.expect_value(tt, line_text(t, 0), "abc")
	testing.expect_value(tt, line_text(t, 1), "❤\uFE0Fx")
	testing.expect(tt, row_ln(t, 0).wrapped && row(t, 1)[0].wide == 1 && row(t, 1)[0].fg == PAL | 1 && row(t, 1)[2].fg == DEF_FG)
	// without autowrap it stays narrow
	feed(t, "\x1b[H\x1b[2J\x1b[?7labc❤\uFE0F")
	testing.expect_value(tt, line_text(t, 0), "abc❤\uFE0F")
	testing.expect(tt, row(t, 0)[3].wide == 0)
	// what it grows over loses its other half; inserting moves the rest
	feed(t, "\x1b[?7h\x1b[H\x1b[2J漢字\x1b[H\x1b[1;1H❤\uFE0F")
	testing.expect_value(tt, line_text(t, 0), "❤\uFE0F字")
	feed(t, "\x1b[H\x1b[2Jab\x1b[H\x1b[4h❤\uFE0F\x1b[4l")
	testing.expect_value(tt, line_text(t, 0), "❤\uFE0Fab")
	feed(t, "\x1bc\x1b[?2027$p")
	testing.expect(tt, !t.graphemes)
}

@(test)
test_preedit_config :: proc(tt: ^testing.T) {
	fg, bg, ul := cfg.preedit_fg, cfg.preedit_bg, cfg.preedit_ul // only these: the tests share cfg and run at the same time
	defer cfg.preedit_fg, cfg.preedit_bg, cfg.preedit_ul = fg, bg, ul
	errs := make([dynamic]string, context.temp_allocator)
	config_apply_text("preedit-foreground = #102030\npreedit-background = #405060\npreedit-underline = curly\n", &errs)
	testing.expect(tt, len(errs) == 0 && cfg.preedit_fg == 0x102030 && cfg.preedit_bg == 0x405060 && cfg.preedit_ul == .Curly)
	config_apply_text("preedit-foreground = none\npreedit-underline = none\n", &errs)
	testing.expect(tt, len(errs) == 0 && cfg.preedit_fg == NO_COLOR && cfg.preedit_ul == .None)
	config_apply_text("preedit-underline = wavy\n", &errs)
	testing.expect(tt, len(errs) == 1 && cfg.preedit_ul == .None)
}
