package kuraokami

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"

// What the sidebar tells about a pane besides the agent: git branch, listening ports, unread notifications.
// All of it is looked up only while the expanded sidebar is on screen.

BRANCH_EVERY :: 2.0 // seconds
PORTS_EVERY :: 5.0
MAX_NOTICES :: 50

Notice :: struct {
	at:   f64,
	pane: int, // pane_id: the pane may be gone
	text: string,
}

// Branch of the repository `dir` is in ("" outside one, a short hash on a detached HEAD). Reads .git/HEAD
// itself: no git process, and worktrees (.git is a file there) work too.
git_branch :: proc(dir: string) -> string {
	d := dir
	for d != "" {
		g := fmt.tprintf("%s/.git", d)
		if os.exists(g) {
			if !os.is_dir(g) {
				data, err := os.read_entire_file_from_path(g, context.temp_allocator)
				if err != nil do return ""
				p := strings.trim_space(strings.trim_prefix(string(data), "gitdir:"))
				g = p if filepath.is_abs(p) else fmt.tprintf("%s/%s", d, p)
			}
			data, err := os.read_entire_file_from_path(fmt.tprintf("%s/HEAD", g), context.temp_allocator)
			if err != nil do return ""
			head := strings.trim_space(string(data))
			if strings.has_prefix(head, "ref: ") do return strings.trim_prefix(head[5:], "refs/heads/")
			return head[:min(7, len(head))]
		}
		i := strings.last_index_byte(d, '/')
		if i < 0 do break
		d = d[:i]
	}
	return ""
}

Ports_Pane :: struct {
	pane, pid: int,
	ports:     [6]u16, // ascending, 0 = no more
}

ports_mu: sync.Mutex
ports_result: []Ports_Pane // set by the scan thread, taken by the UI thread
ports_busy: bool // atomic

pane_info_tick :: proc() {
	if !agent_sidebar_visible() || sidebar_folded() || app.quick_hidden do return
	leaves := make([dynamic]^Node, context.temp_allocator)
	for tab in all_tabs() do collect_leaves(tab.root, &leaves)
	if app.now - app.branch_time >= BRANCH_EVERY {
		app.branch_time = app.now
		for n in leaves {
			sync.mutex_lock(&n.term.mu)
			wanted := n.term.agent.name != ""
			sync.mutex_unlock(&n.term.mu)
			b := ""
			if wanted || n.ports[0] != 0 {
				dir := pty_job_cwd(n.term) // an agent started with `cd dir && claude`
				b = git_branch(dir if dir != "" else shell_cwd(n.term))
			}
			if b != n.branch {
				delete(n.branch)
				n.branch = strings.clone(b)
				app.redraw = true
			}
		}
	}
	when ODIN_OS == .Linux {
		sync.mutex_lock(&ports_mu)
		res := ports_result
		ports_result = nil
		sync.mutex_unlock(&ports_mu)
		for r in res do for n in leaves do if n.term.pane_id == r.pane && n.ports != r.ports {
			n.ports = r.ports
			app.redraw = true
		}
		delete(res)
		if app.now - app.ports_time >= PORTS_EVERY && !sync.atomic_exchange(&ports_busy, true) {
			app.ports_time = app.now
			req := make([]Ports_Pane, len(leaves))
			for n, i in leaves do req[i] = {pane = n.term.pane_id, pid = int(n.term.pty.pid)}
			thread.create_and_start_with_poly_data(req, proc(req: []Ports_Pane) {
				ports_scan(req)
				sync.mutex_lock(&ports_mu)
				delete(ports_result)
				ports_result = req
				sync.mutex_unlock(&ports_mu)
				sync.atomic_store(&ports_busy, false)
				push_wake()
			}, self_cleanup = true)
		}
	}
}

ports_label :: proc(ports: [6]u16) -> string {
	b := strings.builder_make(context.temp_allocator)
	for p in ports do if p != 0 do fmt.sbprintf(&b, "%s:%d", "" if strings.builder_len(b) == 0 else " ", p)
	return strings.to_string(b)
}

ports_add :: proc(ports: ^[6]u16, p: u16) {
	if slice.contains(ports[:], p) do return
	for &q in ports do if q == 0 {q = p; break}
	n := 0
	for n < len(ports) && ports[n] != 0 do n += 1
	slice.sort(ports[:n])
}

// ---------- unread notifications ----------

// The pane wants attention while the user looks elsewhere.
notice_add :: proc(n: ^Node, text: string) {
	if n.unread == 0 do n.unread = app.now
	if len(app.notices) >= MAX_NOTICES {
		delete(app.notices[0].text)
		ordered_remove(&app.notices, 0)
	}
	append(&app.notices, Notice{app.now, n.term.pane_id, strings.clone(clip_bytes(text, 200))})
	app.redraw = true
}

// The next pane with something unread: agents waiting for an answer first, then the oldest one.
next_unread :: proc() {
	best: ^Node
	best_tab := 0
	rank := max(f64)
	for tab, i in all_tabs() {
		leaves := make([dynamic]^Node, context.temp_allocator)
		collect_leaves(tab.root, &leaves)
		for n in leaves {
			if n == current_tab().focus do continue
			blocked := n.term.agent.shown == .Blocked
			if n.unread == 0 && !blocked do continue
			if r := n.unread - (1e12 if blocked else 0); r < rank do best, best_tab, rank = n, i, r
		}
	}
	if best == nil {show_toast("未読の通知はありません"); return}
	focus_pane(best_tab, best)
}

unread_count :: proc() -> int {
	c := 0
	for tab in all_tabs() do for_leaves(tab.root, proc(n: ^Node, data: rawptr) {if n.unread != 0 do (^int)(data)^ += 1}, &c)
	return c
}

notice_label :: proc(n: Notice) -> string {
	m := int((app.now - n.at) / 60)
	return fmt.tprintf("通知 %s: %s", "たった今" if m < 1 else fmt.tprintf("%d 分前", m) if m < 60 else fmt.tprintf("%d 時間前", m / 60), n.text)
}

// ---------- a git worktree for a new agent ----------

// Opens a tab that creates branch `name` in ../<repo>-worktrees/<name> and starts the agent there. The command
// is typed into a normal shell, so what git does (or refuses to do) is on the screen, and the shell stays.
worktree_open :: proc(name: string, agent := "") -> (^Term, string) {
	dir := shell_cwd(focused())
	root := dir
	for root != "" && !os.exists(fmt.tprintf("%s/.git", root)) {
		i := strings.last_index_byte(root, '/')
		root = root[:max(i, 0)]
	}
	if root == "" do return nil, "ここは git のリポジトリではありません"
	b := strings.builder_make(context.temp_allocator)
	for r in strings.trim_space(name) {
		switch r {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '.', '_', '/', '-': strings.write_rune(&b, r)
		case: strings.write_rune(&b, '-')
		}
	}
	branch := strings.trim(strings.to_string(b), "-./")
	if branch == "" || strings.contains(branch, "..") do return nil, "ブランチの名前に使えるのは英数字と . _ - / です"
	cmd := agent if agent != "" else worktree_agent()
	if cmd == "" do return nil, "AI エージェントが見つかりません（設定の agent-worktree-command で指定できます）"
	t := new_term(root)
	if t == nil do return nil, "シェルを起動できませんでした"
	path := fmt.tprintf("%s-worktrees/%s", root, branch)
	if os.exists(path) do pty_write(t, transmute([]u8)fmt.tprintf("cd %s" + THEN + "%s\r", shell_quote(path), cmd)) // made earlier
	else do pty_write(t, transmute([]u8)fmt.tprintf("git worktree add -b %s %s" + THEN + "cd %s" + THEN + "%s\r", shell_quote(branch), shell_quote(path), shell_quote(path), cmd))
	add_tab(t)
	return t, ""
}

// agent-worktree-command, or the first agent of agent-commands that is installed.
worktree_agent :: proc() -> string {
	if cfg.worktree_agent != "" do return cfg.worktree_agent
	for a in strings.split(cfg.agent_commands, ",", context.temp_allocator) do if n := strings.trim_space(a); n != "" && in_path(n) do return n
	return ""
}

// Between two commands typed into a shell: Windows PowerShell has no &&.
THEN :: "\r" when ODIN_OS == .Windows else " && "
