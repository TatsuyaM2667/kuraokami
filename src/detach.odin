package kuraokami


// Closing the window without ending what runs in it (keep-running, or "detach_window" in the palette): the
// process stays, without a window and without drawing, and the next plain `kuraokami` shows it again.
// Shells, agents, scrollback and layout are simply still there.
// shortcut: it lives inside this process, so logging out or a crash still ends it; surviving those needs a separate server.

window_detach :: proc() -> bool {
	if app.quick || app.ctl_path == "" {
		show_toast("この環境では裏で動かせません") // nothing could bring it back
		return false
	}
	session_save() // if the session ends meanwhile, at least the layout can be restored
	quick_hide()
	notify("kuraokami", "裏で動き続けています。もう一度 kuraokami を起動すると戻ります")
	return true
}

// A program runs in some pane, or an agent has not finished.
window_busy :: proc() -> bool {
	for tab in all_tabs() do if tab_busy(tab) do return true
	return false
}

