package kuraokami

import "core:c"
import "core:dynlib"

// Speaking to the compositor on SDL's connection, for what SDL has no API for (blur_linux.odin,
// activation_linux.odin), with own event queues: SDL's events are never dispatched from here. libwayland is
// already loaded by SDL; looking the functions up at runtime keeps it out of the binary's dependencies.

WL_DESTROY :: 1 // WL_MARSHAL_FLAG_DESTROY

Wl_Message :: struct {
	name, signature: cstring,
	types:           [^]^Wl_Interface,
}
Wl_Interface :: struct {
	name:         cstring,
	version:      c.int,
	method_count: c.int,
	methods:      [^]Wl_Message,
	event_count:  c.int,
	events:       [^]Wl_Message,
}
Wl_Argument :: struct #raw_union {
	u: u32,
	i: i32,
	s: cstring,
	o: rawptr,
}

Wayland :: struct {
	wl_display_create_queue:           proc "c" (d: rawptr) -> rawptr,
	wl_display_roundtrip_queue:        proc "c" (d, q: rawptr) -> c.int,
	wl_display_dispatch_queue_pending: proc "c" (d, q: rawptr) -> c.int,
	wl_display_flush:                  proc "c" (d: rawptr) -> c.int,
	wl_proxy_create_wrapper:           proc "c" (p: rawptr) -> rawptr,
	wl_proxy_wrapper_destroy:          proc "c" (p: rawptr),
	wl_proxy_set_queue:                proc "c" (p, q: rawptr),
	wl_proxy_add_listener:             proc "c" (p: rawptr, impl: rawptr, data: rawptr) -> c.int,
	wl_proxy_marshal_array_flags:      proc "c" (p: rawptr, op: u32, i: ^Wl_Interface, version, flags: u32, args: [^]Wl_Argument) -> rawptr,
	wl_proxy_destroy:                  proc "c" (p: rawptr),
	wl_registry_interface:             ^Wl_Interface,
	wl_compositor_interface:           ^Wl_Interface,
	wl_region_interface:               ^Wl_Interface,
	wl_surface_interface:              ^Wl_Interface,
	wl_seat_interface:                 ^Wl_Interface,
	wl_keyboard_interface:             ^Wl_Interface,
	wl_pointer_interface:              ^Wl_Interface,
	__handle:                          dynlib.Library,
}

wl: Wayland

wl_load :: proc() -> bool {
	if wl.__handle != nil do return true
	if n, ok := dynlib.initialize_symbols(&wl, "libwayland-client.so.0"); !ok || n < 17 {wl = {}; return false}
	return true
}

// A new event queue and the registry on it, whose globals the listener has been told. The queue stays.
wl_globals :: proc(display: rawptr, listener: ^[2]rawptr) -> (queue, registry: rawptr) {
	q := wl.wl_display_create_queue(display)
	wrapped := wl.wl_proxy_create_wrapper(display)
	if q == nil || wrapped == nil do return
	defer wl.wl_proxy_wrapper_destroy(wrapped)
	wl.wl_proxy_set_queue(wrapped, q)
	new_id: [1]Wl_Argument
	r := wl.wl_proxy_marshal_array_flags(wrapped, 1, wl.wl_registry_interface, 1, 0, &new_id[0]) // get_registry
	if r == nil do return
	wl.wl_proxy_add_listener(r, listener, nil)
	if wl.wl_display_roundtrip_queue(display, q) < 0 {wl.wl_proxy_destroy(r); return}
	return q, r
}

wl_bind :: proc(registry: rawptr, name: u32, i: ^Wl_Interface, version: u32 = 1) -> rawptr {
	a := [4]Wl_Argument{{u = name}, {s = i.name}, {u = version}, {o = nil}}
	return wl.wl_proxy_marshal_array_flags(registry, 0, i, version, 0, &a[0])
}

wl_no_event :: proc "c" (data, registry: rawptr, name: u32) {}
