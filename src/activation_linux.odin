package kuraokami

import "core:strings"
import "core:sys/posix"
import sdl "vendor:sdl3"

// Tokens of xdg_activation_v1. A compositor gives a useful one only for the serial of the last key or button,
// and SDL keeps its serials to itself: the seat is bound a second time to learn them. That happens with the
// first request, so nobody pays for it who does not need it.
// shortcut: the serial of the very first token is that of the keyboard focus, not of a key. wlroots and KWin
// take it, GNOME may not; bind the seat at the start if that matters.

@(private = "file")
Activation :: struct {
	display, queue, manager, seat: rawptr,
	keyboard, pointer:             rawptr,
	manager_name, seat_name:       u32,
	capabilities, serial:          u32,
	press:                         u32, // serial of the left button while it is down, for drag_linux.odin
	asked:                         rawptr, // the xdg_activation_token_v1 that has not answered
	token:                         [1024]u8,
	length:                        int,
	done, listening:               bool,
}
@(private = "file")
act: Activation
@(private = "file")
types: [6]^Wl_Interface
@(private = "file")
manager_methods, token_methods: [5]Wl_Message
@(private = "file")
token_events: [1]Wl_Message
@(private = "file")
manager_interface, token_interface: Wl_Interface

@(private = "file")
on_global :: proc "c" (data, registry: rawptr, name: u32, iface: cstring, version: u32) {
	switch string(iface) {
	case "xdg_activation_v1": act.manager_name = name
	case "wl_seat": if act.seat_name == 0 do act.seat_name = name
	}
}
@(private = "file")
on_capabilities :: proc "c" (data, seat: rawptr, caps: u32) {act.capabilities = caps}
@(private = "file")
on_keymap :: proc "c" (data, keyboard: rawptr, format: u32, fd: i32, size: u32) {posix.close(posix.FD(fd))}
@(private = "file")
on_enter :: proc "c" (data, keyboard: rawptr, serial: u32, surface, keys: rawptr) {act.serial = serial}
@(private = "file")
on_leave :: proc "c" (data, proxy: rawptr, serial: u32, surface: rawptr) {}
@(private = "file")
on_key :: proc "c" (data, keyboard: rawptr, serial, time, key, state: u32) {if state == 1 do act.serial = serial}
@(private = "file")
on_modifiers :: proc "c" (data, keyboard: rawptr, serial, pressed, latched, locked, group: u32) {}
@(private = "file")
on_pointer_enter :: proc "c" (data, pointer: rawptr, serial: u32, surface: rawptr, x, y: i32) {}
@(private = "file")
on_motion :: proc "c" (data, pointer: rawptr, time: u32, x, y: i32) {}
@(private = "file")
on_button :: proc "c" (data, pointer: rawptr, serial, time, button, state: u32) {
	if state == 1 do act.serial = serial
	BTN_LEFT :: 0x110
	if button == BTN_LEFT do act.press = serial if state == 1 else 0
}
@(private = "file")
on_axis :: proc "c" (data, pointer: rawptr, time, axis: u32, value: i32) {}
@(private = "file")
on_done :: proc "c" (data, proxy: rawptr, token: cstring) {
	s := string(token)
	act.length = copy(act.token[:], s) if len(s) <= len(act.token) else 0
	act.done = true
}

@(private = "file")
registry_listener := [2]rawptr{rawptr(on_global), rawptr(wl_no_event)}
@(private = "file")
seat_listener := [1]rawptr{rawptr(on_capabilities)}
@(private = "file")
keyboard_listener := [5]rawptr{rawptr(on_keymap), rawptr(on_enter), rawptr(on_leave), rawptr(on_key), rawptr(on_modifiers)}
@(private = "file")
pointer_listener := [5]rawptr{rawptr(on_pointer_enter), rawptr(on_leave), rawptr(on_motion), rawptr(on_button), rawptr(on_axis)}
@(private = "file")
token_listener := [1]rawptr{rawptr(on_done)}

window_wayland :: proc(window: ^sdl.Window) -> (display, surface: rawptr) {
	props := sdl.GetWindowProperties(window)
	return sdl.GetPointerProperty(props, sdl.PROP_WINDOW_WAYLAND_DISPLAY_POINTER, nil), sdl.GetPointerProperty(props, sdl.PROP_WINDOW_WAYLAND_SURFACE_POINTER, nil)
}

// Finds the manager, once.
wayland_activation :: proc(display: rawptr) -> bool {
	if act.display != nil do return act.manager != nil
	act.display = display
	if !wl_load() do return false
	types = {&token_interface, wl.wl_surface_interface, nil, wl.wl_seat_interface, nil, wl.wl_surface_interface}
	manager_methods = {{"destroy", "", nil}, {"get_activation_token", "n", &types[0]}, {"activate", "so", &types[4]}, {}, {}}
	token_methods = {{"set_serial", "uo", &types[2]}, {"set_app_id", "s", &types[2]}, {"set_surface", "o", &types[1]}, {"commit", "", nil}, {"destroy", "", nil}}
	token_events = {{"done", "s", &types[2]}}
	manager_interface = {"xdg_activation_v1", 1, 3, &manager_methods[0], 0, nil}
	token_interface = {"xdg_activation_token_v1", 1, 5, &token_methods[0], 1, &token_events[0]}
	registry: rawptr
	act.queue, registry = wl_globals(display, &registry_listener)
	if registry == nil do return false
	defer wl.wl_proxy_destroy(registry)
	if act.seat_name != 0 do act.seat = wl_bind(registry, act.seat_name, wl.wl_seat_interface)
	if act.manager_name != 0 do act.manager = wl_bind(registry, act.manager_name, &manager_interface)
	return act.manager != nil
}

// The seat and the serial of the left button if it is down. The first call only starts listening.
seat_press :: proc(display: rawptr) -> (seat: rawptr, serial: u32) {
	wayland_activation(display)
	listen()
	if act.queue != nil do wl.wl_display_dispatch_queue_pending(display, act.queue)
	devices()
	return act.seat, act.press
}

// Listens to the keyboard and the mouse for their serials.
@(private = "file")
listen :: proc() {
	if act.seat == nil || act.listening do return
	act.listening = true
	wl.wl_proxy_add_listener(act.seat, &seat_listener, nil)
	if wl.wl_display_roundtrip_queue(act.display, act.queue) < 0 do return
	devices()
	wl.wl_display_roundtrip_queue(act.display, act.queue) // where the keyboard is
}

// The mouse and the keyboard come and go. Asking a seat for one it lacks ends the connection.
@(private = "file")
devices :: proc() {
	if !act.listening do return
	one :: proc(proxy: ^rawptr, bit, op: u32, i: ^Wl_Interface, listener: rawptr) {
		has := act.capabilities & bit != 0
		if has == (proxy^ != nil) do return
		if !has {wl.wl_proxy_destroy(proxy^); proxy^ = nil; return}
		new_id: [1]Wl_Argument
		proxy^ = wl.wl_proxy_marshal_array_flags(act.seat, op, i, 1, 0, &new_id[0])
		if proxy^ != nil do wl.wl_proxy_add_listener(proxy^, listener, nil)
	}
	if act.capabilities & 1 == 0 do act.press = 0
	one(&act.pointer, 1, 0, wl.wl_pointer_interface, &pointer_listener)
	one(&act.keyboard, 2, 1, wl.wl_keyboard_interface, &keyboard_listener)
}

// Asks for a token; token_poll has it later. Returns the error code of OSC 5524, or "".
token_request :: proc(window: ^sdl.Window) -> string {
	display, surface := window_wayland(window)
	if display == nil || surface == nil do return "EUNSUPPORTED" // X11
	return "" if wayland_token(display, surface) else "EFAILED"
}

wayland_token :: proc(display, surface: rawptr) -> bool {
	if !wayland_activation(display) do return false
	listen()
	token_drop()
	call :: proc(op: u32, args: ..Wl_Argument) {
		wl.wl_proxy_marshal_array_flags(act.asked, op, nil, 1, 0, raw_data(args))
	}
	new_id: [1]Wl_Argument
	act.asked = wl.wl_proxy_marshal_array_flags(act.manager, 1, &token_interface, 1, 0, &new_id[0])
	if act.asked == nil do return false
	wl.wl_proxy_add_listener(act.asked, &token_listener, nil)
	if act.serial != 0 do call(0, {u = act.serial}, {o = act.seat})
	if surface != nil do call(2, {o = surface})
	call(3)
	return wl.wl_display_roundtrip_queue(display, act.queue) >= 0 // most answer at once
}

// Called with every turn of the main loop: the queue must not grow.
token_poll :: proc() -> (token: string, done: bool) {
	if act.queue == nil do return
	wl.wl_display_dispatch_queue_pending(act.display, act.queue)
	devices()
	if !act.done do return
	token = strings.clone(string(act.token[:act.length]), context.temp_allocator)
	token_drop()
	return token, true
}

token_drop :: proc() {
	if act.asked != nil do wl.wl_proxy_marshal_array_flags(act.asked, 4, nil, 1, WL_DESTROY, nil)
	act.asked, act.done, act.length = nil, false, 0
}

// Another launch of kuraokami hands over the token it was started with: this window may have the keyboard.
window_activate :: proc(window: ^sdl.Window, token: string) {
	display, surface := window_wayland(window)
	if token == "" || display == nil || surface == nil || !wayland_activation(display) do return
	a := [2]Wl_Argument{{s = strings.clone_to_cstring(token, context.temp_allocator)}, {o = surface}}
	wl.wl_proxy_marshal_array_flags(act.manager, 2, nil, 1, 0, &a[0])
	wl.wl_display_flush(display)
}
