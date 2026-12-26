#+build !linux
package kuraokami

import sdl "vendor:sdl3"

// XDG activation is a Wayland protocol.
token_request :: proc(window: ^sdl.Window) -> string {return "EUNSUPPORTED"}
token_poll :: proc() -> (token: string, done: bool) {return}
token_drop :: proc() {}
window_activate :: proc(window: ^sdl.Window, token: string) {}
