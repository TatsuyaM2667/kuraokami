#+build !linux
package kuraokami

import sdl "vendor:sdl3"

// Dragging out of the window needs the system's own drag and drop: only written for Wayland so far.
DRAG_OUT :: false

drag_prepare :: proc(window: ^sdl.Window) {}
drag_start :: proc(window: ^sdl.Window, t: ^Term) -> string {return "ENOTSUP"}
drag_icon :: proc(t: ^Term) {}
drag_active :: proc() -> bool {return false}
drag_own :: proc(at: u64) -> bool {return false}
drag_write :: proc(fd: i32, data: []u8) {}
