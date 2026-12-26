package kuraokami

import "core:fmt"
import "core:sync"

// Folding the output of finished commands down to their prompt line. The lines stay in the ring with their
// numbers; only the view leaves them out, so the screen the program knows never changes. Everything that
// turns a line into a row of the view, or back, goes through View.

View :: struct {
	first: i64, // absolute line of the oldest one
	start: int, // visible lines above row 0
	total: int, // visible lines
	folds: [][2]i64, // hidden lines [a, b), oldest first; valid while t.mu is held
}

// Caller holds t.mu.
view_of :: proc(t: ^Term, off: int) -> (v: View) {
	r := screen(t)
	v.first, v.total = first_abs(t), r.count
	v.start = r.count - t.rows - off
	if len(t.folds) == 0 || t.use_alt do return
	v.folds = t.folds[:]
	for f in v.folds do v.total -= int(max(f[1] - max(f[0], v.first), 0))
	v.start = max(v.total - t.rows - off, 0) // too few lines left: they start at the top, like in a new window
	return
}

// For use after t.mu is released.
view_keep :: proc(v: View) -> View {
	v, folds := v, make([][2]i64, len(v.folds), context.temp_allocator)
	copy(folds, v.folds)
	v.folds = folds
	return v
}

view_line_no :: proc(v: View, y: int) -> i64 {
	abs := v.first + i64(v.start + y)
	if v.start + y < 0 do return abs
	for f in v.folds {
		if f[1] <= v.first do continue
		a := max(f[0], v.first)
		if abs < a do break
		abs += f[1] - a
	}
	return abs
}

// Row of a line. A hidden one has the row of the next line that is shown.
view_y :: proc(v: View, abs: i64) -> (y: i64, shown: bool) {
	y, shown = abs - v.first - i64(v.start), true
	for f in v.folds {
		if f[1] <= v.first do continue
		a := max(f[0], v.first)
		if abs < a do break
		y -= min(abs, f[1]) - a
		if abs < f[1] do return y, false
	}
	return
}

// Whether a picture that starts at this line is in view.
view_has :: proc(t: ^Term, v: View, line: i64, rows: int) -> bool {
	y, shown := view_y(v, line)
	return shown && y + i64(rows) > 0 && y < i64(t.rows)
}

// Furthest the view goes back.
view_max :: proc(t: ^Term) -> int {return max(view_of(t, 0).total - t.rows, 0)}

// Row of the cursor in the view that is not scrolled back.
cursor_row :: proc(t: ^Term) -> int {
	if len(t.folds) == 0 || t.use_alt do return t.cy
	y, _ := view_y(view_of(t, 0), t.total_pushed + i64(t.cy))
	return int(y)
}

// Moves the view so that a line is at this row, as far as it goes.
scroll_to :: proc(t: ^Term, abs: i64, row: int) {
	y, _ := view_y(view_of(t, t.view_off), abs)
	scroll_view(t, row - int(y))
}

foldable :: proc(t: ^Term, m: Mark) -> bool {return m.out > m.prompt && m.end > m.out && m.end <= t.total_pushed + i64(t.rows)}

folds_update :: proc(t: ^Term) {
	clear(&t.folds)
	for &m in t.marks do if m.folded {
		if foldable(t, m) do append(&t.folds, [2]i64{m.out, m.end})
		else do m.folded = false
	}
	t.view_off = min(t.view_off, view_max(t))
	t.dirty = true
}

// Lines from here on are about to change: what is hidden there must be seen again.
folds_open_from :: proc(t: ^Term, abs: i64) {
	if len(t.folds) == 0 || t.folds[len(t.folds) - 1][1] <= abs do return
	for &m in t.marks do if m.end > abs do m.folded = false
	folds_update(t)
}

// Opens the fold a line is in.
fold_reveal :: proc(t: ^Term, abs: i64) {
	for &m in t.marks do if m.folded && abs >= m.out && abs < m.end {m.folded = false; folds_update(t); return}
}

// The same line, or the first one after the fold it is in.
fold_end :: proc(t: ^Term, abs: i64) -> i64 {
	if !t.use_alt do for f in t.folds do if abs >= f[0] && abs < f[1] do return f[1]
	return abs
}

// After every piece of output. The cursor inside a fold: a program draws there.
// shortcut: text written into a fold by a program that then moves away in the same read stays hidden; catching it needs a check per written row.
folds_guard :: proc(t: ^Term) {
	if !t.use_alt do fold_reveal(t, t.total_pushed + i64(t.cy))
}

// Folds or opens the output of the command whose prompt is at this line.
fold_toggle_at :: proc(t: ^Term, prompt: i64) -> bool {
	for &m in t.marks do if m.prompt == prompt && foldable(t, m) {
		before, _ := view_y(view_of(t, t.view_off), prompt)
		m.folded = !m.folded
		folds_update(t)
		// At the bottom the view stays there when lines go; else the prompt line stays where it is.
		if !m.folded || t.view_off > 0 do scroll_to(t, prompt, int(before))
		return true
	}
	return false
}

// The newest finished command in view.
fold_toggle :: proc(t: ^Term) {
	sync.mutex_lock(&t.mu)
	bottom := view_abs(t, t.rows - 1)
	ok := false
	if !t.use_alt do #reverse for m in t.marks do if m.prompt <= bottom && foldable(t, m) {ok = fold_toggle_at(t, m.prompt); break}
	sync.mutex_unlock(&t.mu)
	app.redraw = true
	if !ok do show_toast("折りたためる出力がありません（シェル統合が必要です）")
}

// Folds every finished output; opens all of them when none is left to fold.
fold_all :: proc(t: ^Term) {
	sync.mutex_lock(&t.mu)
	n, open := 0, 0
	if !t.use_alt do for m in t.marks do if foldable(t, m) {n += 1; if !m.folded do open += 1}
	top := view_abs(t, 0)
	if n > 0 {
		for &m in t.marks do m.folded = open > 0 && foldable(t, m)
		folds_update(t)
		if t.view_off > 0 do scroll_to(t, top, 0)
	}
	sync.mutex_unlock(&t.mu)
	app.redraw = true
	if n == 0 do show_toast("折りたためる出力がありません（シェル統合が必要です）")
}

// The label behind the prompt line of a folded command: its first column and text. Caller holds t.mu.
fold_label :: proc(t: ^Term, m: Mark) -> (col: int, text: string) {
	text = fmt.tprintf(" … %d 行 ", m.end - m.out)
	l, _ := abs_line(t, m.out - 1)
	end := 0
	for c, x in l do if c.ch > ' ' || c.wide == 2 do end = x + 1
	return max(min(end + 1, t.cols - text_cells(text)), 0), text
}
