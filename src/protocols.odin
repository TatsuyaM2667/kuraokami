package kuraokami

import "base:runtime"
import "core:crypto"
import "core:encoding/base64"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:time"
import "core:unicode/utf8"
import sdl "vendor:sdl3"

// Newer terminal protocols that need more than a line in the parser: extra cursors (kitty), typed clipboard
// (OSC 5522), "who is in control" contexts (OSC 3008), visibility and size reports (modes 2033, 2048) and mouse pointer shapes (OSC 22). OSC 99 is in notes.odin.

// ---------- extra cursors: CSI > SHAPE ; TYPE : COORDS ; ... SP q ----------

Cursor_Color :: struct {
	space: u8, // 0 as the main cursor, 1 reversed cell, 2 rgb, 5 palette index
	c:     u32, // cell color for 2 and 5
}

cursor_key :: #force_inline proc(x, y: int) -> u32 {return u32(y) << 16 | u32(x)}

cursors_clear :: proc(t: ^Term) {if len(t.cursors) > 0 do clear(&t.cursors)}

// `s`: the parameters without ">" and " q".
cursors_command :: proc(t: ^Term, s: string) {
	if s == "" {reply(t, "\x1b[>1;2;3;29;30;40;100;101 q"); return}
	color :: proc(c: Cursor_Color) -> string {
		switch c.space {
		case 2: return fmt.tprintf("2:%d:%d:%d", c.c >> 16 & 0xff, c.c >> 8 & 0xff, c.c & 0xff)
		case 5: return fmt.tprintf("5:%d", c.c & 0xff)
		}
		return fmt.tprint(c.space)
	}
	rest := s
	head, _ := strings.split_iterator(&rest, ";")
	what, ok := strconv.parse_int(head, 10)
	if !ok do return
	budget := 1 << 16 // cells one command may touch: overlapping rectangles must not hang the parser
	nums: [dynamic]int
	nums.allocator = context.temp_allocator
	switch what {
	case 100:
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "\x1b[>100")
		for k, shape in t.cursors do fmt.sbprintf(&b, ";%d:2:%d:%d", shape, k >> 16 + 1, k & 0xffff + 1)
		strings.write_string(&b, " q")
		reply(t, strings.to_string(b))
	case 101:
		reply(t, fmt.tprintf("\x1b[>101;30:%s;40:%s q", color(t.cursors_fg), color(t.cursors_bg)))
	case 0, 1, 2, 3, 29, 30, 40:
		for group in strings.split_iterator(&rest, ";") {
			clear(&nums)
			g := group
			for n in strings.split_iterator(&g, ":") {
				v, _ := strconv.parse_int(n, 10)
				append(&nums, clamp(v, 0, 99999))
			}
			if len(nums) == 0 do continue
			if what == 30 || what == 40 {
				c: Cursor_Color
				switch {
				case nums[0] == 1: c.space = 1
				case nums[0] == 2 && len(nums) >= 4: c = {2, u32(min(nums[1], 255)) << 16 | u32(min(nums[2], 255)) << 8 | u32(min(nums[3], 255))}
				case nums[0] == 5 && len(nums) >= 2: c = {5, PAL | u32(min(nums[1], 255))}
				}
				if what == 30 do t.cursors_fg = c
				else do t.cursors_bg = c
				continue
			}
			set :: proc(t: ^Term, y0, x0, y1, x1, shape: int, budget: ^int) { 	// 1-based, inclusive
				for y in max(y0, 1) ..= min(y1, t.rows) do for x in max(x0, 1) ..= min(x1, t.cols) {
					if budget^ <= 0 do return
					budget^ -= 1
					if shape == 0 do delete_key(&t.cursors, cursor_key(x - 1, y - 1))
					else do t.cursors[cursor_key(x - 1, y - 1)] = u8(shape)
				}
			}
			v := nums[1:]
			switch nums[0] {
			case 0:
				set(t, t.cy + 1, t.cx + 1, t.cy + 1, t.cx + 1, what, &budget)
			case 2:
				for ; len(v) >= 2; v = v[2:] do set(t, v[0], v[1], v[0], v[1], what, &budget)
			case 4:
				if len(v) == 0 {
					if what == 0 do cursors_clear(t)
					else do set(t, 1, 1, t.rows, t.cols, what, &budget)
				}
				for ; len(v) >= 4; v = v[4:] do set(t, v[0], v[1], v[2], v[3], what, &budget)
			}
		}
	}
}

// ---------- visibility: mode 2033, CSI ? 998 n ----------

visibility_report :: proc(t: ^Term) -> string {return "\x1b[?999;2n" if t.unseen else "\x1b[?999;1n"}

// Every turn of the main loop: which panes can be seen, and what is on the other end of them.
panes_tick :: proc() {
	ime_update()
	flags := sdl.GetWindowFlags(app.window)
	covered := app.quick_hidden || .OCCLUDED in flags || .MINIMIZED in flags || .HIDDEN in flags
	app.event_wait = max(f64)
	for tab, i in all_tabs() {
		leaves := make([dynamic]^Node, context.temp_allocator)
		collect_leaves(tab.root, &leaves)
		for n in leaves {
			t := n.term
			unseen := covered || !on_screen(i) || (tab.zoom != nil && tab.zoom != n)
			sync.mutex_lock(&t.mu)
			tell := unseen != t.unseen && t.vis_notify
			t.unseen = unseen
			place := place_update(t)
			cwd := strings.clone(t.cwd, context.temp_allocator) if t.cwd != n.cwd_told else ""
			sync.mutex_unlock(&t.mu)
			if tell do pty_write(t, transmute([]u8)visibility_report(t))
			event_cwd(n, cwd)
			if place != n.place {n.place = place; app.redraw = true}
		}
	}
}

// ---------- contexts: OSC 3008 ----------

// Where the program in a pane really runs.
Place_Kind :: enum u8 {Here, Remote, Container, Vm, Root, User}

// Fixed size: copied from the terminal to the UI without owning memory.
Place :: struct {
	kind: Place_Kind,
	len:  u8,
	buf:  [40]u8,
}

Context :: struct {
	id:    string,
	place: Place,
	since: time.Tick,
}

MAX_CONTEXTS :: 32
OWN_CONTEXT :: "\x01" // read off the command line; no OSC can carry this id

place_make :: proc(kind: Place_Kind, name: string) -> (p: Place) {
	p.kind = kind
	for r in name do if r >= ' ' && r != 0x7f {
		buf, n := utf8.encode_rune(r)
		if int(p.len) + n > len(p.buf) do break
		copy(p.buf[p.len:], buf[:n])
		p.len += u8(n)
	}
	return
}

place_text :: proc(p: ^Place) -> string {return string(p.buf[:p.len])}

context_push :: proc(t: ^Term, id: string, place: Place) {
	context_pop(t, id) // the same id again: an update, and whatever ran inside it is over
	if len(t.contexts) >= MAX_CONTEXTS do return
	append(&t.contexts, Context{strings.clone(id), place, time.tick_now()})
}

context_pop :: proc(t: ^Term, id: string) {
	for c, i in t.contexts do if c.id == id {
		for d in t.contexts[i:] do delete(d.id)
		resize(&t.contexts, i)
		return
	}
}

context_command :: proc(t: ^Term, s: string) {
	rest := s
	head, _ := strings.split_iterator(&rest, ";")
	if strings.has_prefix(head, "end=") {context_pop(t, head[4:]); return}
	if !strings.has_prefix(head, "start=") do return
	id := head[6:]
	if id == "" || len(id) > 64 || id == OWN_CONTEXT do return
	type, name, host, user: string
	for f in strings.split_iterator(&rest, ";") {
		i := strings.index_byte(f, '=')
		if i < 0 || len(f) > 1024 do continue
		v, _ := strings.replace_all(f[i + 1:], `\x3b`, ";", context.temp_allocator)
		v, _ = strings.replace_all(v, `\x5c`, `\`, context.temp_allocator)
		switch f[:i] {
		case "type": type = v
		case "vm", "container": name = v
		case "targethost": host = v
		case "targetuser": user = v
		}
	}
	p: Place
	switch type {
	case "remote": p = place_make(.Remote, host if host != "" else "リモート")
	case "container": p = place_make(.Container, name if name != "" else "コンテナ")
	case "vm": p = place_make(.Vm, name if name != "" else "VM")
	case "elevate": p = place_make(.Root, user if user != "" else "root")
	case "chpriv": p = place_make(.Root if user == "root" else .User, user if user != "" else "別のユーザー")
	}
	context_push(t, id, p)
}

// Most hosts send no OSC 3008, so the command line reported by the shell integration counts too.
context_on_command :: proc(t: ^Term, cmd: string) {
	for c in t.contexts do if c.id == OWN_CONTEXT do return // typed at the far end of an ssh
	if p := command_place(cmd); p.kind != .Here {
		context_push(t, OWN_CONTEXT, p)
		delete(t.container)
		t.container = strings.clone(container_entry(cmd))
	}
}

// First word that is no option; `valued` are the options followed by a value.
skip_options :: proc(w: []string, valued: string) -> (int, string) {
	user := ""
	for i := 0; i < len(w); i += 1 {
		if w[i] == "--" do return i + 1, user
		if len(w[i]) < 2 || w[i][0] != '-' do return i, user
		if w[i][1] == '-' {
			if w[i] == "--user" || w[i] == "--workdir" || w[i] == "--env" || w[i] == "--name" do i += 1
			continue
		}
		for ch, k in w[i][1:] do if strings.contains_rune(valued, ch) {
			v := w[i][k + 2:]
			if v == "" && i + 1 < len(w) {i += 1; v = w[i]}
			if ch == 'u' do user = v
			break
		}
	}
	return len(w), user
}

command_place :: proc(cmd: string) -> Place {
	w := strings.fields(cmd, context.temp_allocator)
	for len(w) > 0 && (w[0] == "exec" || w[0] == "command" || w[0] == "env" || (strings.contains_rune(w[0], '=') && !strings.contains_rune(w[0], '/'))) do w = w[1:]
	if len(w) == 0 do return {}
	name := w[0][strings.last_index_byte(w[0], '/') + 1:]
	w = w[1:]
	if name == "kuraokami" && len(w) > 0 && w[0] == "ssh" do name, w = "ssh", w[1:]
	switch name {
	case "ssh", "autossh", "mosh":
		if i, _ := skip_options(w, SSH_VALUED); i < len(w) {
			h := w[i]
			h = strings.trim_prefix(h, "ssh://")
			return place_make(.Remote, h[strings.last_index_byte(h, '@') + 1:])
		}
	case "su":
		i, _ := skip_options(w, "cgGsTw")
		if i < len(w) && w[i] == "-" do i += 1
		if i < len(w) && w[i] != "root" do return place_make(.User, w[i])
		return place_make(.Root, "root")
	case "sudo", "doas", "run0":
		// Only when a shell opens: `sudo apk add x` is over before a badge helps.
		i, user := skip_options(w, "uCcDghpRTtU")
		shell := i >= len(w) && name == "run0"
		for o in w[:min(i, len(w))] do if o == "-i" || o == "-s" || o == "--login" || o == "--shell" do shell = true
		if i < len(w) do switch w[i][strings.last_index_byte(w[i], '/') + 1:] {
		case "su", "sh", "bash", "zsh", "fish", "dash", "ash", "ksh", "nu": shell = true
		}
		if shell do return place_make(.Root, "root") if user == "" || user == "root" else place_make(.User, user)
	case "docker", "podman", "nerdctl", "distrobox", "toolbox", "kubectl":
		for x, i in w do if x == "exec" || x == "run" || x == "enter" {
			if j, _ := skip_options(w[i + 1:], "uwenvpcm"); i + 1 + j < len(w) do return place_make(.Container, w[i + 1 + j])
			return place_make(.Container, name)
		}
	}
	return {}
}

// The innermost place of the pane. Caller holds t.mu.
place_update :: proc(t: ^Term) -> Place {
	if len(t.contexts) == 0 do return {}
	// Back at our own shell: a dropped connection never said goodbye. The half second is for a command
	// line that was reported but whose program has not started yet.
	if last := t.contexts[len(t.contexts) - 1]; time.duration_seconds(time.tick_since(last.since)) > 0.5 && !pty_busy(t) {
		context_pop(t, t.contexts[0].id)
		return {}
	}
	#reverse for c in t.contexts do if c.place.kind != .Here do return c.place
	return {}
}

place_color :: proc(k: Place_Kind) -> u32 {
	#partial switch k {
	case .Root: return cfg.palette[1]
	case .User: return cfg.palette[3]
	case .Remote: return cfg.palette[4]
	}
	return cfg.palette[6]
}

// A tinted label naming the place; returns its width.
draw_place :: proc(list: ^[dynamic]Vertex, x, y: f32, p: ^Place, room: f32) -> f32 {
	cw, uh := f32(fonts.cell_w), f32(fonts.ui_h)
	text := ui_truncate(place_text(p), room - cw)
	w := ui_text_width(text) + cw
	rounded_rect(list, x, y, x + w, y + uh, uh * 0.3, fade(place_color(p.kind), 0.28))
	draw_ui_text(list, x + cw / 2, y, text, fade(mix(place_color(p.kind), cfg.fg, 0.35), 0.98))
	return w
}

// ---------- typed clipboard: OSC 5522 ----------

CLIP_MAX :: 96 << 20 // base64 bytes of one write: 72 MiB of data, the protocol asks for at least 64

Clip_Item :: struct {
	mime: string,
	data: []u8,
}

Clip_Write :: struct {
	id:      string,
	primary: bool,
	items:   [dynamic]Clip_Item,
	aliases: [dynamic][2]string, // {target, space separated others}
	mime:    string, // being received
	b64:     [dynamic]u8,
	size:    int,
}

// Handed from the parser to the UI thread, which owns the clipboard.
Clip_Request :: struct {
	write:   ^Clip_Write, // nil: a read
	id, pw:  string,
	mimes:   string,
	primary: bool,
}

@(private = "file")
b64_text :: proc(s: string) -> (string, bool) {
	raw, err := base64.decode(s, allocator = context.temp_allocator, options = {.Strict})
	return string(raw), err == nil
}

@(private = "file")
b64_tmp :: proc(s: string) -> string {
	out, _ := base64.encode(transmute([]u8)s, allocator = context.temp_allocator)
	return out
}

clip_write_free :: proc(w: ^Clip_Write) {
	if w == nil do return
	for i in w.items {delete(i.mime); delete(i.data)}
	for a in w.aliases {delete(a[0]); delete(a[1])}
	delete(w.items)
	delete(w.aliases)
	delete(w.id)
	delete(w.mime)
	delete(w.b64)
	free(w)
}

clip_request_free :: proc(r: Clip_Request) {
	clip_write_free(r.write)
	delete(r.id)
	delete(r.pw)
	delete(r.mimes)
}

@(private = "file")
clip_answer :: proc(kind, status, id: string) -> string {
	return fmt.tprintf("\x1b]5522;type=%s:status=%s%s%s\x1b\\", kind, status, ":id=" if id != "" else "", id)
}

clipboard_command :: proc(t: ^Term, s: string) {
	meta, payload := s, ""
	if i := strings.index_byte(s, ';'); i >= 0 do meta, payload = s[:i], s[i + 1:]
	type, mime, id, pw, name: string
	primary, bad := false, false
	for f in strings.split_iterator(&meta, ":") {
		i := strings.index_byte(f, '=')
		if i < 0 do continue
		v, ok := f[i + 1:], true
		switch f[:i] {
		case "type": type = v
		case "mime": mime, ok = b64_text(v)
		case "pw": pw, ok = b64_text(v)
		case "name": name, ok = b64_text(v)
		case "id": id = safe_id(v)
		case "loc": primary = v == "primary"
		}
		if !ok do bad = true
	}
	// Ends the write that is being received.
	fail :: proc(t: ^Term, status: string) {
		reply(t, clip_answer("write", status, t.clip_write.id))
		clip_write_free(t.clip_write)
		t.clip_write = nil
	}
	// The packets of one type decode as a whole.
	finish_item :: proc(t: ^Term) -> bool {
		w := t.clip_write
		if w.mime == "" do return true
		raw, err := base64.decode(string(w.b64[:]), options = {.Strict})
		if err != nil {fail(t, "EINVAL"); return false}
		append(&w.items, Clip_Item{w.mime, raw})
		w.mime = ""
		clear(&w.b64)
		return true
	}
	switch type {
	case "read":
		list, ok := b64_text(payload)
		if bad || !ok || len(t.clip_reqs) >= 16 do return
		append(&t.clip_reqs, Clip_Request{nil, strings.clone(id), strings.clone(pw if name != "" else ""), strings.clone(strings.trim_space(list)), primary})
	case "write":
		clip_write_free(t.clip_write)
		t.clip_write = nil
		w := new(Clip_Write)
		w.id, w.primary = strings.clone(id), primary
		t.clip_write = w
		if !cfg.clipboard_write do fail(t, "EPERM")
	case "wdata":
		w := t.clip_write
		if w == nil do return // after an error
		if bad {fail(t, "EINVAL"); return}
		if mime == "" {
			if payload != "" {fail(t, "EINVAL"); return}
			if !finish_item(t) do return
			if len(t.clip_reqs) >= 16 {fail(t, "EBUSY"); return}
			append(&t.clip_reqs, Clip_Request{write = w})
			t.clip_write = nil
			return
		}
		if mime != w.mime {
			if !finish_item(t) do return
			if len(w.items) >= 64 {fail(t, "EFBIG"); return}
			w.mime = strings.clone(mime)
		}
		if w.size += len(payload); w.size > CLIP_MAX {fail(t, "EFBIG"); return}
		append(&w.b64, payload)
	case "walias":
		w := t.clip_write
		if w == nil do return
		names, ok := b64_text(payload)
		if bad || !ok || mime == "" {fail(t, "EINVAL"); return}
		if len(w.aliases) < 64 do append(&w.aliases, [2]string{strings.clone(mime), strings.clone(names)})
	}
}

safe_id :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for c in s[:min(len(s), 256)] do switch c {
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '-', '_', '+', '.': strings.write_rune(&b, c)
	}
	return strings.to_string(b)
}

// What the system clipboard serves from us until someone else copies something.
Offer :: struct {
	items: [dynamic]Clip_Item, // aliases share the data of `own`
	own:   ^Clip_Write,
	ctx:   runtime.Context, // of the allocator; SDL frees it from C
}

offer_free :: proc "c" (data: rawptr) {
	o := (^Offer)(data)
	context = o.ctx
	for i in o.items[len(o.own.items):] do delete(i.mime) // the first ones belong to `own`
	delete(o.items)
	clip_write_free(o.own)
	free(o)
}

offer_data :: proc "c" (data: rawptr, mime: cstring, size: ^uint) -> rawptr {
	o := (^Offer)(data)
	size^ = 0
	if mime == nil do return nil
	for i in o.items do if i.mime == string(mime) {
		size^ = uint(len(i.data))
		return raw_data(i.data)
	}
	return nil
}

offer_make :: proc(w: ^Clip_Write) -> ^Offer {
	o := new(Offer)
	o.own, o.ctx = w, context
	append(&o.items, ..w.items[:])
	also :: proc(o: ^Offer, name: string, data: []u8) {
		for i in o.items do if i.mime == name do return
		append(&o.items, Clip_Item{strings.clone(name), data})
	}
	for a in w.aliases do for i in w.items do if i.mime == a[0] do for name in strings.fields(a[1], context.temp_allocator) do also(o, name, i.data)
	for i in w.items do if i.mime == "text/plain" { 	// the names other programs ask for text by
		for name in ([?]string{"text/plain;charset=utf-8", "UTF8_STRING", "TEXT", "STRING"}) do also(o, name, i.data)
	}
	return o
}

// UI thread: carry out what the parser collected.
clip_serve :: proc(t: ^Term, r: Clip_Request) {
	defer clip_request_free(Clip_Request{id = r.id, pw = r.pw, mimes = r.mimes})
	if r.write == nil {
		out := clip_read(t, r)
		if len(out) > MAX_WRITE_QUEUE / 2 do out = clip_answer("read", "EBUSY", r.id) // the pane would never get all of it
		pty_write(t, transmute([]u8)out)
		return
	}
	w := r.write
	id := strings.clone(w.id, context.temp_allocator)
	status := "DONE"
	if w.primary { 	// SDL can only put text there
		status = "ENOSYS"
		for i in w.items do if i.mime == "text/plain" && sdl.SetPrimarySelectionText(strings.clone_to_cstring(string(i.data), context.temp_allocator)) do status = "DONE"
		clip_write_free(w)
	} else {
		o := offer_make(w)
		names := make([]cstring, len(o.items), context.temp_allocator)
		for i, k in o.items do names[k] = strings.clone_to_cstring(i.mime, context.temp_allocator)
		if len(names) == 0 {
			_ = sdl.ClearClipboardData()
			offer_free(o)
		} else if !sdl.SetClipboardData(offer_data, offer_free, o, raw_data(names), uint(len(names))) do status = "EIO" // SDL calls offer_free
	}
	pty_write(t, transmute([]u8)clip_answer("write", status, id))
}

clip_types :: proc(primary: bool) -> string {
	if primary do return "text/plain" if sdl.HasPrimarySelectionText() else ""
	n: uint
	list := sdl.GetClipboardMimeTypes(&n)
	if list == nil do return ""
	defer sdl.free(list)
	b := strings.builder_make(context.temp_allocator)
	plain := false
	for i in 0 ..< n {
		name := string(cstring(list[i]))
		if !strings.contains_rune(name, '/') do continue // X11 names such as TARGETS
		if name == "text/plain" do plain = true
		fmt.sbprintf(&b, "%s%s", " " if strings.builder_len(b) > 0 else "", name)
	}
	if !plain && sdl.HasClipboardText() do fmt.sbprintf(&b, "%stext/plain", " " if strings.builder_len(b) > 0 else "")
	return strings.to_string(b)
}

// One type of the clipboard, in temporary memory.
clip_data :: proc(mime: string, primary: bool) -> []u8 {
	if mime == "text/plain" {
		p := sdl.GetPrimarySelectionText() if primary else sdl.GetClipboardText()
		if p == nil do return nil
		defer sdl.free(p)
		return transmute([]u8)strings.clone(string(cstring(p)), context.temp_allocator)
	}
	n: uint
	p := sdl.GetClipboardData(strings.clone_to_cstring(mime, context.temp_allocator), &n) if !primary else nil
	if p == nil do return nil
	defer sdl.free(p)
	out := make([]u8, n, context.temp_allocator)
	copy(out, ([^]u8)(p)[:n])
	return out
}

// Names may be listed freely. Contents only against the one-time password of a paste the user just made:
// programs (also remote ones) must not read the clipboard whenever they like, same as OSC 52.
clip_read :: proc(t: ^Term, r: Clip_Request) -> string {
	b := strings.builder_make(context.temp_allocator)
	if r.mimes == "." {
		strings.write_string(&b, clip_answer("read", "OK", r.id))
		clip_packets(&b, ".", transmute([]u8)clip_types(r.primary), r.id)
	} else {
		if t.paste_pw == "" || r.pw != t.paste_pw || r.primary != t.paste_primary do return clip_answer("read", "EPERM", r.id)
		delete(t.paste_pw)
		t.paste_pw = ""
		strings.write_string(&b, clip_answer("read", "OK", r.id))
		for mime in strings.fields(r.mimes, context.temp_allocator) do if d := clip_data(mime, r.primary); d != nil do clip_packets(&b, mime, d, r.id)
	}
	strings.write_string(&b, clip_answer("read", "DONE", r.id))
	return strings.to_string(b)
}

clip_packets :: proc(b: ^strings.Builder, mime: string, data: []u8, id := "", pw := "") {
	d := data
	for first := true; first || len(d) > 0; first = false {
		n := min(len(d), 4096)
		fmt.sbprintf(b, "\x1b]5522;type=read:status=DATA:mime=%s", b64_tmp(mime))
		if id != "" do fmt.sbprintf(b, ":id=%s", id)
		if pw != "" do fmt.sbprintf(b, ":pw=%s", b64_tmp(pw))
		fmt.sbprintf(b, ";%s\x1b\\", b64_tmp(string(d[:n])))
		d = d[n:]
	}
}

// Mode 5522: the program is told what was pasted and fetches the type it wants.
paste_event :: proc(t: ^Term, types: string, primary: bool) -> string {
	raw: [16]u8
	crypto.rand_bytes(raw[:])
	delete(t.paste_pw)
	hexed, _ := hex.encode(raw[:])
	t.paste_pw, t.paste_primary = string(hexed), primary
	b := strings.builder_make(context.temp_allocator)
	pw := b64_tmp(t.paste_pw)
	fmt.sbprintf(&b, "\x1b]5522;type=read:status=OK%s:pw=%s\x1b\\", ":loc=primary" if primary else "", pw)
	clip_packets(&b, ".", transmute([]u8)types, "", t.paste_pw)
	fmt.sbprintf(&b, "\x1b]5522;type=read:status=DONE:pw=%s\x1b\\", pw)
	return strings.to_string(b)
}

// The paste keys and the middle button.
paste_clipboard :: proc(primary: bool) {
	t := focused()
	sync.mutex_lock(&t.mu)
	event, agent := t.paste_mime, t.agent.name != ""
	sync.mutex_unlock(&t.mu)
	if event && len(broadcast_others()) == 0 {
		if types := clip_types(primary); types != "" do send(paste_event(t, types, primary))
		return
	}
	if text := clip_data("text/plain", primary); len(text) > 0 {paste(string(text)); return}
	// A picture for an AI agent: they take the path of an image file, like one dropped on the window.
	if primary || !agent do return
	EXT := [?][2]string{{"image/png", "png"}, {"image/jpeg", "jpg"}, {"image/webp", "webp"}, {"image/gif", "gif"}}
	for e in EXT do if sdl.HasClipboardData(strings.clone_to_cstring(e[0], context.temp_allocator)) {
		px := clip_data(e[0], false)
		if len(px) == 0 do continue
		dir := os.get_env("XDG_RUNTIME_DIR", context.temp_allocator) // gone after logging out
		if dir == "" do dir = os.get_env("TMPDIR", context.temp_allocator) // private to the user on macOS
		if dir == "" do dir = expand_home("~/.cache")
		app.paste_count += 1
		name := fmt.tprintf("%s/kuraokami-paste-%d-%d.%s", dir, os.get_pid(), app.paste_count, e[1])
		if os.write_entire_file(name, px, os.Permissions{.Read_User, .Write_User}) != nil {show_toast("画像を一時ファイルに保存できませんでした"); return}
		paste(fmt.tprintf("%s ", shell_quote(name)))
		return
	}
}

// ---------- size: mode 2048 ----------

// Caller holds t.mu. The terminal and the tty already have the new size.
size_report :: proc(t: ^Term) -> string {
	s := size_now(t)
	t.size_told = s
	return fmt.tprintf("\x1b[48;%d;%d;%d;%dt", s[0], s[1], s[2], s[3])
}

size_now :: proc(t: ^Term) -> [4]int {return {t.rows, t.cols, t.rows * t.cell_h, t.cols * t.cell_w}}

// ---------- mouse pointer shapes: OSC 22 (kitty; names from CSS) ----------

POINTER_STACK :: 16

// The system has no cursor for some of them (grab, zoom, help, ...): those show the closest one.
@(rodata)
POINTERS := [?]struct {
	name:   string,
	cursor: sdl.SystemCursor,
} {
	{"default", .DEFAULT}, {"text", .TEXT}, {"vertical-text", .TEXT}, {"pointer", .POINTER}, {"alias", .POINTER},
	{"help", .DEFAULT}, {"copy", .DEFAULT}, {"wait", .WAIT}, {"progress", .PROGRESS}, {"crosshair", .CROSSHAIR},
	{"cell", .CROSSHAIR}, {"zoom-in", .CROSSHAIR}, {"zoom-out", .CROSSHAIR}, {"move", .MOVE}, {"grab", .MOVE},
	{"grabbing", .MOVE}, {"not-allowed", .NOT_ALLOWED}, {"no-drop", .NOT_ALLOWED}, {"ew-resize", .EW_RESIZE},
	{"ns-resize", .NS_RESIZE}, {"nwse-resize", .NWSE_RESIZE}, {"nesw-resize", .NESW_RESIZE}, {"n-resize", .N_RESIZE},
	{"e-resize", .E_RESIZE}, {"s-resize", .S_RESIZE}, {"w-resize", .W_RESIZE}, {"ne-resize", .NE_RESIZE},
	{"nw-resize", .NW_RESIZE}, {"se-resize", .SE_RESIZE}, {"sw-resize", .SW_RESIZE},
}

// X11 names, which programs written for xterm send.
@(rodata)
POINTER_ALIASES := [?][2]string {
	{"left_ptr", "default"}, {"arrow", "default"}, {"xterm", "text"}, {"ibeam", "text"}, {"hand", "pointer"},
	{"hand1", "pointer"}, {"hand2", "pointer"}, {"watch", "wait"}, {"left_ptr_watch", "progress"},
	{"question_arrow", "help"}, {"cross", "crosshair"}, {"tcross", "crosshair"}, {"fleur", "move"},
	{"sb_h_double_arrow", "ew-resize"}, {"sb_v_double_arrow", "ns-resize"},
}

// Index into POINTERS + 1; 0 = no such shape.
pointer_find :: proc(name: string) -> u8 {
	name := name
	for a in POINTER_ALIASES do if a[0] == name do name = a[1]
	for p, i in POINTERS do if p.name == name do return u8(i + 1)
	return 0
}

// Shape the program wants now, 0 = the usual one. Caller holds t.mu.
pointer_shape :: proc(t: ^Term) -> u8 {
	s := int(t.use_alt)
	return t.pointers[s][t.pointer_depth[s] - 1] if t.pointer_depth[s] > 0 else 0
}

// "name" or "=name" sets, ">a,b" pushes, "<" pops, "?a,b" asks. Caller holds t.mu.
pointer_command :: proc(t: ^Term, rest: string) {
	op, names := u8('='), rest
	if rest != "" && strings.contains_rune("=<>?", rune(rest[0])) do op, names = rest[0], rest[1:]
	stack, depth := &t.pointers[int(t.use_alt)], &t.pointer_depth[int(t.use_alt)]
	push :: proc(stack: ^[POINTER_STACK]u8, depth: ^int, shape: u8) {
		if depth^ == len(stack) {
			copy(stack[:], stack[1:])
			depth^ -= 1
		}
		stack[depth^] = shape
		depth^ += 1
	}
	if op == '<' {
		depth^ = max(depth^ - 1, 0)
		return
	}
	if op == '=' {
		shape := pointer_find(names)
		if shape == 0 && names != "" do return
		if depth^ > 0 do stack[depth^ - 1] = shape
		else if shape != 0 do push(stack, depth, shape)
		return
	}
	b := strings.builder_make(context.temp_allocator)
	n := 0
	for name in strings.split_iterator(&names, ",") {
		n += 1
		if n > 64 do break
		if op == '>' {push(stack, depth, pointer_find(name)); continue} // unknown ones too: a pop will follow
		if n > 1 do strings.write_byte(&b, ',')
		switch name {
		case "__current__":
			cur := pointer_shape(t)
			strings.write_string(&b, POINTERS[cur - 1].name if cur != 0 else "0")
		case "__default__", "__grabbed__": strings.write_string(&b, "text")
		case: strings.write_string(&b, "1" if pointer_find(name) != 0 else "0")
		}
	}
	if op == '?' do reply(t, fmt.tprintf("\x1b]22;%s\x1b\\", strings.to_string(b)))
}

// A program changed the shape while the mouse was still.
pointer_refresh :: proc() {
	if len(app.tabs) == 0 || app.selecting || app.drag != nil || app.dock_drag || app.float_drag != {} || app.sb_drag != nil do return
	px, py := int(app.mouse_px[0]), int(app.mouse_px[1])
	n := pane_at(px, py)
	if n == nil do return
	sync.mutex_lock(&n.term.mu)
	same := pointer_shape(n.term) == app.pointer
	sync.mutex_unlock(&n.term.mu)
	if !same do pointer_update(px, py)
}

// The pointer over the panes, at window position px, py.
pointer_update :: proc(px, py: int) {
	n := pane_at(px, py)
	if n == nil do return
	d := pane_divider_at(px, py)
	if at_dock := on_dock_divider(px, py); d != nil || at_dock {
		app.pointer = 0
		_ = sdl.SetCursor(app.cursor_ew if (dock_beside() if at_dock else d.vertical) else app.cursor_ns)
		return
	}
	sync.mutex_lock(&n.term.mu)
	app.pointer = pointer_shape(n.term)
	sync.mutex_unlock(&n.term.mu)
	cursor := app.cursor_default
	if app.pointer != 0 {
		if c := system_cursor(POINTERS[app.pointer - 1].cursor); c != nil do cursor = c
	}
	_ = sdl.SetCursor(cursor)
}

system_cursor :: proc(id: sdl.SystemCursor) -> ^sdl.Cursor {
	if app.cursors[id] == nil do app.cursors[id] = sdl.CreateSystemCursor(id)
	return app.cursors[id]
}
