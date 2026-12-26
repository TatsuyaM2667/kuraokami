package kuraokami

import "core:fmt"
import "core:slice"
import "core:strings"
import sdl "vendor:sdl3"

// Browser-style tab bar: tabs sized like a browser's (shrinking as they multiply), a × on each
// tab, a + button, hover highlight, drag to reorder. tab-bar = always | auto | never.

Tab_Hit :: struct {
	index: int, // -1: none
	close: bool,
	plus:  bool,
	chip:  ^Tab_Group,
}

tabbar_visible :: proc() -> bool {
	switch cfg.tab_bar {
	case "never":
		return false
	case "auto":
		return len(app.tabs) > 1
	}
	return true
}

tab_hit :: proc(px, w: int) -> Tab_Hit {
	slots, plus_x := tab_slots(w)
	cw := fonts.cell_w
	if px >= plus_x && px < plus_x + 3 * cw do return {-1, false, true, nil}
	for s in slots do if px >= s.x && px < s.x + s.w {
		if s.chip do return {-1, false, false, app.tabs[s.index].group}
		return {s.index, s.w >= 8 * cw && px >= s.x + s.w - 3 * cw, false, nil}
	}
	return {-1, false, false, nil}
}

close_tab :: proc(i: int) {
	if i < 0 || i >= len(app.tabs) do return
	tab := app.tabs[i]
	app.cur = i
	if len(app.tabs) == 1 do session_save() // the window goes with it
	closed_push(tab, i)
	for tab.over != nil do close_pane(first_leaf(tab.over.root), false)
	for tab.root.term == nil do close_leaf(tab, tab.focus)
	close_pane(tab.root, false)
}

// Something other than an idle shell runs in it.
tab_busy :: proc(tab: ^Tab) -> bool {
	for l in tab_leaves(tab) do if l.term.program || pty_busy(l.term) do return true
	return false
}

// Close every other tab, or those to the right. Tabs with a running program stay: reopening brings back
// the folder, not the program.
close_tabs :: proc(right_only: bool) {
	keep := front_tab()
	closed, busy := 0, 0
	for i := len(app.tabs) - 1; i >= 0; i -= 1 {
		if app.tabs[i] == keep {
			if right_only do break
			continue
		}
		if tab_busy(app.tabs[i]) {busy += 1; continue}
		close_tab(i)
		closed += 1
	}
	for tab, i in app.tabs do if tab == keep do app.cur = i
	app.tab_prev = -1
	layout()
	kept := fmt.tprintf("（実行中の %d 個は残しました）", busy) if busy > 0 else ""
	show_toast(fmt.tprintf("%d 個のタブを閉じました%s", closed, kept))
}

// Tabs of the same folder side by side; the order within a folder stays.
sort_tabs :: proc() {
	Key :: struct {
		tab: ^Tab,
		cwd: string,
	}
	cur := front_tab()
	keys := make([dynamic]Key, context.temp_allocator)
	for tab in app.tabs do append(&keys, Key{tab, shell_cwd(tab.focus.term)})
	slice.stable_sort_by(keys[:], proc(a, b: Key) -> bool {return a.cwd < b.cwd})
	for k, i in keys do app.tabs[i] = k.tab
	groups_gather(app.tabs[:])
	for tab, i in app.tabs do if tab == cur do app.cur = i
	app.tab_prev = -1
	app.redraw = true
}

rename_open :: proc() {
	palette_open()
	app.renaming = front_tab()
	for r in app.renaming.name do append(&app.palette_text, r)
}

rename_done :: proc() {
	for tab in app.tabs do if tab == app.renaming { 	// it may have closed meanwhile
		b := strings.builder_make()
		for r in app.palette_text[:min(len(app.palette_text), 60)] do if r >= ' ' && r != 0x7f do strings.write_rune(&b, r)
		delete(tab.name)
		tab.name = strings.clone(strings.trim_space(strings.to_string(b)))
		strings.builder_destroy(&b)
	}
	app.palette_on, app.renaming = false, nil
}

move_tab :: proc(from, to: int) {
	if from == to || from < 0 || to < 0 || from >= len(app.tabs) || to >= len(app.tabs) do return
	tab := app.tabs[from]
	ordered_remove(&app.tabs, from)
	inject_at(&app.tabs, to, tab)
	group_after_move(app.tabs[:], to)
	groups_gather(app.tabs[:])
	for t, i in app.tabs do if t == tab do app.cur = i
	app.tab_prev = -1 // no slide animation while dragging
	app.redraw = true
}

// Glass tab bar: everything is a translucent tint over the (already translucent) window
// background, so the wallpaper shows through like in the terminal area.
draw_tabbar :: proc(w: int) {
	n := len(app.tabs)
	H := f32(app.tabbar_h)
	cw, ch := f32(fonts.cell_w), f32(fonts.cell_h)
	slots, plus_x := tab_slots(w)
	fgc := cfg.fg
	accent := cfg.cursor
	alpha :: proc(c: u32, a: f32) -> [4]u8 {return rgba(c, u8(clamp(a, 0, 1) * 255))}
	// A faint darkening behind the bar and a hairline where it meets the content.
	quad(&ren.ov, 0, 0, f32(w), H, shade(0.18))
	quad(&ren.ov, 0, H - 1, f32(w), H, alpha(fgc, 0.06))
	top := f32(4)
	uh := f32(fonts.ui_h)
	ty := top + (H - top - uh) / 2 // UI text line box, vertically centered in the tab
	radius := ch * 0.45
	for s in slots {
		i, tb := s.index, app.tabs[s.index]
		if tb.group != nil do quad(&ren.ov, f32(s.x) + (4 if s.chip else 0), H - 3, f32(s.x + s.w), H - 1, alpha(group_color(tb.group), 0.75))
		if s.chip {draw_chip(s, top, H); continue}
		tw_i, tw := s.w, f32(s.w)
		x0 := f32(s.x) + 3
		x1 := f32(s.x + s.w) - 1
		active := i == app.cur
		hover := i == app.tab_hover.index && !app.tab_hover.plus
		if active do rounded_rect(&ren.ov, x0, top, x1, H, radius, alpha(fgc, 0.15), true)
		else if hover do rounded_rect(&ren.ov, x0, top, x1, H, radius, alpha(fgc, 0.08), true)
		else if i + 1 != app.cur && i + 1 < n {
			// thin divider between two inactive tabs
			quad(&ren.ov, x1, top + (H - top) * 0.28, x1 + 1, H - (H - top) * 0.28, alpha(fgc, 0.12))
		}
		show_close := tw_i >= 8 * fonts.cell_w
		room := tw - cw * (4.2 if show_close else 1.6)
		fg := alpha(fgc, 1.0 if active else 0.85 if hover else 0.5)
		lx := x0 + cw * 0.9
		if tb.agent_state != .None {
			// Agent icon with its state (working: a dot circles it; waiting / idle / finished: a badge),
			// and the state in words when the tab has room for it.
			ir := uh * 0.38
			ic := [2]f32{lx + ir * 1.4, ty + uh / 2}
			draw_agent_mark(&ren.ov, tb.agent_kind, tb.agent_initial, ic, ir, 1.0 if active || hover else 0.75)
			draw_agent_badge(&ren.ov, tb.agent_state, ic, ir)
			lx += ir * 2.8 + cw * 0.6
			room -= ir * 2.8 + cw * 0.6
			label := AGENT_STATE_LABELS[tb.agent_state]
			lw := ui_text_width(label)
			if room - lw - cw >= cw * 6 {
				sx := x0 + tw - lw - cw * (3.2 if show_close && (active || hover) else 1.0)
				draw_ui_text(&ren.ov, sx, ty, label, alpha(agent_color(tb.agent_state), 0.95))
				room -= lw + cw
			}
		}
		if tb.over != nil && !tb.over_on && room >= cw * 5 { 	// a small window: something hidden runs over this tab
			a := uh * 0.6
			y := ty + (uh - a) / 2
			rounded_rect(&ren.ov, lx, y, lx + a, y + a, 2, alpha(accent, 0.75))
			quad(&ren.ov, lx + 1.5, y + a * 0.35, lx + a - 1.5, y + a - 1.5, rgba(cfg.bg))
			lx += a + cw * 0.6
			room -= a + cw * 0.6
		}
		if p := &tb.focus.place; p.kind != .Here && room >= cw * 7 {
			pw := draw_place(&ren.ov, lx, ty, p, room * 0.5) + cw * 0.5
			lx += pw
			room -= pw
		}
		label := ui_truncate(tab_title(tb), max(cw, room))
		draw_ui_text(&ren.ov, lx, ty, label, fg)
		if tb.progress.state != .None do draw_progress(&ren.ov, x0 + radius, top + 1, x1 - radius, top + 4, tb.progress)
		if show_close && (active || hover) {
			cx := x1 - cw * 1.6
			cy := top + (H - top) / 2
			cr := ch * 0.42
			if hover && app.tab_hover.close do rounded_rect(&ren.ov, cx - cr, cy - cr, cx + cr, cy + cr, cr, alpha(cfg.palette[1], 0.45))
			draw_ui_text(
				&ren.ov,
				cx - ui_advance('×') / 2,
				cy - uh / 2,
				"×",
				alpha(fgc, 0.9 if hover && app.tab_hover.close else 0.6),
			)
		}
	}
	// + button: a round hover highlight.
	px := f32(plus_x) + cw * 1.5
	py := top + (H - top) / 2
	pr := ch * 0.45
	if app.tab_hover.plus do rounded_rect(&ren.ov, px - pr, py - pr, px + pr, py + pr, pr, alpha(fgc, 0.12))
	draw_ui_text(
		&ren.ov,
		px - ui_advance('+') / 2,
		py - uh / 2,
		"+",
		alpha(fgc, 0.9 if app.tab_hover.plus else 0.55),
	)
	// Sliding accent underline with a soft glow under the active tab.
	p :=
		ease_out((app.now - app.tab_anim_start) / 0.25) if app.tab_prev >= 0 && cfg.animation else 1
	from, to: Tab_Slot
	for s in slots do if !s.chip {
		if s.index == app.cur do to = s
		if s.index == app.tab_prev do from = s
	}
	if from.w == 0 do from = to
	tw := f32(to.w)
	ux := f32(from.x) + f32(to.x - from.x) * p
	inset := tw * 0.18
	rounded_rect(&ren.ov, ux + inset - 2, H - 6, ux + tw - inset + 2, H, 3, alpha(accent, 0.18))
	rounded_rect(&ren.ov, ux + inset, H - 3, ux + tw - inset, H - 1, 1, alpha(accent, 0.95))
}

// Mouse button on the tab bar. Returns true if handled.
tabbar_button :: proc(e: sdl.MouseButtonEvent, px, w: int) -> bool {
	hit := tab_hit(px, w)
	if !e.down {
		if g := app.group_drag; g != nil && !app.group_moved && group_alive(g) do g.folded = !g.folded
		app.tab_drag, app.group_drag = -1, nil
		app.redraw = true
		return true
	}
	switch {
	case hit.chip != nil:
		if e.button == 3 || e.clicks == 2 do for t, i in app.tabs do if t.group == hit.chip && t.group != front_tab().group {switch_tab(i); break} // the palette works on the front tab
		switch {
		case e.button == 3:
			palette_open()
			append(&app.palette_text, 'グ', 'ル', 'ー', 'プ')
		case e.button == 1 && e.clicks == 2:
			hit.chip.folded = !hit.chip.folded // the first click has changed it
			group_ask(.Rename)
		case e.button == 1:
			app.group_drag, app.group_moved = hit.chip, false
		}
	case hit.plus && e.button == 1:
		new_tab()
	case hit.index < 0:
		if e.button == 1 && e.clicks == 2 do new_tab() // double-click empty space: new tab
	case hit.index >= len(app.tabs):
	case e.button == 2 || (e.button == 1 && hit.close):
		close_tab(hit.index)
	case e.button == 3: // the palette, narrowed to what can be done with tabs
		switch_tab(hit.index)
		palette_open()
		append(&app.palette_text, 'タ', 'ブ')
	case e.button == 1 && e.clicks == 2:
		switch_tab(hit.index)
		rename_open()
	case e.button == 1:
		switch_tab(hit.index)
		app.tab_drag = hit.index
	}
	return true
}

// Mouse motion: hover state and drag-to-reorder. Returns true if the pointer is on the bar.
tabbar_motion :: proc(e: sdl.MouseMotionEvent, px, py, w: int) -> bool {
	on_bar := app.tabbar_h > 0 && py < app.tabbar_h
	hit := tab_hit(px, w) if on_bar else Tab_Hit{index = -1}
	if hit != app.tab_hover {app.tab_hover = hit; app.redraw = true}
	if app.group_drag != nil && .LEFT in e.state {
		if on_bar do group_drag_to(px, w)
		return true
	}
	if app.tab_drag >= 0 && .LEFT in e.state {
		if hit.index >= 0 && hit.index < len(app.tabs) && hit.index != app.tab_drag {
			move_tab(app.tab_drag, hit.index)
			app.tab_drag = app.cur
		}
		return true
	}
	return on_bar
}
