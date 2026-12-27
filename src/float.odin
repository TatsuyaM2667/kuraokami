package kuraokami

import "core:strconv"
import "core:strings"
import sdl "vendor:sdl3"

// The floating pane of a tab: a small Tab of its own (it can be split) drawn over the panes. Hidden, its
// programs keep running, like those of the dock.
// shortcut: one per tab; make Tab.over a list, drawn in order, if several are wanted.

FLOAT_RECT :: [4]f32{0.15, 0.12, 0.7, 0.72} // x, y, w, h as parts of the tab's area

Float_Edge :: enum u8 {Move, Left, Right, Top, Bottom}
Float_Edges :: bit_set[Float_Edge;u8]

// The floating pane that can be seen, or nil.
front_float :: proc() -> ^Tab {
	tab := front_tab()
	return tab.over if tab.over_on else nil
}

// The tab a pane counts for: a floating one belongs to the tab below it.
host_tab :: proc(tab: ^Tab) -> ^Tab {return tab.under if tab.under != nil else tab}

// The panes of a tab and of what floats over it.
tab_leaves :: proc(tab: ^Tab) -> []^Node {
	out := make([dynamic]^Node, context.temp_allocator)
	collect_leaves(tab.root, &out)
	if tab.over != nil do collect_leaves(tab.over.root, &out)
	return out[:]
}

float_title_h :: proc() -> int {return fonts.ui_h + 10}

// The frame with its title, in pixels; always reachable inside the area of the tab.
float_frame :: proc(tab: ^Tab, a: Rect) -> Rect {
	f := tab.over_rect
	w := clamp(int(f[2] * f32(a.w)), min(16 * fonts.cell_w, a.w), a.w)
	h := clamp(int(f[3] * f32(a.h)), min(float_title_h() + 4 * fonts.cell_h, a.h), a.h)
	return {a.x + clamp(int(f[0] * f32(a.w)), 0, a.w - w), a.y + clamp(int(f[1] * f32(a.h)), 0, a.h - h), w, h}
}

float_layout :: proc(tab: ^Tab) {
	if tab.over == nil do return
	r := float_frame(tab, app.tab_area)
	th := float_title_h()
	layout_node(view_root(tab.over), {r.x + 1, r.y + th, r.w - 2, r.h - th - 1})
}

float_attach :: proc(tab: ^Tab, root, focus: ^Node) {
	o := new(Tab)
	o.root, o.focus, o.under = root, focus, tab
	tab.over, tab.over_on, tab.over_focus = o, true, true
	if tab.over_rect == {} do tab.over_rect = FLOAT_RECT
}

float_open :: proc(argv: []string = nil) -> ^Term {
	tab := front_tab()
	from := tab.focus.term
	t := new_term(shell_cwd(from), argv)
	if t == nil do return nil
	n := new(Node)
	n.term = t
	float_attach(tab, n, n)
	app.dock_focus = false
	layout()
	if argv == nil do follow_container(from, t)
	return t
}

// Opens it; brings the keyboard to it; hides it when it has the keyboard already.
float_toggle :: proc() {
	tab := front_tab()
	if tab.over == nil {
		if float_open() == nil do show_toast("浮かぶペインを開けませんでした")
		return
	}
	hide := tab.over_on && tab.over_focus && !app.dock_focus
	tab.over_on, tab.over_focus = !hide, !hide
	app.dock_focus = false
	layout()
}

// Its last pane is gone, or went elsewhere.
float_drop :: proc(tab: ^Tab) {
	delete(tab.over.name)
	free(tab.over)
	tab.over, tab.over_on, tab.over_focus = nil, false, false
	app.float_drag = {}
}

// The last pane of app.tabs[i] is gone. What floats over it takes its place. Returns whether the tab is still there.
tab_emptied :: proc(i: int) -> bool {
	tab := app.tabs[i]
	if o := tab.over; o != nil {
		tab.root, tab.focus, tab.zoom, tab.broadcast = o.root, o.focus, o.zoom, o.broadcast
		float_drop(tab)
		return true
	}
	ordered_remove(&app.tabs, i)
	group_leave(app.tabs[:], tab)
	delete(tab.name)
	free(tab)
	return false
}

// What a press at this place would drag: the title moves it, the border resizes.
float_edges_at :: proc(px, py: int) -> (edges: Float_Edges, inside: bool) {
	if front_float() == nil do return
	r := float_frame(front_tab(), app.tab_area)
	G :: 5
	if px < r.x - G || px >= r.x + r.w + G || py < r.y - G || py >= r.y + r.h + G do return
	inside = px >= r.x && px < r.x + r.w && py >= r.y && py < r.y + r.h
	corner := 2 * fonts.cell_w
	left, right := px < r.x + 2, px >= r.x + r.w - 2
	top, bottom := py < r.y + 2, py >= r.y + r.h - 2
	if !left && !right && !top && !bottom do return {.Move} if py < r.y + float_title_h() else {}, inside
	if left || ((top || bottom) && px < r.x + corner) do edges += {.Left}
	if right || ((top || bottom) && px >= r.x + r.w - corner) do edges += {.Right}
	if top || ((left || right) && py < r.y + corner) do edges += {.Top}
	if bottom || ((left || right) && py >= r.y + r.h - corner) do edges += {.Bottom}
	return
}

@(private = "file")
float_close_x :: proc(r: Rect) -> int {return r.x + r.w - 3 * fonts.cell_w}

// A press on the frame. False: not on it.
float_press :: proc(px, py: int) -> bool {
	edges, _ := float_edges_at(px, py)
	if edges == {} do return false
	tab := front_tab()
	r := float_frame(tab, app.tab_area)
	focus_node(tab.over.focus)
	if edges == {.Move} && px >= float_close_x(r) {float_toggle(); return true} // hides it, the program stays
	app.float_drag = edges
	app.float_grab = {px, py}
	app.float_from = r
	return true
}

float_drag_to :: proc(px, py: int) {
	tab, a := front_tab(), app.tab_area
	if tab.over == nil || a.w <= 0 || a.h <= 0 {app.float_drag = {}; return}
	r := app.float_from
	dx, dy := px - app.float_grab.x, py - app.float_grab.y
	min_w, min_h := 16 * fonts.cell_w, float_title_h() + 4 * fonts.cell_h
	if .Move in app.float_drag do r.x, r.y = clamp(r.x + dx, a.x, a.x + a.w - r.w), clamp(r.y + dy, a.y, a.y + a.h - r.h)
	if .Left in app.float_drag {d := clamp(dx, a.x - r.x, max(r.w - min_w, a.x - r.x)); r.x += d; r.w -= d}
	if .Top in app.float_drag {d := clamp(dy, a.y - r.y, max(r.h - min_h, a.y - r.y)); r.y += d; r.h -= d}
	if .Right in app.float_drag do r.w = clamp(r.w + dx, min(min_w, a.x + a.w - r.x), a.x + a.w - r.x)
	if .Bottom in app.float_drag do r.h = clamp(r.h + dy, min(min_h, a.y + a.h - r.y), a.y + a.h - r.y)
	float_place(tab, r)
}

@(private = "file")
float_place :: proc(tab: ^Tab, r: Rect) {
	a := app.tab_area
	w, h := f32(max(a.w, 1)), f32(max(a.h, 1))
	tab.over_rect = {(f32(r.x - a.x) + 0.5) / w, (f32(r.y - a.y) + 0.5) / h, (f32(r.w) + 0.5) / w, (f32(r.h) + 0.5) / h} // + 0.5: back to the same pixel
	layout(true)
}

// The resize_* actions: right and down make it larger, around its middle.
float_resize :: proc(tab: ^Tab, vertical: bool, delta: f32) {
	i := 0 if vertical else 1
	size := clamp(tab.over_rect[i + 2] + delta, 0.2, 1)
	tab.over_rect[i] = clamp(tab.over_rect[i] - (size - tab.over_rect[i + 2]) / 2, 0, 1 - size)
	tab.over_rect[i + 2] = size
	layout(true)
}

// The swap_* actions, when there is no other pane inside to change places with.
float_nudge :: proc(tab: ^Tab, dir: [2]int) {
	for i in 0 ..< 2 do tab.over_rect[i] = clamp(tab.over_rect[i] + f32(dir[i]) * 0.05, 0, max(1 - tab.over_rect[i + 2], 0))
	layout()
}

draw_float :: proc(tab: ^Tab, active: bool, blink: f32) {
	if !tab.over_on do return
	r := float_frame(tab, app.tab_area)
	x0, y0, x1, y1 := f32(r.x), f32(r.y), f32(r.x + r.w), f32(r.y + r.h)
	cw, uh, th := f32(fonts.cell_w), f32(fonts.ui_h), f32(float_title_h())
	focus := active && tab.over_focus
	scissor(0, 0, ren.width, ren.height)
	for k in 1 ..= 5 do rounded_rect(&ren.ov, x0 - f32(k) * 2, y0 - f32(k), x1 + f32(k) * 2, y1 + f32(k) * 3, 8, rgba(0, 16)) // shadow
	edge := mix(cfg.bg, cfg.cursor if focus else cfg.fg, 0.6 if focus else 0.3)
	quad(&ren.ov, x0 - 1, y0 - 1, x1 + 1, y1 + 1, rgba(edge))
	quad(&ren.ov, x0 + 1, y0 + 1, x1 - 1, y1 - 1, rgba(cfg.bg)) // nothing shines through
	quad(&ren.ov, x0 + 1, y0 + 1, x1 - 1, y0 + th, rgba(mix(cfg.bg, cfg.fg, 0.12 if focus else 0.07)))
	title := ui_truncate(tab_title(tab.over), x1 - x0 - cw * 5)
	draw_ui_text(&ren.ov, x0 + cw, y0 + 5, title, rgba(cfg.fg, 235 if focus else 150))
	hot := int(app.mouse_px.x) >= float_close_x(r) && f32(app.mouse_px.x) < x1 && app.mouse_px.y >= y0 && app.mouse_px.y < y0 + th
	draw_ui_text(&ren.ov, x1 - cw * 1.5 - ui_advance('×') / 2, y0 + 5, "×", rgba(cfg.fg, 235 if hot else 130))
	flush(&ren.ov, fonts.atlas)
	draw_tab(tab.over, focus, blink)
}

// The pointer over the frame, or .DEFAULT.
float_cursor :: proc(e: Float_Edges) -> sdl.SystemCursor {
	switch {
	case e == {.Left, .Top} || e == {.Right, .Bottom}: return .NWSE_RESIZE
	case e == {.Right, .Top} || e == {.Left, .Bottom}: return .NESW_RESIZE
	case .Left in e || .Right in e: return .EW_RESIZE
	case .Top in e || .Bottom in e: return .NS_RESIZE
	}
	return .DEFAULT
}

// "float x y w h shown focus" of a saved session.
float_parse :: proc(line: string) -> (rect: [4]f32, on: bool, focus: int, ok: bool) {
	f := strings.fields(line, context.temp_allocator)
	if len(f) != 7 || f[0] != "float" do return
	for i in 0 ..< 4 {
		v := strconv.parse_f32(f[i + 1]) or_return
		if !(v >= 0 && v <= 1) do return // NaN too
		rect[i] = v
	}
	focus = strconv.parse_int(f[6]) or_return
	return rect, f[5] == "1", focus, true
}
