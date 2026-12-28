package kuraokami

import "core:c"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"
import "core:thread"
import "core:unicode"
import "core:unicode/utf8"
import gl "vendor:OpenGL"
import sdl "vendor:sdl3"

VERSION :: "0.2.0"

Node :: struct {
	term:           ^Term, // leaf when non-nil
	a, b:           ^Node,
	vertical:       bool, // a | b side by side
	ratio:          f32,
	parent:         ^Node,
	rect:           Rect,
	// animation state (leaves)
	scroll_vis:     f32,
	cur_vis, trail: [2]f32,
	cur_target:     [2]f32,
	cur_prev:       [2]f32, // previous target (for shaders)
	cur_change:     f64,
	anim_init:      bool,
	sized:          f64, // when its size was last changed on purpose (size_label.odin)
	splash:         f64, // when the agent launch animation started (0: none)
	splash_kind:    Agent_Kind,
	scroll_time:    f64, // last time the view moved through the scrollback (scrollbar)
	// sidebar (pane_info.odin)
	unread:         f64, // since when something here waits to be seen (0: nothing)
	branch:         string,
	ports:          [6]u16,
	place:          Place, // ssh, container, root (protocols.odin)
	cwd_told:       string, // events.odin
	cwd_time:       f64,
}

Tab :: struct {
	root, focus: ^Node,
	name:        string, // given by the user; "" = follow the focused pane
	agent_state: Agent_State, // most urgent agent state in this tab (tab bar icon)
	agent_kind:    Agent_Kind, // which agent that is (its icon); copied, so no string outlives the Term
	agent_initial: rune,
	progress:    Progress, // OSC 9;4 of its panes, the most important one
	broadcast:   bool, // typing goes to every pane of the tab
	zoom:        ^Node, // pane blown up to the whole tab (tmux-style zoom); only while it has the focus
	group:       ^Tab_Group, // tab_group.odin; shared by its tabs
	over:        ^Tab, // the floating pane (float.odin), or nil
	under:       ^Tab, // the tab this one floats over
	over_on, over_focus: bool, // it is shown; it has the keyboard
	over_rect:   [4]f32, // x, y, w, h as parts of the tab's area
}

App :: struct {
	window:                                             ^sdl.Window,
	tabs:                                               [dynamic]^Tab,
	cur:                                                int,
	sel:                                                Selection,
	selecting:                                          bool,
	sel_mode:                                           int, // 1 char, 2 word, 3 line
	preedit:                                            string,
	density:                                            f32,
	font_pt:                                            f32,
	wake_type:                                          u32,
	redraw:                                             bool,
	suppress_until:                                     u64, // event timestamp (ns): drop the TEXT_INPUT produced by a key we already handled
	sizing:                                             bool, // layout() runs because the user changes a size
	sized:                                              f64, // when that last changed a pane
	preedit_end:                                        u64, // when the IME composition last ended (ns)
	tabbar_h:                                           int,
	running:                                            bool,
	exec_argv:                                          []string,
	fetch_done:                                         bool,
	last_mouse_cell:                                    [2]int,
	mouse_px:                                           [2]f32,
	drag:                                               ^Node, // split divider being dragged
	cursor_default, cursor_ew, cursor_ns, cursor_arrow: ^sdl.Cursor,
	cursors:                                            [sdl.SystemCursor]^sdl.Cursor, // for OSC 22, made when first needed
	pointer:                                            u8, // shape shown over the panes (index into POINTERS + 1)
	// search
	search_on:                                          bool,
	search_text:                                        [dynamic]rune,
	search_cur:                                         [2]i64,
	search_count:                                       int,
	search_lines:                                       [dynamic]i64, // lines with a match, for the scrollbar
	hints:                                              Hint_Mode,
	copy:                                               Copy_Mode,
	sb_drag:                                            ^Node, // pane whose scrollbar is being dragged
	sb_grab:                                            f32,
	sticky:                                             Sticky, // the pinned command line on screen
	notices:                                            [dynamic]Notice,
	branch_time, ports_time:                            f64,
	note_budget, note_time:                             f64,
	paste_count:                                        int,
	close_requested:                                    bool, // the window's close button, not a signal
	naming_worktree:                                    bool, // the palette asks for a branch name
	// animation clocks (seconds)
	t0, now, last_frame:                                f64,
	start_time:                                         f64,
	season_start:                                       f64, // seasonal animation: window start, new tab, config change
	bell_time:                                          f64,
	tab_anim_start:                                     f64,
	tab_prev:                                           int,
	tab_dir:                                            f32,
	last_input:                                         f64,
	toast:                                              string,
	toast_time:                                         f64,
	pending_paste:                                      string, // multi-line paste waiting for confirmation
	pending_paste_time:                                 f64,
	hover_url:                                          string, // link target shown while Ctrl is held over it
	last_notify:                                        f64,
	cli_cwd:                                            string, // --working-directory (overrides the config)
	agents_on:     bool, // agent sidebar enabled (Ctrl+Shift+G)
	agents_collapsed: bool, // sidebar folded to an icon rail
	over_sidebar:  bool,
	agent_count:   int,
	agent_hits:    [dynamic]Agent_Hit,
	ctl_waits:     [dynamic]Ctl_Wait,
	ctl_path:      string, // this instance's control socket
	ime_paused:    bool, // a mode of ours reads keys (ime_update)
	drop:          Drop_Over, // drag from another window over this one (dnd.odin)
	press_term:    ^Term, // where the left button went down, while it is down
	press_at:      [2]int,
	quick:                                              bool, // running as the quick terminal (--quick)
	quick_hidden:                                       bool,
	tab_hover:                                          Tab_Hit,
	tab_drag:                                           int, // tab being dragged to reorder (-1: none)
	palette_on:                                         bool,
	prefix:                                             Chord, // first key of a two-key binding, waiting for the second
	palette_text:                                       [dynamic]rune,
	palette_sel:                                        int,
	palette_time:                                       f64,
	palette_mode:                                       Palette_Mode,
	palette_back:                                       string, // what was typed in the list an entry came from
	palette_back_sel:                                   int,
	palette_box:                                        Rect, // the rows on screen
	palette_first:                                      int,
	palette_press:                                      bool, // the release belongs to the palette too
	config_text:                                        string, // the config file while the settings are open
	setting:                                            int, // index into SETTINGS
	key_action:                                         Action, // gets the next key
	key_arg:                                            int,
	key_again:                                          Chord, // in use elsewhere: pressed twice it is taken
	dock:                                               ^Tab, // dock.odin; nil: none
	dock_on, dock_focus, dock_drag:                     bool, // shown; has the keyboard; its divider is being dragged
	dock_size:                                          f32, // after resizing it, 0 = dock-size
	dock_rect, dock_area:                               Rect,
	token_term:                                         ^Term, // it waits for an activation token
	token_since:                                        f64,
	tab_area:                                           Rect, // where the tabs are: the window without bars, panels and dock
	float_drag:                                         Float_Edges, // of the floating pane
	float_grab:                                         [2]int, // where the drag began, and the frame then
	float_from:                                         Rect,
	group_drag:                                         ^Tab_Group, // its chip is pressed
	group_moved:                                        bool, // and has moved the group: the release does not fold it
	grouping:                                           Group_Ask, // the palette asks for the name of a group
	event_wait:                                         f64, // seconds until a held back cwd event
	renaming:                                           ^Tab, // the palette asks for this tab's name
	closed:                                             [dynamic]Closed_Tab, // tabs closed in this window, latest last
	saved:                                              [dynamic]Saved_Session, // refreshed when the palette opens
	session_loaded:                                     bool, // restored the newest saved session at launch
}

app: App
wake_pending: bool // atomic
config_dirty: bool // atomic, set by the config watcher
quick_toggle: bool // atomic, set by the quick-terminal IPC thread
quick_token: string // the activation token that came with it
quick_mu: sync.Mutex

quick_hide :: proc() {
	_ = sdl.HideWindow(app.window)
	app.quick_hidden = true
}

// token: XDG_ACTIVATION_TOKEN of the launch that asked for the window.
quick_show :: proc(token := "") {
	_ = sdl.ShowWindow(app.window)
	_ = sdl.RaiseWindow(app.window)
	window_activate(app.window, token)
	app.quick_hidden = false
	if cfg.background_blur do _ = window_blur(app.window, true) // the surface may be a new one
	app.start_time, app.season_start = app.now, app.now // replay the fade-in
	app.redraw = true
}

now_s :: proc() -> f64 {return f64(sdl.GetTicksNS()) / 1e9}

push_wake :: proc() {
	if sync.atomic_exchange(&wake_pending, true) do return
	ev: sdl.Event
	ev.type = sdl.EventType(app.wake_type)
	_ = sdl.PushEvent(&ev)
}

// Frees the Term once both the UI and the reader thread are done with it.
term_release :: proc(t: ^Term) {
	if sync.atomic_sub(&t.refs, 1) == 1 {
		pty_free(t)
		term_destroy(t)
		free(t)
	}
}

reader_proc :: proc(t: ^Term) {
	buf: [1 << 16]u8
	out := make([dynamic]u8)
	defer delete(out)
	for {
		pack_when_quiet(t)
		n := pty_read(t, buf[:])
		if n <= 0 || sync.atomic_load(&t.closing) {
			sync.mutex_lock(&t.mu)
			t.exited = true
			sync.mutex_unlock(&t.mu)
			if !sync.atomic_load(&t.closing) do push_wake()
			term_stop(t) // also wakes the writer so it can exit
			term_release(t)
			return
		}
		sync.mutex_lock(&t.mu)
		if t.rec != nil do record_event(t.rec, "o", buf[:n])
		term_feed(t, buf[:n])
		clear(&out)
		append(&out, ..t.reply[:])
		clear(&t.reply)
		sync.mutex_unlock(&t.mu)
		if len(out) > 0 do pty_write(t, out[:])
		free_all(context.temp_allocator)
		push_wake()
	}
}

focused :: proc() -> ^Term {return current_tab().focus.term}

show_toast :: proc(msg: string) {
	delete(app.toast)
	app.toast = strings.clone(msg)
	app.toast_time = app.now
	app.redraw = true
}

shell_cwd :: proc(t: ^Term) -> string {
	if t == nil do return ""
	sync.mutex_lock(&t.mu)
	cwd := strings.clone(t.cwd, context.temp_allocator)
	sync.mutex_unlock(&t.mu)
	if cwd != "" do return cwd
	return pty_cwd(t)
}

in_path :: proc(name: string) -> bool {
	when ODIN_OS == .Windows do return find_program(name) != ""
	else {
		if strings.contains_rune(name, '/') do return os.exists(name)
		path := os.get_env("PATH", context.temp_allocator)
		for dir in strings.split(path, ":", context.temp_allocator) {
			if dir != "" && os.exists(fmt.tprintf("%s/%s", dir, name)) do return true
		}
		return false
	}
}

// Words of a command in the config. "C:\Program Files\Git\bin\bash.exe" is one word when it is a file.
command_words :: proc(cmd: string) -> []string {
	when ODIN_OS == .Windows do if os.is_file(cmd) {
		out := make([]string, 1, context.temp_allocator)
		out[0] = cmd
		return out
	}
	return strings.fields(cmd, context.temp_allocator)
}

shell_argv :: proc() -> ([]string, [][2]string) {
	if len(app.exec_argv) > 0 && len(app.tabs) == 0 do return app.exec_argv, nil
	shell := cfg.shell
	// zsh is the built-in experience (integration + preset), even when the login shell is /bin/sh.
	when ODIN_OS != .Windows {
		if shell == "" && in_path("zsh") do shell = "zsh"
	}
	when ODIN_OS == .Windows { 	// $SHELL there is a Git Bash path (/usr/bin/bash) that Windows cannot start
		if shell == "" do shell = "pwsh.exe" if in_path("pwsh.exe") else "powershell.exe"
	} else {
		if shell == "" do shell = os.get_env("SHELL", context.temp_allocator)
		if shell == "" do shell = "/bin/sh"
	}
	words := command_words(shell)
	// macOS sets PATH (Homebrew too) in the profile files, which only a login shell reads.
	when ODIN_OS == .Darwin do if len(words) == 1 && (strings.has_suffix(words[0], "zsh") || strings.has_suffix(words[0], "fish")) {
		login := make([]string, 2, context.temp_allocator)
		login[0], login[1] = words[0], "-l"
		words = login
	}
	argv, env := integrate(words)
	// Built-in greeting: run fastfetch once in the first terminal, then exec the real shell.
	when ODIN_OS != .Windows {
		if !app.fetch_done && cfg.startup_fetch && len(app.exec_argv) == 0 {
			app.fetch_done = true
			fetch := strings.fields(cfg.fetch_command, context.temp_allocator)
			if len(fetch) > 0 && in_path(fetch[0]) {
				out := make([dynamic]string, context.temp_allocator)
				// $0 = the shell itself so fastfetch reports the real shell
				// Wait (max ~0.6s) until the tiling WM has settled the size, so the fetch isn't printed at the
				// pre-tile size and then rewrapped.
				WAIT :: `p=; n=0; i=0; while [ $i -lt 12 ]; do c=$(stty size 2>/dev/null); if [ "$c" = "$p" ]; then n=$((n+1)); [ $n -ge 2 ] && break; else n=0; fi; p=$c; i=$((i+1)); sleep 0.05; done; `
				append(
					&out,
					"/bin/sh",
					"-c",
					fmt.tprintf(
						"%s%s%s; exec \"$0\" \"$@\"",
						WAIT,
						cfg.fetch_command,
						fetch_logo_args(),
					),
				)
				append(&out, ..argv)
				return out[:], env
			}
		}
	}
	return argv, env
}

new_term :: proc(cwd: string, argv: []string = nil, scroll := "") -> ^Term {
	cols, rows := 80, 24
	t := new(Term)
	t.cell_w, t.cell_h = fonts.cell_w, fonts.cell_h
	term_init(t, cols, rows)
	if scroll != "" do scroll_feed(t, scroll)
	args := argv
	env: [][2]string
	t.program = argv != nil || (len(app.exec_argv) > 0 && len(app.tabs) == 0)
	if args == nil do args, env = shell_argv()
	// Every pane knows its id and how to reach kuraokami (`kuraokami ctl`, used by agents).
	pane_counter += 1
	t.pane_id = pane_counter
	env2 := make([dynamic][2]string, context.temp_allocator)
	append(&env2, ..env)
	if app.ctl_path != "" do append(&env2, [2]string{"KURAOKAMI_SOCKET", app.ctl_path})
	append(&env2, [2]string{"KURAOKAMI_PANE_ID", fmt.tprint(t.pane_id)})
	env = env2[:]
	if !pty_spawn(t, cwd, args, env) {
		term_destroy(t)
		free(t)
		return nil
	}
	t.refs = 3 // UI + reader + writer
	thread.create_and_start_with_poly_data(t, reader_proc, context, self_cleanup = true)
	thread.create_and_start_with_poly_data(t, writer_proc, context, self_cleanup = true)
	return t
}

switch_tab :: proc(i: int) {
	if i < 0 || i >= len(app.tabs) do return
	dock_unfocus()
	if i == app.cur do return
	app.tab_prev = app.cur
	app.tab_dir = 1 if i > app.cur else -1
	app.tab_anim_start = app.now
	app.cur = i
	layout()
}

// Shows a new terminal in its own tab.
add_tab :: proc(t: ^Term) {
	n := new(Node)
	n.term = t
	tab := new(Tab)
	tab.root, tab.focus = n, n
	append(&app.tabs, tab)
	if len(app.tabs) > 1 do switch_tab(len(app.tabs) - 1)
	layout()
}

new_tab :: proc() {
	// The first terminal starts in working-directory (home by default), not wherever the launcher
	// happened to run us; later tabs follow the current tab like a browser.
	cwd := shell_cwd(focused()) if len(app.tabs) > 0 else start_dir()
	from := focused() if len(app.tabs) > 0 else nil
	t := new_term(cwd)
	if t == nil {show_toast("failed to start shell"); return}
	app.season_start = app.now
	add_tab(t)
	follow_container(from, t)
}

split :: proc(vertical: bool) {
	tab := current_tab()
	from := tab.focus.term
	follow_container(from, split_leaf(tab, tab.focus, vertical))
}

// Split `leaf` in two; the new pane (running argv, or the shell) gets the focus.
split_leaf :: proc(tab: ^Tab, leaf: ^Node, vertical: bool, argv: []string = nil, cwd := "") -> ^Term {
	t := new_term(cwd if cwd != "" else shell_cwd(leaf.term), argv)
	if t == nil do return nil
	old := new(Node)
	old^ = leaf^
	old.parent = leaf
	nn := new(Node)
	nn.term = t
	nn.parent = leaf
	leaf.term = nil
	leaf.a, leaf.b, leaf.vertical, leaf.ratio = old, nn, vertical, 0.5
	if tab.zoom == leaf do tab.zoom = nil
	tab.focus = nn
	layout()
	return t
}

// What a tab shows: the zoomed pane, or the whole tree.
view_root :: proc(tab: ^Tab) -> ^Node {
	if tab.zoom != nil && tab.zoom == tab.focus && tab.zoom.term != nil do return tab.zoom
	return tab.root
}

toggle_zoom :: proc(tab: ^Tab) {
	if tab.root.term != nil do return // a single pane: nothing to zoom
	tab.zoom = nil if view_root(tab) != tab.root else tab.focus
	layout()
}

first_leaf :: proc(n: ^Node) -> ^Node {
	n := n
	for n.term == nil do n = n.a
	return n
}

// Unlink a leaf from its tab's tree; the leaf node itself (and its terminal) survives.
// Returns false when it was the tab's only pane.
detach_leaf :: proc(tab: ^Tab, leaf: ^Node) -> bool {
	tab.zoom = nil
	p := leaf.parent
	if p == nil do return false
	// The sibling takes the parent's slot. Leaf nodes never move, so pointers to them stay valid.
	sibling := p.b if p.a == leaf else p.a
	gp := p.parent
	sibling.parent = gp
	if gp == nil do tab.root = sibling
	else if gp.a == p do gp.a = sibling
	else do gp.b = sibling
	if app.drag == p do app.drag = nil
	free(p)
	leaf.parent = nil
	if tab.focus == leaf do tab.focus = first_leaf(sibling)
	return true
}

// Remove a leaf; returns false if the whole tab is gone.
close_leaf :: proc(tab: ^Tab, leaf: ^Node) -> bool {
	t := leaf.term
	if app.sel.term == t do app.sel = {}
	if app.hints.term == t do hints_close()
	if app.copy.term == t do copy_close()
	activation_forget(t)
	dnd_forget(t)
	if app.sb_drag == leaf do app.sb_drag = nil
	if app.sticky.node == leaf do app.sticky = {}
	event_close(leaf, "exit" if t.exited else "closed")
	ctl_run_over(t)
	delete(leaf.branch)
	delete(leaf.cwd_told)
	pty_close(t)
	term_stop(t)
	// GPU textures belong to this (GL) thread: release them before the Term can be freed.
	sync.mutex_lock(&t.mu)
	for _, img in t.gfx.images do if img.tex != 0 {tex := img.tex; gl.DeleteTextures(1, &tex); img.tex = 0}
	for tex in t.gfx.dead_tex {tex := tex; gl.DeleteTextures(1, &tex)}
	clear(&t.gfx.dead_tex)
	sync.mutex_unlock(&t.mu)
	term_release(t)
	ok := detach_leaf(tab, leaf)
	free(leaf)
	return ok
}

// Gather every running AI agent from all tabs into one tab, tiled as an even grid (tmux-like).
agents_tile :: proc() {
	leaves := make([dynamic]^Node, context.temp_allocator)
	for tab in app.tabs do for_leaves(tab.root, proc(n: ^Node, data: rawptr) {
		t := n.term
		sync.mutex_lock(&t.mu)
		is_agent := t.agent.name != "" && !t.agent.done
		sync.mutex_unlock(&t.mu)
		if is_agent do append((^[dynamic]^Node)(data), n)
	}, &leaves)
	if len(leaves) < 2 {show_toast("並べるには AI エージェントが 2 つ以上必要です"); return}
	was_focus := focused()
	for n in leaves {
		for tab, i in app.tabs {
			if !contains_leaf(tab.root, n) do continue
			if !detach_leaf(tab, n) do tab_emptied(i)
			break
		}
	}
	cols := int(math.ceil(math.sqrt(f64(len(leaves)))))
	rows := make([dynamic]^Node, context.temp_allocator)
	for i := 0; i < len(leaves); i += cols do append(&rows, build_chain(leaves[i:min(i + cols, len(leaves))], true))
	tab := new(Tab)
	tab.root = build_chain(rows[:], false)
	tab.root.parent = nil
	tab.focus = leaves[0]
	for n in leaves do if n.term == was_focus do tab.focus = n
	append(&app.tabs, tab)
	app.cur, app.tab_prev = len(app.tabs) - 1, -1
	app.dock_focus = false
	layout()
}

// nodes laid side by side (vertical) or stacked, each getting an equal share.
build_chain :: proc(nodes: []^Node, vertical: bool) -> ^Node {
	if len(nodes) == 1 do return nodes[0]
	p := new(Node)
	p.vertical, p.ratio = vertical, 1 / f32(len(nodes))
	p.a, p.b = nodes[0], build_chain(nodes[1:], vertical)
	p.a.parent, p.b.parent = p, p
	return p
}

close_pane :: proc(leaf: ^Node, remember := true) {
	if app.drag != nil do app.drag = nil
	if app.dock != nil && contains_leaf(app.dock.root, leaf) {
		if !close_leaf(app.dock, leaf) do dock_drop()
		layout()
		return
	}
	for tab, i in app.tabs {
		if tab.over != nil && contains_leaf(tab.over.root, leaf) {
			if !close_leaf(tab.over, leaf) do float_drop(tab)
			break
		}
		if !contains_leaf(tab.root, leaf) do continue
		if remember && tab.root == leaf && tab.over == nil do closed_push(tab, i)
		if !close_leaf(tab, leaf) && !tab_emptied(i) {
			if len(app.tabs) == 0 {
				app.running = false
				if !app.quick do session_forget() // every shell exited on purpose: start fresh next time
				return
			}
			app.tab_prev = -1
			if i < app.cur do app.cur -= 1 // stay on the same tab
			app.cur = min(app.cur, len(app.tabs) - 1)
		}
		break
	}
	layout()
}

contains_leaf :: proc(n, leaf: ^Node) -> bool {
	if n == leaf do return true
	if n.term != nil do return false
	return contains_leaf(n.a, leaf) || contains_leaf(n.b, leaf)
}

for_leaves :: proc(n: ^Node, f: proc(n: ^Node, data: rawptr), data: rawptr) {
	if n.term != nil {f(n, data); return}
	for_leaves(n.a, f, data)
	for_leaves(n.b, f, data)
}

layout_node :: proc(n: ^Node, r: Rect) {
	n.rect = r
	if n.term != nil {
		pad := cfg.padding
		cols := max(2, (r.w - 2 * pad) / fonts.cell_w)
		rows := max(1, (r.h - 2 * pad) / fonts.cell_h)
		t := n.term
		sync.mutex_lock(&t.mu)
		if t.cell_h != fonts.cell_h do regions_clear(t) // they count in pixels
		t.cell_w, t.cell_h = fonts.cell_w, fonts.cell_h
		changed := cols != t.cols || rows != t.rows
		term_resize(t, cols, rows)
		sync.mutex_unlock(&t.mu)
		if changed {
			pty_resize(t)
			if app.sel.term == t do app.sel = {}
			if app.hints.term == t do hints_close() // its positions are gone
			n.scroll_vis = 0
			if app.sizing do n.sized, app.sized = app.now, app.now
		}
		sync.mutex_lock(&t.mu)
		report := size_report(t) if t.size_notify && t.size_told != size_now(t) else ""
		sync.mutex_unlock(&t.mu)
		if report != "" do pty_write(t, transmute([]u8)report)
		return
	}
	if n.vertical {
		w := int(f32(r.w) * n.ratio)
		layout_node(n.a, {r.x, r.y, w - 1, r.h})
		layout_node(n.b, {r.x + w + 1, r.y, r.w - w - 1, r.h})
	} else {
		h := int(f32(r.h) * n.ratio)
		layout_node(n.a, {r.x, r.y, r.w, h - 1})
		layout_node(n.b, {r.x, r.y + h + 1, r.w, r.h - h - 1})
	}
}

layout :: proc(sizing := false) {
	if len(app.tabs) == 0 do return
	app.sizing = sizing
	defer app.sizing = false
	w, h: c.int
	_ = sdl.GetWindowSizeInPixels(app.window, &w, &h)
	app.tabbar_h = fonts.cell_h + 14 if tabbar_visible() else 0
	sw := agent_sidebar_w() // agent sidebar on the left, below the tab bar
	pw := agent_panel_w() // Claude Code panel on the right
	area := Rect{sw, app.tabbar_h, int(w) - sw - pw, int(h) - app.tabbar_h}
	if app.dock_on {
		app.dock_area = area
		area, app.dock_rect = dock_cut(area, cfg.dock_position, dock_ratio())
		layout_node(view_root(app.dock), app.dock_rect)
	}
	app.tab_area = area
	for tab in app.tabs {
		layout_node(view_root(tab), area)
		float_layout(tab)
	}
	app.redraw = true
	update_ime_rect()
}

// Where the cursor is drawn when the view is not scrolled back. Caller holds t.mu.
cursor_px :: proc(t: ^Term) -> [2]f32 {
	y := cursor_row(t) * fonts.cell_h
	if r := region_at(t, t.cx, t.cy); r != nil do y += r.off
	return {f32(t.cx * fonts.cell_w), f32(y)}
}

update_ime_rect :: proc() {
	if len(app.tabs) == 0 do return
	leaf := current_tab().focus
	sync.mutex_lock(&leaf.term.mu)
	at := cursor_px(leaf.term)
	sync.mutex_unlock(&leaf.term.mu)
	d := app.density
	r := sdl.Rect {
		c.int((f32(leaf.rect.x + cfg.padding) + at.x) / d),
		c.int((f32(leaf.rect.y + cfg.padding) + at.y) / d),
		c.int(f32(fonts.cell_w) / d),
		c.int(f32(fonts.cell_h) / d),
	}
	_ = sdl.SetTextInputArea(app.window, &r, 0)
}

set_font_size :: proc(pt: f32) {
	app.font_pt = clamp(pt, 4, 200)
	fonts_load(int(math.round(app.font_pt * 96.0 / 72.0 * font_scale())))
	layout()
}

// Windows counts mouse and window sizes in pixels at any zoom: only the text has to grow with it.
font_scale :: proc() -> f32 {
	when ODIN_OS == .Windows do return max(sdl.GetWindowDisplayScale(app.window), 1)
	else do return app.density
}

apply_config :: proc() {
	season, secs, dock := cfg.season, cfg.season_seconds, cfg.dock_size
	errs := config_load()
	if cfg.dock_size != dock do app.dock_size = 0
	if cfg.season != season || cfg.season_seconds != secs do app.season_start = app.now // show the new one
	set_font_size(cfg.font_size)
	refresh_term_colors()
	background_load()
	blur_ok := window_blur(app.window, cfg.background_blur)
	ambiguous_width_set(cfg.ambiguous_wide)
	if e := post_shader_load(cfg.custom_shader); e != "" do show_toast(e)
	else if len(errs) > 0 do show_toast(fmt.tprintf("config: %s", strings.join(errs, " / ", context.temp_allocator)))
	else if !blur_ok do show_toast("background-blur はこの環境では使えません")
	else do show_toast("config reloaded")
	layout()
}

// ---------- animation ----------

approach :: proc(cur, target: f32, dt, tau: f64, snap: f32) -> f32 {
	if !cfg.animation || abs(target - cur) < snap do return target
	k := f32(1 - math.exp(-dt / tau))
	return cur + (target - cur) * k
}

ease_out :: proc(p: f64) -> f32 {
	q := clamp(p, 0, 1)
	return f32(1 - (1 - q) * (1 - q) * (1 - q))
}

blink_alpha :: proc() -> (alpha: f32, next_ms: i32) {
	if !cfg.cursor_blink || sdl.GetKeyboardFocus() != app.window do return 1, -1
	idle := app.now - app.last_input
	if idle > 30 do return 1, -1 // stop blinking when idle: no wakeups at all
	p := math.mod(idle, 1.0)
	switch {
	case p < 0.5:
		return 1, i32((0.5 - p) * 1000) + 1
	// Fades step at ~30 fps instead of every vsync: a 0.1 s fade needs 3 frames, not 10 at 100 Hz.
	case p < 0.6:
		return f32(1 - (p - 0.5) / 0.1), 33
	case p < 0.9:
		return 0, i32((0.9 - p) * 1000) + 1
	case:
		return f32((p - 0.9) / 0.1), 33
	}
}

// Advance per-pane animations; returns true while anything is still moving.
anim_tick :: proc(dt: f64) -> bool {
	active := false
	if len(app.tabs) == 0 do return false
	Ctx :: struct {
		dt:     f64,
		active: bool,
	}
	ctx := Ctx{dt, false}
	for_visible(
		proc(n: ^Node, data: rawptr) {
			ctx := (^Ctx)(data)
			t := n.term
			sync.mutex_lock(&t.mu)
			target := cursor_px(t)
			voff := f32(t.view_off)
			sync.mutex_unlock(&t.mu)
			if !n.anim_init {
				n.cur_vis, n.trail, n.cur_target, n.cur_prev = target, target, target, target
				n.scroll_vis = voff
				n.anim_init = true
			}
			if target != n.cur_target {
				n.cur_prev = n.cur_target
				n.cur_target = target
				n.cur_change = app.now
				app.last_input = app.now // keep the cursor solid while it moves
			}
			for i in 0 ..< 2 {
				n.cur_vis[i] = approach(
					n.cur_vis[i],
					target[i],
					ctx.dt,
					0.025 if cfg.cursor_trail else 0.0001,
					0.5,
				)
				n.trail[i] = approach(n.trail[i], n.cur_vis[i], ctx.dt, 0.06, 0.5)
			}
			if !cfg.cursor_trail do n.trail = n.cur_vis
			if n.scroll_vis != voff do n.scroll_time = app.now
			if a := app.now - n.scroll_time; cfg.scrollbar && n.scroll_time > 0 && a >= SCROLLBAR_HOLD && a < SCROLLBAR_HOLD + SCROLLBAR_FADE do ctx.active = true
			n.scroll_vis = approach(
				n.scroll_vis,
				voff,
				ctx.dt,
				0.045 if cfg.smooth_scroll else 0.0001,
				0.01,
			)
			if n.cur_vis != target || n.trail != n.cur_vis || n.scroll_vis != voff do ctx.active = true
			if n.splash > 0 {
				if app.now - n.splash < SPLASH_LEN do ctx.active = true
				else do n.splash = 0
			}
		},
		&ctx,
	)
	active = ctx.active
	if touch_fling(dt) do active = true
	if cfg.animation {
		if app.now - app.start_time < 0.35 do active = true
		if cfg.visual_bell && app.now - app.bell_time < 0.3 do active = true
		if app.tab_prev >= 0 && app.now - app.tab_anim_start < 0.25 do active = true
		if app.toast != "" && app.now - app.toast_time < 4.5 && app.now - app.toast_time > 3.5 do active = true
	}
	if ren.post != 0 && cfg.shader_animation && sdl.GetKeyboardFocus() == app.window do active = true
	if ren.post != 0 && shader_event_recent(focused()) do active = true
	return active
}

// ---------- rendering ----------

leaf_opts :: proc(n: ^Node, focus: bool, blink: f32) -> Draw_Opts {
	o := Draw_Opts {
		focused        = focus,
		sel            = &app.sel,
		preedit        = app.preedit if focus && !app.search_on && !app.palette_on else "",
		view_vis       = n.scroll_vis,
		cursor         = n.cur_vis,
		trail          = n.trail,
		cursor_alpha   = blink if focus else 1,
		cursor_arrived = abs(n.cur_vis[0] - n.cur_target[0]) <
			1 && abs(n.cur_vis[1] - n.cur_target[1]) < 1,
	}
	if focus && app.search_on {
		o.search = app.search_text[:]
		o.search_cur = app.search_cur
	}
	return o
}

draw_tab :: proc(tab: ^Tab, active: bool, blink: f32) {
	Ctx :: struct {
		tab:    ^Tab,
		active: bool,
		blink:  f32,
	}
	ctx := Ctx{tab, active, blink}
	for_leaves(view_root(tab), proc(n: ^Node, data: rawptr) {
			ctx := (^Ctx)(data)
			t := n.term
			pad := cfg.padding
			r := Rect{n.rect.x + pad, n.rect.y + pad, n.rect.w - 2 * pad, n.rect.h - 2 * pad}
			is_focus := ctx.active && n == ctx.tab.focus && sdl.GetKeyboardFocus() == app.window
			sync.mutex_lock(&t.mu)
			if t.bg_color != cfg.bg {
				scissor(n.rect.x, n.rect.y, n.rect.w, n.rect.h)
				quad(
					&ren.bg,
					f32(n.rect.x),
					f32(n.rect.y),
					f32(n.rect.x + n.rect.w),
					f32(n.rect.y + n.rect.h),
					rgba(t.bg_color, u8(cfg.opacity * 255)),
				)
				flush(&ren.bg, fonts.atlas)
			}
			if !n.anim_init {
				n.cur_vis = cursor_px(t)
				n.trail, n.cur_target = n.cur_vis, n.cur_vis
				n.scroll_vis = f32(t.view_off)
			}
			sync.mutex_unlock(&t.mu)
			draw_term(t, r, leaf_opts(n, n == ctx.tab.focus && ctx.active, ctx.blink))
			draw_pane_extras(n, n == ctx.tab.focus && ctx.active)
			if cfg.inactive_dim > 0 && (n != ctx.tab.focus || ((app.dock_on || host_tab(ctx.tab).over_on) && ctx.tab != current_tab())) && !ctx.tab.broadcast do dim_pane(n.rect, t.bg_color)
		}, &ctx)
	scissor(0, 0, ren.width, ren.height)
	draw_dividers(view_root(tab))
	flush(&ren.ov, fonts.atlas)
}

// Fades what is drawn in a pane towards its background. The window stays as see-through as it was: its alpha
// is left alone, and the color is scaled by it like everything in the frame.
dim_pane :: proc(r: Rect, bg: u32) {
	scissor(r.x, r.y, r.w, r.h)
	c := rgba(mix(0, bg, cfg.opacity), u8(cfg.inactive_dim * 255))
	quad(&ren.ov, f32(r.x), f32(r.y), f32(r.x + r.w), f32(r.y + r.h), c)
	gl.BlendFuncSeparate(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, gl.ZERO, gl.ONE)
	flush(&ren.ov, fonts.atlas)
	gl.BlendFuncSeparate(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, gl.ONE, gl.ONE_MINUS_SRC_ALPHA)
}

draw_dividers :: proc(n: ^Node) {
	if n.term != nil do return
	col := rgba(mix(cfg.bg, cfg.fg, 0.45 if n == app.drag else 0.25))
	if n.vertical {
		x := f32(n.a.rect.x + n.a.rect.w)
		quad(&ren.ov, x, f32(n.rect.y), x + 2, f32(n.rect.y + n.rect.h), col)
	} else {
		y := f32(n.a.rect.y + n.a.rect.h)
		quad(&ren.ov, f32(n.rect.x), y, f32(n.rect.x + n.rect.w), y + 2, col)
	}
	draw_dividers(n.a)
	draw_dividers(n.b)
}

tab_title :: proc(tab: ^Tab) -> string {
	if tab.name != "" do return tab.name
	t := tab.focus.term
	title := t.title if t.title != "" else "kuraokami"
	// A directory title (shell integration sets the cwd) shows just the folder name, like a browser
	// shows the page name; commands and other titles stay as they are.
	if (strings.has_prefix(title, "/") ||
		   strings.has_prefix(title, "~/") ||
		   strings.has_prefix(title, "…/")) &&
	   !strings.contains_rune(title, ' ') {
		trimmed := strings.trim_right(title, "/")
		if i := strings.last_index_byte(trimmed, '/'); i >= 0 && i + 1 < len(trimmed) do return trimmed[i + 1:]
	}
	return title
}

truncate_cells :: proc(s: string, maxc: int) -> string {
	cells := 0
	for ch, bi in s {
		cw := rune_width(ch)
		if cells + cw > maxc do return s[:bi]
		cells += cw
	}
	return s
}

draw_overlay_ui :: proc(w, h: int) {
	set_offset(0)
	scissor(0, 0, w, h)
	draw_agent_sidebar(w, h)
	draw_agent_panel(w, h)
	draw_splashes()
	if app.tabbar_h > 0 do draw_tabbar(w)
	if app.search_on {
		leaf := current_tab().focus
		label := fmt.tprintf(
			" 検索: %s%s▏ %d 件 ",
			utf8.runes_to_string(app.search_text[:], context.temp_allocator),
			app.preedit,
			app.search_count,
		)
		cells := 0
		for c in label do cells += rune_width(c) // cells, not runes: Japanese text is two cells wide
		wpx := f32(fonts.cell_w * (cells + 2))
		x := f32(leaf.rect.x + leaf.rect.w) - wpx - 8
		draw_text(&ren.ov, x, f32(leaf.rect.y + 4), label, cfg.bg, mix(cfg.fg, cfg.cursor, 0.3))
	}
	if app.palette_on do palette_draw(w, h)
	if m := mode_label(); m != "" {
		label := truncate_cells(m, max(1, w / fonts.cell_w - 2))
		draw_text(&ren.ov, (f32(w) - f32(text_cells(label) * fonts.cell_w)) / 2, f32(h - fonts.cell_h - 6), label, cfg.bg, mix(cfg.fg, cfg.palette[3], 0.5))
	}
	if app.hover_url != "" {
		label := truncate_cells(
			fmt.tprintf(" リンク: %s ", app.hover_url),
			max(1, w / fonts.cell_w - 2),
		)
		draw_text(&ren.ov, 6, f32(h - fonts.cell_h - 6), label, cfg.fg, mix(cfg.bg, cfg.fg, 0.2))
	}
	if app.toast != "" {
		age := app.now - app.toast_time
		if age < 4.5 {
			a := u8(255 * clamp(min(age / 0.15, (4.5 - age)), 0, 1)) if cfg.animation else 255
			msg := truncate_cells(fmt.tprintf("  %s  ", app.toast), max(1, w / fonts.cell_w - 2))
			mw := f32(fonts.cell_w * text_cells(msg))
			slide := f32(0) if !cfg.animation else (1 - ease_out(age / 0.2)) * f32(fonts.cell_h)
			draw_text(
				&ren.ov,
				(f32(w) - mw) / 2,
				f32(h - fonts.cell_h * (2 if mode_label() == "" else 3)) + slide - (0 if mode_label() == "" else 4),
				msg,
				cfg.bg,
				cfg.fg,
				a,
			)
		}
	}
	if cfg.animation && cfg.visual_bell && app.now - app.bell_time < 0.3 {
		a := u8(60 * (1 - (app.now - app.bell_time) / 0.3))
		quad(&ren.ov, 0, 0, f32(w), f32(h), rgba(cfg.fg, a))
	}
	if cfg.animation && app.now - app.start_time < 0.35 {
		a := u8(255 * (1 - ease_out((app.now - app.start_time) / 0.35)))
		quad(&ren.ov, 0, 0, f32(w), f32(h), rgba(cfg.bg, a))
	}
	flush(&ren.ov, fonts.atlas)
}

// When something happened, on the clock of iTime. Long ago if never.
shader_time :: proc(at: time.Tick) -> f32 {
	return -1e6 if at == {} else f32(app.now - app.t0 - time.duration_seconds(time.tick_since(at)))
}

// A shader that reacts to the bell or to commands has something to show for a moment after one, focused or not.
shader_event_recent :: proc(t: ^Term) -> bool {
	if !ren.post_events do return false
	for at in ([?]time.Tick{t.bell_at, t.cmd_start, t.cmd_end}) do if at != {} && time.tick_since(at) < SHADER_EVENT_TIME do return true
	return false
}
SHADER_EVENT_TIME :: 2 * time.Second

render :: proc() {
	w, h: c.int
	_ = sdl.GetWindowSizeInPixels(app.window, &w, &h)
	blink, _ := blink_alpha()
	for {
		frame_begin(int(w), int(h))
		draw_background(int(w), int(h))
		p := ease_out((app.now - app.tab_anim_start) / 0.25)
		if cfg.animation && app.tab_prev >= 0 && app.tab_prev < len(app.tabs) && p < 1 && !(app.dock_on && dock_beside()) { // it would slide under the dock
			set_offset(-app.tab_dir * p * f32(w))
			draw_tab(app.tabs[app.tab_prev], false, blink)
			draw_float(app.tabs[app.tab_prev], false, blink)
			set_offset(app.tab_dir * (1 - p) * f32(w))
		} else do set_offset(0)
		draw_tab(front_tab(), front_tab() == current_tab(), blink)
		draw_float(front_tab(), !app.dock_focus, blink)
		set_offset(0)
		draw_dock(blink)
		draw_overlay_ui(int(w), int(h))
		if !fonts.atlas_reset do break
		fonts.atlas_reset = false
		atlas_clear()
	}
	if ren.post != 0 {
		leaf := current_tab().focus
		pad := f32(cfg.padding)
		cr :: proc(leaf: ^Node, p: [2]f32, pad: f32, h: c.int) -> [4]f32 {
			return {
				f32(leaf.rect.x) + pad + p[0],
				f32(h) - (f32(leaf.rect.y) + pad + p[1]),
				f32(fonts.cell_w),
				f32(fonts.cell_h),
			}
		}
		frame_post(
			Post_Uniforms {
				time = f32(app.now - app.t0),
				dt = f32(app.now - app.last_frame),
				cursor = cr(leaf, leaf.cur_vis, pad, h),
				prev = cr(leaf, leaf.cur_prev, pad, h),
				cursor_color = leaf.term.cursor_color,
				cursor_change = f32(leaf.cur_change - app.t0),
				mouse = app.mouse_px,
				bell = shader_time(leaf.term.bell_at),
				cmd_start = shader_time(leaf.term.cmd_start),
				cmd_end = shader_time(leaf.term.cmd_end),
				cmd_running = leaf.term.cmd_running,
				cmd_status = leaf.term.cmd_status,
			},
		)
	}
	if shot := os.get_env("KURAOKAMI_SHOT", context.temp_allocator); shot != "" {
		// Debug aid: dump each frame as a PNG (used for headless visual checks).
		gl.BindFramebuffer(gl.FRAMEBUFFER, 0)
		px := make([]u8, int(w) * int(h) * 4, context.temp_allocator) // RGBA: the only read-back format GLES guarantees
		gl.PixelStorei(gl.PACK_ALIGNMENT, 1)
		gl.ReadPixels(0, 0, w, h, gl.RGBA, gl.UNSIGNED_BYTE, raw_data(px))
		for i in 0 ..< int(w) * int(h) do px[i * 4 + 3] = 255 // show the content, not the window alpha
		_ = os.write_entire_file(shot, png_encode(px, int(w), int(h), 4, true))
		alpha: [4]u8
		gl.ReadPixels(w - 1, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, &alpha[0])
		fmt.eprintfln("kuraokami-shot: corner rgba=%v", alpha)
		fmt.eprintfln("kuraokami-shot: pixels=%dx%d", w, h)
	}
	_ = sdl.GL_SwapWindow(app.window)
	app.last_frame = app.now
	app.redraw = false
}

// ---------- input ----------

send :: proc(s: string) {
	current_tab().focus.splash = 0 // typing skips the launch animation
	focused().pressed = app.now
	send_to(focused(), s)
}

// The other visible panes of the tab while typing goes to all of them (broadcast_input).
broadcast_others :: proc() -> []^Term {
	out := make([dynamic]^Term, context.temp_allocator)
	tab := current_tab()
	if tab.broadcast {
		leaves := make([dynamic]^Node, context.temp_allocator)
		collect_leaves(view_root(tab), &leaves)
		for n in leaves do if n != tab.focus do append(&out, n.term)
	}
	return out[:]
}

send_to :: proc(t: ^Term, s: string) {
	agent_user_input(t) // typing into an agent answers whatever it was waiting for
	if t.view_off != 0 {
		sync.mutex_lock(&t.mu)
		t.view_off = 0
		sync.mutex_unlock(&t.mu)
		app.redraw = true
	}
	app.last_input = app.now
	pty_write(t, transmute([]u8)s)
}

paste :: proc(text: string) {
	others := broadcast_others()
	bracketed := focused().bracketed
	for o in others do bracketed &= o.bracketed
	// Paste protection: without bracketed paste, a newline runs the command immediately.
	// Ask for a second paste of the same text before sending it.
	if cfg.paste_protection && !bracketed && strings.contains_any(text, "\r\n") {
		if app.pending_paste != text || app.now - app.pending_paste_time > 5 {
			delete(app.pending_paste)
			app.pending_paste = strings.clone(text)
			app.pending_paste_time = app.now
			show_toast(
				"改行を含む貼り付けです。実行するにはもう一度貼り付けてください",
			)
			return
		}
		delete(app.pending_paste)
		app.pending_paste = ""
	}
	send(paste_bytes(focused(), text))
	for o in others do send_to(o, paste_bytes(o, text))
}

paste_bytes :: proc(t: ^Term, text: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	if t.bracketed do strings.write_string(&b, "\x1b[200~")
	for i := 0; i < len(text); i += 1 {
		ch := text[i]
		// Never let pasted text inject escapes/control keys (^C, ^Z, ESC ending the bracket...).
		if (ch < 0x20 && ch != '\t' && ch != '\n' && ch != '\r') || ch == 0x7f do continue
		if ch == '\r' && i + 1 < len(text) && text[i + 1] == '\n' do continue
		strings.write_byte(&b, '\r' if ch == '\n' else ch)
	}
	if t.bracketed do strings.write_string(&b, "\x1b[201~")
	return strings.to_string(b)
}

mods_param :: proc(m: sdl.Keymod) -> int {
	p := 1
	if m & sdl.KMOD_SHIFT != {} do p += 1
	if m & sdl.KMOD_ALT != {} do p += 2
	if m & sdl.KMOD_CTRL != {} do p += 4
	return p
}

special_key :: proc(t: ^Term, key: sdl.Keycode, mod: sdl.Keymod) -> string {
	mp := mods_param(mod)
	csi_letter :: proc(t: ^Term, l: u8, mp: int) -> string {
		if mp > 1 do return fmt.tprintf("\x1b[1;%d%c", mp, l)
		return fmt.tprintf("\x1bO%c", l) if t.app_cursor else fmt.tprintf("\x1b[%c", l)
	}
	tilde :: proc(n, mp: int) -> string {
		if mp > 1 do return fmt.tprintf("\x1b[%d;%d~", n, mp)
		return fmt.tprintf("\x1b[%d~", n)
	}
	switch key {
	case sdl.K_UP:
		return csi_letter(t, 'A', mp)
	case sdl.K_DOWN:
		return csi_letter(t, 'B', mp)
	case sdl.K_RIGHT:
		return csi_letter(t, 'C', mp)
	case sdl.K_LEFT:
		return csi_letter(t, 'D', mp)
	case sdl.K_HOME:
		return csi_letter(t, 'H', mp)
	case sdl.K_END:
		return csi_letter(t, 'F', mp)
	case sdl.K_INSERT:
		return tilde(2, mp)
	case sdl.K_DELETE:
		return tilde(3, mp)
	case sdl.K_PAGEUP:
		return tilde(5, mp)
	case sdl.K_PAGEDOWN:
		return tilde(6, mp)
	case sdl.K_F1 ..= sdl.K_F4:
		l := u8('P' + int(key - sdl.K_F1))
		return fmt.tprintf("\x1b[1;%d%c", mp, l) if mp > 1 else fmt.tprintf("\x1bO%c", l)
	case sdl.K_F5 ..= sdl.K_F12:
		codes := [8]int{15, 17, 18, 19, 20, 21, 23, 24}
		return tilde(codes[key - sdl.K_F5], mp)
	case sdl.K_RETURN, sdl.K_KP_ENTER:
		return "\x1b\r" if mod & sdl.KMOD_ALT != {} else "\r"
	case sdl.K_BACKSPACE:
		if mod & sdl.KMOD_CTRL != {} do return "\x08"
		return "\x1b\x7f" if mod & sdl.KMOD_ALT != {} else "\x7f"
	case sdl.K_TAB:
		return "\x1b[Z" if mod & sdl.KMOD_SHIFT != {} else "\t"
	case sdl.K_ESCAPE:
		return "\x1b"
	}
	return ""
}

scroll_lines :: proc(t: ^Term, n: int) {
	sync.mutex_lock(&t.mu)
	scroll_view(t, n)
	sync.mutex_unlock(&t.mu)
	app.redraw = true
}

jump_prompt :: proc(t: ^Term, dir: int) {
	sync.mutex_lock(&t.mu)
	defer sync.mutex_unlock(&t.mu)
	if t.use_alt || len(t.marks) == 0 do return
	top := view_abs(t, 0)
	target: i64 = -1
	if dir < 0 {
		for i := len(t.marks) - 1; i >= 0; i -= 1 do if t.marks[i].prompt < top {target = t.marks[i].prompt; break}
	} else {
		for m in t.marks do if m.prompt > top {target = m.prompt; break}
	}
	if target < 0 do return
	scroll_to(t, target, 0)
	app.redraw = true
}

// Move the nearest ancestor divider of the focused pane.
resize_split :: proc(vertical: bool, delta: f32) {
	n := current_tab().focus.parent
	for n != nil && n.vertical != vertical do n = n.parent
	if tab := current_tab().under; n == nil && tab != nil {float_resize(tab, vertical, delta); return}
	if n == nil {dock_resize(vertical, delta); return}
	n.ratio = clamp(n.ratio + delta, 0.1, 0.9)
	layout(true)
}

equalize :: proc(n: ^Node) {
	if n.term != nil do return
	n.ratio = 0.5
	equalize(n.a)
	equalize(n.b)
}

clear_scrollback :: proc(t: ^Term) {
	sync.mutex_lock(&t.mu)
	defer sync.mutex_unlock(&t.mu)
	if t.use_alt do return
	r := &t.primary
	r.head = (r.head + r.count - t.rows) % len(r.buf)
	r.count = t.rows
	t.view_off = 0
	t.dirty = true
}

run_action :: proc(b: Keybind) {
	t := focused()
	switch b.action {
	case .None, .Unbind:
	case .Copy:
		set_clipboard(selection_text())
	case .Paste:
		paste_clipboard(false)
	case .Paste_Selection:
		paste_clipboard(true)
	case .Select_All:
		sync.mutex_lock(&t.mu)
		app.sel = {
			active = true,
			a      = {first_abs(t), 0},
			b      = {view_abs_at(t, 0, t.rows - 1), i64(t.cols - 1)},
			term   = t,
		}
		sync.mutex_unlock(&t.mu)
		app.redraw = true
	case .New_Tab:
		new_tab()
	case .Close_Pane:
		close_pane(current_tab().focus)
	case .Broadcast_Input:
		tab := current_tab()
		if !tab.broadcast && tab.root.term != nil {show_toast("ペインが 1 つだけです。分割してから使ってください"); return}
		tab.broadcast = !tab.broadcast
		show_toast("見えている全ペインに同時に入力します" if tab.broadcast else "同時入力をやめました")
	case .Toggle_Recording:
		toggle_recording(t)
	case .Toggle_Dock:
		dock_toggle()
	case .Settings:
		settings_open(.Settings)
	case .Edit_Keys:
		settings_open(.Keys)
	case .Split_Right:
		split(true)
	case .Split_Down:
		split(false)
	case .Focus_Left:
		focus_dir({-1, 0})
	case .Focus_Right:
		focus_dir({1, 0})
	case .Focus_Up:
		focus_dir({0, -1})
	case .Focus_Down:
		focus_dir({0, 1})
	case .Swap_Left:
		swap_pane({-1, 0})
	case .Swap_Right:
		swap_pane({1, 0})
	case .Swap_Up:
		swap_pane({0, -1})
	case .Swap_Down:
		swap_pane({0, 1})
	case .Pane_To_Tab:
		pane_to_tab(b.arg)
	case .Next_Tab:
		switch_tab(tab_beside(1))
	case .Prev_Tab:
		switch_tab(tab_beside(-1))
	case .Goto_Tab:
		switch_tab(b.arg - 1)
	case .Resize_Left:
		resize_split(true, -0.05)
	case .Resize_Right:
		resize_split(true, 0.05)
	case .Resize_Up:
		resize_split(false, -0.05)
	case .Resize_Down:
		resize_split(false, 0.05)
	case .Equalize_Splits:
		equalize(current_tab().root); layout()
	case .Scroll_Page_Up:
		scroll_lines(t, t.rows - 1)
	case .Scroll_Page_Down:
		scroll_lines(t, -(t.rows - 1))
	case .Scroll_Top:
		scroll_lines(t, 1 << 30)
	case .Scroll_Bottom:
		scroll_lines(t, -(1 << 30))
	case .Prompt_Prev:
		jump_prompt(t, -1)
	case .Prompt_Next:
		jump_prompt(t, 1)
	case .Font_Inc:
		set_font_size(app.font_pt + 1)
	case .Font_Dec:
		set_font_size(app.font_pt - 1)
	case .Font_Reset:
		set_font_size(cfg.font_size)
	case .Open_Config:
		os.make_directory_all(config_dir())
		if !os.exists(config_path()) do _ = os.write_entire_file(config_path(), transmute([]u8)string(SAMPLE_CONFIG))
		ed := os.get_env("EDITOR", context.temp_allocator)
		if t2 := new_term("", {ed if ed != "" else "vi", config_path()}); t2 != nil do add_tab(t2)
	case .Reload_Config:
		apply_config()
	case .Toggle_Agents:
		app.agents_on = !app.agents_on
		layout()
	case .Collapse_Agents:
		app.agents_collapsed = !app.agents_collapsed
		layout()
	case .Agents_Tile:
		agents_tile()
	case .Reopen_Tab:
		reopen_tab()
	case .Rename_Tab:
		rename_open()
	case .Move_Tab_Left:
		move_tab(app.cur, app.cur - 1)
	case .Move_Tab_Right:
		move_tab(app.cur, app.cur + 1)
	case .Group_Tab:
		group_ask(.Join)
	case .Rename_Group:
		group_ask(.Rename)
	case .Group_Color, .Fold_Group, .Ungroup, .Move_Group_Left, .Move_Group_Right:
		group_action(b.action)
	case .Toggle_Float:
		float_toggle()
	case .Sort_Tabs:
		sort_tabs()
	case .Close_Other_Tabs:
		close_tabs(false)
	case .Close_Tabs_Right:
		close_tabs(true)
	case .Toggle_Zoom:
		toggle_zoom(current_tab())
	case .Command_Palette:
		palette_open()
	case .Hints:
		hints_open(.Copy)
	case .Hints_Open:
		hints_open(.Open)
	case .Copy_Mode:
		copy_open()
	case .Fold_Output:
		fold_toggle(t)
	case .Fold_All:
		fold_all(t)
	case .Select_Output:
		select_output(t)
	case .Copy_Output:
		copy_output(t)
	case .Next_Unread:
		next_unread()
	case .Notifications:
		if len(app.notices) == 0 {show_toast("通知はまだありません"); return}
		palette_open()
		append(&app.palette_text, '通', '知')
	case .Agent_Worktree:
		palette_open()
		app.naming_worktree = true
	case .Detach_Window:
		window_detach()
	case .Search:
		app.search_on = true
		clear(&app.search_text)
		sync.mutex_lock(&t.mu)
		app.search_cur = {view_abs_at(t, 0, t.rows - 1) + 1, 0}
		sync.mutex_unlock(&t.mu)
		app.search_count = 0
		app.redraw = true
	case .Clear_Scrollback:
		clear_scrollback(t)
	case .Toggle_Fullscreen:
		_ = sdl.SetWindowFullscreen(app.window, .FULLSCREEN not_in sdl.GetWindowFlags(app.window))
	}
}

SAMPLE_CONFIG :: SAMPLE_1 + (SAMPLE_BLUR when ODIN_OS == .Linux else "") + SAMPLE_2 + (SAMPLE_FETCH when ODIN_OS != .Windows else "") + SAMPLE_3

@(private = "file")
SAMPLE_1 :: `# kuraokami config (hot-reloaded on save)
# theme = light:catppuccin-latte,dark:kuraokami   # follow the desktop
# theme = tokyonight          # tokyonight catppuccin-mocha dracula gruvbox-dark nord solarized-dark
# font-family = JetBrainsMono Nerd Font Mono
# font-size = 12
# window-columns = 120         # initial window size in cells
# window-rows = 40
# font-ligatures = true
# background-opacity = 0.7
# shell-preset = true          # built-in zsh niceties (suggestions, highlighting, completion, prompt)
# animation = true
# cursor-blink = true
# cursor-trail = true
# smooth-scroll = true
# custom-shader = builtin:aurora   # builtin:crt builtin:aurora builtin:cursor-glow builtin:signals or a .glsl path
# season-effect = auto         # off auto snow christmas sakura fireflies momiji
# season-effect-seconds = 30   # 0 = never stops
# background-image = ~/Pictures/x.png
`
@(private = "file")
SAMPLE_BLUR :: "# background-blur = true       # Wayland: GNOME 51, KDE Plasma\n"
@(private = "file")
SAMPLE_2 :: `# inactive-pane-dim = 0.3     # 0 - 0.9: panes without focus
# ambiguous-width = wide      # two cells for characters like ○ and ※
# preedit-underline = curly   # text being composed in the input method: none single double curly dotted dashed
# preedit-background = #313244 # and preedit-foreground
# dock-position = right        # bottom top left right: pane that stays in every tab (action toggle_dock)
# follow-container = true      # splits of a pane inside a container open in the same container
# event-command = ~/bin/on-event   # called with: cwd <pane> <dir> | close <pane> exit|closed|window
# editor = zed                 # Ctrl+click or hints on "file:line"; default $VISUAL, $EDITOR, or one that is installed
# keep-running = busy          # closing the window keeps running programs alive: false busy true
`
@(private = "file")
SAMPLE_FETCH :: "# startup-fetch = true\n"
@(private = "file")
SAMPLE_3 :: `# keybind = ctrl+shift+d=split_right
# keybind = ctrl+a>c=new_tab        two keys one after the other
# trigger = (?i)error|failed => highlight:#f38ba8
# trigger = deploy .* done => notify
`

Focus_Search :: struct {
	from: Rect,
	dir:  [2]int,
	best: ^Node,
	dist: int,
}

focus_dir :: proc(dir: [2]int) {
	n := pane_beside(dir)
	if tab := current_tab(); n == nil && tab.under != nil do n = tab.under.focus // off the floating pane there is always the one below
	if n != nil do focus_node(n)
}

// within: only among these panes, else among all in the window.
pane_beside :: proc(dir: [2]int, within: ^Node = nil) -> ^Node {
	tab := current_tab()
	fs := Focus_Search {
		from = tab.focus.rect,
		dir  = dir,
		dist = max(int),
	}
	look :: proc(n: ^Node, data: rawptr) {
		fs := (^Focus_Search)(data)
		a, b := fs.from, n.rect
		ac := [2]int{a.x + a.w / 2, a.y + a.h / 2}
		bc := [2]int{b.x + b.w / 2, b.y + b.h / 2}
		d := [2]int{bc.x - ac.x, bc.y - ac.y}
		along := d.x * fs.dir.x + d.y * fs.dir.y
		if along <= 0 do return
		dist := along + 2 * abs(d.x * fs.dir.y + d.y * fs.dir.x)
		if dist < fs.dist {fs.dist = dist; fs.best = n}
	}
	if within != nil do for_leaves(within, look, &fs)
	else do for_visible(look, &fs)
	return fs.best
}

// ---------- search ----------

search_step :: proc(dir: int) {
	t := focused()
	sync.mutex_lock(&t.mu)
	defer sync.mutex_unlock(&t.mu)
	if len(app.search_text) == 0 do return
	pos, ok := search(t, app.search_text[:], app.search_cur, dir)
	if !ok do return
	app.search_cur = pos
	if !t.use_alt {
		fold_reveal(t, pos[0])
		if y, _ := view_y(view_of(t, t.view_off), pos[0]); y < 0 || y >= i64(t.rows) do scroll_to(t, pos[0], t.rows / 2)
	}
	app.redraw = true
}

search_changed :: proc() {
	t := focused()
	sync.mutex_lock(&t.mu)
	app.search_count = 0
	clear(&app.search_lines)
	ms := make([dynamic][2]int, context.temp_allocator)
	if len(app.search_text) > 0 {
		r := screen(t)
		for i in 0 ..< r.count {
			clear(&ms)
			line_matches(t, ring_line(r, i), app.search_text[:], &ms)
			app.search_count += len(ms)
			if len(ms) > 0 && len(app.search_lines) < 2000 do append(&app.search_lines, first_abs(t) + i64(i))
		}
	}
	app.search_cur = {view_abs_at(t, 0, t.rows - 1) + 1, 0}
	sync.mutex_unlock(&t.mu)
	search_step(-1)
	app.redraw = true
}

search_key :: proc(e: sdl.KeyboardEvent) {
	if app.copy.on && (e.key == sdl.K_ESCAPE || e.key == sdl.K_RETURN || e.key == sdl.K_KP_ENTER) {
		// Back to copy mode, at the match unless it was given up.
		t := app.copy.term
		app.search_on = false
		sync.mutex_lock(&t.mu)
		if e.key != sdl.K_ESCAPE && app.search_count > 0 {
			app.copy.at = app.search_cur
			if !t.use_alt do fold_reveal(t, app.search_cur[0])
		}
		copy_sync()
		sync.mutex_unlock(&t.mu)
		ime_pause(true)
		app.redraw = true
		return
	}
	switch e.key {
	case sdl.K_ESCAPE:
		app.search_on = false
		app.redraw = true
	case sdl.K_RETURN, sdl.K_KP_ENTER:
		search_step(1 if e.mod & sdl.KMOD_SHIFT != {} else -1)
	case sdl.K_BACKSPACE:
		if len(app.search_text) > 0 {pop(&app.search_text); search_changed()}
	case sdl.K_V:
		if e.mod & sdl.KMOD_CTRL != {} {
			if p := sdl.GetClipboardText(); p != nil {
				for r in string(cstring(p)) do if r >= ' ' do append(&app.search_text, unicode.to_lower(r))
				sdl.free(p)
				search_changed()
			}
		}
	}
}

on_key :: proc(e: sdl.KeyboardEvent) {
	app.suppress_until = 0
	app.last_input = app.now
	// IME composing: keys belong to the input method (Enter confirms the conversion, it must not
	// submit the line). Also swallow the Enter that some IMEs deliver right after the commit.
	if app.preedit != "" do return
	if (e.key == sdl.K_RETURN || e.key == sdl.K_KP_ENTER) && app.preedit_end != 0 && e.timestamp - app.preedit_end < 80_000_000 do return
	if app.search_on {
		search_key(e)
		suppress_text_of(e, e.mod & sdl.KMOD_CTRL != {})
		return
	}
	if app.palette_on {
		recording := app.palette_mode == .Record // the key was meant for the binding, not for the list
		palette_key(e)
		suppress_text_of(e, recording || e.mod & sdl.KMOD_CTRL != {})
		return
	}
	if app.hints.on || app.copy.on {
		if is_modifier_key(e.key) do return
		k := sdl.GetKeyFromScancode(e.scancode, e.mod & sdl.KMOD_SHIFT if app.copy.on else {}, false)
		r := rune(k) if k >= 32 && k < 0x40000000 && k != 127 else 0
		if app.hints.on do hints_key(r, e.mod & sdl.KMOD_SHIFT != {}, e.key)
		else do copy_key(r, e.key, e.mod & sdl.KMOD_CTRL != {})
		suppress_text_of(e, true)
		return
	}
	if prefix_key(e) {
		suppress_text_of(e, true)
		return
	}
	if b, ok := find_bind(e.key, e.mod); ok {
		run_action(b)
		suppress_text_of(e, true)
		return
	}
	s := key_bytes(focused(), e)
	if s == "" { 	// a character: on_text sends it, but none comes while the input method is off
		if r := typed_rune(e); r != 0 && !sdl.TextInputActive(app.window) && e.mod & (sdl.KMOD_CTRL | sdl.KMOD_GUI) == {} {
			app.suppress_until = 0
			on_text(fmt.tprint(r), e.timestamp)
		}
		return
	}
	others := broadcast_others() // before sending: it may end a mode
	send(s)
	for o in others {
		// Each program has its own keyboard mode, and for one without any this key may be plain text.
		os := key_bytes(o, e)
		if os == "" && e.mod & (sdl.KMOD_CTRL | sdl.KMOD_ALT | sdl.KMOD_GUI) == {} do if r := typed_rune(e); r != 0 do os = fmt.tprint(r)
		if os != "" do send_to(o, os)
	}
	suppress_text_of(e, true)
}

typed_rune :: proc(e: sdl.KeyboardEvent) -> rune {
	if r := keypad_rune(e.key, e.mod); r != 0 do return r
	k := sdl.GetKeyFromScancode(e.scancode, e.mod & (sdl.KMOD_SHIFT | sdl.KMOD_CAPS | sdl.KMOD_MODE), false)
	return rune(k) if k >= 32 && k < 0x40000000 && k != 127 else 0
}

keypad_rune :: proc(key: sdl.Keycode, mod: sdl.Keymod) -> rune {
	switch key {
	case sdl.K_KP_DIVIDE: return '/'
	case sdl.K_KP_MULTIPLY: return '*'
	case sdl.K_KP_MINUS: return '-'
	case sdl.K_KP_PLUS: return '+'
	case sdl.K_KP_EQUALS: return '='
	case sdl.K_KP_1 ..= sdl.K_KP_9: if mod & sdl.KMOD_NUM != {} do return '1' + rune(key - sdl.K_KP_1)
	case sdl.K_KP_0: if mod & sdl.KMOD_NUM != {} do return '0'
	case sdl.K_KP_PERIOD: if mod & sdl.KMOD_NUM != {} do return '.'
	}
	return 0
}

// The keypad without NumLock moves the cursor: SDL still names the digit.
keypad_nav :: proc(key: sdl.Keycode, mod: sdl.Keymod) -> sdl.Keycode {
	if mod & sdl.KMOD_NUM != {} || key < sdl.K_KP_1 || key > sdl.K_KP_PERIOD do return key
	nav := [?]sdl.Keycode{sdl.K_END, sdl.K_DOWN, sdl.K_PAGEDOWN, sdl.K_LEFT, key, sdl.K_RIGHT, sdl.K_HOME, sdl.K_UP, sdl.K_PAGEUP, sdl.K_INSERT, sdl.K_DELETE}
	return nav[key - sdl.K_KP_1]
}

// What a key press sends to the program in `t`; "" for keys that arrive as text (and for modifiers).
key_bytes :: proc(t: ^Term, e: sdl.KeyboardEvent) -> string {
	sync.mutex_lock(&t.mu)
	flags := kb_flags(t)
	sync.mutex_unlock(&t.mu)
	if flags != 0 {
		text := rune(0)
		if flags & 16 != 0 {
			k := sdl.GetKeyFromScancode(e.scancode, e.mod & sdl.KMOD_SHIFT, false)
			if k >= 32 && k < 0x40000000 do text = rune(k)
		}
		if s := kitty_encode(flags, e.key, mods_of(e.mod), 2 if e.repeat else 1, text); s != "" do return s
		if is_modifier_key(e.key) do return ""
	}
	if s := special_key(t, keypad_nav(e.key, e.mod), e.mod); s != "" do return s
	if e.mod & sdl.KMOD_CTRL == {} {
		// SDL sends no text while Alt is down, except on macOS, where Option types other letters.
		when ODIN_OS != .Darwin do if e.mod & sdl.KMOD_ALT != {} && e.mod & (sdl.KMOD_GUI | sdl.KMOD_MODE) == {} do if r := typed_rune(e); r != 0 do return fmt.tprintf("\x1b%c", r)
		return ""
	}
	b: int = -1
	switch e.key {
	case sdl.K_A ..= sdl.K_Z:
		b = int(e.key - sdl.K_A) + 1
	case sdl.K_SPACE, sdl.K_2:
		b = 0
	case sdl.K_LEFTBRACKET, sdl.K_3:
		b = 27
	case sdl.K_BACKSLASH, sdl.K_4:
		b = 28
	case sdl.K_RIGHTBRACKET, sdl.K_5:
		b = 29
	case sdl.K_6:
		b = 30
	case sdl.K_SLASH, sdl.K_7, sdl.K_MINUS:
		b = 31
	case sdl.K_8:
		b = 127
	}
	if b < 0 do return ""
	bytes := [2]u8{0x1b, u8(b)}
	return strings.clone(string(bytes[:] if e.mod & sdl.KMOD_ALT != {} else bytes[1:]), context.temp_allocator)
}

on_key_up :: proc(e: sdl.KeyboardEvent) {
	if app.search_on || app.palette_on || app.hints.on || app.copy.on || app.prefix != {} || len(app.tabs) == 0 do return
	key_up(focused(), e)
	for o in broadcast_others() do key_up(o, e)
}

key_up :: proc(t: ^Term, e: sdl.KeyboardEvent) {
	sync.mutex_lock(&t.mu)
	flags := kb_flags(t)
	sync.mutex_unlock(&t.mu)
	if flags & 2 == 0 do return
	if s := kitty_encode(flags, e.key, mods_of(e.mod), 3, 0); s != "" do pty_write(t, transmute([]u8)s)
}

// Only the text produced by the very key we handled is dropped (matched by timestamp), and only
// for keys that produce text at all: Enter/Tab/arrows never do, so an IME commit that follows
// them is never lost.
suppress_text_of :: proc(e: sdl.KeyboardEvent, on: bool) {
	makes_text := e.key >= 32 && e.key < 0x40000000 && e.key != 127
	app.suppress_until = e.timestamp + 50_000_000 if on && makes_text else 0
}

on_text :: proc(text: string, ts: u64) {
	if app.suppress_until != 0 && ts <= app.suppress_until {app.suppress_until = 0; return}
	delete(app.preedit)
	app.preedit = ""
	if app.search_on {
		for r in text do append(&app.search_text, unicode.to_lower(r))
		search_changed()
		return
	}
	if app.palette_on {palette_text_input(text); return}
	out := text
	if sdl.GetModState() & sdl.KMOD_ALT != {} && len(text) == 1 do out = fmt.tprintf("\x1b%s", text)
	others := broadcast_others()
	send(out)
	for o in others do send_to(o, out)
}

// ---------- mouse & selection ----------

pane_at :: proc(px, py: int) -> ^Node {
	Hit :: struct {
		x, y: int,
		n:    ^Node,
	}
	h := Hit{px, py, nil}
	if e, inside := float_edges_at(px, py); inside || e != {} { 	// what is below it is covered
		for_leaves(view_root(front_float()), proc(n: ^Node, data: rawptr) {
			h := (^Hit)(data)
			r := n.rect
			if h.x >= r.x && h.x < r.x + r.w && h.y >= r.y && h.y < r.y + r.h do h.n = n
		}, &h)
		return h.n
	}
	for_visible(proc(n: ^Node, data: rawptr) {
			h := (^Hit)(data)
			r := n.rect
			if h.x >= r.x && h.x < r.x + r.w && h.y >= r.y && h.y < r.y + r.h do h.n = n
		}, &h)
	return h.n
}

divider_at :: proc(n: ^Node, px, py: int) -> ^Node {
	if n.term != nil do return nil
	r := n.rect
	if px >= r.x && px < r.x + r.w && py >= r.y && py < r.y + r.h {
		if n.vertical {
			x := n.a.rect.x + n.a.rect.w + 1
			if abs(px - x) <= 4 do return n
		} else {
			y := n.a.rect.y + n.a.rect.h + 1
			if abs(py - y) <= 4 do return n
		}
	}
	if d := divider_at(n.a, px, py); d != nil do return d
	return divider_at(n.b, px, py)
}

pane_divider_at :: proc(px, py: int) -> ^Node {
	if e, inside := float_edges_at(px, py); inside || e != {} do return divider_at(view_root(front_float()), px, py)
	if d := divider_at(view_root(front_tab()), px, py); d != nil || !app.dock_on do return d
	return divider_at(view_root(app.dock), px, py)
}

cell_at :: proc(n: ^Node, px, py: int) -> (int, int) {
	t := n.term
	x := clamp((px - n.rect.x - cfg.padding) / fonts.cell_w, 0, t.cols - 1)
	y := clamp((py - n.rect.y - cfg.padding) / fonts.cell_h, 0, t.rows - 1)
	sync.mutex_lock(&t.mu)
	defer sync.mutex_unlock(&t.mu)
	return x, region_row(t, x, y, py - n.rect.y - cfg.padding)
}

mouse_report :: proc(t: ^Term, button, x, y: int, press: bool, motion := false) {
	y := y
	sync.mutex_lock(&t.mu)
	if len(t.folds) > 0 && !t.use_alt do y = clamp(int(view_abs(t, y) - t.total_pushed), 0, t.rows - 1) // the row the program knows
	sync.mutex_unlock(&t.mu)
	mod := sdl.GetModState()
	b := button
	if mod & sdl.KMOD_SHIFT != {} do b += 4
	if mod & sdl.KMOD_ALT != {} do b += 8
	if mod & sdl.KMOD_CTRL != {} do b += 16
	if motion do b += 32
	if t.mouse_sgr {
		pty_write(
			t,
			transmute([]u8)fmt.tprintf("\x1b[<%d;%d;%d%c", b, x + 1, y + 1, 'M' if press else 'm'),
		)
	} else {
		if !press do b = 3 + (b & ~int(3))
		if x > 222 || y > 222 do return
		bytes := [6]u8{0x1b, '[', 'M', u8(32 + b), u8(33 + x), u8(33 + y)}
		pty_write(t, bytes[:])
	}
}

is_word :: proc(r: rune) -> bool {
	if r > 0x7f do return true
	if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') do return true
	return strings.contains_rune("-_./~:@%+?&=#", r)
}

expand_selection :: proc(t: ^Term) {
	if app.sel_mode == 1 do return
	a, b := &app.sel.a, &app.sel.b
	if a[0] > b[0] || (a[0] == b[0] && a[1] > b[1]) do a, b = b, a
	if app.sel_mode == 3 {
		// Whole logical line, following soft wraps.
		for {
			prev := abs_ln(t, a[0] - 1)
			if prev == nil || !prev.wrapped do break
			a[0] -= 1
		}
		for {
			ln := abs_ln(t, b[0])
			if ln == nil || !ln.wrapped do break
			b[0] += 1
		}
		a[1] = 0
		b[1] = i64(t.cols - 1)
		return
	}
	if l, ok := abs_line(t, a[0]); ok {
		x := int(a[1])
		for x > 0 && is_word(l[x - 1].ch) && is_word(l[x].ch) do x -= 1
		a[1] = i64(x)
	}
	if l, ok := abs_line(t, b[0]); ok {
		x := int(b[1])
		for x + 1 < len(l) && is_word(l[x + 1].ch) && is_word(l[x].ch) do x += 1
		b[1] = i64(x)
	}
}

selection_text :: proc() -> string {return lines_text(app.sel.term, app.sel)}

lines_text :: proc(t: ^Term, s: Selection) -> string {
	if !s.active || t == nil do return ""
	sync.mutex_lock(&t.mu)
	defer sync.mutex_unlock(&t.mu)
	a, b := s.a, s.b
	if a[0] > b[0] || (a[0] == b[0] && a[1] > b[1]) do a, b = b, a
	sb := strings.builder_make(context.temp_allocator)
	for ln := a[0]; ln <= b[0]; ln += 1 {
		line := abs_ln(t, ln)
		if line == nil do continue
		l := line.cells
		x0 := int(a[1]) if ln == a[0] else 0
		x1 := int(b[1]) if ln == b[0] else len(l) - 1
		if s.block do x0, x1 = int(min(a[1], b[1])), int(max(a[1], b[1]))
		part := strings.builder_make(context.temp_allocator)
		for x in x0 ..= min(x1, len(l) - 1) {
			if l[x].wide == 2 do continue
			buf: [4]u8
			strings.write_string(&part, cell_text(t, l[x].ch, &buf) if l[x].ch != 0 else " ")
		}
		txt := strings.to_string(part)
		// Soft-wrapped lines join without a newline (and keep their trailing spaces).
		if line.wrapped && ln != b[0] && !s.block do strings.write_string(&sb, txt)
		else {
			strings.write_string(&sb, strings.trim_right(txt, " "))
			if ln != b[0] do strings.write_byte(&sb, '\n')
		}
	}
	return strings.to_string(sb)
}

// Links come from untrusted output (OSC 8 / text): only hand safe schemes to the system opener.
WINDOWS_SAFE_EXT := [?]string{".txt", ".md", ".log", ".csv", ".json", ".toml", ".yaml", ".yml", ".pdf", ".htm", ".html", ".png", ".jpg", ".jpeg", ".gif", ".webp", ".bmp", ".mp3", ".mp4", ".wav", ".webm"}

// file:// is allowed for documents and directories, never for executables or .desktop launchers.
url_allowed :: proc(u: string) -> bool {
	lower := strings.to_lower(u, context.temp_allocator)
	for s in ([?]string{"http://", "https://", "ftp://", "mailto:"}) do if strings.has_prefix(lower, s) do return true
	if strings.has_prefix(lower, "file://") {
		p := u[7:]
		// The link itself is opened, host and all: on Windows a foreign host would get our credentials (SMB).
		if i := strings.index_byte(p, '/'); i > 0 {
			when ODIN_OS == .Windows do if !strings.equal_fold(p[:i], "localhost") do return false
			p = p[i:] // file://host/path
		}
		p = percent_decode(p)
		defer delete(p)
		// Windows has no executable bit, and far more endings that run code than ones that do not.
		when ODIN_OS == .Windows {
			q := p[1:] if len(p) > 0 && p[0] == '/' else p
			if !local_path(q) do return false
			return os.is_dir(q) || (os.is_file(q) && has_ext(q, WINDOWS_SAFE_EXT[:]))
		}
		if strings.has_suffix(strings.to_lower(p, context.temp_allocator), ".desktop") do return false
		fi, err := os.stat(p, context.temp_allocator)
		if err != nil do return false
		if fi.type == .Directory do return true
		return fi.type == .Regular && transmute(u32)fi.mode & 0o111 == 0
	}
	return false
}

on_mouse_button :: proc(e: sdl.MouseButtonEvent) {
	px, py := int(e.x * app.density), int(e.y * app.density)
	if e.button == 1 && !e.down do dnd_release()
	if !e.down && app.palette_press {app.palette_press = false; return}
	if e.down && app.palette_on && palette_click(px, py) {app.palette_press = true; return}
	if e.down && agent_sidebar_visible() && agent_sidebar_click(px, py) do return
	if e.down && agent_panel_click(px, py) do return
	if (app.tabbar_h > 0 && py < app.tabbar_h && app.float_drag == {}) || (!e.down && (app.tab_drag >= 0 || app.group_drag != nil)) {
		w, h: c.int
		_ = sdl.GetWindowSizeInPixels(app.window, &w, &h)
		tabbar_button(e, px, int(w))
		return
	}
	if e.button == 1 {
		if e.down {
			if float_press(px, py) do return
			if on_dock_divider(px, py) {app.dock_drag = true; app.redraw = true; return}
			if d := pane_divider_at(px, py); d != nil {app.drag = d; app.redraw = true; return}
		} else if app.float_drag != {} {app.float_drag = {}; app.redraw = true; return
		} else if app.dock_drag {app.dock_drag = false; app.redraw = true; return
		} else if app.drag != nil {app.drag = nil; app.redraw = true; return}
	}
	n := pane_at(px, py)
	if e.button == 1 && !e.down && app.sb_drag != nil {
		app.sb_drag.scroll_time = app.now
		app.sb_drag = nil
		app.redraw = true
		return
	}
	if n == nil do return
	if e.down && app.hints.on do hints_close()
	if e.down && app.copy.on do copy_close()
	if e.button == 1 && e.down && extras_click(n, px, py) do return
	if e.down && current_tab().focus != n do focus_node(n)
	t := n.term
	if e.down do t.pressed = app.now
	if e.down && e.button == 1 do dnd_press(t, px, py)
	x, y := cell_at(n, px, py)
	mod := sdl.GetModState()
	btn := 0 if e.button == 1 else 1 if e.button == 2 else 2
	if t.mouse_mode != 0 && mod & sdl.KMOD_SHIFT == {} {
		mouse_report(t, btn, x, y, e.down)
		return
	}
	if e.button == 2 && e.down {
		paste_clipboard(true)
		return
	}
	if e.button != 1 do return
	if e.down {
		if mod & (sdl.KMOD_CTRL | sdl.KMOD_GUI) != {} {
			if h, ok := hint_at(t, x, y); ok {hint_run(t, h, .Open); return}
		}
		sync.mutex_lock(&t.mu)
		abs := view_abs(t, y)
		app.sel = Selection {
			active = e.clicks > 1,
			a      = {abs, i64(x)},
			b      = {abs, i64(x)},
			term   = t,
			block  = mod & sdl.KMOD_ALT != {}, // Alt+drag: a rectangle
		}
		app.sel_mode = min(int(e.clicks), 3)
		expand_selection(t)
		sync.mutex_unlock(&t.mu)
		app.selecting = true
		app.redraw = true
	} else {
		app.selecting = false
		// Click (no drag) on the line being typed at a shell prompt: move the cursor there,
		// like a text editor. Only with shell integration (OSC 133) and outside full-screen apps.
		if !app.sel.active && e.clicks == 1 && cfg.click_to_move && app.sel.term == t do click_to_move(t, x, y)
		if app.sel.active && cfg.copy_on_select {
			set_primary(selection_text())
		}
	}
}

on_mouse_motion :: proc(e: sdl.MouseMotionEvent) {
	px, py := int(e.x * app.density), int(e.y * app.density)
	app.mouse_px = {f32(px), f32(py)}
	// Sidebar hover highlight / rail tooltip: redraw while over it, and once on leaving.
	over := agent_sidebar_visible() && px < agent_sidebar_w()
	if over || over != app.over_sidebar do app.redraw = true
	app.over_sidebar = over
	{
		w, h: c.int
		_ = sdl.GetWindowSizeInPixels(app.window, &w, &h)
		on_panel := px >= int(w) - agent_panel_w()
		if on_panel || on_panel != cp.over do app.redraw = true
		cp.over = on_panel
		if tabbar_motion(e, px, py, int(w)) {_ = sdl.SetCursor(app.cursor_arrow); return}
	}
	// Ctrl+hover shows where a link really goes (OSC 8 text can disguise its target).
	hover := ""
	if e.state == {} && sdl.GetModState() & (sdl.KMOD_CTRL | sdl.KMOD_GUI) != {} {
		if n := pane_at(px, py); n != nil {
			x, y := cell_at(n, px, py)
			if h, ok := hint_at(n.term, x, y); ok {
				hover = h.text if h.kind == .Url else fmt.tprintf("%s:%d", h.file, h.line) if h.line > 0 else h.file
			}
		}
	}
	if hover != app.hover_url {
		delete(app.hover_url)
		app.hover_url = strings.clone(hover)
		app.redraw = true
	}
	if app.sb_drag != nil {scrollbar_drag_to(app.sb_drag, py); return}
	if app.float_drag != {} {float_drag_to(px, py); return}
	if app.dock_drag {dock_drag_to(px, py); return}
	if app.drag != nil {
		n := app.drag
		if n.vertical do n.ratio = clamp(f32(px - n.rect.x) / f32(max(n.rect.w, 1)), 0.1, 0.9)
		else do n.ratio = clamp(f32(py - n.rect.y) / f32(max(n.rect.h, 1)), 0.1, 0.9)
		layout(true)
		return
	}
	if e.state == {} {
		if e, _ := float_edges_at(px, py); e != {} {
			_ = sdl.SetCursor(system_cursor(float_cursor(e)))
			app.redraw = true // the × lights up
		} else if pane_at(px, py) != nil do pointer_update(px, py)
		else do _ = sdl.SetCursor(app.cursor_default)
	}
	dnd_gesture(px, py, e.state)
	leaf := current_tab().focus
	t := leaf.term
	if t.mouse_mode != 0 && sdl.GetModState() & sdl.KMOD_SHIFT == {} {
		x, y := cell_at(leaf, px, py)
		if x == app.last_mouse_cell.x && y == app.last_mouse_cell.y do return
		app.last_mouse_cell = {x, y}
		pressed := e.state != {}
		if t.mouse_mode == 1003 || (t.mouse_mode == 1002 && pressed) {
			btn := 3
			if .LEFT in e.state do btn = 0
			else if .MIDDLE in e.state do btn = 1
			else if .RIGHT in e.state do btn = 2
			mouse_report(t, btn, x, y, true, true)
		}
		return
	}
	if !app.selecting || app.sel.term != t do return
	x, y := cell_at(leaf, px, py)
	sync.mutex_lock(&t.mu)
	if py < leaf.rect.y do scroll_view(t, 1)
	else if py > leaf.rect.y + leaf.rect.h do scroll_view(t, -1)
	app.sel.b = {view_abs(t, y), i64(x)}
	app.sel.active = true
	expand_selection(t)
	sync.mutex_unlock(&t.mu)
	app.redraw = true
}

wheel_accum: f32

click_to_move :: proc(t: ^Term, x, y: int) {
	sync.mutex_lock(&t.mu)
	at_prompt :=
		!t.use_alt &&
		!t.cmd_running &&
		len(t.marks) > 0 &&
		t.view_off == 0 &&
		view_abs(t, y) >= t.marks[len(t.marks) - 1].prompt &&
		t.mouse_mode == 0
	delta := (int(view_abs(t, y) - screen_top_abs(t)) - t.cy) * t.cols + (x - t.cx)
	app_cursor := t.app_cursor
	sync.mutex_unlock(&t.mu)
	if !at_prompt || delta == 0 || abs(delta) > 2000 do return
	key :=
		("\x1bOC" if app_cursor else "\x1b[C") if delta > 0 else ("\x1bOD" if app_cursor else "\x1b[D")
	b := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< abs(delta) do strings.write_string(&b, key)
	send(strings.to_string(b))
}

on_wheel :: proc(e: sdl.MouseWheelEvent) {
	px, py := int(e.mouse_x * app.density), int(e.mouse_y * app.density)
	if py >= app.tabbar_h && agent_panel_wheel(px, e.y) do return
	if app.tabbar_h > 0 && py < app.tabbar_h && e.integer_y != 0 { 	// wheel over the tab bar: switch tabs
		switch_tab((app.cur + (len(app.tabs) - 1 if e.integer_y > 0 else 1)) % len(app.tabs))
		return
	}
	n := pane_at(px, py)
	if n == nil do return
	t := n.term
	// Touchpads deliver fractional deltas: accumulate them so scrolling stays smooth.
	wheel_accum += e.y * 3
	lines := int(wheel_accum)
	if lines == 0 do return
	wheel_accum -= f32(lines)
	x, y := cell_at(n, px, py)
	if t.mouse_mode != 0 {
		for _ in 0 ..< max(1, abs(lines) / 3) do mouse_report(t, 64 if lines > 0 else 65, x, y, true)
		return
	}
	if t.use_alt && t.alt_scroll {
		k :=
			("\x1bOA" if t.app_cursor else "\x1b[A") if lines > 0 else ("\x1bOB" if t.app_cursor else "\x1b[B")
		for _ in 0 ..< abs(lines) do pty_write(t, transmute([]u8)k)
		return
	}
	scroll_lines(t, lines)
}

// ---------- events from terminals ----------

process_wake :: proc() {
	sync.atomic_store(&wake_pending, false)
	ctl_process()
	if sync.atomic_exchange(&quick_toggle, false) {
		sync.mutex_lock(&quick_mu)
		token := quick_token
		quick_token = ""
		sync.mutex_unlock(&quick_mu)
		if app.quick_hidden do quick_show(token)
		else do quick_hide()
		delete(token)
	}
	requests_tick()
	background_take()
	pointer_refresh()
	if sync.atomic_exchange(&config_dirty, false) && config_file_mtime() != config_mtime do apply_config()
	dead := make([dynamic]^Node, context.temp_allocator)
	asks := make([dynamic]^Term, context.temp_allocator)
	dnds := make([dynamic]^Term, context.temp_allocator)
	Ctx :: struct {
		dead:    ^[dynamic]^Node,
		asks:    ^[dynamic]^Term,
		dnds:    ^[dynamic]^Term,
		visible: bool,
		tab:     ^Tab,
	}
	for tab, ti in all_tabs() {
		host := host_tab(tab)
		ctx := Ctx{&dead, &asks, &dnds, on_screen(ti), host}
		progress := host.progress
		if host == tab do tab.progress = {}
		defer if host.progress != progress do app.redraw = true
		for_leaves(
			tab.root,
			proc(n: ^Node, data: rawptr) {
				ctx := (^Ctx)(data)
				t := n.term
				sync.mutex_lock(&t.mu)
				defer sync.mutex_unlock(&t.mu)
				if t.exited do append(ctx.dead, n)
				if t.token_id != "" do append(ctx.asks, t)
				if t.dnd != nil && t.dnd.ui do append(ctx.dnds, t)
				if t.sel_stale {
					t.sel_stale = false
					if app.sel.term == t do app.sel = {}
				}
				if progress_rank(t.progress) > progress_rank(ctx.tab.progress) do ctx.tab.progress = t.progress
				held := t.sync_output && time.duration_seconds(time.tick_since(t.sync_since)) < 1
				if t.dirty && ctx.visible && !held do app.redraw = true
				if t.title_changed {
					t.title_changed = false
					app.redraw = true
				}
				if t.clipboard_pending {
					t.clipboard_pending = false
					// OSC 52: programs (also remote ones over ssh) may set the clipboard only if allowed.
					if cfg.clipboard_write do _ = sdl.SetClipboardText(strings.clone_to_cstring(t.clipboard_set, context.temp_allocator))
				}
				if t.cmd_done.pending {
					// Long command finished while you weren't looking at it: tell the desktop.
					d := t.cmd_done
					t.cmd_done.pending = false
					unseen := !ctx.visible || sdl.GetKeyboardFocus() != app.window
					if cfg.notify_after > 0 && d.seconds >= cfg.notify_after && unseen {
						cmd := t.title if t.title != "" else "command"
						head :=
							"完了" if d.status == 0 else fmt.tprintf("失敗 (終了コード %d)", d.status)
						notify(head, fmt.tprintf("%s — %.1f 秒", cmd, d.seconds))
					}
				}
				if t.bell {
					t.bell = false
					app.bell_time = app.now
					_ = sdl.FlashWindow(app.window, .BRIEFLY)
				}
				if len(cfg.triggers) > 0 do triggers_check(t, ctx.visible && n == current_tab().focus && sdl.GetKeyboardFocus() == app.window)
				for msg in t.notify {
					title, body := "kuraokami", msg
					if i := strings.index_byte(msg, ';'); i >= 0 do title, body = msg[:i], msg[i + 1:]
					if !ctx.visible || n != current_tab().focus || sdl.GetKeyboardFocus() != app.window do notice_add(n, body)
					// Rate-limited: a program spamming OSC 9 must not flood the desktop.
					if app.now - app.last_notify >= 1 {
						notify(title, body)
						app.last_notify = app.now
					}
					delete(msg)
				}
				clear(&t.notify)
			},
			&ctx,
		)
	}
	for t in asks do activation_serve(t)
	for t in dnds do dnd_serve(t)
	if !drag_active() do drag_icon(nil)
	for n in dead do close_pane(n)
	if app.running && len(app.tabs) > 0 {
		t := focused()
		title := t.title if t.title != "" else "kuraokami"
		_ = sdl.SetWindowTitle(app.window, strings.clone_to_cstring(title, context.temp_allocator))
		update_ime_rect()
	}
}

// ---------- main ----------

font_init_ok: c.int // set by the font init thread, read after it is joined

main :: proc() {
	args := os.args
	when ODIN_OS == .Windows do if len(args) > 1 {
		switch args[1] { 	// the list of packaging/windows/console/console.odin
		case "ctl", "ssh", "agent-state", "claude-status", "agy-status", "--shell", "-h", "--help", "-v", "--version": console_attach()
		}
	}
	// Subcommands that run without a window.
	if len(args) > 1 && args[1] == "ctl" do os.exit(ctl_client(args[2:]))
	if len(args) > 1 && args[1] == "ssh" {ssh_cli(args[2:]); return}
	if len(args) > 1 && args[1] == "agent-state" do os.exit(agent_state_cli(args[2:]))
	if len(args) > 1 && args[1] == "claude-status" do os.exit(claude_status_cli(args[2:]))
	if len(args) > 1 && args[1] == "agy-status" do os.exit(agy_status_cli(args[2:]))
	fresh := false // asked for a window of its own
	for i := 1; i < len(args); i += 1 {
		switch args[i] {
		case "-v", "--version":
			fmt.println("kuraokami", VERSION)
			return
		case "-h", "--help":
			fmt.println("usage: kuraokami [--working-directory DIR] [--quick] [--shell] [-e command args...]")
			fmt.println("  --new-window   open a new window even when one is running in the background (keep-running)")
			fmt.println("  --shell   no window: start the shell with kuraokami's integration (for other terminals, e.g. Zed)")
			fmt.println("       kuraokami ctl <command>          control panes and agents from inside kuraokami (kuraokami ctl help)")
			fmt.println("       kuraokami ssh [options] host     ssh that brings the shell integration along")
			fmt.println("       kuraokami agent-state <state>    report an AI agent's state: working|blocked|idle|done|clear")
			fmt.println("       kuraokami claude-status          Claude Code statusLine command (plan usage for the panel); --install adds it")
			fmt.println("       kuraokami agy-status             the same for Antigravity CLI (agy)")
			fmt.println("config:", config_path())
			return
		case "--shell":
			shell_mode = true
		case "-d", "--working-directory":
			if i + 1 < len(args) {
				app.cli_cwd = args[i + 1]
				fresh = true
				i += 1
			}
		case "--new-window":
			fresh = true
		case "--quick":
			fresh = true
			if quick_send_toggle() do return // an instance is running: it shows/hides itself
			app.quick = true
		case "-e":
			app.exec_argv = args[i + 1:]
			fresh = true
			i = len(args)
		}
	}
	if !fresh && !shell_mode && attach_running() do return // a closed window came back
	platform_init()
	errs := config_load()
	install_shell_integration()
	if shell_mode {run_shell_mode(); return}
	// fontconfig's first FcInit reads its whole config and cache (10+ ms): overlap it with SDL and window setup.
	font_init_thread := thread.create_and_start(proc() {font_init_ok = kf_init()})

	_ = sdl.SetHint(sdl.HINT_KEYCODE_OPTIONS, "unmodified,latin_letters")
	_ = sdl.SetHint(sdl.HINT_APP_NAME, "kuraokami")
	_ = sdl.SetHint(sdl.HINT_APP_ID, "kuraokami") // Wayland app_id: matches kuraokami.desktop for the launcher icon
	_ = sdl.SetHint(sdl.HINT_IME_IMPLEMENTED_UI, "composition")
	_ = sdl.SetHint(sdl.HINT_TOUCH_MOUSE_EVENTS, "0") // touch.odin does it
	if !sdl.Init({.VIDEO, .EVENTS}) {
		fmt.eprintln("kuraokami: SDL_Init failed:", sdl.GetError())
		os.exit(1)
	}
	if cfg.theme_auto && sdl.GetSystemTheme() == .LIGHT do errs = config_load() // only known once SDL runs
	_ = sdl.GL_SetAttribute(.CONTEXT_MAJOR_VERSION, 3)
	_ = sdl.GL_SetAttribute(.CONTEXT_MINOR_VERSION, 3)
	_ = sdl.GL_SetAttribute(.CONTEXT_PROFILE_MASK, i32(transmute(u32)sdl.GL_CONTEXT_PROFILE_CORE))
	when ODIN_OS == .Darwin do _ = sdl.GL_SetAttribute(.CONTEXT_FLAGS, 2) // forward-compatible, required for core 3.3 on macOS
	_ = sdl.GL_SetAttribute(.ALPHA_SIZE, 8)
	_ = sdl.GL_SetAttribute(.DEPTH_SIZE, 0)
	// Always alpha-capable so background-opacity can change live on config reload.
	// Hidden until the fonts are loaded, so it can be mapped at its final size (window-columns / -rows).
	flags := sdl.WindowFlags{.OPENGL, .RESIZABLE, .HIGH_PIXEL_DENSITY, .TRANSPARENT, .HIDDEN}
	app.window = sdl.CreateWindow("kuraokami", 960, 600, flags)
	if app.window == nil {fmt.eprintln("kuraokami: window:", sdl.GetError()); os.exit(1)}
	glctx: sdl.GLContext
	if cfg.renderer != "gles" do glctx = sdl.GL_CreateContext(app.window)
	if glctx == nil {
		// No desktop GL 3.3 (Raspberry Pi, some ARM boards, VMs): fall back to OpenGL ES 3.0.
		_ = sdl.GL_SetAttribute(
			.CONTEXT_PROFILE_MASK,
			i32(transmute(u32)sdl.GL_CONTEXT_PROFILE_ES),
		)
		_ = sdl.GL_SetAttribute(.CONTEXT_MAJOR_VERSION, 3)
		_ = sdl.GL_SetAttribute(.CONTEXT_MINOR_VERSION, 0)
		when ODIN_OS == .Darwin do _ = sdl.GL_SetAttribute(.CONTEXT_FLAGS, 0)
		glctx = sdl.GL_CreateContext(app.window)
		ren.gles = true
	}
	if glctx ==
	   nil {fmt.eprintln("kuraokami: no OpenGL 3.3 or OpenGL ES 3.0:", sdl.GetError()); os.exit(1)}
	gl.load_up_to(3, 3, sdl.gl_set_proc_address)
	_ = sdl.GL_SetSwapInterval(1)
	if !renderer_init() {fmt.eprintln("kuraokami: shader compile failed"); os.exit(1)}
	app.cursor_default = sdl.CreateSystemCursor(.TEXT)
	app.cursor_ew = sdl.CreateSystemCursor(.EW_RESIZE)
	app.cursor_ns = sdl.CreateSystemCursor(.NS_RESIZE)
	app.cursor_arrow = sdl.CreateSystemCursor(.DEFAULT)
	app.tab_drag = -1
	app.density = max(sdl.GetWindowPixelDensity(app.window), 1)
	app.wake_type = sdl.RegisterEvents(1)
	app.font_pt = cfg.font_size
	app.t0 = now_s()
	app.now = app.t0
	app.start_time, app.last_frame, app.last_input = app.now, app.now, app.now
	app.season_start = app.now
	app.bell_time, app.tab_anim_start = -100, -100
	app.tab_prev = -1
	thread.join(font_init_thread)
	thread.destroy(font_init_thread)
	if font_init_ok == 0 {fmt.eprintln("kuraokami: the font libraries did not start"); os.exit(1)}
	fonts_load(int(math.round(app.font_pt * 96.0 / 72.0 * font_scale())))
	ambiguous_width_set(cfg.ambiguous_wide)
	if e := post_shader_load(cfg.custom_shader); e != "" do show_toast(e)
	else if len(errs) > 0 do show_toast(fmt.tprintf("config: %s", strings.join(errs, " / ", context.temp_allocator)))
	app.running = true
	// Control socket first: every pane (also the first one) gets KURAOKAMI_SOCKET.
	app.agents_on = cfg.agent_sidebar != "never"
	app.agents_collapsed = cfg.agent_sidebar == "collapsed"
	if !app.quick {
		p := ctl_socket_path()
		if ctl_serve(p) do app.ctl_path = strings.clone(p)
		when ODIN_OS == .Windows do _ = os.set_env("KURAOKAMI_SOCKET", app.ctl_path) // for event-command
	}
	// Map at the configured size in cells: the shell's first size query already sees it (no resize after the WM shows the window).
	if !app.quick && (cfg.window_cols > 0 || cfg.window_rows > 0) {
		w, h: c.int
		_ = sdl.GetWindowSize(app.window, &w, &h)
		d, pad := app.density, 2 * cfg.padding
		tabbar := fonts.cell_h + 14 if tabbar_visible() else 0
		if cfg.window_cols > 0 do w = c.int(math.ceil(f32(cfg.window_cols * fonts.cell_w + pad + agent_sidebar_w()) / d))
		if cfg.window_rows > 0 do h = c.int(math.ceil(f32(cfg.window_rows * fonts.cell_h + pad + tabbar) / d))
		_ = sdl.SetWindowSize(app.window, w, h)
	}
	_ = sdl.ShowWindow(app.window)
	_ = sdl.SyncWindow(app.window) // SetWindowSize is asynchronous in SDL3: commit it before the first pane is sized
	when ODIN_OS == .Linux do _ = os.unset_env("XDG_ACTIVATION_TOKEN") // SDL has used it up; not for the programs in the panes
	if !(cfg.restore_session && len(app.exec_argv) == 0 && !app.quick && session_restore()) do new_tab()
	if len(app.tabs) == 0 {fmt.eprintln("kuraokami: failed to spawn shell"); os.exit(1)}
	_ = sdl.StartTextInput(app.window)
	config_watch_start()
	background_load()
	if cfg.background_blur do _ = window_blur(app.window, true)
	if app.quick {
		// A window with a size hint floats on River/ame-shell instead of being tiled.
		_ = sdl.SetWindowSize(app.window, 1100, 420)
		_ = sdl.SetWindowMinimumSize(app.window, 1100, 420)
		_ = sdl.SetWindowPosition(app.window, sdl.WINDOWPOS_CENTERED, 0) // top-center where allowed (X11); WM decides on Wayland
		quick_listen(proc(token: string) {
			sync.mutex_lock(&quick_mu)
			delete(quick_token)
			quick_token = strings.clone(token)
			sync.mutex_unlock(&quick_mu)
			sync.atomic_store(&quick_toggle, true)
			push_wake()
		})
	}

	for app.running {
		ev: sdl.Event
		// Block until something happens. While animating, vsync paces frames; idle = zero wakeups.
		timeout := i32(-1)
		app.now = now_s()
		panes_tick()
		animating := anim_tick(0) && !app.quick_hidden
		if animating do timeout = 4
		else {
			_, bms := blink_alpha()
			if bms >= 0 do timeout = bms
			if app.toast != "" {
				age := app.now - app.toast_time
				if age < 4.5 {
					ms := i32((3.5 - age) * 1000) + 1 if age < 3.5 else 0
					timeout = ms if timeout < 0 else min(timeout, ms)
				}
			}
		}
		// Animated fetch logo: wake exactly at its next frame (15 fps), not every vsync.
		when ODIN_OS != .Windows do if lms := logo_anim_tick(); lms >= 0 do timeout = lms if timeout < 0 else min(timeout, lms)
		if ims := image_anim_tick(); ims >= 0 do timeout = ims if timeout < 0 else min(timeout, ims)
		if sms := season_tick(); sms >= 0 do timeout = sms if timeout < 0 else min(timeout, sms)
		// Running agents: re-check once a second (working -> idle needs time to pass). No agents, no wakeups.
		if ams := agent_tick(); ams >= 0 do timeout = ams if timeout < 0 else min(timeout, ams)
		for ms in ([?]i32{brain_tick(), size_label_tick(), scrollbar_tick(), progress_tick(), event_tick(), activation_tick()}) do if ms >= 0 do timeout = ms if timeout < 0 else min(timeout, ms)
		got := sdl.WaitEvent(&ev) if timeout < 0 else sdl.WaitEventTimeout(&ev, timeout)
		app.now = now_s()
		if got {
			for {
				handle_event(&ev)
				if !app.running || !sdl.PollEvent(&ev) do break
			}
		}
		if !app.running do break
		// Also draw once more on the frame an animation settles, so its final state is shown.
		still := anim_tick(app.now - app.last_frame)
		if still || animating || timeout >= 0 do app.redraw = true
		if app.redraw && !app.quick_hidden do render()
		free_all(context.temp_allocator)
	}
	for tab in all_tabs() do for_leaves(tab.root, proc(n: ^Node, _: rawptr) {event_close(n, "window"); pty_close(n.term)}, nil)
	if app.quick do quick_cleanup()
	ctl_cleanup(app.ctl_path)
	sdl.Quit()
}

handle_event :: proc(ev: ^sdl.Event) {
	if u32(ev.type) == app.wake_type {process_wake(); return}
	#partial switch ev.type {
	case .QUIT:
		if app.quick {quick_hide(); return} 	// the quick terminal stays alive in the background
		asked := app.close_requested // SIGTERM and logging out end the program for real
		app.close_requested = false
		if asked && (cfg.keep_running == .Always || (cfg.keep_running == .Busy && window_busy())) && window_detach() do return
		session_save()
		app.running = false
	case .WINDOW_PIXEL_SIZE_CHANGED, .WINDOW_RESIZED:
		layout(app.now - app.start_time > 1) // at the start it is the window finding its place
	case .WINDOW_DISPLAY_SCALE_CHANGED:
		app.density = max(sdl.GetWindowPixelDensity(app.window), 1)
		set_font_size(app.font_pt)
	case .WINDOW_CLOSE_REQUESTED:
		app.close_requested = true
	case .SYSTEM_THEME_CHANGED:
		if cfg.theme_auto do apply_config()
	case .WINDOW_EXPOSED:
		app.redraw = true
	case .WINDOW_FOCUS_GAINED, .WINDOW_FOCUS_LOST:
		if ev.type == .WINDOW_FOCUS_LOST && app.quick && cfg.quick_autohide && !app.quick_hidden do quick_hide()
		if ev.type == .WINDOW_FOCUS_LOST do prefix_end()
		if ev.type == .WINDOW_FOCUS_LOST && app.preedit != "" {
			// The IME may never send the "composition ended" event once we lose focus.
			delete(app.preedit)
			app.preedit = ""
		}
		app.redraw = true
		app.last_input = app.now
		if ev.type == .WINDOW_FOCUS_GAINED && ODIN_OS != .Linux && config_file_mtime() != config_mtime do apply_config()
		if len(app.tabs) > 0 {
			t := focused()
			if t.focus_events do pty_write(t, transmute([]u8)string("\x1b[I" if ev.type == .WINDOW_FOCUS_GAINED else "\x1b[O"))
		}
	case .KEY_DOWN:
		on_key(ev.key)
	case .KEY_UP:
		on_key_up(ev.key)
	case .TEXT_INPUT:
		on_text(string(ev.text.text), ev.text.timestamp)
	case .TEXT_EDITING:
		if ev.edit.text == nil || len(ev.edit.text) == 0 {
			if app.preedit != "" do app.preedit_end = ev.edit.timestamp
		}
		delete(app.preedit)
		app.preedit = strings.clone(string(ev.edit.text))
		app.redraw = true
	case .MOUSE_BUTTON_DOWN, .MOUSE_BUTTON_UP:
		on_mouse_button(ev.button)
	case .MOUSE_MOTION:
		on_mouse_motion(ev.motion)
	case .MOUSE_WHEEL:
		on_wheel(ev.wheel)
	case .FINGER_DOWN, .FINGER_MOTION, .FINGER_UP, .FINGER_CANCELED:
		if sdl.GetTouchDeviceType(ev.tfinger.touchID) == .DIRECT do touch_event(ev.tfinger) // no trackpads
	case .DROP_POSITION:
		drop_move(ev.drop.x, ev.drop.y)
	case .DROP_FILE:
		drop_add(string(ev.drop.data), "")
	case .DROP_TEXT:
		drop_add("", string(ev.drop.data))
	case .DROP_COMPLETE:
		drop_complete(ev.drop.timestamp)
	}
}

// working-directory = home (default) | inherit (the directory kuraokami was started in) | <path>
start_dir :: proc() -> string {
	if app.cli_cwd != "" && os.is_dir(expand_home(app.cli_cwd)) do return expand_home(app.cli_cwd)
	switch cfg.working_dir {
	case "inherit":
		return ""
	case "", "home":
		return home_dir()
	}
	p := expand_home(cfg.working_dir)
	return p if os.is_dir(p) else home_dir()
}

// --shell: no window. Start the user's shell with kuraokami's integration (prompt, suggestions,
// abbreviations, j, fastfetch) inside another terminal, e.g. Zed's terminal panel.
shell_mode: bool

run_shell_mode :: proc() {
	// Other terminals may not show images: keep only text logos.
	when ODIN_OS != .Windows {
		v := expand_home(strings.trim_space(cfg.fetch_logo))
		if strings.contains_rune(v, '/') && !has_ext(v, TEXT_EXT[:]) do cfg.fetch_logo = ""
	}
	if app.cli_cwd != "" do _ = os.set_working_directory(start_dir())
	argv, env := shell_argv()
	exec_shell(argv, env)
}

pane_counter: int
