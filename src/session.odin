package kuraokami

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:time"

// Closing a window saves its tabs, splits, ratios, tab names and each pane's cwd; the last few windows are
// kept (session, session.1, ...) and can be brought back from the palette or with reopen_tab.
// With restore-session the newest one comes back by itself. Tabs closed in this window are kept in memory.
// What the panes showed is saved only with save-scrollback (scrollback_save.odin).
// shortcut: running programs are not saved, only layout and directories.

SESSION_KEEP :: 5
CLOSED_KEEP :: 20

Closed_Tab :: struct {
	text:  string, // the tab in the format of the session file
	index: int,
}

Saved_Session :: struct {
	path, label: string,
}

session_path :: proc() -> string {
	when ODIN_OS == .Windows {
		return fmt.tprintf("%s/session", config_dir())
	} else {
		if x := os.get_env("XDG_STATE_HOME", context.temp_allocator); x != "" do return fmt.tprintf("%s/kuraokami/session", x)
		return fmt.tprintf("%s/.local/state/kuraokami/session", home_dir())
	}
}

collect_leaves :: proc(n: ^Node, out: ^[dynamic]^Node) {
	if n.term != nil {append(out, n); return}
	collect_leaves(n.a, out)
	collect_leaves(n.b, out)
}

write_tab :: proc(b: ^strings.Builder, tab: ^Tab, kind := "tab") {
	write_node :: proc(b: ^strings.Builder, n: ^Node) {
		if n.term != nil {
			cwd := shell_cwd(n.term)
			cwd, _ = strings.replace_all(cwd, "\n", "", context.temp_allocator)
			fmt.sbprintf(b, "leaf %s\n", cwd)
			if cfg.save_scrollback do scroll_write(b, n.term)
			return
		}
		fmt.sbprintf(b, "split %s %v\n", "v" if n.vertical else "h", n.ratio)
		write_node(b, n.a)
		write_node(b, n.b)
	}
	leaves := make([dynamic]^Node, context.temp_allocator)
	collect_leaves(tab.root, &leaves)
	focus := 0
	for l, i in leaves do if l == tab.focus do focus = i
	if g := tab.group; g != nil do fmt.sbprintf(b, "group %d %d %s\n", g.color, 1 if g.folded else 0, g.name)
	if tab.name != "" do fmt.sbprintf(b, "name %s\n", tab.name)
	fmt.sbprintf(b, "%s %d\n", kind, focus)
	write_node(b, tab.root)
	if o := tab.over; o != nil { 	// versions without floating panes skip these lines
		clear(&leaves)
		collect_leaves(o.root, &leaves)
		for l, i in leaves do if l == o.focus do focus = i
		r := tab.over_rect
		fmt.sbprintf(b, "float %v %v %v %v %d %d\n", r[0], r[1], r[2], r[3], 1 if tab.over_on else 0, focus)
		write_node(b, o.root)
	}
}

// One unnamed tab with one pane: nothing worth bringing back.
session_trivial :: proc(text: string) -> bool {
	return strings.count(text, "\nleaf") <= 1 && !strings.contains(text, "\nname ") && !strings.contains(text, "\nscroll ")
}

session_file :: proc(path: string, i: int) -> string {
	return path if i == 0 else fmt.tprintf("%s.%d", path, i)
}

// Makes room for a new newest session: session -> session.1 -> ... The oldest one goes.
session_rotate :: proc(path: string) {
	data, err := os.read_entire_file_from_path(path, context.temp_allocator)
	if err != nil do return
	if session_trivial(string(data)) {_ = os.remove(path); return}
	for i := SESSION_KEEP - 2; i >= 0; i -= 1 do _ = os.rename(session_file(path, i), session_file(path, i + 1))
}

session_save :: proc() {
	if len(app.tabs) == 0 || app.quick || len(app.exec_argv) > 0 do return
	if !cfg.save_scrollback do for i in 0 ..< SESSION_KEEP { 	// turned off: older sessions forget it too
		path := session_file(session_path(), i)
		data, err := os.read_entire_file_from_path(path, context.temp_allocator)
		if err != nil do continue
		if s := scroll_strip(string(data)); len(s) != len(data) do session_write(path, s)
	}
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "kuraokami-session 1\nfont %v\nactive %d\n", app.font_pt, app.cur)
	for tab in app.tabs do write_tab(&b, tab)
	if app.dock != nil do write_tab(&b, app.dock, "dock")
	text := strings.to_string(b)
	if session_trivial(text) && !cfg.restore_session do return
	path := session_path()
	_ = os.make_directory_all(path[:strings.last_index_byte(path, '/')])
	if !app.session_loaded do session_rotate(path) // else this window is the newer state of that file
	session_write(path, text)
}

session_write :: proc(path, text: string) {
	tmp := fmt.tprintf("%s.%d.tmp", path, os.get_pid())
	if os.write_entire_file(tmp, transmute([]u8)text, {.Read_User, .Write_User}) != nil || os.rename(tmp, path) != nil do _ = os.remove(tmp)
}

// Every shell exited on purpose: the next launch starts fresh, the saved session stays in the history.
session_forget :: proc() {if cfg.restore_session do session_rotate(session_path())}

// The saved sessions, newest first, with a line that tells them apart.
sessions_scan :: proc() {
	for s in app.saved {delete(s.path); delete(s.label)}
	clear(&app.saved)
	for i in 0 ..< SESSION_KEEP {
		if i == 0 && app.session_loaded do continue // it is this window
		path := session_file(session_path(), i)
		data, err := os.read_entire_file_from_path(path, context.temp_allocator)
		if err != nil || session_trivial(string(data)) do continue
		at, _ := os.modification_time_by_path(path)
		append(&app.saved, Saved_Session{strings.clone(path), session_label(string(data), app_time_ago(at))})
	}
}

app_time_ago :: proc(at: time.Time) -> string {
	m := int(time.duration_minutes(time.since(at)))
	switch {
	case m < 1: return "たった今"
	case m < 60: return fmt.tprintf("%d 分前", m)
	case m < 60 * 24: return fmt.tprintf("%d 時間前", m / 60)
	}
	return fmt.tprintf("%d 日前", m / (60 * 24))
}

// "前回のセッションを復元（3 時間前）: 4 タブ kuraokami, docs"
session_label :: proc(text, ago: string) -> string {
	names := make([dynamic]string, context.temp_allocator)
	tabs := 0
	named := false
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		n := ""
		switch {
		case strings.has_prefix(line, "tab "): tabs += 1
		case strings.has_prefix(line, "name "): n, named = line[5:], true
		case strings.has_prefix(line, "leaf "):
			if named do named = false // the name stands for the first pane
			else do n = line[strings.last_index_byte(line, '/') + 1:]
		}
		if n != "" && !slice.contains(names[:], n) do append(&names, n)
	}
	return fmt.aprintf("前回のセッションを復元（%s）: %d タブ %s", ago, tabs, strings.join(names[:], ", ", context.temp_allocator))
}

// Rebuild saved session i in this window, next to the tabs already here.
session_open :: proc(i: int) {
	if i < 0 || i >= len(app.saved) do return
	path := app.saved[i].path
	data, err := os.read_entire_file_from_path(path, context.temp_allocator)
	base := len(app.tabs)
	blank := app.tabs[0] if base == 1 && tab_blank(app.tabs[0]) else nil
	if err != nil || !session_build(string(data)) {show_toast("セッションを復元できませんでした"); return}
	show_toast(fmt.tprintf("%d 個のタブを復元しました", len(app.tabs) - base))
	if blank != nil do close_pane(blank.root, false) // else every restore would add one empty tab
	if !app.quick && len(app.exec_argv) == 0 do _ = os.remove(path) // it lives on in this window, which is saved when it closes
}

// Still as it opened: an idle shell in the starting folder that has not filled one screen.
tab_blank :: proc(tab: ^Tab) -> bool {
	t := tab.root.term
	if t == nil || tab.name != "" || tab.over != nil || tab.group != nil || tab_busy(tab) || shell_cwd(t) != start_dir() do return false
	sync.mutex_lock(&t.mu)
	defer sync.mutex_unlock(&t.mu)
	return t.total_pushed == 0
}

// Remember a tab that is about to close.
closed_push :: proc(tab: ^Tab, index: int) {
	b := strings.builder_make()
	strings.write_string(&b, "kuraokami-session 1\n")
	write_tab(&b, tab)
	if len(app.closed) >= CLOSED_KEEP {
		delete(app.closed[0].text)
		ordered_remove(&app.closed, 0)
	}
	append(&app.closed, Closed_Tab{strings.to_string(b), index})
}

// Like a browser: the tab closed last, and when there is none left, the last window.
reopen_tab :: proc() {
	if len(app.closed) == 0 {
		sessions_scan()
		if len(app.saved) == 0 {show_toast("元に戻せるタブはありません"); return}
		session_open(0)
		return
	}
	c := pop(&app.closed)
	defer delete(c.text)
	if session_build(c.text) do move_tab(app.cur, min(c.index, len(app.tabs) - 1))
}

session_restore :: proc() -> bool {
	data, err := os.read_entire_file_from_path(session_path(), context.temp_allocator)
	if err != nil do return false
	app.session_loaded = session_build(string(data))
	return app.session_loaded
}

// Adds the tabs of a saved session after the open ones and shows its active tab. False: nothing was added.
session_build :: proc(text: string) -> bool {
	lines := strings.split_lines(strings.trim_space(text), context.temp_allocator)
	if len(lines) == 0 || lines[0] != "kuraokami-session 1" do return false
	base := len(app.tabs)
	active := 0
	name := ""
	i := 1
	parse_node :: proc(lines: []string, i: ^int) -> ^Node {
		if i^ >= len(lines) do return nil
		line := lines[i^]
		i^ += 1
		if strings.has_prefix(line, "leaf ") || line == "leaf" {
			cwd := strings.trim_space(line[min(5, len(line)):])
			if cwd == "" || !os.is_dir(cwd) do cwd = start_dir() // directory gone since last time
			scroll := ""
			if i^ < len(lines) && strings.has_prefix(lines[i^], "scroll ") {
				scroll = lines[i^][7:]
				i^ += 1
			}
			t := new_term(cwd, scroll = scroll)
			if t == nil do return nil
			n := new(Node)
			n.term = t
			return n
		}
		f := strings.fields(line, context.temp_allocator)
		if len(f) != 3 || f[0] != "split" do return nil
		ratio, _ := strconv.parse_f32(f[2])
		a := parse_node(lines, i)
		b := parse_node(lines, i)
		if a == nil do return b
		if b == nil do return a
		n := new(Node)
		n.vertical, n.ratio, n.a, n.b = f[1] == "v", clamp(ratio, 0.1, 0.9), a, b
		a.parent, b.parent = n, n
		return n
	}
	last, group: ^Tab
	group_line := ""
	for i < len(lines) {
		if strings.has_prefix(lines[i], "name ") do name = lines[i][5:]
		if strings.has_prefix(lines[i], "group ") do group_line = lines[i]
		if rect, on, focus, ok := float_parse(lines[i]); ok {
			i += 1
			root := parse_node(lines, &i)
			if root == nil do continue
			leaves := make([dynamic]^Node, context.temp_allocator)
			collect_leaves(root, &leaves)
			if last == nil || last.over != nil { 	// a damaged file: keep the panes in a tab of their own
				lone := new(Tab)
				lone.root, lone.focus = root, leaves[0]
				append(&app.tabs, lone)
				continue
			}
			last.over_rect = rect
			float_attach(last, root, leaves[clamp(focus, 0, len(leaves) - 1)])
			last.over_on, last.over_focus = on, false
			continue
		}
		f := strings.fields(lines[i], context.temp_allocator)
		i += 1
		if len(f) != 2 do continue
		switch f[0] {
		case "font":
			if pt, ok := strconv.parse_f32(f[1]); ok && base == 0 && pt >= 4 && pt <= 200 && pt != app.font_pt do set_font_size(pt)
		case "active":
			active, _ = strconv.parse_int(f[1])
		case "tab", "dock":
			focus, _ := strconv.parse_int(f[1])
			root := parse_node(lines, &i)
			if root == nil do continue
			leaves := make([dynamic]^Node, context.temp_allocator)
			collect_leaves(root, &leaves)
			tab := new(Tab)
			tab.root, tab.focus = root, leaves[clamp(focus, 0, len(leaves) - 1)]
			tab.name = strings.clone(name)
			name = ""
			last = nil
			if f[0] == "dock" && app.dock == nil do app.dock, app.dock_on = tab, true
			else {
				last = tab
				if color, folded, g, ok := group_parse(group_line); ok {
					tab.group = group_find(app.tabs[:], g)
					if tab.group == nil {
						tab.group = group_new(app.tabs[:], g)
						tab.group.color, tab.group.folded = color, folded
					}
				}
				append(&app.tabs, tab)
			}
			group_line = ""
		}
	}
	if len(app.tabs) == base do return false
	front := app.tabs[clamp(base + active, base, len(app.tabs) - 1)]
	groups_gather(app.tabs[:]) // a group of the same name was open already
	for tab, k in app.tabs do if tab == front do app.cur = k
	app.tab_prev = -1
	app.dock_focus = false
	layout()
	return true
}
