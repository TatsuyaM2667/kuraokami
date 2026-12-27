package kuraokami

import "core:fmt"

// "columns×rows" in the middle of each pane whose size is being changed: by the window, or by hand inside it.
// Changes that only follow from something else (a new split, a panel, the font size) do not show it.

SIZE_LABEL_TIME :: 0.8 // seconds after the last change

size_label_on :: proc(n: ^Node) -> bool {return n.sized != 0 && app.now - n.sized < SIZE_LABEL_TIME}

// Milliseconds until a label has to go away, -1 if there is none.
size_label_tick :: proc() -> i32 {
	left := app.sized + SIZE_LABEL_TIME - app.now
	return i32(left * 1000) + 1 if app.sized != 0 && left > 0 else -1
}

// Caller set the scissor to the pane.
draw_size_label :: proc(n: ^Node, cols, rows: int) {
	if !size_label_on(n) do return
	label := truncate_cells(fmt.tprintf(" %d×%d ", cols, rows), max(n.rect.w / fonts.cell_w, 1))
	x := n.rect.x + (n.rect.w - text_cells(label) * fonts.cell_w) / 2
	y := n.rect.y + (n.rect.h - fonts.cell_h) / 2
	draw_text(&ren.ov, f32(x), f32(y), label, cfg.bg, cfg.fg)
}
