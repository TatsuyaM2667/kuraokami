package kuraokami

import "core:fmt"
import "core:math/rand"
import "core:strings"
import "core:testing"

// ---------- tab groups ----------

// "a1 a2 b c1": a letter is a group, "-" none.
@(private = "file")
tabs_of :: proc(spec: string) -> [dynamic]^Tab {
	tabs := make([dynamic]^Tab, context.temp_allocator)
	for w in strings.fields(spec, context.temp_allocator) {
		t := new(Tab)
		t.name = strings.clone(w)
		if w[0] != '-' {
			g := group_find(tabs[:], w[:1])
			t.group = g if g != nil else group_new(tabs[:], w[:1])
		}
		append(&tabs, t)
	}
	return tabs
}

@(private = "file")
names :: proc(tabs: []^Tab, groups := false) -> string {
	out := make([dynamic]string, context.temp_allocator)
	for t in tabs do append(&out, t.name if !groups else t.group.name if t.group != nil else "-")
	return strings.join(out[:], " ", context.temp_allocator)
}

@(private = "file")
tabs_free :: proc(tabs: []^Tab) {
	for t in tabs {
		group_leave(tabs, t)
		delete(t.name)
		free(t)
	}
}

@(test)
test_group_order :: proc(tt: ^testing.T) {
	Case :: struct {from: string, at, dir: int, want: string}
	cases := []Case{
		{"-1 a1 a2 -2", 1, 1, "-1 -2 a1 a2"},
		{"-1 a1 a2 -2", 2, -1, "a1 a2 -1 -2"},
		{"a1 a2 b1 b2 b3", 0, 1, "b1 b2 b3 a1 a2"},
		{"a1 a2 b1 b2 b3", 4, -1, "b1 b2 b3 a1 a2"},
		{"-1 a1", 0, 1, "a1 -1"}, // a tab passes a whole group, too
	}
	for c in cases {
		tabs := tabs_of(c.from)
		testing.expect(tt, group_shift(tabs[:], c.at, c.dir))
		testing.expect_value(tt, names(tabs[:]), c.want)
		tabs_free(tabs[:])
	}
	tabs := tabs_of("a1 a2 -1")
	testing.expect(tt, !group_shift(tabs[:], 1, -1))
	testing.expect(tt, !group_shift(tabs[:], 2, 1))
	tabs_free(tabs[:])
	tabs = tabs_of("a1 -1 a2 b1 -2 a3 b2")
	groups_gather(tabs[:])
	testing.expect_value(tt, names(tabs[:]), "a1 a2 a3 -1 b1 b2 -2")
	tabs_free(tabs[:])
}

// Moving one tab: dropped inside a group it joins, pulled away it leaves.
@(test)
test_group_membership :: proc(tt: ^testing.T) {
	Case :: struct {from: string, a, b: int, want: string}
	cases := []Case{
		{"a1 a2 -1", 2, 1, "a a a"},
		{"a1 a2 -1", 2, 0, "- a a"},
		{"a1 a2 -1", 1, 2, "a - -"},
		{"a1 a2 -1", 0, 1, "a a -"},
		{"a1 -1 -2", 0, 2, "- - a"}, // alone it takes its group along
		{"a1 b1 b2", 0, 1, "b b b"},
	}
	for c in cases {
		tabs := tabs_of(c.from)
		tab := tabs[c.a]
		ordered_remove(&tabs, c.a)
		inject_at(&tabs, c.b, tab)
		group_after_move(tabs[:], c.b)
		testing.expect_value(tt, names(tabs[:], true), c.want)
		tabs_free(tabs[:])
	}
}

// Whatever is done, groups stay in one piece and none is lost or leaked (the test allocator checks).
@(test)
test_fuzz_groups :: proc(tt: ^testing.T) {
	for _ in 0 ..< 300 {
		tabs := tabs_of("a1 a2 -1 b1 -2 -3 c1 c2 c3")
		for _ in 0 ..< 30 {
			i := rand.int_max(len(tabs))
			switch rand.int_max(3) {
			case 0:
				tab, to := tabs[i], rand.int_max(len(tabs))
				ordered_remove(&tabs, i)
				inject_at(&tabs, to, tab)
				group_after_move(tabs[:], to)
				groups_gather(tabs[:])
			case 1: group_shift(tabs[:], i, 1 if rand.int_max(2) == 0 else -1)
			case 2: group_leave(tabs[:], tabs[i]); groups_gather(tabs[:])
			}
			for t, k in tabs do if t.group != nil {
				a, b := group_span(tabs[:], k)
				for o, m in tabs do if o.group == t.group && (m < a || m > b) {
					testing.expectf(tt, false, "torn apart: %s / %s", names(tabs[:]), names(tabs[:], true))
					return
				}
			}
		}
		testing.expect_value(tt, len(tabs), 9)
		tabs_free(tabs[:])
		free_all(context.temp_allocator)
	}
}

@(test)
test_session_lines :: proc(tt: ^testing.T) {
	color, folded, name, ok := group_parse("group 2 1 my work: a b")
	testing.expect(tt, ok && color == 2 && folded && name == "my work: a b")
	color, _, _, ok = group_parse("group 99 0 x")
	testing.expect(tt, ok && color < len(GROUP_COLORS))
	for bad in ([]string{"", "group", "group 1 0", "group 1 0 ", "group x 0 y", "tab 1"}) {
		_, _, _, ok = group_parse(bad)
		testing.expect(tt, !ok, bad)
	}
	rect, on, focus, ok2 := float_parse("float 0.1 0.2 0.5 1 1 3")
	testing.expect(tt, ok2 && on && focus == 3)
	testing.expect_value(tt, rect, [4]f32{0.1, 0.2, 0.5, 1})
	for bad in ([]string{"", "float 0 0 1 1 1", "float 0 0 1 2 1 0", "float 0 0 nan 1 1 0", "float 0 0 1 -1 1 0", "tab 0"}) {
		_, _, _, ok2 = float_parse(bad)
		testing.expect(tt, !ok2, bad)
	}
}

// ---------- floating pane ----------

@(test)
test_float_frame :: proc(tt: ^testing.T) {
	fonts.cell_w, fonts.cell_h, fonts.ui_h = 10, 20, 18 // no fonts in tests
	area := Rect{100, 50, 1000, 600}
	tab := Tab{over_rect = FLOAT_RECT}
	testing.expect_value(tt, float_frame(&tab, area), Rect{250, 122, 700, 432})
	for r in ([][4]f32{{0, 0, 1, 1}, {0.9, 0.9, 0.5, 0.5}, {0, 0, 0, 0}, {1, 1, 0.01, 0.01}}) {
		tab.over_rect = r
		for a in ([]Rect{area, {0, 0, 90, 60}, {5, 5, 1, 1}}) { 	// larger than the area it may not get
			f := float_frame(&tab, a)
			testing.expectf(tt, f.x >= a.x && f.y >= a.y && f.x + f.w <= a.x + a.w && f.y + f.h <= a.y + a.h && f.w > 0 && f.h > 0, "%v in %v: %v", r, a, f)
		}
	}
}

// ---------- activation tokens ----------

@(test)
test_activation :: proc(tt: ^testing.T) {
	ask :: proc(t: ^Term, s: string) -> string {
		clear(&t.reply)
		feed(t, fmt.tprintf("\x1b]5524;%s\x1b\\", s))
		return string(t.reply[:])
	}
	t := mk(20, 4)
	defer {term_destroy(t); free(t)}
	testing.expect_value(tt, ask(t, "i=a.b-1:p=?"), "\x1b]5524;i=a.b-1:p=?;ok\x1b\\")
	long := strings.repeat("x", 65, context.temp_allocator)
	for bad in ([]string{"", "i=", "p=?", "i=a b", "i=a:p", "i=a:p=x", "i=a:p=", "i=ä", fmt.tprintf("i=%s", long)}) {
		testing.expect_value(tt, ask(t, bad), "")
		testing.expect_value(tt, t.token_id, "")
	}
	testing.expect_value(tt, ask(t, "i=one:z=9"), "") // the UI thread answers it
	testing.expect_value(tt, t.token_id, "one")
	testing.expect_value(tt, ask(t, "i=two"), "\x1b]5524;i=two:e=EFAILED\x1b\\")
	testing.expect_value(tt, t.token_id, "one")
	testing.expect_value(tt, activation_refusal(false, 0), "ENOTFOCUSED")
	testing.expect_value(tt, activation_refusal(true, 11), "ENOINPUT")
	testing.expect_value(tt, activation_refusal(true, 1), "")
}
