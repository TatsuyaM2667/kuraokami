package kuraokami

import "core:encoding/base64"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import sdl "vendor:sdl3"

// Desktop notifications with a title, buttons, updates and answers: OSC 99 (kitty). The desktop side goes
// through notify-send (libnotify 0.8 or newer waits for the click and prints it); one helper process and one
// thread live as long as their notification.

Note :: struct {
	id:             string,
	title, body:    [dynamic]u8,
	buttons:        [dynamic]u8, // separated by U+2028
	app_name, icon: string,
	focus, report:  bool, // what a click does
	close_event:    bool,
	silent:         bool,
	occasion:       u8, // 'a'lways, 'u'nfocused, 'i'nvisible
	urgency:        int,
	expire:         int, // ms; -1: up to the desktop
	command:        u8, // 0: show, 'c': close the one with this id, 'a': list the ones alive
}

MAX_LIVE_NOTES :: 32

note_free :: proc(n: ^Note) {
	delete(n.id)
	delete(n.title)
	delete(n.body)
	delete(n.buttons)
	delete(n.app_name)
	delete(n.icon)
	free(n)
}

note_command :: proc(t: ^Term, s: string) {
	i := strings.index_byte(s, ';')
	if i < 0 do return
	meta, payload := s[:i], s[i + 1:]
	id, kind := "", "title"
	done, encoded := true, false
	text :: proc(s: string) -> string {
		raw, err := base64.decode(s, allocator = context.temp_allocator)
		return string(raw) if err == nil else ""
	}
	m := meta
	for f in strings.split_iterator(&m, ":") do if len(f) >= 2 && f[1] == '=' {
		switch f[0] {
		case 'i': id = safe_id(f[2:])
		case 'p': kind = f[2:]
		case 'd': done = f[2:] != "0"
		case 'e': encoded = f[2:] == "1"
		}
	}
	command := u8(0)
	switch kind {
	case "?":
		can := "a=focus,report:c=1:o=always,unfocused,invisible:p=title,body,close,?,alive,buttons:s=system,silent:u=0,1,2:w=1"
		when !NOTES_INTERACTIVE do can = "o=always,unfocused,invisible:p=title,body,?"
		reply(t, fmt.tprintf("\x1b]99;i=%s:p=?;%s\x1b\\", id if id != "" else "0", can))
		return
	case "close":
		if id == "" do return
		command = 'c'
	case "alive":
		command = 'a'
	case "title", "body", "buttons":
	case:
		payload = "" // unknown payloads (icons) are dropped, the rest of the notification still counts
		kind = ""
	}
	n: ^Note
	if command == 0 do for p, k in t.note_parts do if p.id == id {n = p; unordered_remove(&t.note_parts, k); break}
	if n == nil {
		n = new(Note)
		n.id = strings.clone(id)
		n.focus, n.occasion, n.urgency, n.expire, n.command = true, 'a', 1, -1, command
	}
	for f in strings.split_iterator(&meta, ":") do if len(f) >= 2 && f[1] == '=' {
		v := f[2:]
		switch f[0] {
		case 'a':
			for a in strings.split_iterator(&v, ",") do switch a {
			case "focus": n.focus = true
			case "-focus": n.focus = false
			case "report": n.report = true
			case "-report": n.report = false
			}
		case 'c': n.close_event = v == "1"
		case 'f': delete(n.app_name); n.app_name = plain_line(text(v), 64)
		case 'n': if n.icon == "" do n.icon = plain_line(text(v), 128)
		case 's': n.silent = text(v) == "silent"
		case 'o': if v != "" do n.occasion = v[0]
		case 'u': n.urgency, _ = strconv.parse_int(v, 10)
		case 'w': if ms, ok := strconv.parse_int(v, 10); ok do n.expire = max(ms, -1)
		}
	}
	if encoded do payload = text(payload)
	switch kind {
	case "title": if len(n.title) < 1024 do append(&n.title, payload)
	case "body": if len(n.body) < 8192 do append(&n.body, payload)
	case "buttons": if len(n.buttons) < 1024 do append(&n.buttons, payload)
	}
	if !done && command == 0 {
		if len(t.note_parts) >= 8 {note_free(t.note_parts[0]); ordered_remove(&t.note_parts, 0)}
		append(&t.note_parts, n)
		return
	}
	if (command == 0 && len(n.title) == 0 && len(n.body) == 0) || len(t.notes) >= 16 {note_free(n); return}
	append(&t.notes, n)
	if command == 0 do agent_attention(t)
}

// One line without control characters.
plain_line :: proc(s: string, limit: int, allocator := context.allocator) -> string {
	b := strings.builder_make(context.temp_allocator)
	for r in clip_bytes(s, limit) do strings.write_rune(&b, r if r >= ' ' && r != 0x7f else ' ')
	return strings.clone(strings.trim_space(strings.to_string(b)), allocator)
}

// ---------- on the desktop ----------

Live_Note :: struct {
	pane:                       int,
	id:                         string,
	focus, report, close_event: bool,
	args:                       []string, // for the helper; owned
	title, body:                string,
	// under notes_mu, written by the helper's thread
	os_id:                      int,
	clicked:                    int, // -1 nothing, 0 the notification, 1.. a button
	over:                       bool,
	replaced:                   bool, // a newer one took its place on the desktop
}

notes_mu: sync.Mutex
live_notes: [dynamic]^Live_Note // UI thread only; the fields above need the mutex

live_note_free :: proc(l: ^Live_Note) {
	for a in l.args do delete(a)
	delete(l.args)
	delete(l.id)
	delete(l.title)
	delete(l.body)
	free(l)
}

// UI thread: a request from the program in pane `n`.
note_serve :: proc(n: ^Node, tab: int, q: ^Note) {
	defer note_free(q)
	t := n.term
	switch q.command {
	case 'a':
		b := strings.builder_make(context.temp_allocator)
		for l in live_notes do if l.pane == t.pane_id && l.id != "" && !l.replaced do fmt.sbprintf(&b, "%s%s", "," if strings.builder_len(b) > 0 else "", l.id)
		pty_write(t, transmute([]u8)fmt.tprintf("\x1b]99;i=%s:p=alive;%s\x1b\\", q.id if q.id != "" else "0", strings.to_string(b)))
		return
	case 'c':
		for l in live_notes do if l.pane == t.pane_id && l.id == q.id {
			sync.mutex_lock(&notes_mu)
			os_id := l.os_id
			sync.mutex_unlock(&notes_mu)
			if os_id > 0 do note_close(os_id)
		}
		return
	}
	title, body := string(q.title[:]), string(q.body[:])
	if title == "" do title, body = body, ""
	title = plain_line(title, 1024, context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	for r in clip_bytes(body, 8192) do if r == '\n' || (r >= ' ' && r != 0x7f) do strings.write_rune(&b, r)
	body = strings.to_string(b)
	watched := tab == app.cur && n == current_tab().focus && sdl.GetKeyboardFocus() == app.window
	if !watched do notice_add(n, fmt.tprintf("%s%s%s", title, ": " if body != "" else "", body))
	if (q.occasion == 'u' && watched) || (q.occasion == 'i' && !t.unseen) do return
	// A burst is fine (progress updates), a flood is not: five at once, then one a second.
	app.note_budget = min(5, app.note_budget + app.now - app.note_time)
	app.note_time = app.now
	if app.note_budget < 1 || len(live_notes) >= MAX_LIVE_NOTES do return
	app.note_budget -= 1
	when !NOTES_INTERACTIVE {
		notify(title, body)
	} else {
		args := make([dynamic]string)
		put :: proc(args: ^[dynamic]string, s: string) {append(args, strings.clone(s))}
		put(&args, "notify-send")
		put(&args, "--print-id")
		put(&args, "--wait")
		put(&args, fmt.tprintf("--app-name=%s", q.app_name if q.app_name != "" else "kuraokami"))
		put(&args, fmt.tprintf("--urgency=%s", "low" if q.urgency == 0 else "critical" if q.urgency == 2 else "normal"))
		if q.expire >= 0 do put(&args, fmt.tprintf("--expire-time=%d", q.expire))
		icon := q.icon if q.icon != "" else q.app_name
		switch icon {
		case "": icon = "kuraokami"
		case "error": icon = "dialog-error"
		case "warn", "warning": icon = "dialog-warning"
		case "info": icon = "dialog-information"
		case "question": icon = "dialog-question"
		case "help": icon = "help-browser"
		case "file-manager": icon = "system-file-manager"
		case "system-monitor": icon = "utilities-system-monitor"
		case "text-editor": icon = "accessories-text-editor"
		}
		if strings.contains_rune(icon, '/') do icon = "kuraokami" // a name, never a file of this computer
		put(&args, fmt.tprintf("--icon=%s", icon))
		if q.silent do put(&args, "--hint=boolean:suppress-sound:true")
		if q.focus || q.report do put(&args, "--action=default=開く")
		rest, k := string(q.buttons[:]), 0
		for label in strings.split_iterator(&rest, "\u2028") {
			k += 1
			if k <= 8 && label != "" do put(&args, fmt.tprintf("--action=b%d=%s", k, plain_line(label, 80, context.temp_allocator)))
		}
		if q.id != "" do for l in live_notes do if l.pane == t.pane_id && l.id == q.id {
			sync.mutex_lock(&notes_mu)
			// shortcut: an update sent before the desktop answered the first one shows as a second notification.
			if l.os_id > 0 {
				put(&args, fmt.tprintf("--replace-id=%d", l.os_id))
				l.replaced = true
			}
			sync.mutex_unlock(&notes_mu)
		}
		put(&args, "--")
		put(&args, title)
		put(&args, notify_markup_escape(body))
		l := new(Live_Note)
		l^ = {pane = t.pane_id, id = strings.clone(q.id), focus = q.focus, report = q.report, close_event = q.close_event, args = args[:], title = strings.clone(title), body = strings.clone(body), clicked = -1}
		append(&live_notes, l)
		thread.create_and_start_with_poly_data(l, proc(l: ^Live_Note) {
			run_lines(l.args, l, proc(data: rawptr, line: string) {
				l := (^Live_Note)(data)
				sync.mutex_lock(&notes_mu)
				defer sync.mutex_unlock(&notes_mu)
				if v, ok := strconv.parse_int(line, 10); ok && l.os_id == 0 do l.os_id = v
				else if line == "default" do l.clicked = 0
				else if len(line) > 1 && line[0] == 'b' do l.clicked, _ = strconv.parse_int(line[1:], 10)
			})
			free_all(context.temp_allocator)
			sync.mutex_lock(&notes_mu)
			l.over = true // freed by the UI thread from here on
			sync.mutex_unlock(&notes_mu)
			push_wake()
		}, self_cleanup = true)
	}
}

// UI thread: clicks and closed notifications.
notes_tick :: proc() {
	for i := len(live_notes) - 1; i >= 0; i -= 1 {
		l := live_notes[i]
		sync.mutex_lock(&notes_mu)
		over, clicked, os_id, replaced := l.over, l.clicked, l.os_id, l.replaced
		sync.mutex_unlock(&notes_mu)
		if !over do continue
		unordered_remove(&live_notes, i)
		defer live_note_free(l)
		if os_id == 0 do notify(l.title, l.body) // an old notify-send without --wait: at least show it
		n, tab := find_pane(l.pane)
		if n == nil || replaced do continue
		id := l.id if l.id != "" else "0"
		if clicked >= 0 {
			if l.focus {
				if app.quick_hidden do quick_show()
				_ = sdl.RaiseWindow(app.window)
				focus_pane(tab, n)
			}
			if l.report do pty_write(n.term, transmute([]u8)fmt.tprintf("\x1b]99;i=%s;%s\x1b\\", id, fmt.tprint(clicked) if clicked > 0 else ""))
		}
		if l.close_event && os_id > 0 do pty_write(n.term, transmute([]u8)fmt.tprintf("\x1b]99;i=%s:p=close;\x1b\\", id))
	}
}

// UI thread, on every wake: everything the parsers left for it.
requests_tick :: proc() {
	notes_tick()
	for tab, ti in app.tabs {
		leaves := make([dynamic]^Node, context.temp_allocator)
		collect_leaves(tab.root, &leaves)
		for n in leaves {
			t := n.term
			sync.mutex_lock(&t.mu)
			clips, notes := t.clip_reqs, t.notes
			t.clip_reqs, t.notes = {}, {}
			sync.mutex_unlock(&t.mu)
			for r in clips do clip_serve(t, r)
			for q in notes do note_serve(n, ti, q)
			delete(clips)
			delete(notes)
		}
	}
}
