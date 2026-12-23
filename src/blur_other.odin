#+build !linux
package kuraokami

import sdl "vendor:sdl3"

// shortcut: blur only on Wayland (Linux); macOS and Windows need their own window calls and a machine to test them on.
window_blur :: proc(window: ^sdl.Window, on: bool) -> bool {return !on}
