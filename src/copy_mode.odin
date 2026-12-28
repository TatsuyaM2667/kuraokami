package kuraokami

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:unicode"
import sdl "vendor:sdl3"

// Copy mode: walk the screen and the scrollback with vi keys, select, copy.

Copy_Mode :: struct {
	on:     bool,
	term:   ^Term,
	at:     [2]i64, // {absolute line, column}
	anchor: [2]i64,
	last:   i64, // line before this key
	sel:    u8, // 0, or 'v' characters, 'V' lines, 'b' block
}

copy_open :: proc() {
	t := focused()
	sync.mutex_lock(&t.mu)
	at := [2]i64{view_abs(t, t.rows - 1), 0}
	if t.view_off == 0 do at = {screen_top_abs(t) + i64(t.cy), i64(t.cx)}
	sync.mutex_unlock(&t.mu)
	app.copy = {on = true, term = t, at = at}
	app.sel = {}
	ime_pause(true)
	app.redraw = true
}

copy_close :: proc() {
	if !app.copy.on do return
	app.copy = {}
	app.sel = {}
	ime_pause(false)
	app.redraw = true
}

@(private = "file")
char_class :: proc(l: []Cell, x: int) -> int {
	r := l[x].ch
	if l[x].wide == 2 && x > 0 do r = l[x - 1].ch
	if r <= ' ' do return 0
	return 1 if r > 0x7f || unicode.is_letter(r) || unicode.is_digit(r) || r == '_' else 2
}

// Next word start (dir > 0), previous word start (dir < 0), or next word end. Caller holds t.mu.
word_move :: proc(t: ^Term, at: [2]i64, dir: int, to_end := false) -> [2]i64 {
	step :: proc(t: ^Term, p: ^[2]i64, dir: int) -> bool {
		l, ok := abs_line(t, p[0])
		if !ok do return false
		if x := p[1] + i64(dir); x >= 0 && x < i64(len(l)) {p[1] = x; return true}
		n, ok2 := abs_line(t, p[0] + i64(dir))
		if !ok2 do return false
		p^ = {p[0] + i64(dir), 0 if dir > 0 else i64(len(n) - 1)}
		return true
	}
	class :: proc(t: ^Term, p: [2]i64) -> int {
		l, ok := abs_line(t, p[0])
		return char_class(l, int(p[1])) if ok && int(p[1]) < len(l) else 0
	}
	p := at
	if dir > 0 && !to_end {
		c, ln := class(t, p), p[0]
		for class(t, p) == c && c != 0 && p[0] == ln do if !step(t, &p, 1) do return at
		for class(t, p) == 0 do if !step(t, &p, 1) do return at
		return p
	}
	if !step(t, &p, dir) do return at
	for class(t, p) == 0 do if !step(t, &p, dir) do return at
	c := class(t, p)
	for {
		q := p
		if !step(t, &q, dir) || q[0] != p[0] || class(t, q) != c do return p
		p = q
	}
}

// A character as typed on the keyboard, or a key without one.
copy_key :: proc(r: rune, key: sdl.Keycode, ctrl: bool) {
	c := &app.copy
	t := c.term
	app.redraw = true
	if t != focused() {copy_close(); return}
	sync.mutex_lock(&t.mu)
	lo, hi := first_abs(t), screen_top_abs(t) + i64(t.rows) - 1
	last_x := i64(t.cols - 1)
	page := i64(t.rows)
	c.at[0] = clamp(c.at[0], lo, hi)
	quit, copy_it := false, false
	defer {
		if !quit && !copy_it do copy_sync()
		sync.mutex_unlock(&t.mu)
		if copy_it {
			text := selection_text()
			set_clipboard(text)
			copy_close()
			show_toast(fmt.tprintf("コピーしました（%d 文字）", strings.rune_count(text)))
		} else if quit do copy_close()
	}
	switch key {
	case sdl.K_ESCAPE:
		if c.sel != 0 do c.sel = 0
		else do quit = true
		return
	case sdl.K_RETURN, sdl.K_KP_ENTER:
		if c.sel == 0 do quit = true
		else do copy_it = true
		return
	case sdl.K_LEFT: c.at[1] = max(0, c.at[1] - 1); return
	case sdl.K_RIGHT: c.at[1] = min(last_x, c.at[1] + 1); return
	case sdl.K_UP: c.at[0] -= 1; return
	case sdl.K_DOWN: c.at[0] += 1; return
	case sdl.K_PAGEUP: c.at[0] -= page; return
	case sdl.K_PAGEDOWN: c.at[0] += page; return
	case sdl.K_HOME: c.at[1] = 0; return
	case sdl.K_END: c.at[1] = last_x; return
	}
	toggle :: proc(c: ^Copy_Mode, kind: u8) {
		if c.sel == 0 do c.anchor = c.at
		c.sel = 0 if c.sel == kind else kind
	}
	if ctrl {
		switch r {
		case 'u': c.at[0] -= page / 2
		case 'd': c.at[0] += page / 2
		case 'b': c.at[0] -= page
		case 'f': c.at[0] += page
		case 'v': toggle(c, 'b')
		case 'c': quit = true
		}
		return
	}
	l, _ := abs_line(t, c.at[0])
	switch r {
	case 'h': c.at[1] = max(0, c.at[1] - (2 if int(c.at[1]) < len(l) && c.at[1] >= 2 && l[c.at[1] - 1].wide == 2 else 1))
	case 'l': c.at[1] = min(last_x, c.at[1] + (2 if int(c.at[1]) < len(l) && l[c.at[1]].wide == 1 else 1))
	case 'k': c.at[0] -= 1
	case 'j': c.at[0] += 1
	case 'w': c.at = word_move(t, c.at, 1)
	case 'b': c.at = word_move(t, c.at, -1)
	case 'e': c.at = word_move(t, c.at, 1, true)
	case '0': c.at[1] = 0
	case '^', '$':
		a, b := i64(0), i64(0)
		for cell, x in l do if cell.ch > ' ' {
			if a == 0 && l[0].ch <= ' ' do a = i64(x)
			b = i64(x)
		}
		c.at[1] = a if r == '^' else b
	case 'g': c.at = {lo, 0}
	case 'G': c.at = {hi, 0}
	case 'H': c.at[0] = view_abs(t, 0)
	case 'M': c.at[0] = view_abs(t, t.rows / 2)
	case 'L': c.at[0] = view_abs(t, t.rows - 1)
	case '[', '{':
		for i := len(t.marks) - 1; i >= 0; i -= 1 do if t.marks[i].prompt < c.at[0] {c.at = {t.marks[i].prompt, 0}; break}
	case ']', '}':
		for m in t.marks do if m.prompt > c.at[0] {c.at = {m.prompt, 0}; break}
	case 'z':
		#reverse for m in t.marks do if m.prompt <= c.at[0] {
			if !t.use_alt && fold_toggle_at(t, m.prompt) do c.at = {m.prompt, 0}
			break
		}
	case 'v', ' ': toggle(c, 'v')
	case 'V': toggle(c, 'V')
	case 'o': if c.sel != 0 do c.at, c.anchor = c.anchor, c.at
	case 'y': copy_it = c.sel != 0
	case 'q': quit = true
	case 'n', 'N', '/', '?':
		if r == 'n' || r == 'N' {
			if len(app.search_text) > 0 {
				if p, ok := search(t, app.search_text[:], c.at, -1 if r == 'n' else 1); ok {
					c.at, app.search_cur = p, p
					if !t.use_alt do fold_reveal(t, p[0])
				}
			}
			return
		}
		app.search_on = true
		clear(&app.search_text)
		app.search_cur = c.at
		app.search_count = 0
		ime_pause(false)
	}
}

// Clamp the cursor, keep it in view and rebuild the selection. Caller holds t.mu.
copy_sync :: proc() {
	c := &app.copy
	t := c.term
	c.at[0] = clamp(c.at[0], first_abs(t), screen_top_abs(t) + i64(t.rows) - 1)
	c.at[1] = clamp(c.at[1], 0, i64(t.cols - 1))
	if l, ok := abs_line(t, c.at[0]); ok && int(c.at[1]) < len(l) && l[c.at[1]].wide == 2 && c.at[1] > 0 do c.at[1] -= 1
	margin := i64(1 if t.rows > 6 else 0) // the pinned command line covers the first row
	if !t.use_alt do for f in t.folds do if c.at[0] >= f[0] && c.at[0] < f[1] do c.at[0] = f[0] - 1 if c.at[0] < c.last else f[1] // over a fold
	c.last = c.at[0]
	y, _ := view_y(view_of(t, t.view_off), c.at[0])
	if y < margin do scroll_view(t, int(margin - y))
	if y > i64(t.rows - 1) do scroll_view(t, int(i64(t.rows - 1) - y))
	if c.sel == 0 {app.sel = {}; return}
	a, b := c.anchor, c.at
	if c.sel == 'V' {
		if a[0] > b[0] do a, b = b, a
		a[1], b[1] = 0, i64(t.cols - 1)
	} else if hi := &a if a[0] > b[0] || (a[0] == b[0] && a[1] > b[1]) else &b; hi[1] + 1 < i64(t.cols) {
		if l, ok := abs_line(t, hi[0]); ok && int(hi[1]) < len(l) && l[hi[1]].wide == 1 do hi[1] += 1 // the whole wide character
	}
	app.sel = {active = true, a = a, b = b, term = t, block = c.sel == 'b'}
}

draw_copy_cursor :: proc(t: ^Term, x0, y0: f32, view: View, frac: f32) {
	c := &app.copy
	if !c.on || c.term != t do return
	cw, ch := f32(fonts.cell_w), f32(fonts.cell_h)
	line, _ := view_y(view, c.at[0])
	x, y := x0 + f32(c.at[1]) * cw, y0 + (f32(line) + frac) * ch
	col := cfg.palette[3]
	quad(&ren.ov, x, y, x + cw, y + ch, fade(col, 0.45))
	quad(&ren.ov, x, y, x + cw, y + 2, rgba(col))
	quad(&ren.ov, x, y + ch - 2, x + cw, y + ch, rgba(col))
	quad(&ren.ov, x, y, x + 2, y + ch, rgba(col))
	quad(&ren.ov, x + cw - 2, y, x + cw, y + ch, rgba(col))
}

// One line of help at the bottom while a keyboard mode is on.
mode_label :: proc() -> string {
	if app.copy.on && !app.search_on {
		what := "移動 hjkl w b g G  選択 v V Ctrl+v  検索 / n N  コマンド [ ]  折りたたみ z  終了 q"
		if app.copy.sel != 0 do what = "コピー y  反対の端へ o  解除 Esc"
		return fmt.tprintf(" コピーモード  %s ", what)
	}
	if app.hints.on {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, " ヒント  ")
		for op in Hint_Op do fmt.sbprintf(&b, "[%s] " if op == app.hints.op else " %s  ", HINT_OPS[op])
		other := Hint_Op.Copy if app.hints.op == .Open else Hint_Op.Open
		fmt.sbprintf(&b, " Tab で切り替え  Shift+文字で%s  Esc で終了 ", HINT_OPS[other])
		return strings.to_string(b)
	}
	if app.prefix != {} {
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, " %s  ", chord_label(app.prefix))
		for k in cfg.binds do if k.prefix == app.prefix {
			what := ACTION_LABELS[k.action] if ACTION_LABELS[k.action] != "" else fmt.tprintf("%v %d", k.action, k.arg)
			fmt.sbprintf(&b, "%s %s   ", chord_label(k.chord), what)
		}
		strings.write_string(&b, "Esc でやめる ")
		return truncate_cells(strings.to_string(b), max(10, ren.width / max(fonts.cell_w, 1) - 2))
	}
	return ""
}

// Keys must arrive as keys while a mode is on: an active input method (Japanese) would swallow the letters.
ime_pause :: proc(on: bool) {
	app.ime_paused = on
	ime_update()
}

// Turns the input method on or off: a mode of ours, or the program in the focused pane (CSI ? 737769 l).
// Called with every turn of the main loop. While it is off no text events come: on_key makes the characters.
ime_update :: proc() {
	if app.window == nil do return
	want := !app.ime_paused
	if want && !app.search_on && !app.palette_on && len(app.tabs) > 0 {
		t := focused()
		sync.mutex_lock(&t.mu)
		want = !t.ime_off
		sync.mutex_unlock(&t.mu)
	}
	if want == sdl.TextInputActive(app.window) do return
	if want {_ = sdl.StartTextInput(app.window); return}
	_ = sdl.StopTextInput(app.window)
	delete(app.preedit)
	app.preedit = ""
	app.redraw = true
}
