package kuraokami

import "core:c"
import "core:fmt"
import "core:strings"
import sdl "vendor:sdl3"

// The dock: panes at one edge of the window that stay while the tabs change (dock-position, dock-size,
// dock-command). It is a Tab like the others, but not one of app.tabs; hidden, its programs keep running.
// shortcut: one dock per window; make app.dock a list if several edges are wanted.

// The tab shown in the window, wherever the keyboard focus is.
front_tab :: proc() -> ^Tab {return app.tabs[app.cur]}

// The tab with the keyboard focus: the front one or the dock.
current_tab :: proc() -> ^Tab {return app.dock if app.dock_focus else front_tab()}

// The tabs, and after them the dock: its index is len(app.tabs).
all_tabs :: proc() -> []^Tab {
	if app.dock == nil do return app.tabs[:]
	out := make([]^Tab, len(app.tabs) + 1, context.temp_allocator)
	copy(out, app.tabs[:])
	out[len(app.tabs)] = app.dock
	return out
}

on_screen :: proc(i: int) -> bool {return i == app.cur || (i == len(app.tabs) && app.dock_on)}

tab_label :: proc(i: int) -> string {return "ドック" if i == len(app.tabs) else fmt.tprintf("タブ %d", i + 1)}

// Every pane that is in the window now.
for_visible :: proc(f: proc(n: ^Node, data: rawptr), data: rawptr) {
	for_leaves(view_root(front_tab()), f, data)
	if app.dock_on do for_leaves(view_root(app.dock), f, data)
}

focus_node :: proc(n: ^Node) {
	for tab in all_tabs() do if contains_leaf(tab.root, n) {
		tab.focus = n
		app.dock_focus = tab == app.dock
	}
	app.redraw = true
	update_ime_rect()
}

dock_unfocus :: proc() {
	if !app.dock_focus do return
	app.dock_focus = false
	app.redraw = true
	update_ime_rect()
}

// Left and right docks are beside the tab, the others above or below it.
dock_beside :: proc() -> bool {return cfg.dock_position == "left" || cfg.dock_position == "right"}

dock_ratio :: proc() -> f32 {return app.dock_size if app.dock_size > 0 else cfg.dock_size}

// What is left of r for the tab, and the dock's part; two pixels between them hold the divider.
dock_cut :: proc(r: Rect, position: string, ratio: f32) -> (rest, dock: Rect) {
	w, h := int(f32(r.w) * ratio), int(f32(r.h) * ratio)
	switch position {
	case "top": return {r.x, r.y + h + 1, r.w, r.h - h - 1}, {r.x, r.y, r.w, h - 1}
	case "left": return {r.x + w + 1, r.y, r.w - w - 1, r.h}, {r.x, r.y, w - 1, r.h}
	case "right": return {r.x, r.y, r.w - w - 1, r.h}, {r.x + r.w - w + 1, r.y, w - 1, r.h}
	}
	return {r.x, r.y, r.w, r.h - h - 1}, {r.x, r.y + r.h - h + 1, r.w, h - 1}
}

// The two pixels between dock and tab.
dock_divider :: proc() -> Rect {
	r, a := app.dock_rect, app.dock_area
	switch cfg.dock_position {
	case "top": return {a.x, r.y + r.h, a.w, 2}
	case "left": return {r.x + r.w, a.y, 2, a.h}
	case "right": return {r.x - 2, a.y, 2, a.h}
	}
	return {a.x, r.y - 2, a.w, 2}
}

on_dock_divider :: proc(px, py: int) -> bool {
	if !app.dock_on do return false
	r := dock_divider()
	return px >= r.x - 3 && px < r.x + r.w + 3 && py >= r.y - 3 && py < r.y + r.h + 3 && py >= app.dock_area.y
}

dock_drag_to :: proc(px, py: int) {
	a := app.dock_area
	x, y := f32(px - a.x) / f32(max(a.w, 1)), f32(py - a.y) / f32(max(a.h, 1))
	size := y
	switch cfg.dock_position {
	case "left": size = x
	case "right": size = 1 - x
	case "bottom": size = 1 - y
	}
	app.dock_size = clamp(size, 0.1, 0.8)
	layout()
}

// The resize_* actions, when no split of the tab is in the way: vertical, the divider moves right by delta.
dock_resize :: proc(vertical: bool, delta: f32) {
	if !app.dock_on || vertical != dock_beside() do return
	near := cfg.dock_position == "top" || cfg.dock_position == "left"
	app.dock_size = clamp(dock_ratio() + (delta if near else -delta), 0.1, 0.8)
	layout()
}

draw_dock :: proc(blink: f32) {
	if !app.dock_on do return
	draw_tab(app.dock, app.dock_focus, blink)
	r := dock_divider()
	quad(&ren.ov, f32(r.x), f32(r.y), f32(r.x + r.w), f32(r.y + r.h), rgba(mix(cfg.bg, cfg.fg, 0.45 if app.dock_drag else 0.25)))
	flush(&ren.ov, fonts.atlas)
}

dock_open :: proc(argv: []string = nil) -> ^Term {
	t := new_term(shell_cwd(focused()), argv)
	if t == nil do return nil
	n := new(Node)
	n.term = t
	app.dock = new(Tab)
	app.dock.root, app.dock.focus = n, n
	app.dock_on, app.dock_focus = true, true
	layout()
	return t
}

dock_toggle :: proc() {
	if app.dock != nil {
		app.dock_on = !app.dock_on
		app.dock_focus = app.dock_on
		layout()
		return
	}
	argv := strings.fields(cfg.dock_command, context.temp_allocator)
	if dock_open(argv if len(argv) > 0 else nil) == nil do show_toast("ドックを開けませんでした")
}

// Its last pane is gone.
dock_drop :: proc() {
	delete(app.dock.name)
	free(app.dock)
	app.dock, app.dock_on, app.dock_focus, app.dock_drag = nil, false, false, false
}

window_px :: proc() -> (int, int) {
	w, h: c.int
	_ = sdl.GetWindowSizeInPixels(app.window, &w, &h)
	return int(w), int(h)
}
