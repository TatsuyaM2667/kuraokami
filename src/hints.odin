package kuraokami

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:unicode/utf8"
import sdl "vendor:sdl3"

// Things on the screen worth jumping to: links, files (with a line number), git hashes, IP addresses, UUIDs.
// Hint mode puts a one or two letter label on each; Ctrl+click uses the same scanner for a single cell.

Hint_Kind :: enum u8 {Url, Path, Hash, Ip, Uuid}

Hint :: struct {
	kind:      Hint_Kind,
	text:      string, // as shown (copied and pasted)
	file:      string, // Path: absolute file name, "" when it does not exist here
	line, col: int, // 0 = not given
	a, b:      [2]i64, // first and last cell {absolute line, column}
	label:     string,
}

Hint_Op :: enum u8 {Copy, Open, Paste}
HINT_OPS := [Hint_Op]string{.Copy = "コピー", .Open = "開く", .Paste = "貼り付け"}

// ---------- scanner ----------

// One logical line (soft wraps joined) with the cell of every character.
Scan_Line :: struct {
	rs:  [dynamic]rune,
	pos: [dynamic][2]i64,
	uri: [dynamic]string, // OSC 8 target per character
}

// Caller holds t.mu. Returns the line after the last one it read.
scan_line :: proc(t: ^Term, from: i64) -> (s: Scan_Line, next: i64) {
	s.rs.allocator, s.pos.allocator, s.uri.allocator = context.temp_allocator, context.temp_allocator, context.temp_allocator
	next = from
	for len(s.rs) < 1 << 14 {
		ln := abs_ln(t, next)
		if ln == nil do break
		for c, x in ln.cells {
			if c.wide >= 2 do continue
			r := c.ch
			if r >= CLUSTER_BASE {buf: [4]u8; r, _ = utf8_first(cell_text(t, r, &buf))}
			append(&s.rs, r if r != 0 else ' ')
			append(&s.pos, [2]i64{next, i64(x)})
			id := int(cell_link(c))
			append(&s.uri, t.links[id].uri if id < len(t.links) else "")
		}
		next += 1
		if !ln.wrapped do break
	}
	return
}

logical_start :: proc(t: ^Term, abs: i64) -> i64 {
	a := abs
	for abs - a < 200 {
		p := abs_ln(t, a - 1)
		if p == nil || !p.wrapped do break
		a -= 1
	}
	return a
}

@(private = "file")
is_stop :: proc(r: rune) -> bool {
	if r <= ' ' || r == 0x3000 do return true
	if r >= 0x2500 && r <= 0x259F do return true // box drawing: TUI frames
	return strings.contains_rune("\"'<>`|「」『』【】（）、。…❯", r)
}

@(private = "file")
is_digit :: proc(r: rune) -> bool {return r >= '0' && r <= '9'}
@(private = "file")
is_hex :: proc(r: rune) -> bool {return is_digit(r) || (r >= 'a' && r <= 'f')}
@(private = "file")
is_alnum :: proc(r: rune) -> bool {return is_digit(r) || (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z')}

// The rest of `rs` starting with a number: its value and length (0 = no number).
@(private = "file")
number_at :: proc(rs: []rune, i: int) -> (v, n: int) {
	for i + n < len(rs) && n < 9 && is_digit(rs[i + n]) {
		v = v * 10 + int(rs[i + n] - '0')
		n += 1
	}
	return
}

// "main.odin:12:5", "main.odin(12:5)", "main.cs(12,5)", "main.odin" -> length of the file name, line, column,
// and the length of the whole reference.
split_location :: proc(rs: []rune) -> (name, line, col, total: int) {
	for i in 1 ..< len(rs) {
		if rs[i] != ':' && rs[i] != '(' do continue
		v, n := number_at(rs, i + 1)
		if n == 0 do continue
		j := i + 1 + n
		c := 0
		if j < len(rs) && (rs[j] == ':' || (rs[i] == '(' && rs[j] == ',')) {
			if cv, cn := number_at(rs, j + 1); cn > 0 {c = cv; j += 1 + cn}
		}
		if rs[i] == '(' {
			if j >= len(rs) || rs[j] != ')' do continue
			j += 1
		} else if j < len(rs) && is_alnum(rs[j]) do continue // "a:12px"
		return i, v, c, j
	}
	return len(rs), 0, 0, len(rs)
}

// Absolute name of an existing file or directory, tried in each directory; git's a/ and b/ prefixes count.
resolve_path :: proc(p: string, dirs: []string) -> string {
	if p == "" || p == "." || p == ".." || p == "/" do return ""
	when ODIN_OS == .Windows { 	// "//host/share" on the screen must not make us connect to that host
		if p[0] == '/' || p[0] == '\\' do return ""
		if local_path(p) do return strings.clone(p, context.temp_allocator) if os.exists(p) else ""
		if strings.contains_rune(p, ':') do return ""
	}
	if strings.has_prefix(p, "~/") || p[0] == '/' {
		full := expand_home(p)
		return strings.clone(full, context.temp_allocator) if os.exists(full) else ""
	}
	for d in dirs do if d != "" {
		for q in ([2]string{p, p[2:] if strings.has_prefix(p, "a/") || strings.has_prefix(p, "b/") else ""}) {
			if q == "" do continue
			full, _ := filepath.join({d, q}, context.temp_allocator)
			when ODIN_OS == .Windows do full, _ = strings.replace_all(full, "\\", "/", context.temp_allocator)
			if os.exists(full) do return full
		}
	}
	return ""
}

scan_hints :: proc(s: Scan_Line, dirs: []string, out: ^[dynamic]Hint) {
	str :: proc(rs: []rune) -> string {return utf8.runes_to_string(rs, context.temp_allocator)}
	add :: proc(s: Scan_Line, out: ^[dynamic]Hint, h: Hint, x0, x1: int) { 	// [x0, x1)
		h := h
		if h.text == "" do h.text = str(s.rs[x0:x1])
		h.a, h.b = s.pos[x0], s.pos[x1 - 1]
		append(out, h)
	}
	// Returns the end of the path it added, or 0.
	path :: proc(s: Scan_Line, dirs: []string, out: ^[dynamic]Hint, x0, x1: int) -> int {
		rs := s.rs[x0:x1]
		if len(rs) < 2 do return 0
		name, line, col, total := split_location(rs)
		p := str(rs[:name])
		shaped := strings.contains_rune(p, '/') || strings.contains_rune(p, '.') || line > 0
		if !shaped && !(name >= 6 && dirs != nil) do return 0 // a bare word is only a file when it is one (Makefile)
		file := resolve_path(p, dirs)
		if file == "" {
			if x0 > 0 && s.rs[x0 - 1] == '…' do return 0 // a shortened path in a prompt
			// Not here (another host, a deleted file): still worth copying when it clearly is a path.
			rooted := strings.has_prefix(p, "/") || strings.has_prefix(p, "~/") || strings.has_prefix(p, "./") || strings.has_prefix(p, "../")
			if !(rooted && strings.count(p, "/") > 1) && !(line > 0 && strings.contains_rune(p, '.') && is_alnum(rs[0]) && !is_digit(rs[0])) do return 0
		}
		if line == 0 { 	// Python: File "x.py", line 12
			mark := []rune{'"', ',', ' ', 'l', 'i', 'n', 'e', ' '}
			if e := x0 + total; e + len(mark) < len(s.rs) {
				same := true
				for r, i in mark do if s.rs[e + i] != r do same = false
				if same do line, _ = number_at(s.rs[:], e + len(mark))
			}
		}
		add(s, out, Hint{kind = .Path, file = file, line = line, col = col}, x0, x0 + total)
		return x0 + total
	}
	rs := s.rs[:]
	for x := 0; x < len(rs); {
		if s.uri[x] != "" {
			e := x
			for e < len(rs) && s.uri[e] == s.uri[x] do e += 1
			add(s, out, Hint{kind = .Url, text = strings.clone(s.uri[x], context.temp_allocator)}, x, e)
			x = e
			continue
		}
		if is_stop(rs[x]) {x += 1; continue}
		e := x
		for e < len(rs) && !is_stop(rs[e]) && s.uri[e] == "" do e += 1
		end := e
		for x < e && strings.contains_rune("([{", rs[x]) do x += 1
		// Closing punctuation belongs to the sentence, a bracket only when it was opened outside.
		trim: for e > x {
			switch rs[e - 1] {
			case '.', ',', ';', ':', '!', '?':
			case ')', ']', '}':
				depth := 0
				for r in rs[x:e] {
					if strings.contains_rune("([{", r) do depth += 1
					else if strings.contains_rune(")]}", r) do depth -= 1
				}
				if depth >= 0 do break trim
			case:
				break trim
			}
			e -= 1
		}
		b := x
		x = end
		// URL
		found := false
		for i in b ..< e - 2 do if rs[i] == ':' && rs[i + 1] == '/' && rs[i + 2] == '/' {
			st := i
			for st > b && is_alnum(rs[st - 1]) do st -= 1
			if i - st >= 3 && i + 3 < e {add(s, out, Hint{kind = .Url}, st, e); found = true}
			break
		}
		if found do continue
		if b >= e do continue
		// Path: the whole word, then what follows "=" or ":" (--out=/tmp/x), then its ASCII parts (日本語main.odinです)
		if path(s, dirs, out, b, e) != 0 do continue
		for i in b ..< e {
			if rs[i] == '=' || rs[i] == ':' do if path(s, dirs, out, i + 1, e) != 0 {found = true; break}
		}
		if !found do for i := b; i < e; {
			if rs[i] > 0x7e {i += 1; continue}
			j := i
			for j < e && rs[j] <= 0x7e do j += 1
			if (i > b || j < e) && path(s, dirs, out, i, j) != 0 do found = true
			i = j
		}
		if found do continue
		// IP addresses
		if n := ipv4_len(rs[b:e]); n > 0 {add(s, out, Hint{kind = .Ip}, b, b + n); continue}
		if is_ipv6(rs[b:e]) {add(s, out, Hint{kind = .Ip}, b, e); continue}
		// Hashes and UUIDs
		for i := b; i < e; {
			if !is_alnum(rs[i]) {i += 1; continue}
			j := i
			hex, digit, letter := true, false, false
			dashes := 0
			for j < e && (is_alnum(rs[j]) || rs[j] == '-') {
				if rs[j] == '-' do dashes += 1
				else if is_digit(rs[j]) do digit = true
				else if is_hex(rs[j]) do letter = true
				else do hex = false
				j += 1
			}
			n := j - i
			if hex && dashes == 4 && n == 36 && rs[i + 8] == '-' && rs[i + 13] == '-' && rs[i + 18] == '-' && rs[i + 23] == '-' {
				add(s, out, Hint{kind = .Uuid}, i, j)
			} else {
				for k := i; k < j; { 	// "abc1234-dirty", "v1.2-5-gabc1234"
					m := k
					h, d, l := true, false, false
					for m < j && rs[m] != '-' {
						if is_digit(rs[m]) do d = true
						else if is_hex(rs[m]) do l = true
						else if !(m == k && rs[m] == 'g') do h = false
						m += 1
					}
					st := k + 1 if m > k && rs[k] == 'g' else k
					if w := m - st; h && d && l && ((w >= 7 && w <= 40) || w == 64) do add(s, out, Hint{kind = .Hash}, st, m)
					k = m + 1
				}
			}
			i = j
		}
	}
}

@(private = "file")
ipv4_len :: proc(rs: []rune) -> int {
	i := 0
	for part in 0 ..< 4 {
		v, n := number_at(rs, i)
		if n == 0 || n > 3 || v > 255 do return 0
		i += n
		if part < 3 {
			if i >= len(rs) || rs[i] != '.' do return 0
			i += 1
		}
	}
	if i < len(rs) && rs[i] == ':' {
		if _, n := number_at(rs, i + 1); n > 0 do i += 1 + n
	}
	return i if i == len(rs) || !(is_alnum(rs[i]) || rs[i] == '.') else 0
}

@(private = "file")
is_ipv6 :: proc(rs: []rune) -> bool {
	colons, digits := 0, 0
	double := false
	for r, i in rs {
		if r == ':' {
			colons += 1
			if i > 0 && rs[i - 1] == ':' do double = true
		} else if is_hex(r) || (r >= 'A' && r <= 'F') do digits += 1
		else do return false
	}
	return digits >= 3 && colons <= 7 && (colons == 7 || (double && colons >= 2))
}

// Directories a relative path on this pane's screen may start from.
hint_dirs :: proc(t: ^Term) -> []string {
	dirs := make([]string, 2, context.temp_allocator)
	dirs[0] = shell_cwd(t)
	if j := pty_job_cwd(t); j != dirs[0] do dirs[1] = j
	return dirs
}

// The link, file, ... under a cell of the view (Ctrl+click). Caller does not hold t.mu.
hint_at :: proc(t: ^Term, x, y: int) -> (hit: Hint, ok: bool) {
	sync.mutex_lock(&t.mu)
	at := [2]i64{view_abs(t, y), i64(x)}
	s, _ := scan_line(t, logical_start(t, at[0]))
	for &u in s.uri do if u != "" do u = strings.clone(u, context.temp_allocator)
	sync.mutex_unlock(&t.mu)
	out := make([dynamic]Hint, context.temp_allocator)
	scan_hints(s, hint_dirs(t), &out)
	for h in out {
		if h.kind != .Url && h.file == "" do continue // nothing a click could open
		after := at[0] > h.a[0] || (at[0] == h.a[0] && at[1] >= h.a[1])
		before := at[0] < h.b[0] || (at[0] == h.b[0] && at[1] <= h.b[1] + 1) // + 1: the tail of a wide character
		if after && before do return h, true
	}
	return
}

// ---------- hint mode ----------

HINT_LETTERS :: "asdfghjklqwertyuiopzxcvbnm"

Hint_Mode :: struct {
	on:    bool,
	op:    Hint_Op,
	term:  ^Term,
	list:  [dynamic]Hint,
	typed: [2]u8,
	n:     int,
}

hints_open :: proc(op: Hint_Op) {
	hints_close()
	t := focused()
	found := make([dynamic]Hint, context.temp_allocator)
	lines := make([dynamic]Scan_Line, context.temp_allocator)
	sync.mutex_lock(&t.mu)
	top, bot := view_abs(t, 0), view_abs(t, t.rows - 1)
	for abs := logical_start(t, top); abs <= bot; abs = fold_end(t, abs) {
		s, next := scan_line(t, abs)
		if next == abs do break
		for &u in s.uri do if u != "" do u = strings.clone(u, context.temp_allocator)
		append(&lines, s)
		abs = next
	}
	sync.mutex_unlock(&t.mu)
	dirs := hint_dirs(t)
	for s in lines do scan_hints(s, dirs, &found)
	hm := &app.hints
	for h in found {
		if h.b[0] < top || h.a[0] > bot do continue
		h := h
		h.text, h.file = strings.clone(h.text), strings.clone(h.file)
		append(&hm.list, h)
	}
	if len(hm.list) == 0 {show_toast("画面にリンクやファイル名が見つかりません"); return}
	hint_labels(hm.list[:])
	hm.on, hm.op, hm.term, hm.n = true, op, t, 0
	ime_pause(true)
	app.redraw = true
}

// Shortest labels nearest to the prompt; the same text shares one label.
hint_labels :: proc(list: []Hint) {
	seen := make(map[string]string, context.temp_allocator)
	for h in list do seen[h.text] = ""
	two := len(seen) > len(HINT_LETTERS)
	n := 0
	for i := len(list) - 1; i >= 0; i -= 1 {
		h := &list[i]
		if l := seen[h.text]; l != "" {h.label = strings.clone(l); continue}
		L := HINT_LETTERS
		if n >= len(L) * len(L) do break // no label left: hundreds of links on one screen
		h.label = strings.clone(L[n:n + 1]) if !two else fmt.aprintf("%c%c", L[n / len(L)], L[n % len(L)])
		seen[h.text] = h.label
		n += 1
	}
}

hints_close :: proc() {
	hm := &app.hints
	if hm.on do ime_pause(false)
	for h in hm.list {delete(h.text); delete(h.file); delete(h.label)}
	clear(&hm.list)
	hm.on, hm.n, hm.term = false, 0, nil
	app.redraw = true
}

hint_run :: proc(t: ^Term, h: Hint, op: Hint_Op) {
	switch op {
	case .Copy:
		set_clipboard(h.text)
		show_toast(fmt.tprintf("コピーしました: %s", h.text))
	case .Paste:
		paste(h.text)
	case .Open:
		switch {
		case h.kind == .Url:
			if url_allowed(h.text) do _ = sdl.OpenURL(strings.clone_to_cstring(h.text, context.temp_allocator))
			else do show_toast(fmt.tprintf("このリンクは開きません: %s", h.text))
		case h.file != "":
			if os.is_dir(h.file) do _ = sdl.OpenURL(fmt.ctprintf("file://%s%s", "/" when ODIN_OS == .Windows else "", h.file))
			else do open_in_editor(h.file, h.line, h.col)
		case h.kind == .Path:
			show_toast(fmt.tprintf("ファイルが見つかりません: %s", h.text))
		case:
			hint_run(t, h, .Copy) // a hash or an address has nothing to open
		}
	}
}

// A letter, or a control key (0 = something else).
hints_key :: proc(r: rune, shift: bool, key: sdl.Keycode) {
	hm := &app.hints
	app.redraw = true
	switch key {
	case sdl.K_TAB, sdl.K_SPACE:
		hm.op = Hint_Op((int(hm.op) + 1) % len(Hint_Op))
		return
	case sdl.K_BACKSPACE:
		hm.n = max(0, hm.n - 1)
		return
	}
	if r < 'a' || r > 'z' {
		if key != sdl.K_LSHIFT && key != sdl.K_RSHIFT do hints_close()
		return
	}
	hm.typed[hm.n] = u8(r)
	hm.n += 1
	typed := string(hm.typed[:hm.n])
	some := false
	for h in hm.list {
		if h.label == typed {
			h := h
			h.text, h.file = strings.clone(h.text, context.temp_allocator), strings.clone(h.file, context.temp_allocator)
			t, op := hm.term, hm.op
			if shift do op = .Copy if op == .Open else .Open
			hints_close()
			if t == focused() do hint_run(t, h, op)
			return
		}
		if strings.has_prefix(h.label, typed) do some = true
	}
	if !some || hm.n >= len(hm.typed) do hints_close()
}

draw_hints :: proc(t: ^Term, x0, y0: f32, view: View, frac: f32) {
	hm := &app.hints
	if !hm.on || hm.term != t do return
	cw, ch := f32(fonts.cell_w), f32(fonts.cell_h)
	typed := string(hm.typed[:hm.n])
	accent := cfg.palette[3]
	for h in hm.list {
		if h.label == "" || !strings.has_prefix(h.label, typed) do continue
		for l in h.a[0] ..= h.b[0] {
			line, shown := view_y(view, l)
			y := y0 + (f32(line) + frac) * ch
			if !shown || line < 0 || y > f32(ren.height) do continue
			c0 := h.a[1] if l == h.a[0] else 0
			c1 := h.b[1] if l == h.b[0] else i64(t.cols - 1)
			quad(&ren.ov, x0 + f32(c0) * cw, y, x0 + f32(c1 + 1) * cw, y + ch, fade(accent, 0.16))
			quad(&ren.ov, x0 + f32(c0) * cw, y + ch - 2, x0 + f32(c1 + 1) * cw, y + ch, fade(accent, 0.8))
		}
		// The label stands before the text when there is room, so the text stays readable.
		line, shown := view_y(view, h.a[0])
		y := y0 + (f32(line) + frac) * ch
		if !shown || line < 0 do continue
		w := f32(len(h.label)) * cw + 4
		x := x0 + f32(h.a[1]) * cw
		x = max(x - w, x0 - f32(cfg.padding) + 1)
		rounded_rect(&ren.ov, x, y, x + w, y + ch, 3, rgba(accent))
		dark := mix(accent, 0x000000, 0.85)
		draw_label(&ren.ov, x + 2, y, h.label, rgba(dark, 110))
		draw_label(&ren.ov, x + 2 + f32(hm.n) * cw, y, h.label[hm.n:], rgba(dark))
	}
}

// ---------- editor ----------

when ODIN_OS == .Windows {
	GUI_EDITORS := [?]string{"zed", "code", "codium", "code-insiders", "cursor", "windsurf", "subl", "gvim", "notepad"}
	AUTO_EDITORS := [?]string{"zed", "code", "codium", "nvim", "vim", "hx", "micro", "notepad"}
} else when ODIN_OS == .Darwin {
	GUI_EDITORS := [?]string{"zed", "code", "codium", "code-insiders", "cursor", "windsurf", "subl", "mate", "bbedit"}
	AUTO_EDITORS := [?]string{"zed", "code", "codium", "nvim", "vim", "hx", "micro", "nano", "vi"}
} else {
	GUI_EDITORS := [?]string{"zed", "zeditor", "dev.zed.Zed", "code", "codium", "code-insiders", "cursor", "windsurf", "subl", "gvim", "kate", "gedit"}
	AUTO_EDITORS := [?]string{"zed", "zeditor", "dev.zed.Zed", "code", "codium", "nvim", "vim", "hx", "micro", "nano", "vi"}
}

// Command line that opens a file at a line. `spec` is the editor setting: a program, or a command with
// {file}, {line} and {col}. Every part stays one argument: names never go through a shell.
editor_argv :: proc(spec, file: string, line, col: int) -> (argv: []string, gui: bool) {
	out := make([dynamic]string, context.temp_allocator)
	parts := command_words(spec)
	if len(parts) == 0 do return nil, false
	base := filepath.base(parts[0])
	when ODIN_OS == .Windows do base = strings.trim_suffix(strings.trim_suffix(base, ".exe"), ".cmd")
	for g in GUI_EDITORS do if base == g do gui = true
	if strings.contains(spec, "{file}") {
		for p in parts {
			q, _ := strings.replace_all(p, "{line}", fmt.tprint(max(line, 1)), context.temp_allocator)
			q, _ = strings.replace_all(q, "{col}", fmt.tprint(max(col, 1)), context.temp_allocator)
			q, _ = strings.replace_all(q, "{file}", file, context.temp_allocator)
			append(&out, q)
		}
		return out[:], gui
	}
	append(&out, ..parts)
	at := file
	if line > 0 do at = fmt.tprintf("%s:%d", file, line)
	if line > 0 && col > 0 do at = fmt.tprintf("%s:%d:%d", file, line, col)
	when ODIN_OS == .Windows do if base == "notepad" { 	// has no way to name a line
		append(&out, file)
		return out[:], gui
	}
	switch base {
	case "zed", "zeditor", "dev.zed.Zed", "subl", "hx", "helix":
		append(&out, at)
	case "code", "codium", "code-insiders", "cursor", "windsurf":
		append(&out, "-g", at)
	case "kate":
		if line > 0 do append(&out, "-l", fmt.tprint(line))
		append(&out, file)
	case: 	// vi, vim, nvim, gvim, nano, emacs, kak, micro
		if line > 0 do append(&out, fmt.tprintf("+%d", line))
		append(&out, file)
	}
	return out[:], gui
}

editor_command :: proc() -> string {
	if cfg.editor != "" do return cfg.editor
	for v in ([?]string{"VISUAL", "EDITOR"}) do if e := os.get_env(v, context.temp_allocator); e != "" do return e
	for e in AUTO_EDITORS do if in_path(e) do return e
	return "vi"
}

open_in_editor :: proc(file: string, line, col: int) {
	argv, gui := editor_argv(editor_command(), file, line, col)
	if len(argv) == 0 || !in_path(argv[0]) {
		show_toast(fmt.tprintf("エディタが見つかりません: %s（設定の editor で指定できます）", editor_command()))
		return
	}
	if gui {
		spawn_detached(argv)
		show_toast(fmt.tprintf("%s で開きました: %s", filepath.base(argv[0]), filepath.base(file)))
		return
	}
	if t := new_term(filepath.dir(file), argv); t != nil do add_tab(t)
}
