package kuraokami

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import "core:sync"
import sdl "vendor:sdl3"

// What the shell integration (OSC 133) and OSC 9;4 tell about commands, and everything drawn from it:
// success / failure marks in the margin, the scrollbar, the pinned command line, selecting an output.

// ---------- parser side (t.mu held) ----------

Mark :: struct {
	prompt:   i64, // absolute line of the prompt
	out, end: i64, // the output: first line, and one past the last; -1 until known
	status:   int,
	secs:     f64,
	cmd:      string, // command line as reported by kuraokami's shell integration, or ""
	folded:   bool, // the output is hidden (fold.odin)
}

MAX_MARKS :: 4096

last_mark :: proc(t: ^Term) -> ^Mark {
	return &t.marks[len(t.marks) - 1] if len(t.marks) > 0 else nil
}

clip_bytes :: proc(s: string, n: int) -> string {
	n := min(n, len(s))
	for n > 0 && n < len(s) && s[n] & 0xC0 == 0x80 do n -= 1
	return s[:n]
}

// OSC 133;A at the cursor. Marks at or below it belong to text that is no longer there (the screen was
// cleared, or the shell draws the same prompt again).
mark_prompt :: proc(t: ^Term) {
	if t.use_alt do return
	abs := t.total_pushed + i64(t.cy)
	if m := last_mark(t); m != nil && m.prompt == abs && m.out < 0 do return
	marks_drop(t, abs)
	if m := last_mark(t); m != nil do m.out, m.end = min(m.out, abs), min(m.end, abs) // its last lines were written over
	if len(t.marks) >= MAX_MARKS {
		for m in t.marks[:1024] do delete(m.cmd)
		remove_range(&t.marks, 0, 1024)
		folds_update(t)
	}
	append(&t.marks, Mark{prompt = abs, out = -1, end = -1})
}

marks_drop :: proc(t: ^Term, from: i64) {
	folds_open_from(t, from)
	for m := last_mark(t); m != nil && m.prompt >= from; m = last_mark(t) {
		delete(m.cmd)
		pop(&t.marks)
	}
}

// The visible screen was erased. A prompt that is being typed at (Ctrl+L) is drawn again at the top.
marks_cleared :: proc(t: ^Term) {
	m := last_mark(t)
	if t.use_alt || m == nil || m.prompt < t.total_pushed do return
	typing := m.out < 0
	marks_drop(t, t.total_pushed)
	if typing do append(&t.marks, Mark{prompt = t.total_pushed, out = -1, end = -1})
}

Progress_State :: enum u8 {None, Normal, Error, Busy, Paused} // the values of OSC 9;4;<state>

Progress :: struct {
	state:   Progress_State,
	percent: u8,
}

// OSC 9;<n>;... with a small number is a ConEmu command, not a notification: 4 = progress, 9 = directory.
conemu_command :: proc(t: ^Term, rest: string) -> bool {
	i := strings.index_byte(rest, ';')
	n, ok := strconv.parse_int(rest if i < 0 else rest[:i], 10)
	if !ok || n < 1 || n > 12 || (i < 0 && n != 4) do return false
	arg := "" if i < 0 else rest[i + 1:]
	switch n {
	case 4:
		j := strings.index_byte(arg, ';')
		st, _ := strconv.parse_int(arg if j < 0 else arg[:j], 10)
		if st < 0 || st > int(max(Progress_State)) do return true
		p := Progress{Progress_State(st), t.progress.percent}
		if j >= 0 {
			if v, vok := strconv.parse_int(strings.trim_right(arg[j + 1:], ";"), 10); vok do p.percent = u8(clamp(v, 0, 100))
		}
		if p.state == .None do p.percent = 0
		t.progress = p
	case 9:
		if d := strings.trim(arg, "\""); strings.has_prefix(d, "/") || ODIN_OS == .Windows {
			set_cwd(t, strings.clone(d))
		}
	}
	return true
}

// Mode 2031 / DSR 996: "\e[?997;1n" dark, "\e[?997;2n" light.
color_scheme_report :: proc(t: ^Term) -> string {
	return "\x1b[?997;2n" if light_color(t.bg_color) else "\x1b[?997;1n"
}

// Lines of a command's output (last one inclusive).
mark_output :: proc(t: ^Term, m: Mark) -> (a, b: i64, ok: bool) {
	if m.out < 0 do return
	b = m.end - 1 if m.end >= 0 else t.total_pushed + i64(t.cy)
	return max(m.out, first_abs(t)), b, b >= max(m.out, first_abs(t))
}

// The newest command that has output and starts above line `before`.
output_before :: proc(t: ^Term, before: i64) -> (m: Mark, a, b: i64, ok: bool) {
	if t.use_alt do return
	for i := len(t.marks) - 1; i >= 0; i -= 1 {
		m = t.marks[i]
		if m.prompt >= before do continue
		if a, b, ok = mark_output(t, m); ok do return
	}
	return
}

// ---------- selecting output ----------

// Selects the output of the command in view; again: of the one before it.
select_output :: proc(t: ^Term, before := max(i64)) {
	sync.mutex_lock(&t.mu)
	before := before
	if before == max(i64) {
		before = view_abs(t, t.rows - 1) + 1
		if app.sel.active && app.sel.term == t && !app.sel.block && app.sel.a[1] == 0 {
			for m in t.marks do if a, b, ok := mark_output(t, m); ok && a == app.sel.a[0] && b == app.sel.b[0] do before = m.prompt
		}
	}
	m, a, b, ok := output_before(t, before)
	if ok {
		app.sel = {active = true, a = {a, 0}, b = {b, i64(t.cols - 1)}, term = t}
		if y, _ := view_y(view_of(t, t.view_off), a); y < 0 || y >= i64(t.rows) do scroll_to(t, max(m.prompt, first_abs(t)), 0)
	}
	sync.mutex_unlock(&t.mu)
	app.redraw = true
	if !ok {show_toast("コマンドの出力が見つかりません（シェル統合が必要です）"); return}
	if cfg.copy_on_select do set_primary(selection_text())
}

copy_output :: proc(t: ^Term) {
	keep := app.sel
	select_output(t)
	if !app.sel.active || app.sel == keep {app.sel = keep; return}
	text := selection_text()
	set_clipboard(text)
	show_toast(fmt.tprintf("出力をコピーしました（%d 行）", strings.count(text, "\n") + 1))
}

set_clipboard :: proc(s: string) {if s != "" do _ = sdl.SetClipboardText(strings.clone_to_cstring(s, context.temp_allocator))}
set_primary :: proc(s: string) {if s != "" do _ = sdl.SetPrimarySelectionText(strings.clone_to_cstring(s, context.temp_allocator))}

// ---------- drawing ----------

SCROLLBAR_HOLD :: 1.0 // seconds it stays after the last scroll
SCROLLBAR_FADE :: 0.3

Scrollbar :: struct {
	x0, x1:     f32,
	y, h:       f32, // track
	ty, th:     f32, // thumb
	count, rows: int,
}

scrollbar_of :: proc(n: ^Node, count, rows: int) -> (b: Scrollbar) {
	r := n.rect
	b.x1 = f32(r.x + r.w) - 3
	b.x0 = b.x1 - 6
	b.y, b.h = f32(r.y) + 4, f32(r.h) - 8
	b.count, b.rows = count, rows
	b.th = max(b.h * f32(rows) / f32(max(count, 1)), min(28, b.h))
	b.ty = b.y + (b.h - b.th) * (1 - n.scroll_vis / f32(max(count - rows, 1)))
	return
}

// 0 hidden ... 1 shown. The bar is there while scrolling, dragging or searching, then fades out.
scrollbar_alpha :: proc(n: ^Node) -> f32 {
	if !cfg.scrollbar do return 0
	if app.sb_drag == n || (app.search_on && n == current_tab().focus) do return 1
	age := app.now - n.scroll_time
	if n.scroll_time == 0 || age > SCROLLBAR_HOLD + SCROLLBAR_FADE do return 0
	return f32(clamp((SCROLLBAR_HOLD + SCROLLBAR_FADE - age) / SCROLLBAR_FADE, 0, 1))
}

// Milliseconds until a shown scrollbar starts to fade (anim_tick runs the fade itself), or -1.
scrollbar_tick :: proc() -> i32 {
	next := i32(-1)
	if cfg.scrollbar do for_visible(proc(n: ^Node, data: rawptr) {
			left := n.scroll_time + SCROLLBAR_HOLD - app.now
			if n.scroll_time == 0 || left <= 0 do return
			next := (^i32)(data)
			ms := i32(left * 1000) + 1
			next^ = ms if next^ < 0 else min(next^, ms)
		}, &next)
	return next
}

mark_color :: proc(m: Mark, running: bool) -> u32 {
	if m.end < 0 do return cfg.palette[4] if running else mix(cfg.fg, cfg.bg, 0.6)
	return cfg.palette[2] if m.status == 0 else cfg.palette[1]
}

Sticky :: struct {
	node:   ^Node,
	prompt: i64,
}

// Everything around a pane's text: margin marks, pinned command line, scrollbar, hints, copy mode cursor.
draw_pane_extras :: proc(n: ^Node, focus: bool) {
	t := n.term
	sync.mutex_lock(&t.mu)
	alt, rows, cols := t.use_alt, t.rows, t.cols
	off := int(math.floor(n.scroll_vis))
	view := view_keep(view_of(t, off))
	count, top := view.total, view_line_no(view, 0)
	frac := n.scroll_vis - f32(off)
	first := first_abs(t)
	running := t.cmd_running
	recording, everywhere := t.rec != nil, false
	for tab in all_tabs() do if contains_leaf(tab.root, n) do everywhere = tab.broadcast
	marks := make([dynamic]Mark, context.temp_allocator)
	Fold_Label :: struct {row, col: int, text: string}
	labels := make([dynamic]Fold_Label, context.temp_allocator)
	pinned: Mark
	pin := false
	if !alt do for m in t.marks {
		if m.prompt < first do continue
		c := m
		c.cmd = "" // may be freed once the lock is gone
		append(&marks, c)
		if m.folded do if y, _ := view_y(view, m.out - 1); y >= -1 && y < i64(rows) {
			col, text := fold_label(t, m)
			append(&labels, Fold_Label{int(y), col, text})
		}
		if a, b, ok := mark_output(t, m); ok && m.prompt < top && a <= top && b >= top {
			pinned, pin = m, true
			pinned.cmd = strings.clone(m.cmd, context.temp_allocator)
			if pinned.cmd == "" do pinned.cmd = row_string(t, max(m.out - 1, m.prompt))
		}
	}
	sync.mutex_unlock(&t.mu)

	scissor(n.rect.x, n.rect.y, n.rect.w, n.rect.h)
	pad, ch, cw := f32(cfg.padding), f32(fonts.cell_h), f32(fonts.cell_w)
	x0, y0 := f32(n.rect.x) + pad, f32(n.rect.y) + pad
	if cfg.command_marks && pad >= 6 do for m in marks {
		if m.out < 0 do continue // still typing: nothing to tell
		line, _ := view_y(view, m.prompt)
		y := y0 + (f32(line) + frac) * ch
		if y < y0 - 1 || y > y0 + f32(rows) * ch do continue
		mx := x0 - min(pad * 0.5, 10)
		rounded_rect(&ren.ov, mx - 1.5, y + ch * 0.18, mx + 1.5, y + ch * 0.82, 1.5, fade(mark_color(m, running), 0.9))
	}
	for l in labels {
		x, y := x0 + f32(l.col) * cw, y0 + (f32(l.row) + frac) * ch
		rounded_rect(&ren.ov, x, y + 1, x + f32(text_cells(l.text)) * cw, y + ch - 1, 4, rgba(mix(cfg.bg, cfg.fg, 0.2)))
		draw_label(&ren.ov, x, y, l.text, rgba(mix(cfg.fg, cfg.bg, 0.15)))
	}
	if app.sticky.node == n do app.sticky = {}
	if pin && cfg.sticky_command && n.scroll_vis >= 1 {
		// The command whose output fills the top of the view, over the first row. Click: go to it.
		bg := mix(cfg.bg, cfg.fg, 0.14)
		info := ""
		if pinned.end >= 0 {
			if pinned.secs >= 0.1 do info = fmt.tprintf("%.1f 秒", pinned.secs)
			if pinned.status != 0 do info = fmt.tprintf("終了コード %d%s%s", pinned.status, " · " if info != "" else "", info)
		}
		quad(&ren.ov, f32(n.rect.x), y0 - 4, f32(n.rect.x + n.rect.w), y0 + ch + 4, rgba(bg))
		quad(&ren.ov, f32(n.rect.x), y0 + ch + 4, f32(n.rect.x + n.rect.w), y0 + ch + 5, fade(cfg.fg, 0.15))
		quad(&ren.ov, f32(n.rect.x), y0 - 4, f32(n.rect.x) + 3, y0 + ch + 4, rgba(mark_color(pinned, running)))
		iw := text_cells(info)
		draw_label(&ren.ov, x0, y0, truncate_cells(pinned.cmd, max(1, cols - iw - 2)), rgba(cfg.fg))
		if info != "" do draw_label(&ren.ov, x0 + f32(cols - iw) * cw, y0, info, fade(cfg.fg, 0.6))
		app.sticky = {n, pinned.prompt}
	}
	if a := scrollbar_alpha(n); a > 0 && !alt && count > rows {
		b := scrollbar_of(n, count, rows)
		rounded_rect(&ren.ov, b.x0, b.y, b.x1, b.y + b.h, 3, fade(cfg.fg, 0.08 * a))
		at :: proc(b: Scrollbar, v: View, line: i64) -> f32 {
			y, _ := view_y(v, line)
			return b.y + b.h * f32(y + i64(v.start)) / f32(b.count)
		}
		if cfg.command_marks do for m in marks do if m.end >= 0 {
			y := at(b, view, m.prompt)
			quad(&ren.ov, b.x0, y, b.x1, y + 2, fade(mark_color(m, running), (0.95 if m.status != 0 else 0.45) * a))
		}
		if app.search_on && focus do for l in app.search_lines {
			y := at(b, view, l)
			quad(&ren.ov, b.x0 - 3, y, b.x1, y + 2, fade(cfg.palette[3], 0.9 * a))
		}
		rounded_rect(&ren.ov, b.x0, b.ty, b.x1, b.ty + b.th, 3, fade(cfg.fg, (0.55 if app.sb_drag == n else 0.35) * a))
	}
	if focus {
		draw_hints(t, x0, y0, view, frac)
		draw_copy_cursor(t, x0, y0, view, frac)
	}
	if everywhere || recording {
		r := n.rect
		x := f32(r.x + r.w - 10)
		tag :: proc(x: ^f32, y: f32, s: string, c: u32) {
			w := ui_text_width(s)
			x^ -= w + 12
			rounded_rect(&ren.ov, x^, y + 2, x^ + w + 12, y + f32(cfg.padding) - 2, 4, rgba(c))
			_ = draw_ui_text(&ren.ov, x^ + 6, y + (f32(cfg.padding) - f32(fonts.ui_h)) / 2, s, rgba(cfg.bg))
			x^ -= 6
		}
		if recording do tag(&x, f32(r.y), "録画中", cfg.palette[1])
		if everywhere {
			tag(&x, f32(r.y), "同時入力", cfg.palette[3])
			c := fade(cfg.palette[3], 0.9)
			x0, y0, x1, y1 := f32(r.x), f32(r.y), f32(r.x + r.w), f32(r.y + r.h)
			quad(&ren.ov, x0, y0, x1, y0 + 2, c)
			quad(&ren.ov, x0, y1 - 2, x1, y1, c)
			quad(&ren.ov, x0, y0, x0 + 2, y1, c)
			quad(&ren.ov, x1 - 2, y0, x1, y1, c)
		}
	}
	draw_size_label(n, cols, rows)
	flush(&ren.ov, fonts.atlas)
}

text_cells :: proc(s: string) -> (n: int) {
	for c in s do n += rune_width(c)
	return
}

row_string :: proc(t: ^Term, abs: i64) -> string {
	l, ok := abs_line(t, abs)
	if !ok do return ""
	b := strings.builder_make(context.temp_allocator)
	for c in l do if c.wide != 2 {
		buf: [4]u8
		strings.write_string(&b, cell_text(t, c.ch, &buf) if c.ch != 0 else " ")
	}
	return strings.trim_right(strings.to_string(b), " ")
}

// ---------- mouse ----------

scrollbar_drag_to :: proc(n: ^Node, py: int) {
	t := n.term
	sync.mutex_lock(&t.mu)
	b := scrollbar_of(n, view_of(t, 0).total, t.rows)
	p := clamp((f32(py) - b.y - app.sb_grab) / max(b.h - b.th, 1), 0, 1)
	scroll_view(t, int(math.round((1 - p) * f32(b.count - b.rows))) - t.view_off)
	sync.mutex_unlock(&t.mu)
	app.redraw = true
}

// A press on the scrollbar, the pinned command line or a margin mark. Returns whether it was one.
extras_click :: proc(n: ^Node, px, py: int) -> bool {
	t := n.term
	x, y := f32(px), f32(py)
	sync.mutex_lock(&t.mu)
	view := view_keep(view_of(t, t.view_off))
	alt, count, rows := t.use_alt, view.total, t.rows
	sync.mutex_unlock(&t.mu)
	if alt do return false
	text_y := f32(n.rect.y + cfg.padding)
	if count > rows && scrollbar_alpha(n) > 0 {
		b := scrollbar_of(n, count, rows)
		if x >= b.x0 - 6 {
			app.sb_drag = n
			app.sb_grab = y - b.ty if y >= b.ty && y < b.ty + b.th else b.th / 2
			scrollbar_drag_to(n, py)
			return true
		}
	}
	if app.sticky.node == n && y >= text_y - 4 && y < text_y + f32(fonts.cell_h) + 4 {
		sync.mutex_lock(&t.mu)
		scroll_to(t, app.sticky.prompt, 0)
		sync.mutex_unlock(&t.mu)
		app.redraw = true
		return true
	}
	if y < text_y do return false
	abs := view_line_no(view, int((y - text_y) / f32(fonts.cell_h)))
	margin := px < n.rect.x + cfg.padding
	open := margin && sdl.GetModState() & (sdl.KMOD_CTRL | sdl.KMOD_GUI) != {} // on a mark: fold; else select
	hit := false
	sync.mutex_lock(&t.mu)
	for m in t.marks {
		if margin && cfg.command_marks && m.prompt == abs && m.out >= 0 do hit = true
		if m.folded && !margin && m.out - 1 == abs {
			col, text := fold_label(t, m)
			at := int(x) - n.rect.x - cfg.padding - col * fonts.cell_w
			if at >= 0 && at < text_cells(text) * fonts.cell_w do hit, open, abs = true, true, m.prompt
		}
		if hit {
			if open || m.folded do hit, open = fold_toggle_at(t, m.prompt), true
			break
		}
	}
	sync.mutex_unlock(&t.mu)
	if hit && !open do select_output(t, abs + 1)
	app.redraw = true
	return hit
}

// ---------- progress (OSC 9;4) ----------

progress_rank :: proc(p: Progress) -> int {
	switch p.state {
	case .None: return 0
	case .Busy: return 1
	case .Normal: return 2
	case .Paused: return 3
	case .Error: return 4
	}
	return 0
}

progress_color :: proc(p: Progress) -> u32 {
	#partial switch p.state {
	case .Error: return cfg.palette[1]
	case .Paused: return cfg.palette[3]
	}
	return cfg.palette[4]
}

// A thin bar; without a percentage a short piece runs back and forth.
draw_progress :: proc(list: ^[dynamic]Vertex, x0, y0, x1, y1: f32, p: Progress) {
	if p.state == .None do return
	w := x1 - x0
	r := (y1 - y0) / 2
	rounded_rect(list, x0, y0, x1, y1, r, fade(cfg.fg, 0.12))
	a, b := x0, x0 + w * f32(p.percent) / 100
	if p.state == .Busy {
		s := f32(math.sin(app.now * 2.2)) * 0.5 + 0.5 if cfg.animation else 0.5
		a = x0 + w * 0.7 * s
		b = a + w * 0.3
	}
	if b - a >= 1 do rounded_rect(list, a, y0, b, y1, r, fade(progress_color(p), 0.95))
}

// 100 ms steps while a visible tab shows a bar without a percentage, else -1.
progress_tick :: proc() -> i32 {
	if cfg.animation do for tab in app.tabs do if tab.progress.state == .Busy && !app.quick_hidden do return 100
	return -1
}
