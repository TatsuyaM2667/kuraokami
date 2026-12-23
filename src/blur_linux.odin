package kuraokami

import "core:c"
import "core:dynlib"
import sdl "vendor:sdl3"

// Blur behind the translucent window on Wayland: ext-background-effect-v1 (GNOME 51, Plasma 6.7) or KWin's
// older org_kde_kwin_blur. SDL has no API for it, so this speaks to the compositor on SDL's connection,
// with an own event queue (SDL's events are never dispatched from here). libwayland is already loaded by
// SDL; looking the functions up at runtime keeps it out of the binary's dependencies.

@(private = "file")
Message :: struct {
	name, signature: cstring,
	types:           [^]^Interface,
}
@(private = "file")
Interface :: struct {
	name:         cstring,
	version:      c.int,
	method_count: c.int,
	methods:      [^]Message,
	event_count:  c.int,
	events:       [^]Message,
}
@(private = "file")
Argument :: struct #raw_union {
	u: u32,
	i: i32,
	s: cstring,
	o: rawptr,
}

@(private = "file")
Wayland :: struct {
	wl_display_create_queue:         proc "c" (d: rawptr) -> rawptr,
	wl_display_roundtrip_queue:      proc "c" (d, q: rawptr) -> c.int,
	wl_proxy_create_wrapper:         proc "c" (p: rawptr) -> rawptr,
	wl_proxy_wrapper_destroy:        proc "c" (p: rawptr),
	wl_proxy_set_queue:              proc "c" (p, q: rawptr),
	wl_proxy_add_listener:           proc "c" (p: rawptr, impl: rawptr, data: rawptr) -> c.int,
	wl_proxy_marshal_array_flags:    proc "c" (p: rawptr, op: u32, i: ^Interface, version, flags: u32, args: [^]Argument) -> rawptr,
	wl_proxy_destroy:                proc "c" (p: rawptr),
	wl_registry_interface:           ^Interface,
	wl_compositor_interface:         ^Interface,
	wl_region_interface:             ^Interface,
	wl_surface_interface:            ^Interface,
	__handle:                        dynlib.Library,
}

@(private = "file")
Found :: struct {
	compositor, ext, kde: u32, // names of the globals, 0 = absent
	blur:                 bool, // the ext manager says it can blur
}

@(private = "file")
wl: Wayland
@(private = "file")
types: [8]^Interface
@(private = "file")
ext_manager_methods, ext_surface_methods, ext_manager_events, kde_manager_methods, kde_blur_methods: [3]Message
@(private = "file")
ext_manager, ext_surface, kde_manager, kde_blur: Interface
@(private = "file")
effect, effect_surface: rawptr // the blur object and the wl_surface it belongs to
@(private = "file")
kde: rawptr // KWin's manager: there the blur outlives its object and must be unset
@(private = "file")
globals: Found

@(private = "file")
on_global :: proc "c" (data, registry: rawptr, name: u32, iface: cstring, version: u32) {
	switch string(iface) {
	case "wl_compositor": globals.compositor = name
	case "ext_background_effect_manager_v1": globals.ext = name
	case "org_kde_kwin_blur_manager": globals.kde = name
	}
}
@(private = "file")
on_global_remove :: proc "c" (data, registry: rawptr, name: u32) {}
@(private = "file")
on_capabilities :: proc "c" (data, manager: rawptr, flags: u32) {globals.blur = flags & 1 != 0}

@(private = "file")
registry_listener := [2]rawptr{rawptr(on_global), rawptr(on_global_remove)}
@(private = "file")
manager_listener := [1]rawptr{rawptr(on_capabilities)}

// Turns the blur of the whole window on or off. False: the compositor offers none.
window_blur :: proc(window: ^sdl.Window, on: bool) -> bool {
	props := sdl.GetWindowProperties(window)
	display := sdl.GetPointerProperty(props, sdl.PROP_WINDOW_WAYLAND_DISPLAY_POINTER, nil)
	surface := sdl.GetPointerProperty(props, sdl.PROP_WINDOW_WAYLAND_SURFACE_POINTER, nil)
	if display == nil || surface == nil do return false // X11
	return wayland_blur(display, surface, on)
}

wayland_blur :: proc(display, surface: rawptr, on: bool) -> bool {
	DESTROY :: 1 // WL_MARSHAL_FLAG_DESTROY
	if effect != nil && (!on || effect_surface != surface) {
		if kde != nil {
			gone := [1]Argument{{o = effect_surface}}
			wl.wl_proxy_marshal_array_flags(kde, 1, nil, 1, 0, &gone[0])
		}
		op := u32(2) if globals.ext == 0 else 0 // release / destroy
		wl.wl_proxy_marshal_array_flags(effect, op, nil, 1, DESTROY, nil)
		effect, effect_surface = nil, nil
	}
	if !on do return true
	if effect != nil do return true
	if wl.__handle == nil {
		if n, ok := dynlib.initialize_symbols(&wl, "libwayland-client.so.0"); !ok || n < 12 {wl = {}; return false}
		types = {&ext_surface, wl.wl_surface_interface, wl.wl_region_interface, &kde_blur, wl.wl_surface_interface, nil, nil, nil}
		ext_manager_methods = {{"destroy", "", nil}, {"get_background_effect", "no", &types[0]}, {}}
		ext_manager_events[0] = {"capabilities", "u", &types[5]}
		ext_surface_methods = {{"destroy", "", nil}, {"set_blur_region", "?o", &types[2]}, {}}
		kde_manager_methods = {{"create", "no", &types[3]}, {"unset", "o", &types[4]}, {}}
		kde_blur_methods = {{"commit", "", nil}, {"set_region", "?o", &types[2]}, {"release", "", nil}}
		ext_manager = {"ext_background_effect_manager_v1", 1, 2, &ext_manager_methods[0], 1, &ext_manager_events[0]}
		ext_surface = {"ext_background_effect_surface_v1", 1, 2, &ext_surface_methods[0], 0, nil}
		kde_manager = {"org_kde_kwin_blur_manager", 1, 2, &kde_manager_methods[0], 0, nil}
		kde_blur = {"org_kde_kwin_blur", 1, 3, &kde_blur_methods[0], 0, nil}
	}
	queue := wl.wl_display_create_queue(display) // stays: the manager keeps receiving events on it
	wrapped := wl.wl_proxy_create_wrapper(display)
	if queue == nil || wrapped == nil do return false
	defer wl.wl_proxy_wrapper_destroy(wrapped)
	wl.wl_proxy_set_queue(wrapped, queue)
	new_id: [1]Argument
	registry := wl.wl_proxy_marshal_array_flags(wrapped, 1, wl.wl_registry_interface, 1, 0, &new_id[0]) // get_registry
	if registry == nil do return false
	defer wl.wl_proxy_destroy(registry)
	globals = {}
	wl.wl_proxy_add_listener(registry, &registry_listener, nil)
	if wl.wl_display_roundtrip_queue(display, queue) < 0 do return false
	if globals.compositor == 0 || (globals.ext == 0 && globals.kde == 0) do return false
	bind :: proc(registry: rawptr, name: u32, i: ^Interface) -> rawptr {
		a := [4]Argument{{u = name}, {s = i.name}, {u = 1}, {o = nil}}
		return wl.wl_proxy_marshal_array_flags(registry, 0, i, 1, 0, &a[0])
	}
	manager := bind(registry, globals.ext if globals.ext != 0 else globals.kde, &ext_manager if globals.ext != 0 else &kde_manager)
	if manager == nil do return false
	kde = manager if globals.ext == 0 else nil
	if globals.ext != 0 {
		wl.wl_proxy_add_listener(manager, &manager_listener, nil)
		if wl.wl_display_roundtrip_queue(display, queue) < 0 || !globals.blur do return false
	}
	compositor := bind(registry, globals.compositor, wl.wl_compositor_interface)
	if compositor == nil do return false
	defer wl.wl_proxy_destroy(compositor)
	a := [2]Argument{{o = nil}, {o = surface}}
	effect = wl.wl_proxy_marshal_array_flags(manager, 1 if globals.ext != 0 else 0, &ext_surface if globals.ext != 0 else &kde_blur, 1, 0, &a[0])
	effect_surface = surface
	if effect == nil do return false
	// The compositor clips the region to the window, so it never has to follow a resize.
	region := wl.wl_proxy_marshal_array_flags(compositor, 1, wl.wl_region_interface, 1, 0, &new_id[0])
	whole := [4]Argument{{i = 0}, {i = 0}, {i = max(i32)}, {i = max(i32)}}
	wl.wl_proxy_marshal_array_flags(region, 1, nil, 1, 0, &whole[0])
	set := [1]Argument{{o = region}}
	wl.wl_proxy_marshal_array_flags(effect, 1, nil, 1, 0, &set[0])
	wl.wl_proxy_marshal_array_flags(region, 0, nil, 1, DESTROY, nil)
	if globals.ext == 0 do wl.wl_proxy_marshal_array_flags(effect, 0, nil, 1, 0, nil) // org_kde_kwin_blur.commit
	return true // shown with the next frame's wl_surface.commit
}
