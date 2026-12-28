package kuraokami

import "base:runtime"
import "core:c"
import "core:dynlib"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"
import sdl "vendor:sdl3"

// Starts drags out of the window (dnd.odin) on Wayland, which SDL has no API for: a wl_data_source of our own.
// Its events are read by a thread that lives as long as the drag. SDL waits only 14 ms for what is dropped on
// this very window, while it blocks the main thread, so the answer cannot come from there.
// shortcut: with X11 programs are never told about the gesture; XDND would need its own implementation.

DRAG_OUT :: true

DRAG_FINISH :: 600 // seconds after the drop: a target that never says it is done must not keep this one waiting

@(private = "file")
Lib :: struct {
	wl_display_prepare_read_queue:    proc "c" (d, q: rawptr) -> c.int,
	wl_display_read_events:           proc "c" (d: rawptr) -> c.int,
	wl_display_cancel_read:           proc "c" (d: rawptr),
	wl_display_get_fd:                proc "c" (d: rawptr) -> c.int,
	wl_data_device_manager_interface: ^Wl_Interface,
	wl_data_source_interface:         ^Wl_Interface,
	wl_data_device_interface:         ^Wl_Interface,
	wl_shm_interface:                 ^Wl_Interface,
	wl_shm_pool_interface:            ^Wl_Interface,
	wl_buffer_interface:              ^Wl_Interface,
	__handle:                         dynlib.Library,
}
@(private = "file")
lib: Lib

@(private = "file")
Names :: struct {
	manager, manager_version, compositor, shm: u32,
}

// One drag at a time. Written by the UI thread before the thread starts, then by that thread; the icon stays
// with the UI thread.
@(private = "file")
State :: struct {
	display, queue:             rawptr,
	names:                      Names,
	manager, compositor, shm:   rawptr,
	source, device, icon:       rawptr,
	term:                       ^Term,
	offers:                     [dynamic]rawptr,
	action:                     u32,
	dropped:                    time.Tick,
	active:                     bool, // atomic
	began, ended:               u64, // atomic, SDL's clock
	icon_shown:                 int,
}
@(private = "file")
ds: State

@(private = "file")
call :: proc "contextless" (proxy: rawptr, op: u32, args: ..Wl_Argument, flags: u32 = 0) {
	wl.wl_proxy_marshal_array_flags(proxy, op, nil, 3, flags, raw_data(args))
}

@(private = "file")
create :: proc(proxy: rawptr, op: u32, i: ^Wl_Interface, version: u32, args: ..Wl_Argument) -> rawptr {
	return wl.wl_proxy_marshal_array_flags(proxy, op, i, version, 0, raw_data(args))
}

@(private = "file")
on_global :: proc "c" (data, registry: rawptr, name: u32, iface: cstring, version: u32) {
	switch string(iface) {
	case "wl_data_device_manager": ds.names.manager, ds.names.manager_version = name, version
	case "wl_compositor": ds.names.compositor = name
	case "wl_shm": ds.names.shm = name
	}
}

// Tells the program about the drag. The thread of the drag only.
@(private = "file")
tell :: proc(meta: string) {
	sync.mutex_lock(&ds.term.mu)
	id := ds.term.dnd.id
	sync.mutex_unlock(&ds.term.mu)
	pty_write(ds.term, transmute([]u8)dnd_code(id, meta))
}

@(private = "file")
finish :: proc() {
	sync.mutex_lock(&ds.term.mu)
	if g := ds.term.dnd.drag; g != nil do sync.atomic_store(&g.over, true)
	sync.mutex_unlock(&ds.term.mu)
}

@(private = "file")
on_target :: proc "c" (data, source: rawptr, mime: cstring) {
	context = runtime.default_context()
	if mime == nil do return
	k := -1
	sync.mutex_lock(&ds.term.mu)
	if g := ds.term.dnd.drag; g != nil do for item, i in g.items do if item.mime == string(mime) do k = i
	sync.mutex_unlock(&ds.term.mu)
	if k >= 0 do tell(fmt.tprintf("t=e:x=1:y=%d", k))
}
@(private = "file")
on_send :: proc "c" (data, source: rawptr, mime: cstring, fd: i32) {
	context = runtime.default_context()
	sync.mutex_lock(&ds.term.mu)
	defer sync.mutex_unlock(&ds.term.mu)
	if d := ds.term.dnd; d.drag != nil do drag_wanted(ds.term, d, string(mime), fd)
	else do posix.close(posix.FD(fd))
}
@(private = "file")
on_cancelled :: proc "c" (data, source: rawptr) {
	context = runtime.default_context()
	sync.mutex_lock(&ds.term.mu)
	over := ds.term.dnd.drag == nil || sync.atomic_load(&ds.term.dnd.drag.over)
	sync.mutex_unlock(&ds.term.mu)
	if over do return // wlroots says this after "finished", too
	tell("t=e:x=4:y=1")
	finish()
}
@(private = "file")
on_dropped :: proc "c" (data, source: rawptr) {
	context = runtime.default_context()
	ds.dropped = time.tick_now()
	tell("t=e:x=3")
}
@(private = "file")
on_finished :: proc "c" (data, source: rawptr) {
	context = runtime.default_context()
	tell(fmt.tprintf("t=e:x=4:y=0:o=%d", ds.action)) // the last action is the one that was done
	finish()
}
@(private = "file")
on_action :: proc "c" (data, source: rawptr, action: u32) {
	context = runtime.default_context()
	action := action if action <= 2 else 0
	if action == ds.action do return
	ds.action = action
	tell(fmt.tprintf("t=e:x=2:o=%d", action))
}

@(private = "file")
on_offer :: proc "c" (data, device, offer: rawptr) {
	context = runtime.default_context()
	append(&ds.offers, offer) // SDL has its own offer for the same drag; destroying this one now would end it
}
@(private = "file")
on_enter :: proc "c" (data, device: rawptr, serial: u32, surface: rawptr, x, y: i32, offer: rawptr) {}
@(private = "file")
on_leave :: proc "c" (data, device: rawptr) {}
@(private = "file")
on_motion :: proc "c" (data, device: rawptr, time: u32, x, y: i32) {}
@(private = "file")
on_selection :: proc "c" (data, device, offer: rawptr) {}

@(private = "file")
registry_listener := [2]rawptr{rawptr(on_global), rawptr(wl_no_event)}
@(private = "file")
source_listener := [6]rawptr{rawptr(on_target), rawptr(on_send), rawptr(on_cancelled), rawptr(on_dropped), rawptr(on_finished), rawptr(on_action)}
@(private = "file")
device_listener := [6]rawptr{rawptr(on_offer), rawptr(on_enter), rawptr(on_leave), rawptr(on_motion), rawptr(on_leave), rawptr(on_selection)}

drag_active :: proc() -> bool {return sync.atomic_load(&ds.active)}

// Whether a drop that SDL told about at that time is of our own drag, which may be over by now.
drag_own :: proc(at: u64) -> bool {
	return at >= ds.began && ds.began != 0 && (drag_active() || at <= sync.atomic_load(&ds.ended))
}

// A program offers drags: the serial of the button that starts one has to be known, so listen from now on.
drag_prepare :: proc(window: ^sdl.Window) {
	if display, _ := window_wayland(window); display != nil do seat_press(display)
}

@(private = "file")
connect :: proc(display: rawptr) -> bool {
	if ds.manager != nil do return true
	if ds.display != nil || !wl_load() do return false // tried before
	ds.display = display
	if n, ok := dynlib.initialize_symbols(&lib, "libwayland-client.so.0"); !ok || n < 10 do return false
	registry: rawptr
	ds.queue, registry = wl_globals(display, &registry_listener)
	if registry == nil do return false
	defer wl.wl_proxy_destroy(registry)
	if ds.names.manager == 0 || ds.names.manager_version < 3 do return false // older ones never tell how it ended
	if ds.names.compositor != 0 do ds.compositor = wl_bind(registry, ds.names.compositor, wl.wl_compositor_interface)
	if ds.names.shm != 0 do ds.shm = wl_bind(registry, ds.names.shm, lib.wl_shm_interface)
	ds.manager = wl_bind(registry, ds.names.manager, lib.wl_data_device_manager_interface, 3)
	return ds.manager != nil
}

// Starts the drag that the program of t has described. Returns the error of the protocol, or "".
drag_start :: proc(window: ^sdl.Window, t: ^Term) -> string {
	display, surface := window_wayland(window)
	if display == nil || surface == nil do return "ENOTSUP"
	if drag_active() do return "EPERM"
	seat, serial := seat_press(display)
	if seat == nil || serial == 0 do return "EPERM" // the button is up again
	if !connect(display) do return "ENOTSUP"
	sync.mutex_lock(&t.mu)
	d := t.dnd
	if d == nil || d.drag == nil || !d.offers {sync.mutex_unlock(&t.mu); return "EPERM"}
	g := d.drag
	ds.source = create(ds.manager, 0, lib.wl_data_source_interface, 3, {o = nil})
	ds.device = create(ds.manager, 1, lib.wl_data_device_interface, 3, {o = nil}, {o = seat})
	if ds.source == nil || ds.device == nil {sync.mutex_unlock(&t.mu); return "EIO"}
	wl.wl_proxy_add_listener(ds.source, &source_listener, nil)
	wl.wl_proxy_add_listener(ds.device, &device_listener, nil)
	for item in g.items do call(ds.source, 0, {s = strings.clone_to_cstring(item.mime, context.temp_allocator)})
	call(ds.source, 2, {u = u32(g.flags)})
	g.started = true
	pixels: []u8
	w, h: int
	if len(g.images) > 0 do pixels, w, h = drag_picture(&g.images[0])
	sync.mutex_unlock(&t.mu)
	defer delete(pixels)
	if len(pixels) > 0 && ds.compositor != nil && ds.shm != nil do ds.icon = create(ds.compositor, 0, wl.wl_surface_interface, 1, {o = nil})
	ds.term, ds.action, ds.dropped, ds.icon_shown = t, 0, {}, 0
	call(ds.device, 0, {o = ds.source}, {o = surface}, {o = ds.icon}, {u = serial})
	if ds.icon != nil do icon_draw(pixels, w, h)
	ds.began = sdl.GetTicksNS()
	sync.atomic_store(&ds.active, true)
	wl.wl_display_flush(display)
	sync.atomic_add(&t.refs, 1)
	thread.create_and_start(drag_loop, self_cleanup = true)
	return ""
}

@(private = "file")
drag_loop :: proc() {
	t := ds.term
	fd := posix.FD(lib.wl_display_get_fd(ds.display))
	for {
		wl.wl_display_dispatch_queue_pending(ds.display, ds.queue)
		sync.mutex_lock(&t.mu)
		over := t.dnd == nil || t.dnd.drag == nil || sync.atomic_load(&t.dnd.drag.over)
		sync.mutex_unlock(&t.mu)
		late := ds.dropped != {} && time.duration_seconds(time.tick_since(ds.dropped)) > DRAG_FINISH
		if over || late || sync.atomic_load(&t.closing) do break
		wl.wl_display_flush(ds.display)
		if lib.wl_display_prepare_read_queue(ds.display, ds.queue) != 0 do continue // more has come meanwhile
		p := posix.pollfd{fd = fd, events = {.IN}}
		if posix.poll(&p, 1, 200) > 0 {
			if lib.wl_display_read_events(ds.display) < 0 do break // the connection is gone, and so is the window
		} else do lib.wl_display_cancel_read(ds.display)
		free_all(context.temp_allocator)
	}
	call(ds.source, 1, flags = WL_DESTROY)
	for o in ds.offers do call(o, 2, flags = WL_DESTROY)
	clear(&ds.offers)
	call(ds.device, 2, flags = WL_DESTROY)
	wl.wl_display_flush(ds.display)
	sync.mutex_lock(&t.mu)
	if t.dnd != nil do drag_drop(t.dnd)
	sync.mutex_unlock(&t.mu)
	ds.source, ds.device, ds.term = nil, nil, nil
	sync.atomic_store(&ds.ended, sdl.GetTicksNS())
	sync.atomic_store(&ds.active, false)
	push_wake() // drag_icon takes the surface away
	free_all(context.temp_allocator)
	term_release(t)
}

// ---------- the picture (UI thread) ----------

@(private = "file")
icon_draw :: proc(pixels: []u8, w, h: int) {
	size := w * h * 4
	mem, fd, ok := shm_new(size)
	if !ok do return
	defer posix.close(fd)
	defer posix.munmap(raw_data(mem), uint(size))
	for i in 0 ..< w * h { 	// premultiplied, blue first
		p := pixels[i * 4:]
		a := u32(p[3])
		mem[i * 4], mem[i * 4 + 1], mem[i * 4 + 2], mem[i * 4 + 3] = u8(u32(p[2]) * a / 255), u8(u32(p[1]) * a / 255), u8(u32(p[0]) * a / 255), u8(a)
	}
	pool := create(ds.shm, 0, lib.wl_shm_pool_interface, 1, {o = nil}, {i = i32(fd)}, {i = i32(size)})
	if pool == nil do return
	ARGB8888 :: 0
	buffer := create(pool, 0, lib.wl_buffer_interface, 1, {o = nil}, {i = 0}, {i = i32(w)}, {i = i32(h)}, {i = i32(w * 4)}, {u = ARGB8888})
	call(pool, 1, flags = WL_DESTROY)
	if buffer == nil do return
	call(ds.icon, 1, {o = buffer}, {i = 0}, {i = 0}) // attach
	call(ds.icon, 2, {i = 0}, {i = 0}, {i = i32(w)}, {i = i32(h)}) // damage
	call(ds.icon, 6) // commit
	call(buffer, 0, flags = WL_DESTROY) // the compositor has its own reference to the memory
}

@(private = "file")
shm_new :: proc(size: int) -> (mem: []u8, fd: posix.FD, ok: bool) {
	@(static) n: int
	n += 1
	name := fmt.ctprintf("/kuraokami-drag-%d-%d", posix.getpid(), n)
	fd = posix.shm_open(name, {.RDWR, .CREAT, .EXCL}, {.IRUSR, .IWUSR})
	if fd < 0 do return
	posix.shm_unlink(name)
	cloexec(i32(fd))
	if posix.ftruncate(fd, posix.off_t(size)) == .OK {
		if p := posix.mmap(nil, uint(size), {.READ, .WRITE}, {.SHARED}, fd, 0); p != posix.MAP_FAILED do return slice.bytes_from_ptr(p, size), fd, true
	}
	posix.close(fd)
	return
}

// The program wants another picture, or the drag is over.
drag_icon :: proc(t: ^Term) {
	if ds.icon == nil do return
	if !drag_active() {
		call(ds.icon, 0, flags = WL_DESTROY)
		ds.icon = nil
		return
	}
	if ds.term != t do return
	sync.mutex_lock(&t.mu)
	pixels: []u8
	w, h, k: int
	if g := t.dnd.drag; g != nil {
		k = g.icon
		if k != ds.icon_shown && k >= 0 && k < len(g.images) do pixels, w, h = drag_picture(&g.images[k])
	}
	sync.mutex_unlock(&t.mu)
	if k == ds.icon_shown do return
	ds.icon_shown = k
	defer delete(pixels)
	if len(pixels) > 0 {icon_draw(pixels, w, h); return}
	call(ds.icon, 1, {o = nil}, {i = 0}, {i = 0})
	call(ds.icon, 6)
}

// ---------- data for the target ----------

// Writes data into fd and closes it, on a thread of its own: the reader takes its time.
drag_write :: proc(fd: i32, data: []u8) {
	if len(data) == 0 {posix.close(posix.FD(fd)); return}
	thread.create_and_start_with_poly_data2(fd, slice.clone(data), proc(fd: i32, data: []u8) {
		rest := data
		for len(rest) > 0 {
			n := write(fd, raw_data(rest), uint(len(rest)))
			if n > 0 {rest = rest[n:]; continue}
			if n < 0 && posix.errno() == .EINTR do continue
			if n < 0 && posix.errno() != .EAGAIN do break // it has closed its end
			p := posix.pollfd{fd = posix.FD(fd), events = {.OUT}} // the target made its pipe non-blocking
			if posix.poll(&p, 1, 30_000) <= 0 do break
		}
		posix.close(posix.FD(fd))
		delete(data)
	}, self_cleanup = true)
}
