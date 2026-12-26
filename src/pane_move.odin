package kuraokami

import "core:fmt"

// Moving panes: change places with a neighbour, or go to another tab. Leaf nodes never move in memory, only
// their links do, so a program keeps running and every pointer to its pane stays valid.

swap_leaves :: proc(a, b: ^Node) {
	pa, pb := a.parent, b.parent
	sa := &pa.a if pa.a == a else &pa.b
	sb := &pb.a if pb.a == b else &pb.b
	sa^, sb^ = b, a
	a.parent, b.parent = pb, pa
}

swap_pane :: proc(dir: [2]int) {
	tab := current_tab()
	n := pane_beside(dir, view_root(tab))
	if n == nil {
		if tab.under != nil do float_nudge(tab.under, dir)
		return
	}
	swap_leaves(tab.focus, n)
	layout()
}

// Puts a leaf that is in no tree beside (or below) the focused pane of a tab.
join_leaf :: proc(tab: ^Tab, leaf: ^Node) {
	at := tab.focus
	p := new(Node)
	p.vertical, p.ratio = at.rect.w >= at.rect.h, 0.5
	p.a, p.b, p.parent = at, leaf, at.parent
	if p.parent == nil do tab.root = p
	else if p.parent.a == at do p.parent.a = p
	else do p.parent.b = p
	at.parent, leaf.parent = p, p
	tab.zoom, tab.focus = nil, leaf
}

// Tab numbers count from 1; 0 is a new tab.
pane_to_tab :: proc(number: int) {
	if app.dock_focus {show_toast("ドックのペインは移動できません"); return}
	tab, from := current_tab(), app.cur // the floating pane can go into the tab below it, too
	floats := tab.under != nil
	if number < 0 || number > len(app.tabs) {show_toast(fmt.tprintf("タブ %d はありません", number)); return}
	if !floats && (number - 1 == from || (number == 0 && tab.root == tab.focus && tab.over == nil)) do return // it is there already
	target := app.tabs[number - 1] if number > 0 else nil
	leaf := tab.focus
	if !detach_leaf(tab, leaf) {
		if floats do float_drop(tab.under)
		else do tab_emptied(from)
	}
	if target == nil {
		target = new(Tab)
		target.root, target.focus = leaf, leaf
		target.group = app.tabs[from].group
		inject_at(&app.tabs, from + 1, target)
	} else do join_leaf(target, leaf)
	target.over_focus = false
	for t, i in app.tabs do if t == target do app.cur = i
	app.tab_prev = -1
	layout()
}
