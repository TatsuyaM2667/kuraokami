package kuraokami

import "core:crypto/hash"
import "core:crypto/hmac"
import "core:encoding/base64"
import "core:encoding/hex"
import "core:fmt"
import "core:io"
import "core:os"

import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import sdl "vendor:sdl3"

// Drag and drop with the programs in the panes: OSC 72 (https://sw.kovidgoyal.net/kitty/dnd-protocol/).
// A program that asks for drops gets them as data instead of a pasted path, and one that offers drags can start
// one out of the window. Both work over ssh: the two ends compare machine ids, and files then travel through
// the terminal. This file is the protocol; the half that starts a drag on Wayland is drag_linux.odin.
//
// Everything below Dnd is guarded by Term.mu, except where a comment says otherwise.

DND_TEXT :: 1 << 16 // MIME lists, machine ids, error texts
DND_LISTING :: 4 << 20 // names in one directory
DND_DATA :: 128 << 20 // data and pictures of one drag; the protocol asks for at least 64 MB
DND_FETCH :: 4 << 30 // files of one drag from another machine
DND_FETCH_FILES :: 20000
DND_REQUESTS :: 1024 // waiting requests for dropped data
DND_DIRS :: 4096 // directories of one drop open at a time
DND_CHUNK :: 3072 // bytes that become 4096 of base64
DND_BACKLOG :: 1 << 20 // bytes waiting for the program before more is read from a file

Dnd_Meta :: struct {
	t:                      u8,
	m, i, o, x, y, X, Y, T: int,
	has_y:                  bool,
}

Dnd :: struct {
	id:                  int, // i=, sent back with everything
	meta:                Dnd_Meta, // of the first chunk
	chunking:            bool,
	text:                [dynamic]u8,
	b64:                 B64_Stream,
	ui:                  bool, // something for the UI thread (dnd_serve)
	accepts, far_drop:   bool, // it takes drops; it runs on another machine
	op:                  int, // its answer to the drag over it: 0 no, 1 copy, 2 move, -1 none yet
	drop:                ^Drop,
	offers, far_offer:   bool,
	held:                bool, // the user drags with the button down, and the program has been told
	drag:                ^Drag,
}

// Dropped on the program, until it says that it is done.
Drop :: struct {
	files:   []string,
	text:    string,
	own:     bool, // dragged out of this very window
	listed:  bool, // it has seen the list of files
	over:    bool, // atomic
	worker:  bool, // the thread that answers owns the memory
	reqs:    [dynamic]Dnd_Meta,
	wake:    sync.Sema,
	dirs:    map[int]Drop_Dir, // worker thread only
	next:    int,
}

Drop_Dir :: struct {
	path:  string,
	names: []string,
}

Drag_Item :: struct {
	mime:    string,
	data:    [dynamic]u8,
	have:    bool, // complete
	asked:   bool,
	waiters: [dynamic]i32, // descriptors of targets that want it
}

Drag_Image :: struct {
	format, w, h: int, // 0 text, 24 RGB, 32 RGBA, 100 PNG
	data:         [dynamic]u8,
}

// Dragged out of a program.
Drag :: struct {
	flags:                 int, // 1 copy, 2 move
	items:                 [dynamic]Drag_Item,
	images:                [dynamic]Drag_Image,
	icon:                  int,
	size:                  int,
	start, started, over:  bool, // it wants to begin; it has; `over` (atomic) ends the thread of drag_linux.odin
	fetch:                 ^Fetch,
}

// Files of a drag from another machine, on their way into a directory of ours.
Fetch :: struct {
	base:   string,
	uris:   []string, // lines of the list
	files:  []int, // those of them that are files, in the order the program counts them
	dirs:   map[int]Drop_Dir,
	seen:   map[[2]int]bool,
	left:   int, // entries not complete
	count:  int,
	size:   int,
	out:    ^os.File,
	path:   string, // of the entry being received
	text:   [dynamic]u8, // names of a directory, or where a link points
}

// ---------- the code itself ----------

dnd_parse :: proc(s: string) -> (m: Dnd_Meta) {
	m.t = 'a'
	rest := s
	for part in strings.split_iterator(&rest, ":") {
		if len(part) < 3 || part[1] != '=' do continue
		if part[0] == 't' {m.t = part[2]; continue}
		n, ok := strconv.parse_int(part[2:], 10)
		if !ok do continue
		n = clamp(n, int(min(i32)), int(max(u32)))
		switch part[0] {
		case 'm': m.m = n
		case 'i': m.i = n
		case 'o': m.o = n
		case 'x': m.x = n
		case 'y': m.y, m.has_y = n, true
		case 'X': m.X = n
		case 'Y': m.Y = n
		case 'T': m.T = n
		}
	}
	return
}

dnd_code :: proc(id: int, meta: string, payload := "") -> string {
	return fmt.tprintf("\x1b]72;%s%s%s%s\x1b\\", meta, fmt.tprintf(":i=%d", id) if id != 0 else "", ";" if payload != "" else "", payload)
}

// Base64 that comes in pieces of any length, padded or not.
B64_Stream :: struct {
	acc:  u32,
	bits: uint,
}

b64_feed :: proc(b: ^B64_Stream, s: string, out: ^[dynamic]u8) {
	for c in transmute([]u8)s {
		v: u32
		switch c {
		case 'A' ..= 'Z': v = u32(c - 'A')
		case 'a' ..= 'z': v = u32(c - 'a') + 26
		case '0' ..= '9': v = u32(c - '0') + 52
		case '+', '-': v = 62
		case '/', '_': v = 63
		case '=': b^ = {}; continue
		case: continue
		}
		b.acc = b.acc << 6 | v
		b.bits += 6
		if b.bits >= 8 {
			b.bits -= 8
			append(out, u8(b.acc >> b.bits))
		}
	}
}

// Ours, as the protocol writes it: nobody learns the real id. "" when this machine has none.
dnd_machine_id :: proc() -> string {
	id := strings.trim_space(machine_id())
	if id == "" do return ""
	key := "tty-dnd-protocol-machine-id"
	sum: [32]u8
	hmac.sum(hash.Algorithm.SHA256, sum[:], transmute([]u8)id, transmute([]u8)key)
	h, _ := hex.encode(sum[:], context.temp_allocator)
	return fmt.tprintf("1:%s", string(h))
}

// Whether the program is on another machine. One that names none is believed to be here, unless we know better.
@(private = "file")
is_far :: proc(t: ^Term, id: string) -> bool {
	if id == "" {
		for c in t.contexts do if c.place.kind == .Remote || c.place.kind == .Container || c.place.kind == .Vm do return true
		return false
	}
	return strings.trim_space(id) != dnd_machine_id()
}

// OSC 72 ; metadata ; payload. Caller holds t.mu.
dnd_command :: proc(t: ^Term, s: string) {
	head, payload := s, ""
	if i := strings.index_byte(s, ';'); i >= 0 do head, payload = s[:i], s[i + 1:]
	m := dnd_parse(head)
	if m.t == 'q' || m.t == 'Q' {
		if m.t == 'q' do reply(t, dnd_code(m.i, "t=q", "T=1"))
		return
	}
	d := t.dnd
	if d == nil {
		if m.t != 'a' && m.t != 'o' do return
		d = new(Dnd)
		d.op = -1
		t.dnd = d
	}
	if !d.chunking {
		d.meta, d.b64 = m, {}
		clear(&d.text)
	}
	last := m.m == 0
	d.chunking = !last
	switch d.meta.t {
	case 'p', 'e', 'k':
		bytes := make([dynamic]u8, context.temp_allocator)
		b64_feed(&d.b64, payload, &bytes)
		done := last && payload == ""
		switch d.meta.t {
		case 'p': drag_presend(t, d, bytes[:], done)
		case 'e': drag_data(t, d, bytes[:], done)
		case 'k': fetch_data(t, d, bytes[:], done)
		}
	case:
		if len(d.text) + len(payload) > DND_TEXT {
			if d.meta.t == 'o' && !last do reply(t, dnd_code(d.id, "t=E", "EFBIG"))
			d.meta.t = 0 // the rest of the chunks means nothing
			return
		}
		append(&d.text, payload)
		if last do dnd_execute(t, d, d.meta, string(d.text[:]))
	}
}

@(private = "file")
dnd_execute :: proc(t: ^Term, d: ^Dnd, m: Dnd_Meta, text: string) {
	switch m.t {
	case 'a':
		d.id = m.i
		if m.x == 1 do d.far_drop = is_far(t, text)
		else do d.accepts = true
	case 'A':
		d.accepts = false
		drop_end(d)
	case 'm':
		d.op = clamp(m.o, 0, 2)
	case 'r':
		drop_request(t, d, m)
	case 'o':
		switch {
		case m.x == 1:
			d.id, d.offers, d.far_offer, d.ui = m.i, true, is_far(t, text), true
		case m.x == 2:
			d.offers, d.held = false, false
			if d.drag != nil && !d.drag.started do drag_drop(d)
		case:
			if !d.offers || !d.held || (d.drag != nil && d.drag.started) {reply(t, dnd_code(d.id, "t=E", "EPERM")); return}
			drag_drop(d)
			g := new(Drag)
			g.flags = m.o & 3 if m.o & 3 != 0 else 1
			d.drag = g
			rest := text
			for mime in strings.fields_iterator(&rest) {
				if len(g.items) >= 64 {drag_abort(t, d, "EFBIG"); return}
				append(&g.items, Drag_Item{mime = strings.clone(mime)})
			}
			if len(g.items) == 0 do drag_abort(t, d, "EINVAL")
		}
	case 'P':
		g := d.drag
		if g == nil {if m.x == -1 do reply(t, dnd_code(d.id, "t=E", "EPERM")); return}
		if m.x == -1 do g.start = true
		else do g.icon = m.x
		d.ui = true
	case 'E':
		g := d.drag
		if g == nil do return
		if m.has_y && m.y >= 0 {
			if !g.started {drag_abort(t, d, "EINVAL"); return}
			if m.y < len(g.items) do drag_refuse(&g.items[m.y])
			return
		}
		if g.started do sync.atomic_store(&g.over, true)
		else do drag_drop(d)
	}
}

// The program that had asked is gone (back at the prompt, or a reset). Caller holds t.mu.
dnd_reset :: proc(t: ^Term) {
	d := t.dnd
	if d == nil do return
	d.accepts, d.offers, d.held, d.chunking = false, false, false, false
	drop_end(d)
	if d.drag != nil {
		if d.drag.started do sync.atomic_store(&d.drag.over, true)
		else do drag_drop(d)
	}
}

dnd_free :: proc(t: ^Term) {
	d := t.dnd
	if d == nil do return
	drop_end(d)
	drag_drop(d)
	delete(d.text)
	free(d)
	t.dnd = nil
}

// ---------- dropped on a program ----------

file_uri :: proc(path: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "file://")
	when ODIN_OS == .Windows do strings.write_byte(&b, '/')
	for c in transmute([]u8)path do switch c {
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '/', '-', '_', '.', '~', ':': strings.write_byte(&b, c)
	case:
		if ODIN_OS == .Windows && c == '\\' do strings.write_byte(&b, '/')
		else do fmt.sbprintf(&b, "%%%02X", c)
	}
	return strings.to_string(b)
}

@(private = "file")
uri_list :: proc(files: []string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for f in files do fmt.sbprintf(&b, "%s\r\n", file_uri(f))
	return strings.to_string(b)
}

@(private = "file")
drop_mimes :: proc(files: []string, text: string) -> string {
	if len(files) > 0 && text != "" do return "text/uri-list text/plain"
	return "text/uri-list" if len(files) > 0 else "text/plain"
}

@(private = "file")
drop_free :: proc(p: ^Drop) {
	for f in p.files do delete(f)
	delete(p.files)
	delete(p.text)
	delete(p.reqs)
	for _, dir in p.dirs do drop_dir_free(dir)
	delete(p.dirs)
	free(p)
}

@(private = "file")
drop_dir_free :: proc(dir: Drop_Dir) {
	delete(dir.path)
	for n in dir.names do delete(n)
	delete(dir.names)
}

drop_end :: proc(d: ^Dnd) {
	p := d.drop
	if p == nil do return
	d.drop = nil
	if !p.worker {drop_free(p); return}
	sync.atomic_store(&p.over, true)
	sync.sema_post(&p.wake)
}

@(private = "file")
drop_keys :: proc(m: Dnd_Meta) -> string {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, ":x=%d", m.x)
	if m.y != 0 do fmt.sbprintf(&b, ":y=%d", m.y)
	if m.Y != 0 do fmt.sbprintf(&b, ":Y=%d", m.Y)
	return strings.to_string(b)
}

@(private = "file")
drop_request :: proc(t: ^Term, d: ^Dnd, m: Dnd_Meta) {
	if m.x == 0 && m.Y == 0 {drop_end(d); return} 	// done with it
	p := d.drop
	if p == nil {reply(t, dnd_code(d.id, fmt.tprintf("t=R%s", drop_keys(m)), "EPERM")); return}
	if len(p.reqs) >= DND_REQUESTS {
		reply(t, dnd_code(d.id, fmt.tprintf("t=R%s", drop_keys(m)), "EMFILE"))
		drop_end(d)
		return
	}
	append(&p.reqs, m)
	if !p.worker {
		p.worker = true
		sync.atomic_add(&t.refs, 1)
		thread.create_and_start_with_poly_data2(t, p, drop_worker, self_cleanup = true)
	}
	sync.sema_post(&p.wake)
}

// Answers one request after the other. It reads files, which must not hold up the pane.
@(private = "file")
drop_worker :: proc(t: ^Term, p: ^Drop) {
	for {
		sync.sema_wait(&p.wake)
		if sync.atomic_load(&p.over) do break
		sync.mutex_lock(&t.mu)
		if len(p.reqs) == 0 {sync.mutex_unlock(&t.mu); continue}
		m := p.reqs[0]
		ordered_remove(&p.reqs, 0)
		id, far := t.dnd.id, t.dnd.far_drop
		sync.mutex_unlock(&t.mu)
		if err := drop_answer(t, p, m, id, far); err != "" {
			pty_write(t, transmute([]u8)dnd_code(id, fmt.tprintf("t=R%s", drop_keys(m)), err))
			sync.mutex_lock(&t.mu)
			if t.dnd != nil && t.dnd.drop == p do drop_end(t.dnd) // an error ends the drop
			sync.mutex_unlock(&t.mu)
		}
		free_all(context.temp_allocator)
	}
	drop_free(p)
	free_all(context.temp_allocator)
	term_release(t)
}

@(private = "file")
errno_name :: proc(e: os.Error) -> string {
	if e == os.General_Error.Not_Exist do return "ENOENT"
	if e == io.Error.Permission_Denied do return "EPERM"
	return "EIO"
}

// Chunks of `data`; the empty one that ends it is sent by drop_answer. False: the program or the drop is gone.
@(private = "file")
drop_send :: proc(t: ^Term, p: ^Drop, head: string, id: int, data: []u8) -> bool {
	tail := fmt.tprintf(":i=%d", id) if id != 0 else ""
	rest := data
	for len(rest) > 0 {
		for {
			if sync.atomic_load(&p.over) || sync.atomic_load(&t.closing) do return false
			sync.mutex_lock(&t.wmu)
			waiting := len(t.wq)
			sync.mutex_unlock(&t.wmu)
			if waiting < DND_BACKLOG do break
			time.sleep(2 * time.Millisecond)
		}
		n := min(len(rest), DND_CHUNK)
		code := base64.encode(rest[:n]) or_else ""
		pty_write(t, transmute([]u8)string("\x1b]72;t=r"))
		msg := fmt.aprintf("%s%s:m=1;%s\x1b\\", head, tail, code)
		pty_write(t, transmute([]u8)msg)
		delete(msg)
		delete(code)
		rest = rest[n:]
	}
	return true
}

@(private = "file")
drop_answer :: proc(t: ^Term, p: ^Drop, m: Dnd_Meta, id: int, far: bool) -> string {
	keys := drop_keys(m)
	if m.Y == 0 && m.y == 0 { 	// one of the MIME types
		lists := len(p.files) > 0
		is_list := lists && m.x == 1
		if m.x < 1 || m.x > (1 if lists else 0) + (1 if p.text != "" else 0) do return "ENOENT"
		if is_list {
			p.listed = true
			if far do keys = fmt.tprintf("%s:X=1", keys)
		}
		data := uri_list(p.files) if is_list else p.text
		if drop_send(t, p, keys, id, transmute([]u8)data) do pty_write(t, transmute([]u8)dnd_code(id, fmt.tprintf("t=r%s", keys)))
		return ""
	}
	if p.own do return "EPERM" // a program must not read files by dragging them onto itself
	path: string
	if m.Y != 0 {
		dir, ok := p.dirs[m.Y]
		if m.x == 0 { 	// done with the directory
			if ok {drop_dir_free(dir); delete_key(&p.dirs, m.Y)}
			return ""
		}
		if !ok do return "EINVAL"
		if m.x < 1 || m.x > len(dir.names) do return "ENOENT"
		path = fmt.tprintf("%s/%s", dir.path, dir.names[m.x - 1])
	} else {
		if !p.listed || m.x != 1 || len(p.files) == 0 do return "EINVAL"
		if m.y < 1 || m.y > len(p.files) do return "ENOENT"
		path = p.files[m.y - 1]
	}
	fi, err := os.stat_do_not_follow_links(path, context.temp_allocator)
	if err != nil do return errno_name(err)
	ok := true
	#partial switch fi.type {
	case .Regular:
		f, open_err := os.open(path)
		if open_err != nil do return errno_name(open_err)
		defer os.close(f)
		buf := make([]u8, DND_CHUNK * 64)
		defer delete(buf)
		for ok {
			n, read_err := os.read(f, buf)
			if n <= 0 {
				if read_err != nil && read_err != .EOF do return "EIO"
				break
			}
			ok = drop_send(t, p, keys, id, buf[:n])
		}
	case .Symlink:
		target, link_err := os.read_link(path, context.temp_allocator)
		if link_err != nil do return errno_name(link_err)
		keys = fmt.tprintf("%s:X=1", keys)
		if to, stat_err := os.stat(path, context.temp_allocator); stat_err == nil do keys = fmt.tprintf("%s:T=%d", keys, 2 if to.type == .Directory else 1)
		ok = drop_send(t, p, keys, id, transmute([]u8)target)
	case .Directory:
		if len(p.dirs) >= DND_DIRS do return "ENOMEM"
		list, dir_err := os.read_all_directory_by_path(path, context.temp_allocator)
		if dir_err != nil do return errno_name(dir_err)
		names := make([dynamic]string)
		for e in list do if e.type == .Regular || e.type == .Directory || e.type == .Symlink do append(&names, strings.clone(e.name))
		p.next += 1
		handle := p.next + 1 // 0 and 1 mean a file and a link
		p.dirs[handle] = {strings.clone(path), names[:]}
		keys = fmt.tprintf("%s:X=%d", keys, handle)
		ok = drop_send(t, p, keys, id, transmute([]u8)strings.join(names[:], "\x00", context.temp_allocator))
	case:
		return "EINVAL"
	}
	if ok do pty_write(t, transmute([]u8)dnd_code(id, fmt.tprintf("t=r%s", keys)))
	return ""
}

// ---------- drops, as SDL tells them (UI thread) ----------

Drop_Over :: struct {
	term:  ^Term, // the program that was told about the drag over it
	cell:  [2]int,
	at:    [2]int, // pixels
	moved: bool, // `at` is known
	files: [dynamic]string,
	text:  strings.Builder,
}

@(private = "file")
dnd_accepts :: proc(t: ^Term) -> bool {
	sync.mutex_lock(&t.mu)
	defer sync.mutex_unlock(&t.mu)
	return t.dnd != nil && t.dnd.accepts
}

// Pixels and cell of a point in the window, relative to the text of n.
@(private = "file")
dnd_point :: proc(n: ^Node, at: [2]int) -> (px, cell: [2]int) {
	px = {max(at.x - n.rect.x - cfg.padding, 0), max(at.y - n.rect.y - cfg.padding, 0)}
	cell = {min(px.x / fonts.cell_w, n.term.cols - 1), min(px.y / fonts.cell_h, n.term.rows - 1)}
	return
}

@(private = "file")
drop_tell :: proc(t: ^Term, kind: string, cell, px: [2]int, mimes := "") {
	sync.mutex_lock(&t.mu)
	id := t.dnd.id if t.dnd != nil else 0
	sync.mutex_unlock(&t.mu)
	pty_write(t, transmute([]u8)dnd_code(id, fmt.tprintf("t=%s:x=%d:y=%d:X=%d:Y=%d:o=1", kind, cell.x, cell.y, px.x, px.y), mimes)) // SDL only copies
}

@(private = "file")
drop_leave :: proc() {
	o := &app.drop
	if o.term != nil do drop_tell(o.term, "m", {-1, -1}, {-1, -1})
	o.term = nil
}

// shortcut: SDL does not tell the types before the drop, so a program is told both; the drop itself is exact.
drop_move :: proc(x, y: f32) {
	o := &app.drop
	o.at, o.moved = {int(x * app.density), int(y * app.density)}, true
	n := pane_at(o.at.x, o.at.y)
	t := n.term if n != nil && dnd_accepts(n.term) else nil
	first := t != o.term
	if first do drop_leave()
	if t == nil do return
	px, cell := dnd_point(n, o.at)
	if !first && cell == o.cell do return
	if first {
		sync.mutex_lock(&t.mu)
		if t.dnd != nil do t.dnd.op = -1
		sync.mutex_unlock(&t.mu)
	}
	o.term, o.cell = t, cell
	drop_tell(t, "m", cell, px, "text/uri-list text/plain" if first else "")
}

drop_add :: proc(file, text: string) {
	o := &app.drop
	file, text := file, text
	// Of a drag that has both files and text, SDL reads the text on Wayland and calls its lines files. File
	// managers write paths there; anything else is what it is.
	if file != "" && !os.is_absolute_path(file) do file, text = "", file
	if file != "" do append(&o.files, strings.clone(file))
	if text != "" {
		if strings.builder_len(o.text) > 0 do strings.write_byte(&o.text, '\n') // SDL cuts it into lines
		strings.write_string(&o.text, text)
	}
}

// The end of a drag over the window: something was dropped, or it went away.
drop_complete :: proc(at: u64) {
	o := &app.drop
	defer {
		for f in o.files do delete(f)
		clear(&o.files)
		strings.builder_reset(&o.text)
		o.term, o.moved = nil, false
	}
	text := strings.to_string(o.text)
	if (len(o.files) == 0 && text == "") || len(app.tabs) == 0 {drop_leave(); return}
	n := pane_at(o.at.x, o.at.y) if o.moved else nil
	if n == nil do n = current_tab().focus
	if n.term != o.term do drop_leave()
	if current_tab().focus != n do focus_node(n)
	t := n.term
	if dnd_accepts(t) {
		px, cell := dnd_point(n, o.at)
		sync.mutex_lock(&t.mu)
		d := t.dnd
		wanted := d != nil && d.op != 0
		if wanted {
			drop_end(d)
			p := new(Drop)
			p.files, p.text, p.own = make([]string, len(o.files)), strings.clone(text), drag_own(at)
			for f, i in o.files do p.files[i] = strings.clone(f)
			d.drop = p
		}
		sync.mutex_unlock(&t.mu)
		if wanted do drop_tell(t, "M", cell, px, drop_mimes(o.files[:], text))
		else do drop_leave()
		return
	}
	if len(o.files) == 0 {paste(text); return}
	// Paste the shell-quoted paths. Control characters (a newline in a crafted file name would run a command)
	// are replaced.
	b := strings.builder_make(context.temp_allocator)
	for f in o.files {
		p := transmute([]u8)strings.clone(f, context.temp_allocator)
		for &c in p do if c < 0x20 || c == 0x7f do c = '?'
		fmt.sbprintf(&b, "%s ", shell_quote(string(p)))
	}
	paste(strings.to_string(b))
}

// The pane closes (UI thread).
dnd_forget :: proc(t: ^Term) {
	if app.drop.term == t do app.drop.term = nil
	if app.press_term == t do app.press_term = nil
	sync.mutex_lock(&t.mu)
	dnd_reset(t)
	sync.mutex_unlock(&t.mu)
}

// ---------- dragged out of a program ----------

// The user moves the mouse with the button down: a program that offers drags may want to start one.
dnd_gesture :: proc(px, py: int, state: sdl.MouseButtonFlags) {
	t := app.press_term
	if !DRAG_OUT || t == nil || .LEFT not_in state || sdl.GetModState() & sdl.KMOD_SHIFT != {} do return
	if abs(px - app.press_at.x) + abs(py - app.press_at.y) < int(6 * app.density) do return
	sync.mutex_lock(&t.mu)
	d := t.dnd
	tell := d != nil && d.offers && !d.held && d.drag == nil
	if tell do d.held = true
	id := d.id if d != nil else 0
	sync.mutex_unlock(&t.mu)
	if !tell do return
	n, _ := find_pane(t.pane_id)
	if n == nil do return
	at, cell := dnd_point(n, app.press_at)
	pty_write(t, transmute([]u8)dnd_code(id, fmt.tprintf("t=o:x=%d:y=%d:X=%d:Y=%d", cell.x, cell.y, at.x, at.y)))
}

dnd_press :: proc(t: ^Term, px, py: int) {app.press_term, app.press_at = t, {px, py}}

dnd_release :: proc() {
	t := app.press_term
	app.press_term = nil
	if t == nil do return
	sync.mutex_lock(&t.mu)
	if d := t.dnd; d != nil do d.held = false
	sync.mutex_unlock(&t.mu)
}

// A program has asked for something that only this thread can do.
dnd_serve :: proc(t: ^Term) {
	sync.mutex_lock(&t.mu)
	d := t.dnd
	if d == nil {sync.mutex_unlock(&t.mu); return}
	d.ui = false
	id := d.id
	offers := d.offers
	g := d.drag
	begin := g != nil && g.start && !g.started
	label := ""
	if begin do label = drag_label(g)
	sync.mutex_unlock(&t.mu)
	if offers do drag_prepare(app.window)
	if !begin {
		if g != nil do drag_icon(t)
		return
	}
	err := drag_start(app.window, t)
	if err == "" {
		app.selecting = false
		app.sel = {}
		show_toast(fmt.tprintf("ドラッグ中: %s", label)) // the program chose the picture; this is what it really is
	} else {
		sync.mutex_lock(&t.mu)
		if t.dnd != nil && t.dnd.drag != nil && !t.dnd.drag.started do drag_drop(t.dnd)
		sync.mutex_unlock(&t.mu)
	}
	pty_write(t, transmute([]u8)dnd_code(id, "t=E", err if err != "" else "OK"))
}

// What is being dragged, in a few words.
@(private = "file")
drag_label :: proc(g: ^Drag) -> string {
	for item in g.items do if item.mime == "text/uri-list" {
		rest := string(item.data[:])
		name, n := "", 0
		for line in strings.split_lines_iterator(&rest) {
			if line == "" || line[0] == '#' do continue
			if n == 0 do name = strings.clone(uri_name(line), context.temp_allocator)
			n += 1
		}
		if n > 0 do return fmt.tprintf("%s ほか %d 件", name, n - 1) if n > 1 else name
	}
	return g.items[0].mime
}

// The last part of the path in a URI.
@(private = "file")
uri_name :: proc(uri: string) -> string {
	p := percent_decode(strings.trim_right(strings.trim_prefix(uri, "file://"), "/"))
	defer delete(p)
	name := transmute([]u8)strings.clone(p[strings.last_index_byte(p, '/') + 1:], context.temp_allocator)
	for &c in name do if c < 0x20 || c == 0x7f do c = '?'
	return string(name)
}

@(private = "file")
drag_item_free :: proc(item: ^Drag_Item) {
	drag_refuse(item)
	delete(item.mime)
	delete(item.data)
	delete(item.waiters)
}

// Whoever waits for this data gets none.
drag_refuse :: proc(item: ^Drag_Item) {
	for fd in item.waiters do drag_write(fd, nil)
	clear(&item.waiters)
	item.asked = false
}

// Forgets the drag; its thread must be over, or never have been.
drag_drop :: proc(d: ^Dnd) {
	g := d.drag
	if g == nil do return
	d.drag = nil
	for &i in g.items do drag_item_free(&i)
	delete(g.items)
	for i in g.images do delete(i.data)
	delete(g.images)
	fetch_free(g.fetch)
	free(g)
}

drag_abort :: proc(t: ^Term, d: ^Dnd, err: string) {
	reply(t, dnd_code(d.id, "t=E", err))
	if d.drag == nil do return
	if d.drag.started do sync.atomic_store(&d.drag.over, true)
	else do drag_drop(d)
}

@(private = "file")
drag_presend :: proc(t: ^Term, d: ^Dnd, bytes: []u8, done: bool) {
	g, m := d.drag, d.meta
	if g == nil || g.started do return
	if g.size += len(bytes); g.size > DND_DATA {drag_abort(t, d, "EFBIG"); return}
	if m.x >= 0 {
		if m.x >= len(g.items) {drag_abort(t, d, "EINVAL"); return}
		append(&g.items[m.x].data, ..bytes)
		g.items[m.x].have = true
		return
	}
	k := -m.x - 1
	if k > len(g.images) || k >= 16 {drag_abort(t, d, "EINVAL"); return}
	if k == len(g.images) {
		if done do return
		append(&g.images, Drag_Image{format = m.y, w = m.X, h = m.Y})
	}
	append(&g.images[k].data, ..bytes)
}

@(private = "file")
drag_data :: proc(t: ^Term, d: ^Dnd, bytes: []u8, done: bool) {
	g, y := d.drag, d.meta.y
	if g == nil do return
	if !g.started || y < 0 || y >= len(g.items) {drag_abort(t, d, "EINVAL"); return}
	if g.size += len(bytes); g.size > DND_DATA {drag_abort(t, d, "EFBIG"); return}
	item := &g.items[y]
	if item.have do return
	append(&item.data, ..bytes)
	if done {item.have = true; drag_give(item)}
}

@(private = "file")
drag_give :: proc(item: ^Drag_Item) {
	for fd in item.waiters do drag_write(fd, item.data[:])
	clear(&item.waiters)
}

// Another program wants the data of a type; it goes into fd, which is ours from now on. Caller holds t.mu.
drag_wanted :: proc(t: ^Term, d: ^Dnd, mime: string, fd: i32) {
	g := d.drag
	for &item, i in g.items do if item.mime == mime {
		append(&item.waiters, fd)
		if mime == "text/uri-list" && item.have && d.far_offer {
			if g.fetch == nil do fetch_begin(t, d, &item)
			if g.fetch != nil && g.fetch.left == 0 do drag_give(&item)
			return
		}
		if item.have {drag_give(&item); return}
		if !item.asked do pty_write(t, transmute([]u8)dnd_code(d.id, fmt.tprintf("t=e:x=5:y=%d", i)))
		item.asked = true
		return
	}
	drag_write(fd, nil)
}

// ---------- files of a drag from another machine ----------

fetch_dir :: proc() -> string {return fmt.tprintf("%s/drop", cache_dir())}

// Whoever got the files has copied them by now.
@(private = "file")
fetch_clean :: proc(dir: string) {
	list, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil do return
	for e in list do if e.type == .Directory && time.duration_hours(time.since(e.modification_time)) > 24 do _ = os.remove_all(fmt.tprintf("%s/%s", dir, e.name))
}

@(private = "file")
fetch_begin :: proc(t: ^Term, d: ^Dnd, item: ^Drag_Item) {
	f := new(Fetch)
	d.drag.fetch = f
	uris := make([dynamic]string)
	files := make([dynamic]int)
	rest := string(item.data[:])
	for line in strings.split_lines_iterator(&rest) {
		if line == "" || line[0] == '#' do continue
		if strings.has_prefix(line, "file://") do append(&files, len(uris))
		append(&uris, strings.clone(line))
	}
	f.uris, f.files, f.left, f.count = uris[:], files[:], len(files), len(files)
	if f.count > DND_FETCH_FILES {drag_abort(t, d, "EMFILE"); return}
	dir := fetch_dir()
	fetch_clean(dir)
	f.base = fmt.aprintf("%s/%d-%x", dir, os.get_pid(), time.tick_now()._nsec)
	if len(files) > 0 && os.make_directory_all(f.base, os.perm(0o700)) != nil {drag_abort(t, d, "EIO"); return}
	for i in files do pty_write(t, transmute([]u8)dnd_code(d.id, fmt.tprintf("t=k:x=%d", i + 1)))
}

@(private = "file")
fetch_free :: proc(f: ^Fetch) {
	if f == nil do return
	if f.out != nil do os.close(f.out)
	for u in f.uris do delete(u)
	delete(f.uris)
	delete(f.files)
	for _, dir in f.dirs do drop_dir_free(dir)
	delete(f.dirs)
	delete(f.seen)
	delete(f.base)
	delete(f.path)
	delete(f.text)
	free(f)
}

// One name in a directory, and nothing that leads out of it.
@(private = "file")
name_ok :: proc(s: string) -> bool {
	if s == "" || s == "." || s == ".." || len(s) > 255 do return false
	for c in transmute([]u8)s do if c == '/' || c == 0 || (ODIN_OS == .Windows && (c == '\\' || c == ':')) do return false
	return true
}

@(private = "file")
link_ok :: proc(s: string) -> bool {
	if s == "" || s[0] == '/' || len(s) > 4096 || strings.index_byte(s, 0) >= 0 do return false
	rest := s
	for part in strings.split_iterator(&rest, "/") do if part == ".." do return false
	return true
}

// Where the entry of a chunk goes. "": the program is making things up.
@(private = "file")
fetch_path :: proc(f: ^Fetch, m: Dnd_Meta) -> string {
	if m.Y == 0 {
		if m.x < 1 || m.x > len(f.uris) || !strings.has_prefix(f.uris[m.x - 1], "file://") do return ""
		name := uri_name(f.uris[m.x - 1])
		if !name_ok(name) do return ""
		dir := fmt.tprintf("%s/%d", f.base, m.x) // two files may have the same name
		_ = os.make_directory(dir, os.perm(0o700))
		return fmt.tprintf("%s/%s", dir, name)
	}
	dir, ok := f.dirs[m.Y]
	if !ok || m.y < 1 || m.y > len(dir.names) do return ""
	return fmt.tprintf("%s/%s", dir.path, dir.names[m.y - 1])
}

@(private = "file")
fetch_data :: proc(t: ^Term, d: ^Dnd, bytes: []u8, done: bool) {
	g, m := d.drag, d.meta
	if g == nil || g.fetch == nil || g.fetch.left == 0 do return
	f := g.fetch
	key := [2]int{m.x, 0} if m.Y == 0 else {-m.Y, m.y}
	if f.path == "" { 	// its first chunk
		path := fetch_path(f, m)
		if path == "" || f.seen[key] || m.Y < 0 {drag_abort(t, d, "EINVAL"); return}
		f.seen[key] = true
		if m.X == 0 {
			out, err := os.open(path, {.Write, .Create, .Excl}, os.perm(0o600))
			if err != nil {drag_abort(t, d, "EIO"); return}
			f.out = out
		}
		clear(&f.text)
		f.path = strings.clone(path)
	}
	f.size += len(bytes)
	if f.size > DND_FETCH || (m.X != 0 && len(f.text) + len(bytes) > DND_LISTING) {drag_abort(t, d, "EMFILE"); return}
	if m.X == 0 {
		if len(bytes) > 0 do if _, err := os.write(f.out, bytes); err != nil {drag_abort(t, d, "EIO"); return}
	} else do append(&f.text, ..bytes)
	if !done do return
	switch m.X {
	case 0:
		os.close(f.out)
		f.out = nil
	case 1:
		if link_ok(string(f.text[:])) do _ = os.symlink(string(f.text[:]), f.path)
	case:
		if _, twice := f.dirs[m.X]; twice || m.X < 0 || os.make_directory(f.path, os.perm(0o700)) != nil {drag_abort(t, d, "EINVAL"); return}
		names := make([dynamic]string)
		rest := string(f.text[:])
		bad := false
		for name in strings.split_iterator(&rest, "\x00") {
			if name == "" do continue
			if !name_ok(name) {bad = true; break}
			append(&names, strings.clone(name))
		}
		f.dirs[m.X] = {strings.clone(f.path), names[:]}
		f.left += len(names)
		f.count += len(names)
		if bad || f.count > DND_FETCH_FILES {drag_abort(t, d, "EINVAL" if bad else "EMFILE"); return}
	}
	delete(f.path)
	f.path = ""
	f.left -= 1
	if f.left > 0 do return
	// All here: the same list, with our copies in it.
	for &item in g.items do if item.mime == "text/uri-list" {
		clear(&item.data)
		for u, i in f.uris {
			line := u
			if strings.has_prefix(u, "file://") do line = file_uri(fmt.tprintf("%s/%d/%s", f.base, i + 1, uri_name(u)))
			append(&item.data, line)
			append(&item.data, "\r\n")
		}
		drag_give(&item)
	}
}

// Sizes of a picture to drag that make sense, in pixels.
DRAG_ICON_MAX :: 512

// RGBA pixels of a picture for the drag. Text and anything odd gives none. Caller holds t.mu.
drag_picture :: proc(i: ^Drag_Image) -> (pixels: []u8, w, h: int) {
	k := Kitty_Ctrl{t = 'd', f = i.format, s = i.w, v = i.h}
	if i.format != 24 && i.format != 32 && i.format != 100 do return
	code := base64.encode(i.data[:]) or_else ""
	defer delete(code)
	err: string
	pixels, w, h, err = kitty_load(nil, &k, transmute([]u8)code)
	if err == "" && w <= DRAG_ICON_MAX && h <= DRAG_ICON_MAX do return
	delete(pixels)
	return nil, 0, 0
}

