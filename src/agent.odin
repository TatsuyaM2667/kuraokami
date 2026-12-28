package kuraokami

// AI coding agents (Claude Code, opencode, Antigravity, Codex, Gemini, aider, ...) as first-class
// citizens: kuraokami tracks what each agent is doing, shows it in a sidebar and on the tabs,
// notifies when one needs you, and lets agents drive kuraokami through `kuraokami ctl`.
//
// How the state is known (no agent cooperation needed, but used when available):
//   started / finished   shell integration: OSC 133 C/D, command line from the title (OSC 2)
//   working              output arrived within the last AGENT_QUIET seconds
//   blocked              bell / OSC 9 / OSC 777 notification, or a question on screen ("(y/n)", "Do you want")
//   idle                 quiet and not asking: waiting for your next instruction
//   explicit             OSC 7700 ; working|blocked|idle|done|clear [; detail]  (e.g. from agent hooks)

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "core:path/filepath"
import sdl "vendor:sdl3"

Agent_State :: enum u8 {None, Working, Blocked, Idle, Done}

AGENT_STATE_NAMES := [Agent_State]string{.None = "none", .Working = "working", .Blocked = "blocked", .Idle = "idle", .Done = "done"}
AGENT_STATE_LABELS := [Agent_State]string{.None = "", .Working = "作業中", .Blocked = "入力待ち", .Idle = "待機中", .Done = "終了"}

AGENT_QUIET :: 1.5 // seconds without output before a running agent counts as idle

Agent :: struct {
	name:        string, // detected command, or "agent" when only OSC 7700 told us
	detail:      string, // optional message from OSC 7700
	explicit:    Agent_State,
	attention:   bool, // bell / notification since the user last typed here
	done:        bool,
	started:     time.Tick,
	last_output: time.Tick,
	// UI-thread bookkeeping
	shown:       Agent_State,
	work_since:  f64,
}

// ---------- detection (called by the parser on the PTY reader thread, with t.mu held) ----------

// "claude", "npx @anthropic-ai/claude-code", "FOO=1 opencode run", "cd app && claude" -> agent name, or "".
agent_name_of :: proc(cmdline: string) -> string {
	// Each command of a list or pipeline counts by its own first word.
	seps := [?]string{"&&", "||", ";", "|", "&"}
	segs, _ := strings.split_multi(cmdline, seps[:], context.temp_allocator)
	if len(segs) > 1 {
		for s in segs do if n := agent_name_of(s); n != "" do return n
		return ""
	}
	wrappers := [?]string{"npx", "bunx", "pnpx", "pnpm", "yarn", "uvx", "env", "nice", "time", "command", "exec", "nohup", "dlx"}
	for w in strings.fields(cmdline, context.temp_allocator) {
		if strings.contains_rune(w, '=') || strings.has_prefix(w, "-") do continue
		lw := strings.to_lower(w, context.temp_allocator)
		skip := false
		for x in wrappers do if lw == x {skip = true; break}
		if skip do continue
		base := filepath.base(lw)
		if strings.contains(base, "claude-code") do return "claude"
		for name in strings.split(cfg.agent_commands, ",", context.temp_allocator) {
			n := strings.trim_space(name)
			if n != "" && base == n do return n
		}
		return ""
	}
	return ""
}

agent_reset :: proc(t: ^Term) {
	delete(t.agent.name)
	delete(t.agent.detail)
	t.agent = {}
}

agent_on_command_start :: proc(t: ^Term) {
	if t.agent.name != "" && t.agent.done do agent_reset(t) // a new command after the agent exited
}

agent_on_title :: proc(t: ^Term) {
	if !t.cmd_running || t.agent.name != "" do return
	if n := agent_name_of(t.title); n != "" {
		now := time.tick_now()
		t.agent = {name = strings.clone(n), started = now, last_output = now}
	}
}

agent_on_command_end :: proc(t: ^Term) {
	if t.agent.name == "" do return
	t.agent.done = true
	t.agent.explicit = .None
	t.agent.attention = false
}

agent_attention :: proc(t: ^Term) {
	if t.agent.name != "" && !t.agent.done do t.agent.attention = true
}

agent_explicit :: proc(t: ^Term, rest: string) {
	state, detail := rest, ""
	if i := strings.index_byte(rest, ';'); i >= 0 do state, detail = rest[:i], rest[i + 1:]
	if state == "clear" {agent_reset(t); return}
	s: Agent_State
	switch state {
	case "working": s = .Working
	case "blocked": s = .Blocked
	case "idle": s = .Idle
	case "done": s = .Done
	case: return
	}
	if t.agent.name == "" {
		now := time.tick_now()
		t.agent = {name = strings.clone("agent"), started = now, last_output = now}
	}
	t.agent.explicit = s
	delete(t.agent.detail)
	t.agent.detail = strings.clone(detail[:min(len(detail), 200)])
}

// The user typed into this pane: whatever it was asking for has been answered.
agent_user_input :: proc(t: ^Term) {
	sync.mutex_lock(&t.mu)
	t.agent.attention = false
	if t.agent.explicit == .Blocked do t.agent.explicit = .None
	sync.mutex_unlock(&t.mu)
}

// Phrases agents print when they wait for a yes/no or a choice.
ASK_PATTERNS := [?]string{"do you want", "(y/n)", "[y/n]", "y/n)", "[y/n]?", "allow ", "approve", "permission", "許可", "continue?", "press enter", "enter to confirm", "trust this folder", "❯ 1."}

screen_asks_user :: proc(t: ^Term) -> bool {
	b := strings.builder_make(context.temp_allocator)
	// The agent's latest output is around the cursor (the rest of the screen may be blank or stale).
	for y in max(0, t.cy - 12) ..< min(t.rows, t.cy + 2) {
		for c in row(t, y) {
			if c.wide == 2 do continue
			buf: [4]u8
			strings.write_string(&b, cell_text(t, c.ch, &buf) if c.ch != 0 else " ")
		}
		strings.write_byte(&b, '\n')
	}
	text := strings.to_lower(strings.to_string(b), context.temp_allocator)
	for p in ASK_PATTERNS do if strings.contains(text, p) do return true
	return false
}

// Caller holds t.mu.
agent_state :: proc(t: ^Term) -> Agent_State {
	a := &t.agent
	if a.name == "" do return .None
	if a.done do return .Done
	if a.explicit != .None do return a.explicit
	if a.attention do return .Blocked
	if time.duration_seconds(time.tick_since(a.last_output)) < AGENT_QUIET do return .Working
	if screen_asks_user(t) do return .Blocked
	return .Idle
}

// ---------- UI thread ----------

Agent_Row :: struct {
	tab:     int,
	node:    ^Node,
	state:   Agent_State,
	name:    string,
	folder:  string,
	detail:  string,
	elapsed: f64,
	progress: Progress,
}

agent_color :: proc(s: Agent_State) -> u32 {
	switch s {
	case .Working: return cfg.palette[4]
	case .Blocked: return cfg.palette[3]
	case .Done: return cfg.palette[2]
	case .Idle, .None:
	}
	return mix(cfg.fg, cfg.bg, 0.45)
}

collect_agents :: proc() -> []Agent_Row {
	Ctx :: struct {rows: ^[dynamic]Agent_Row, tab: int}
	rows := make([dynamic]Agent_Row, context.temp_allocator)
	for tab, ti in all_tabs() {
		ctx := Ctx{&rows, ti}
		for_leaves(tab.root, proc(n: ^Node, data: rawptr) {
			ctx := (^Ctx)(data)
			t := n.term
			sync.mutex_lock(&t.mu)
			defer sync.mutex_unlock(&t.mu)
			if t.agent.name == "" do return
			r := Agent_Row{tab = ctx.tab, node = n, state = agent_state(t), name = strings.clone(t.agent.name, context.temp_allocator)}
			r.detail = strings.clone(t.agent.detail, context.temp_allocator)
			r.folder = filepath.base(strings.clone(t.cwd, context.temp_allocator)) if t.cwd != "" else ""
			r.progress = t.progress
			r.elapsed = time.duration_seconds(time.tick_since(t.agent.started))
			append(ctx.rows, r)
		}, &ctx)
	}
	return rows[:]
}

agent_sidebar_visible :: proc() -> bool {
	if !app.agents_on do return false
	return cfg.agent_sidebar == "always" || app.agent_count > 0
}

sidebar_folded :: proc() -> bool {return app.agents_collapsed || panel_folds_sidebar()}

agent_sidebar_w :: proc() -> int {
	if !agent_sidebar_visible() do return 0
	return SIDEBAR_RAIL_CELLS * fonts.cell_w if sidebar_folded() else 30 * fonts.cell_w
}

// Per frame/wake: update states, tab dots, sidebar visibility and notifications.
// Returns ms until the next re-check (idle detection needs time to pass), or -1.
agent_tick :: proc() -> i32 {
	rows := collect_agents()
	for tab in all_tabs() do tab.agent_state = .None
	urgency := [Agent_State]int{.None = 0, .Done = 1, .Idle = 2, .Working = 3, .Blocked = 4}
	active := 0
	working := false
	focused_win := sdl.GetKeyboardFocus() == app.window
	for r in rows {
		tab := host_tab(all_tabs()[r.tab])
		if urgency[r.state] > urgency[tab.agent_state] {
			tab.agent_state = r.state
			tab.agent_kind, tab.agent_initial = agent_kind(r.name)
		}
		if r.state != .Done do active += 1
		t := r.node.term
		prev := t.agent.shown
		if prev == r.state do continue
		t.agent.shown = r.state
		app.redraw = true
		if kind, _ := agent_kind(r.name); prev == .None && kind in SPLASH_KINDS && cfg.agent_splash && cfg.animation {
			r.node.splash, r.node.splash_kind = app.now, kind
		}
		if r.state == .Blocked do r.node.splash = 0 // never cover a question
		if r.state == .Working do t.agent.work_since = app.now
		seen := focused_win && on_screen(r.tab)
		watched := seen && current_tab().focus == r.node
		if r.state == .Blocked && !watched do notice_add(r.node, fmt.tprintf("%s が入力を待っています（%s）", r.name, r.folder))
		if prev == .Working && r.state == .Idle && !watched && app.now - t.agent.work_since >= 8 do notice_add(r.node, fmt.tprintf("%s の応答が終わりました（%s）", r.name, r.folder))
		// Same limit as other notifications: a program flipping OSC 7700 states must not spam the desktop.
		if seen || !cfg.agent_notify || app.now - app.last_notify < 1 do continue
		loc := r.detail if r.detail != "" else r.folder
		if r.state == .Blocked {
			notify(fmt.tprintf("%s: 入力を待っています", r.name), fmt.tprintf("%s · %s", tab_label(r.tab), loc))
			app.last_notify = app.now
		} else if prev == .Working && r.state == .Idle && app.now - t.agent.work_since >= 8 {
			notify(fmt.tprintf("%s: 応答が終わりました", r.name), fmt.tprintf("%s · %s", tab_label(r.tab), loc))
			app.last_notify = app.now
		}
	}
	for r in rows do if r.state == .Working {working = true; break}
	if len(rows) != app.agent_count {
		was := agent_sidebar_visible()
		app.agent_count = len(rows)
		if agent_sidebar_visible() != was do layout()
		app.redraw = true
	}
	if focused_win && len(app.tabs) > 0 do current_tab().focus.unread = 0 // looking at it
	pane_info_tick()
	agent_panel_tick()
	ctl_check_waits(rows)
	if cp.loading do return 1
	if len(cp.typing) > 0 do return 20
	// A working agent animates its tab icon (an orbiting dot): two steps a second, not every frame.
	live := cp.term != nil && cp.term.agent.shown == .Working // the panel follows its numbers
	if working && tabbar_visible() {app.redraw = true; return 250 if live else 500}
	if live do return 250
	for w in app.ctl_waits do if w.deadline != 0 do return 1000
	return 1000 if active > 0 else -1
}

// Firefox-style vertical bar: expanded (name, state, folder, time) or collapsed to an icon rail
// (state-colored initial per agent, details in a hover tooltip). The ‹ / › button at the top toggles.
SIDEBAR_RAIL_CELLS :: 4

agent_sidebar_header_h :: proc() -> f32 {return f32(fonts.ui_h) + 20}

draw_agent_sidebar :: proc(w, h: int) {
	folded := sidebar_folded()
	sw := f32(agent_sidebar_w())
	if sw <= 0 do return
	top := f32(app.tabbar_h)
	cw := f32(fonts.cell_w)
	uh := f32(fonts.ui_h)
	alpha :: proc(c: u32, a: f32) -> [4]u8 {return rgba(c, u8(clamp(a, 0, 1) * 255))}
	quad(&ren.ov, 0, top, sw, f32(h), shade(0.22))
	quad(&ren.ov, sw - 1, top, sw, f32(h), alpha(cfg.fg, 0.08))
	rows := collect_agents()
	mx, my := app.mouse_px.x, app.mouse_px.y
	// Header: title + collapse button (expanded), or just the expand button (collapsed).
	hh := agent_sidebar_header_h()
	btn := "›" if folded else "‹"
	bw := ui_text_width(btn)
	bx := (sw - bw) / 2 if folded else sw - cw - bw
	on_btn := mx < sw && my >= top && my < top + hh && (folded || mx >= bx - cw)
	if on_btn do rounded_rect(&ren.ov, bx - cw * 0.6, top + 6, bx + bw + cw * 0.6, top + hh - 4, 6, alpha(cfg.fg, 0.12))
	draw_ui_text(&ren.ov, bx, top + 10, btn, alpha(cfg.fg, 0.9 if on_btn else 0.55))
	if !folded {
		tx := draw_ui_text(&ren.ov, cw, top + 10, fmt.tprintf("エージェント  %d", len(rows)), alpha(cfg.fg, 0.6))
		if u := unread_count(); u > 0 do draw_ui_text(&ren.ov, cw * 2 + tx, top + 10, fmt.tprintf("未読 %d", u), alpha(cfg.palette[3], 0.95))
	}
	y := top + hh
	clear(&app.agent_hits)
	if len(rows) == 0 {
		if !folded {
			draw_ui_text(&ren.ov, cw, y, "実行中のエージェントはありません", alpha(cfg.fg, 0.4))
			draw_ports(sw, y + uh * 2, f32(h))
		}
		return
	}
	tip: Maybe(Agent_Row)
	tip_y: f32
	row_h := uh * 2 + 14 if !folded else uh * 1.6 + 10
	base_h := row_h
	for r in rows {
		extra := "" // git branch and listening ports: one more line, only when there is something to say
		if !folded {
			extra = ports_label(r.node.ports)
			if r.node.branch != "" do extra = fmt.tprintf("%s%s%s", r.node.branch, "  " if extra != "" else "", extra)
			if r.node.place.kind != .Here do extra = fmt.tprintf("%s%s%s", place_text(&r.node.place), "  " if extra != "" else "", extra)
		}
		row_h := base_h + (uh + 2 if extra != "" else 0) + (6 if r.progress.state != .None && !folded else 0)
		if y + row_h > f32(h) do break
		current := current_tab().focus == r.node
		hover := mx < sw && my >= y && my < y + row_h
		if current || hover do rounded_rect(&ren.ov, 6, y, sw - 8, y + row_h - 4, 8, alpha(cfg.fg, 0.12 if current else 0.07))
		dot := agent_color(r.state)
		da := f32(1)
		if r.state == .Working do da = 0.55 + 0.45 * f32(int(app.now) % 2) // pulses once a second
		if folded {
			// Icon: the agent's mark on a faint state-colored disc, with the state badge.
			cr := uh * 0.62
			cx, cy := sw / 2 - 1, y + (row_h - 4) / 2
			rounded_rect(&ren.ov, cx - cr, cy - cr, cx + cr, cy + cr, cr, alpha(dot, 0.22 * da))
			kind, initial := agent_kind(r.name)
			draw_agent_mark(&ren.ov, kind, initial, {cx, cy}, cr * 0.62, 1)
			draw_agent_badge(&ren.ov, r.state, {cx, cy}, cr * 0.62)
			if hover {tip = r; tip_y = cy}
		} else {
			dr := uh * 0.22
			dx, dy := cw * 1.1, y + 7 + uh / 2
			rounded_rect(&ren.ov, dx - dr, dy - dr, dx + dr, dy + dr, dr, alpha(dot, da))
			label := AGENT_STATE_LABELS[r.state]
			lw := ui_text_width(label)
			draw_ui_text(&ren.ov, sw - lw - cw, y + 7, label, alpha(dot, 0.95))
			draw_ui_text(&ren.ov, cw * 2, y + 7, ui_truncate(r.name, sw - cw * 3 - lw - cw), alpha(cfg.fg, 0.95))
			draw_ui_text(&ren.ov, cw * 2, y + 9 + uh, ui_truncate(agent_row_sub(r), sw - cw * 3), alpha(cfg.fg, 0.5))
			if extra != "" do draw_ui_text(&ren.ov, cw * 2, y + 11 + uh * 2, ui_truncate(extra, sw - cw * 3), alpha(cfg.palette[6], 0.85))
			if r.node.unread != 0 do rounded_rect(&ren.ov, 6, y + 6, 9, y + row_h - 10, 1.5, alpha(cfg.palette[3], 0.95))
			draw_progress(&ren.ov, cw * 2, y + row_h - 8, sw - cw, y + row_h - 5, r.progress)
		}
		append(&app.agent_hits, Agent_Hit{y, y + row_h, r.tab, r.node})
		y += row_h
	}
	if !folded do draw_ports(sw, y + 8, f32(h))
	// Collapsed: hovering an icon shows what it is, like a tooltip next to the rail.
	if r, ok := tip.?; ok {
		text := fmt.tprintf("%s · %s · %s", r.name, AGENT_STATE_LABELS[r.state], agent_row_sub(r))
		tw := ui_text_width(text)
		x0, y0 := sw + 6, tip_y - uh / 2 - 6
		rounded_rect(&ren.ov, x0, y0, x0 + tw + cw * 1.6, y0 + uh + 12, 6, alpha(mix(cfg.bg, cfg.fg, 0.12), 0.97))
		draw_ui_text(&ren.ov, x0 + cw * 0.8, y0 + 6, text, alpha(cfg.fg, 0.95))
	}
}

// Other panes that listen on a port (a dev server in the next tab). Click: go there.
draw_ports :: proc(sw, y0, h: f32) {
	y, uh, cw := y0, f32(fonts.ui_h), f32(fonts.cell_w)
	first := true
	for tab, ti in all_tabs() {
		leaves := make([dynamic]^Node, context.temp_allocator)
		collect_leaves(tab.root, &leaves)
		for n in leaves {
			if (n.ports[0] == 0 && n.place.kind == .Here) || n.term.agent.shown != .None || y + uh * 2 + 8 > h do continue
			if first {
				draw_ui_text(&ren.ov, cw, y, "ポートと接続先", fade(cfg.fg, 0.6))
				y += uh + 8
				first = false
			}
			if app.mouse_px.x < sw && app.mouse_px.y >= y && app.mouse_px.y < y + uh + 8 do rounded_rect(&ren.ov, 6, y, sw - 8, y + uh + 6, 6, fade(cfg.fg, 0.07))
			p := ports_label(n.ports)
			pw := ui_text_width(p)
			if n.place.kind != .Here && p == "" do pw = min(ui_text_width(place_text(&n.place)) + cw, sw * 0.45)
			if n.place.kind != .Here && p == "" do draw_place(&ren.ov, sw - pw - cw, y + 3, &n.place, pw)
			else do draw_ui_text(&ren.ov, sw - pw - cw, y + 3, p, fade(cfg.palette[6], 0.95))
			draw_ui_text(&ren.ov, cw * 2, y + 3, ui_truncate(fmt.tprintf("%s · %s", tab_label(ti), tab_title(tab)), sw - cw * 4 - pw), fade(cfg.fg, 0.8))
			append(&app.agent_hits, Agent_Hit{y, y + uh + 8, ti, n})
			y += uh + 8
		}
	}
}

agent_row_sub :: proc(r: Agent_Row) -> string {
	mins := int(r.elapsed / 60)
	age := fmt.tprintf("%d分", mins) if mins > 0 else fmt.tprintf("%d秒", int(r.elapsed))
	loc := r.detail if r.detail != "" else r.folder
	if loc == "" do return fmt.tprintf("%s · %s", tab_label(r.tab), age)
	return fmt.tprintf("%s · %s · %s", tab_label(r.tab), loc, age)
}

Agent_Hit :: struct {
	y0, y1: f32,
	tab:    int,
	node:   ^Node,
}

// Click in the sidebar: the header toggles collapsed/expanded, a row jumps to that agent's pane.
agent_sidebar_click :: proc(px, py: int) -> bool {
	if f32(px) >= f32(agent_sidebar_w()) || py < app.tabbar_h do return false
	if f32(py) < f32(app.tabbar_h) + agent_sidebar_header_h() {
		app.agents_collapsed = !app.agents_collapsed
		layout()
		return true
	}
	for hit in app.agent_hits {
		if f32(py) >= hit.y0 && f32(py) < hit.y1 && hit.tab < len(all_tabs()) && contains_leaf(all_tabs()[hit.tab].root, hit.node) {
			focus_pane(hit.tab, hit.node)
			break
		}
	}
	return true
}

focus_pane :: proc(tab: int, n: ^Node) {
	to := host_tab(all_tabs()[tab])
	if to == app.dock do app.dock_on = true
	else do for t, i in app.tabs do if t == to do switch_tab(i)
	focus_node(n)
	layout() // a zoomed pane only stays zoomed while it has the focus
}

// ---------- control API: `kuraokami ctl ...` over $KURAOKAMI_SOCKET ----------

Ctl_Req :: struct {
	fd:   i32,
	args: []string, // parts of data
	data: string,
}

Ctl_Wait :: struct {
	fd:       i32,
	pane:     int,
	want:     Agent_State,
	run:      bool, // `run`: until the pane is over
	deadline: f64, // 0: none
}

ctl_mu: sync.Mutex
ctl_queue: [dynamic]Ctl_Req

// Called on the socket thread: hand the request to the UI thread.
ctl_enqueue :: proc(fd: i32, payload: []u8) {
	data := strings.clone(string(payload)) // the caller frees its own at once
	sync.mutex_lock(&ctl_mu)
	append(&ctl_queue, Ctl_Req{fd, strings.split(data, "\x00"), data})
	sync.mutex_unlock(&ctl_mu)
	push_wake()
}

find_pane :: proc(id: int) -> (^Node, int) {
	Find :: struct {id: int, n: ^Node}
	for tab, ti in all_tabs() {
		f := Find{id, nil}
		for_leaves(tab.root, proc(n: ^Node, data: rawptr) {
			f := (^Find)(data)
			if n.term.pane_id == f.id do f.n = n
		}, &f)
		if f.n != nil do return f.n, ti
	}
	return nil, -1
}

pane_text :: proc(t: ^Term, lines: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	sync.mutex_lock(&t.mu)
	defer sync.mutex_unlock(&t.mu)
	r := screen(t)
	end := r.count - t.rows + t.cy + 1 // up to the cursor line: below it is blank screen
	for i in max(0, end - lines) ..< end {
		line := strings.builder_make(context.temp_allocator)
		for c in ring_line(r, i) {
			if c.wide == 2 do continue
			buf: [4]u8
			strings.write_string(&line, cell_text(t, c.ch, &buf) if c.ch != 0 else " ")
		}
		strings.write_string(&b, strings.trim_right(strings.to_string(line), " "))
		strings.write_byte(&b, '\n')
	}
	return fmt.tprintf("%s\n", strings.trim_right(strings.to_string(b), "\n"))
}

ctl_process :: proc() {
	sync.mutex_lock(&ctl_mu)
	reqs := ctl_queue
	ctl_queue = {}
	sync.mutex_unlock(&ctl_mu)
	defer {for r in reqs {delete(r.args); delete(r.data)}; delete(reqs)}
	for r in reqs {
		reply, keep := ctl_handle(r)
		if keep do continue // `wait`: answered later by ctl_check_waits
		ctl_reply(r.fd, reply)
	}
}

// The client may be slow to read, or stopped: a long answer is written by a thread of its own.
ctl_reply :: proc(fd: i32, s: string) {
	if len(s) <= 1 << 14 {ctl_write(fd, s); ctl_close(fd); return} // fits in the socket's buffer
	thread.create_and_start_with_poly_data2(fd, strings.clone(s), proc(fd: i32, s: string) {
		ctl_write(fd, s)
		ctl_close(fd)
		delete(s)
	}, self_cleanup = true)
}

USAGE_CTL :: `usage: kuraokami ctl <command>
  list                       panes: id, tab, agent state, agent, cwd, title
  state <id>                 agent state of a pane (none|working|blocked|idle|done)
  read <id> [lines]          last lines of a pane's screen (default 40)
  send <id> <text>           type text into a pane
  submit <id> <text>         paste text and press Enter
  output <id>                output of the last command in a pane (needs shell integration)
  worktree <branch> [agent]  new tab with a git worktree on a new branch and an agent in it; prints its id
  run [--right|--down|--tab] [--timeout=secs] <command...>
                             run a command in a new pane, wait for its end, print what it printed and
                             leave with its exit code (124: timeout, 125: it could not run or was closed)
  new-tab [command...]       open a tab (optionally running a command); prints its id
  focus <id>                 switch to a pane
  split <id> right|down [command...]   split a pane (optionally running a command); prints the new id
  dock [command...]          open the dock (optionally running a command) or show it; prints its id
  float [command...]         open the floating pane of the tab (optionally running a command) or show it; prints its id
  tile                       gather all running agents into one tab, tiled as a grid
  zoom <id>                  blow a pane up to the whole tab / back
  wait <id> <state> [secs]   block until the pane reaches a state (default 600 s)
`

ctl_handle :: proc(r: Ctl_Req) -> (string, bool) {
	a := r.args
	if len(a) == 0 || a[0] == "" || a[0] == "help" do return USAGE_CTL, false
	pane :: proc(a: []string) -> (^Node, int, string) {
		if len(a) < 2 do return nil, -1, "error: pane id required\n"
		id, ok := strconv.parse_int(a[1])
		if !ok do return nil, -1, "error: bad pane id\n"
		n, tab := find_pane(id)
		if n == nil do return nil, -1, "error: no such pane\n"
		return n, tab, ""
	}
	switch a[0] {
	case "list":
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "id\ttab\tstate\tagent\tcwd\ttitle\n")
		Ctx :: struct {b: ^strings.Builder, tab: string}
		for tab, ti in all_tabs() {
			name := fmt.tprint(ti + 1)
			if tab == app.dock do name = "dock"
			for t, k in app.tabs do if t.over == tab do name = fmt.tprintf("%d:float", k + 1)
			ctx := Ctx{&b, name}
			for_leaves(tab.root, proc(n: ^Node, data: rawptr) {
				ctx := (^Ctx)(data)
				t := n.term
				sync.mutex_lock(&t.mu)
				defer sync.mutex_unlock(&t.mu)
				fmt.sbprintf(ctx.b, "%d\t%s\t%s\t%s\t%s\t%s\n", t.pane_id, ctx.tab, AGENT_STATE_NAMES[agent_state(t)], t.agent.name, t.cwd, t.title)
			}, &ctx)
		}
		return strings.to_string(b), false
	case "state":
		n, _, err := pane(a)
		if n == nil do return err, false
		sync.mutex_lock(&n.term.mu)
		s := agent_state(n.term)
		sync.mutex_unlock(&n.term.mu)
		return fmt.tprintf("%s\n", AGENT_STATE_NAMES[s]), false
	case "read":
		n, _, err := pane(a)
		if n == nil do return err, false
		lines := 40
		if len(a) >= 3 {if v, ok := strconv.parse_int(a[2]); ok do lines = clamp(v, 1, 10000)}
		return pane_text(n.term, lines), false
	case "output":
		n, _, err := pane(a)
		if n == nil do return err, false
		t := n.term
		sync.mutex_lock(&t.mu)
		_, from, to, ok := output_before(t, max(i64))
		sync.mutex_unlock(&t.mu)
		if !ok do return "error: no command output (shell integration needed)\n", false
		return fmt.tprintf("%s\n", lines_text(t, Selection{active = true, a = {from, 0}, b = {to, i64(t.cols - 1)}, term = t})), false
	case "worktree":
		if len(a) < 2 do return "error: branch name required\n", false
		t, err := worktree_open(a[1], strings.join(a[2:], " ", context.temp_allocator))
		if t == nil do return fmt.tprintf("error: %s\n", err), false
		return fmt.tprintf("%d\n", t.pane_id), false
	case "attach": // sent by a new `kuraokami` that finds this one without a window
		if app.quick || !app.quick_hidden do return "error: this window is open\n", false
		quick_show(a[1] if len(a) > 1 else "")
		return "ok\n", false
	case "send", "submit":
		n, _, err := pane(a)
		if n == nil do return err, false
		if len(a) < 3 do return "error: text required\n", false
		text := strings.join(a[2:], " ", context.temp_allocator)
		t := n.term
		if a[0] == "submit" {
			// Paste as a paste (so multi-line text stays one message, and cannot end the paste), then press Enter.
			pty_write(t, transmute([]u8)paste_bytes(t, text))
			pty_write(t, transmute([]u8)string("\r"))
		} else do pty_write(t, transmute([]u8)text)
		agent_user_input(t)
		return "ok\n", false
	case "new-tab":
		cwd := shell_cwd(focused()) if len(app.tabs) > 0 else start_dir()
		argv: []string = a[1:] if len(a) > 1 else nil
		t := new_term(cwd, argv)
		if t == nil do return "error: could not start\n", false
		add_tab(t)
		return fmt.tprintf("%d\n", t.pane_id), false
	case "run": // pane id, directory, right|down|tab, seconds (0: no limit), PATH, command... (see ctl_client)
		if len(a) < 7 do return "error: command required\n", false
		id, _ := strconv.parse_int(a[1])
		secs, _ := strconv.parse_f64(a[4])
		from, tab := find_pane(id)
		was := current_tab().focus.term.pane_id
		argv := run_argv(a[5], a[6:])
		t: ^Term
		if from != nil && a[3] != "tab" do t = split_leaf(all_tabs()[tab], from, a[3] != "down", argv, a[2])
		else if t = new_term(a[2], argv); t != nil do add_tab(t)
		if t == nil do return "error: could not start\n", false
		sync.mutex_lock(&t.mu)
		if t.title == "" do t.title = strings.join(a[6:], " ")
		sync.mutex_unlock(&t.mu)
		if n, back := find_pane(was); n != nil do focus_pane(back, n) // whoever is typing goes on typing
		append(&app.ctl_waits, Ctl_Wait{fd = r.fd, pane = t.pane_id, run = true, deadline = app.now + secs if secs > 0 else 0})
		return "", true
	case "focus":
		n, tab, err := pane(a)
		if n == nil do return err, false
		focus_pane(tab, n)
		return "ok\n", false
	case "split":
		n, tab, err := pane(a)
		if n == nil do return err, false
		if len(a) < 3 || (a[2] != "right" && a[2] != "down") do return "error: direction must be right or down\n", false
		argv: []string = a[3:] if len(a) > 3 else nil
		t := split_leaf(all_tabs()[tab], n, a[2] == "right", argv)
		if t == nil do return "error: could not start\n", false
		return fmt.tprintf("%d\n", t.pane_id), false
	case "dock":
		if app.dock != nil && len(a) > 1 do return "error: the dock is already open\n", false
		if app.dock == nil && dock_open(a[1:] if len(a) > 1 else nil) == nil do return "error: could not start\n", false
		app.dock_on = true
		layout()
		return fmt.tprintf("%d\n", app.dock.focus.term.pane_id), false
	case "float":
		tab := front_tab()
		if tab.over != nil && len(a) > 1 do return "error: the floating pane is already open\n", false
		if tab.over == nil && float_open(a[1:] if len(a) > 1 else nil) == nil do return "error: could not start\n", false
		focus_node(tab.over.focus)
		layout()
		return fmt.tprintf("%d\n", tab.over.focus.term.pane_id), false
	case "tile":
		agents_tile()
		return "ok\n", false
	case "zoom":
		n, tab, err := pane(a)
		if n == nil do return err, false
		focus_pane(tab, n)
		toggle_zoom(all_tabs()[tab])
		return "ok\n", false
	case "wait":
		n, _, err := pane(a)
		if n == nil do return err, false
		if len(a) < 3 do return "error: state required\n", false
		want := Agent_State.None
		for s in Agent_State do if AGENT_STATE_NAMES[s] == a[2] do want = s
		if want == .None do return "error: state must be working|blocked|idle|done\n", false
		secs := 600.0
		if len(a) >= 4 {if v, ok := strconv.parse_f64(a[3]); ok do secs = clamp(v, 0, 86400)}
		append(&app.ctl_waits, Ctl_Wait{fd = r.fd, pane = n.term.pane_id, want = want, deadline = app.now + secs})
		return "", true
	}
	return fmt.tprintf("error: unknown command %q\n%s", a[0], USAGE_CTL), false
}

// A pane is about to go: answers the `run` that opened it with "exit <code>\n" and all of its text.
ctl_run_over :: proc(t: ^Term) {
	for i := len(app.ctl_waits) - 1; i >= 0; i -= 1 {
		w := app.ctl_waits[i]
		if !w.run || w.pane != t.pane_id do continue
		unordered_remove(&app.ctl_waits, i)
		sync.mutex_lock(&t.mu)
		code, ended := pty_exit_code(t)
		r := screen(t)
		last := first_abs(t) + i64(r.count - t.rows + t.cy)
		sync.mutex_unlock(&t.mu)
		if !ended {ctl_reply(w.fd, "error: pane closed\n"); continue}
		text := strings.trim_right(lines_text(t, Selection{active = true, a = {first_abs(t), 0}, b = {last, i64(t.cols - 1)}, term = t}), "\n")
		ctl_reply(w.fd, fmt.tprintf("exit %d\n%s%s", code, text, "\n" if text != "" else ""))
	}
}

ctl_check_waits :: proc(rows: []Agent_Row) {
	for i := len(app.ctl_waits) - 1; i >= 0; i -= 1 {
		w := app.ctl_waits[i]
		n, _ := find_pane(w.pane)
		state := Agent_State.None
		if n != nil do for r in rows do if r.node == n do state = r.state
		switch {
		case n == nil: ctl_reply(w.fd, "error: pane closed\n")
		case w.run:
			if w.deadline == 0 || app.now <= w.deadline do continue
			ctl_reply(w.fd, fmt.tprintf("error: timeout, pane %d is still running\n", w.pane))
		case state == w.want: ctl_reply(w.fd, fmt.tprintf("%s\n", AGENT_STATE_NAMES[state]))
		case app.now > w.deadline: ctl_reply(w.fd, fmt.tprintf("error: timeout (state %s)\n", AGENT_STATE_NAMES[state]))
		case: continue
		}
		unordered_remove(&app.ctl_waits, i)
	}
}
