package kuraokami

import "core:fmt"
import "core:strconv"
import "core:strings"

// Tab groups: neighbouring tabs under a name and a color. The chip before them moves all of them at once and
// folds them away. The tabs of a group are always side by side in app.tabs.

Tab_Group :: struct {
	name:   string,
	color:  int, // index into GROUP_COLORS
	folded: bool, // only the chip is shown, and the tab in use
}

GROUP_COLORS := [?]int{4, 2, 5, 3, 6, 1} // in the palette of the theme

Group_Ask :: enum u8 {None, Join, Rename} // what the palette asks a name for

group_color :: proc(g: ^Tab_Group) -> u32 {return cfg.palette[GROUP_COLORS[g.color % len(GROUP_COLORS)]]}

// A new group in the first color that no other one has.
group_new :: proc(tabs: []^Tab, name: string) -> ^Tab_Group {
	g := new(Tab_Group)
	g.name = strings.clone(name)
	used: bit_set[0 ..< len(GROUP_COLORS)]
	for t in tabs do if t.group != nil do used += {t.group.color % len(GROUP_COLORS)}
	for c in 0 ..< len(GROUP_COLORS) do if c not_in used {g.color = c; break}
	return g
}

// It may have closed since the press on its chip.
group_alive :: proc(g: ^Tab_Group) -> bool {
	for t in app.tabs do if t.group == g do return true
	return false
}

// "group color folded name" of a saved session.
group_parse :: proc(line: string) -> (color: int, folded: bool, name: string, ok: bool) {
	f := strings.split_n(line, " ", 4, context.temp_allocator)
	if len(f) != 4 || f[0] != "group" || f[3] == "" do return
	color = strconv.parse_int(f[1]) or_return
	return clamp(color, 0, len(GROUP_COLORS) - 1), f[2] == "1", f[3], true
}

group_find :: proc(tabs: []^Tab, name: string) -> ^Tab_Group {
	for t in tabs do if t.group != nil && t.group.name == name do return t.group
	return nil
}

// Takes a tab out of its group; the last one takes the group along.
group_leave :: proc(tabs: []^Tab, tab: ^Tab) {
	g := tab.group
	tab.group = nil
	if g == nil do return
	for t in tabs do if t.group == g do return
	delete(g.name)
	free(g)
}

// Puts the tabs of every group side by side, at the place of the first one.
groups_gather :: proc(tabs: []^Tab) {
	out := make([dynamic]^Tab, context.temp_allocator)
	for t, i in tabs {
		if t.group == nil {append(&out, t); continue}
		seen := false
		for o in tabs[:i] do seen |= o.group == t.group
		if !seen do for o in tabs[i:] do if o.group == t.group do append(&out, o)
	}
	copy(tabs, out[:])
}

// Tab i was moved there: between two tabs of a group it belongs to it, away from its own group it does not.
group_after_move :: proc(tabs: []^Tab, i: int) {
	at :: proc(tabs: []^Tab, i: int) -> ^Tab_Group {return tabs[i].group if i >= 0 && i < len(tabs) else nil}
	tab := tabs[i]
	l, r := at(tabs, i - 1), at(tabs, i + 1)
	if l != nil && l == r {
		if tab.group != l {group_leave(tabs, tab); tab.group = l}
		return
	}
	if tab.group == nil || tab.group == l || tab.group == r do return
	alone := true
	for t, k in tabs do if k != i && t.group == tab.group do alone = false
	if !alone do group_leave(tabs, tab)
}

// First and last tab of what stands around tab i as one: its group, or only the tab.
group_span :: proc(tabs: []^Tab, i: int) -> (a, b: int) {
	a, b = i, i
	g := tabs[i].group
	if g == nil do return
	for a > 0 && tabs[a - 1].group == g do a -= 1
	for b + 1 < len(tabs) && tabs[b + 1].group == g do b += 1
	return
}

// Moves the group of tab i past the neighbour on that side, a tab or a whole group.
group_shift :: proc(tabs: []^Tab, i, dir: int) -> bool {
	a, b := group_span(tabs, i)
	if (dir < 0 && a == 0) || (dir > 0 && b == len(tabs) - 1) do return false
	c, d := group_span(tabs, a - 1 if dir < 0 else b + 1)
	out := make([dynamic]^Tab, context.temp_allocator)
	if dir < 0 {
		append(&out, ..tabs[a:b + 1])
		append(&out, ..tabs[c:d + 1])
		copy(tabs[c:], out[:])
	} else {
		append(&out, ..tabs[c:d + 1])
		append(&out, ..tabs[a:b + 1])
		copy(tabs[a:], out[:])
	}
	return true
}

// After app.tabs was put in another order: the same tab stays in front.
@(private = "file")
tabs_reordered :: proc(cur: ^Tab) {
	for t, i in app.tabs do if t == cur do app.cur = i
	app.tab_prev = -1
	app.redraw = true
}

group_move :: proc(i, dir: int) {
	cur := front_tab()
	if group_shift(app.tabs[:], i, dir) do tabs_reordered(cur)
}

// The tab in front goes into the group of this name, a new one if there is none; "" takes it out.
group_join :: proc(name: string) {
	tab := front_tab()
	name := strings.trim_space(name)
	g := group_find(app.tabs[:], name) if name != "" else nil
	if g != nil && g == tab.group do return
	if g == nil && name != "" do g = group_new(app.tabs[:], name)
	a, b := group_span(app.tabs[:], app.cur)
	old := tab.group
	group_leave(app.tabs[:], tab)
	tab.group = g
	if old != nil && a != b { 	// out of the middle: behind the rest of the group it was in
		from := app.cur
		ordered_remove(&app.tabs, from)
		inject_at(&app.tabs, b, tab)
	}
	groups_gather(app.tabs[:])
	tabs_reordered(tab)
}

group_rename :: proc(name: string) {
	g, name := front_tab().group, strings.trim_space(name)
	if g == nil || name == "" do return
	if other := group_find(app.tabs[:], name); other != nil && other != g {show_toast(fmt.tprintf("グループ「%s」はもうあります", name)); return}
	delete(g.name)
	g.name = strings.clone(name)
	app.redraw = true
}

// Opens the palette to ask for the name.
group_ask :: proc(what: Group_Ask) {
	g := front_tab().group
	if what == .Rename && g == nil {show_toast("このタブはグループに入っていません"); return}
	palette_open()
	app.grouping = what
	if g != nil do for r in g.name do append(&app.palette_text, r)
}

group_asked :: proc(text: string) {
	b := strings.builder_make(context.temp_allocator)
	n := 0
	for r in text do if r >= ' ' && r != 0x7f && n < 40 {strings.write_rune(&b, r); n += 1}
	what := app.grouping
	app.palette_on, app.grouping = false, .None
	if what == .Join do group_join(strings.to_string(b))
	else do group_rename(strings.to_string(b))
}

group_action :: proc(a: Action) {
	g := front_tab().group
	if g == nil {show_toast("このタブはグループに入っていません"); return}
	#partial switch a {
	case .Group_Color: g.color = (g.color + 1) % len(GROUP_COLORS)
	case .Fold_Group: g.folded = !g.folded
	case .Ungroup: for t in app.tabs do if t.group == g do group_leave(app.tabs[:], t)
	case .Move_Group_Left: group_move(app.cur, -1)
	case .Move_Group_Right: group_move(app.cur, 1)
	}
	app.redraw = true
}

// Whether the tab bar shows this tab.
tab_shown :: proc(i: int) -> bool {return i == app.cur || app.tabs[i].group == nil || !app.tabs[i].group.folded}

// The next tab in this direction, over the ones that are folded away.
tab_beside :: proc(dir: int) -> int {
	n := len(app.tabs)
	for k in 1 ..< n do if i := (app.cur + (k if dir > 0 else n - k)) % n; tab_shown(i) do return i
	return app.cur
}

// ---------- tab bar ----------

// A piece of the tab bar from left to right: a tab, or the chip of a group (then index is its first tab).
Tab_Slot :: struct {
	index: int,
	chip:  bool,
	x, w:  int,
}

chip_label :: proc(tabs: []^Tab, i: int) -> string {
	g := tabs[i].group
	if !g.folded do return ui_truncate(g.name, f32(14 * fonts.cell_w))
	a, b := group_span(tabs, i)
	return fmt.tprintf("%s  %d", ui_truncate(g.name, f32(14 * fonts.cell_w)), b - a + 1)
}

// The slots and the x of the + button.
tab_slots :: proc(w: int) -> (slots: []Tab_Slot, plus_x: int) {
	cw := fonts.cell_w
	out := make([dynamic]Tab_Slot, context.temp_allocator)
	left, n := w - 4 * cw, 0
	for t, i in app.tabs {
		if t.group != nil && (i == 0 || app.tabs[i - 1].group != t.group) {
			chip := Tab_Slot{i, true, 0, int(ui_text_width(chip_label(app.tabs[:], i))) + 2 * cw}
			append(&out, chip)
			left -= chip.w
		}
		if tab_shown(i) {append(&out, Tab_Slot{index = i}); n += 1}
	}
	tw := clamp(left / max(n, 1), 1, 28 * cw)
	x := 0
	for &s in out {
		s.x = x
		if !s.chip do s.w = tw
		x += s.w
	}
	return out[:], x
}

// The chip being dragged is at px: over the middle of the neighbour, they change places.
group_drag_to :: proc(px, w: int) {
	i := -1
	for t, k in app.tabs do if t.group == app.group_drag {i = k; break}
	if i < 0 {app.group_drag = nil; return}
	a, b := group_span(app.tabs[:], i)
	slots, _ := tab_slots(w)
	extent :: proc(slots: []Tab_Slot, a, b: int) -> (x0, x1: int) {
		x0, x1 = max(int), min(int)
		for s in slots do if s.index >= a && s.index <= b do x0, x1 = min(x0, s.x), max(x1, s.x + s.w)
		return
	}
	for dir in ([2]int{-1, 1}) {
		k := a - 1 if dir < 0 else b + 1
		if k < 0 || k >= len(app.tabs) do continue
		c, d := group_span(app.tabs[:], k)
		x0, x1 := extent(slots, c, d)
		mid := (x0 + x1) / 2
		if (dir < 0 && px < mid) || (dir > 0 && px > mid) {
			group_move(i, dir)
			app.group_moved = true
			return
		}
	}
}

draw_chip :: proc(s: Tab_Slot, top, h: f32) {
	g := app.tabs[s.index].group
	c := group_color(g)
	cw, uh := f32(fonts.cell_w), f32(fonts.ui_h)
	x0, x1 := f32(s.x) + 4, f32(s.x + s.w) - 2
	mid := top + (h - top) / 2
	hover := app.tab_hover.chip == g || app.group_drag == g
	rounded_rect(&ren.ov, x0, mid - uh * 0.68, x1, mid + uh * 0.68, uh * 0.45, rgba(c, 235 if hover else 205))
	label := chip_label(app.tabs[:], s.index)
	dark := light_color(c)
	draw_ui_text(&ren.ov, x0 + (x1 - x0 - ui_text_width(label)) / 2, mid - uh / 2, label, rgba(mix(c, 0, 0.8) if dark else 0xffffff))
}
