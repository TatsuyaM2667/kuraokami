package kuraokami

import sdl "vendor:sdl3"

// Blur behind the translucent window on Wayland: ext-background-effect-v1 (GNOME 51, Plasma 6.7) or KWin's
// older org_kde_kwin_blur.

@(private = "file")
Found :: struct {
	compositor, ext, kde: u32, // names of the globals, 0 = absent
	blur:                 bool, // the ext manager says it can blur
}

@(private = "file")
types: [8]^Wl_Interface
@(private = "file")
ext_manager_methods, ext_surface_methods, ext_manager_events, kde_manager_methods, kde_blur_methods: [3]Wl_Message
@(private = "file")
ext_manager, ext_surface, kde_manager, kde_blur: Wl_Interface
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
on_capabilities :: proc "c" (data, manager: rawptr, flags: u32) {globals.blur = flags & 1 != 0}

@(private = "file")
registry_listener := [2]rawptr{rawptr(on_global), rawptr(wl_no_event)}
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
	if effect != nil && (!on || effect_surface != surface) {
		if kde != nil {
			gone := [1]Wl_Argument{{o = effect_surface}}
			wl.wl_proxy_marshal_array_flags(kde, 1, nil, 1, 0, &gone[0])
		}
		op := u32(2) if globals.ext == 0 else 0 // release / destroy
		wl.wl_proxy_marshal_array_flags(effect, op, nil, 1, WL_DESTROY, nil)
		effect, effect_surface = nil, nil
	}
	if !on do return true
	if effect != nil do return true
	if !wl_load() do return false
	if types[0] == nil {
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
	globals = {}
	queue, registry := wl_globals(display, &registry_listener) // the queue stays: the manager keeps receiving events on it
	if registry == nil do return false
	defer wl.wl_proxy_destroy(registry)
	new_id: [1]Wl_Argument
	if globals.compositor == 0 || (globals.ext == 0 && globals.kde == 0) do return false
	manager := wl_bind(registry, globals.ext if globals.ext != 0 else globals.kde, &ext_manager if globals.ext != 0 else &kde_manager)
	if manager == nil do return false
	kde = manager if globals.ext == 0 else nil
	if globals.ext != 0 {
		wl.wl_proxy_add_listener(manager, &manager_listener, nil)
		if wl.wl_display_roundtrip_queue(display, queue) < 0 || !globals.blur do return false
	}
	compositor := wl_bind(registry, globals.compositor, wl.wl_compositor_interface)
	if compositor == nil do return false
	defer wl.wl_proxy_destroy(compositor)
	a := [2]Wl_Argument{{o = nil}, {o = surface}}
	effect = wl.wl_proxy_marshal_array_flags(manager, 1 if globals.ext != 0 else 0, &ext_surface if globals.ext != 0 else &kde_blur, 1, 0, &a[0])
	effect_surface = surface
	if effect == nil do return false
	// The compositor clips the region to the window, so it never has to follow a resize.
	region := wl.wl_proxy_marshal_array_flags(compositor, 1, wl.wl_region_interface, 1, 0, &new_id[0])
	whole := [4]Wl_Argument{{i = 0}, {i = 0}, {i = max(i32)}, {i = max(i32)}}
	wl.wl_proxy_marshal_array_flags(region, 1, nil, 1, 0, &whole[0])
	set := [1]Wl_Argument{{o = region}}
	wl.wl_proxy_marshal_array_flags(effect, 1, nil, 1, 0, &set[0])
	wl.wl_proxy_marshal_array_flags(region, 0, nil, 1, WL_DESTROY, nil)
	if globals.ext == 0 do wl.wl_proxy_marshal_array_flags(effect, 0, nil, 1, 0, nil) // org_kde_kwin_blur.commit
	return true // shown with the next frame's wl_surface.commit
}
