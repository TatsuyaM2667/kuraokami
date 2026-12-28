package kuraokami

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sync"

// Kitty graphics protocol: animation (a=f, a=a, a=c), placements relative to others (P=, Q=), feature queries (e=).
// https://sw.kovidgoyal.net/kitty/graphics-protocol/

Frame :: struct {
	pixels: []u8, // the whole image, already composed
	gap:    i32, // ms until the next frame; 0: skipped over
}

Anim_State :: enum u8 {
	Stopped,
	Loading, // runs, and waits at the last frame for more
	Running,
}

// Embedded in Image. An image without extra frames has none here; with them, Image.pixels is frames[cur].pixels.
// shortcut: every frame is kept whole in memory, store the differences when long animations hit IMAGE_BUDGET.
Animation :: struct {
	frames:   [dynamic]Frame,
	cur:      int,
	state:    Anim_State,
	loops:    int, // how often to play; 0 = forever
	loop:     int,
	shown_at: f64, // 0: from the next tick on
}

DEFAULT_GAP :: 40
MIN_GAP :: 10 // ms: a faster animation would only burn power

image_drop_pixels :: proc(g: ^Graphics, img: ^Image) {
	if len(img.frames) > 0 do for f in img.frames {g.bytes -= len(f.pixels); delete(f.pixels)}
	else {
		g.bytes -= len(img.pixels)
		delete(img.pixels)
	}
	delete(img.frames)
	img.pixels, img.anim = nil, {}
}

image_show_frame :: proc(img: ^Image, i: int) {
	img.cur, img.pixels = i, img.frames[i].pixels
	img.version += 1
}

anim_runs :: proc(img: ^Image) -> bool {
	if img.state == .Stopped || len(img.frames) < 2 || (img.loops > 0 && img.loop >= img.loops) do return false
	for f in img.frames do if f.gap > 0 do return true
	return false
}

// To the next frame that has a gap. Call only when anim_runs. False: stays where it is.
anim_step :: proc(img: ^Image) -> bool {
	i := img.cur
	for {
		i += 1
		if i == len(img.frames) {
			if img.state == .Loading do return false
			img.loop += 1
			if img.loops > 0 && img.loop >= img.loops do return false
			i = 0
		}
		if img.frames[i].gap > 0 do break
	}
	if i == img.cur do return false
	image_show_frame(img, i)
	return true
}

// Shows the next frame of the animations on screen when it is due. Returns ms until the next one, or -1.
image_anim_tick :: proc() -> i32 {
	if app.quick_hidden || len(app.tabs) == 0 do return -1
	wait := f64(-1)
	for_visible(proc(n: ^Node, data: rawptr) {
			wait := (^f64)(data)
			t := n.term
			if !t.gfx.animated do return // racy peek: the reader thread wakes this loop after setting it
			sync.mutex_lock(&t.mu)
			defer sync.mutex_unlock(&t.mu)
			seen := images_on_screen(t)
			t.gfx.animated = false
			for id, img in t.gfx.images {
				if !anim_runs(img) do continue
				t.gfx.animated = true
				if id not_in seen do continue
				if img.shown_at == 0 do img.shown_at = app.now
				gap := f64(max(img.frames[img.cur].gap, MIN_GAP)) / 1000
				if due := img.shown_at + gap; app.now >= due {
					if !anim_step(img) do continue // the end, or waiting for more frames: those wake us
					img.shown_at = due if app.now - due < 0.1 else app.now
					gap = f64(max(img.frames[img.cur].gap, MIN_GAP)) / 1000
					app.redraw = true
				}
				left := max(img.shown_at + gap - app.now, 0.001)
				if wait^ < 0 || left < wait^ do wait^ = left
			}
		}, &wait)
	return i32(wait * 1000) + 1 if wait >= 0 else -1
}

images_on_screen :: proc(t: ^Term) -> map[u32]bool {
	seen := make(map[u32]bool, 0, context.temp_allocator)
	g := &t.gfx
	for id, img in g.images do if img.virt do seen[id] = true
	view := view_of(t, t.view_off)
	idx := place_index(g)
	for p in g.placements {
		row, _, virt, ok := place_resolve(g, idx, p)
		if ok && (virt != 0 || view_has(t, view, row, p.rows)) do seen[p.img] = true
	}
	return seen
}

// Draws the w*h part of src at (sx, sy) on dst at (dx, dy). Both are RGBA; what lies outside dst is cut off.
pixels_compose :: proc(dst: []u8, dw, dh: int, src: []u8, sw: int, sx, sy, dx, dy, w, h: int, overwrite: bool) {
	w, h := min(w, dw - dx), min(h, dh - dy)
	if w <= 0 || h <= 0 do return
	for y in 0 ..< h {
		s := src[((sy + y) * sw + sx) * 4:][:w * 4]
		d := dst[((dy + y) * dw + dx) * 4:][:w * 4]
		if overwrite {copy(d, s); continue}
		for x := 0; x < w * 4; x += 4 {
			sa, da := u32(s[x + 3]), u32(d[x + 3])
			if sa == 0 do continue
			if sa == 255 || da == 0 {copy(d[x:x + 4], s[x:x + 4]); continue}
			under := da * (255 - sa) / 255
			a := sa + under
			for c in 0 ..< 3 do d[x + c] = u8((u32(s[x + c]) * sa + u32(d[x + c]) * under) / a)
			d[x + 3] = u8(a)
		}
	}
}

// a=f: adds a frame, or draws on the existing frame r.
kitty_frame :: proc(t: ^Term, k: ^Kitty_Ctrl, img: ^Image, payload: []u8) -> string {
	g := &t.gfx
	px, w, h, err := kitty_load(t, k, payload)
	if err != "" do return err
	defer delete(px)
	x, y := int(k.x), int(k.y)
	if w > img.w || h > img.h || x < 0 || y < 0 do return "EINVAL:frame is larger than the image"
	count := max(len(img.frames), 1)
	size := img.w * img.h * 4
	if len(img.pixels) < size do return "EINVAL:image"
	if k.r > 0 && k.r <= count {
		frame_edit(g, img)
		f := &img.frames[k.r - 1]
		pixels_compose(f.pixels, img.w, img.h, px, w, 0, 0, x, y, w, h, k.X == 1)
		if k.z != 0 do f.gap = max(k.z, 0)
		if k.r - 1 == img.cur do img.version += 1
		return ""
	}
	if k.c < 0 || k.c > count do return "ENOENT:no such frame"
	gfx_evict(g, img.id, size)
	if g.bytes + size > IMAGE_BUDGET do return "ENOSPC:too many frames"
	frame_edit(g, img)
	canvas := make([]u8, size)
	if k.c > 0 do copy(canvas, img.frames[k.c - 1].pixels)
	else if k.Y != 0 do for i := 0; i < size; i += 4 {
		canvas[i], canvas[i + 1], canvas[i + 2], canvas[i + 3] = u8(k.Y >> 24), u8(k.Y >> 16), u8(k.Y >> 8), u8(k.Y)
	}
	pixels_compose(canvas, img.w, img.h, px, w, 0, 0, x, y, w, h, k.X == 1)
	append(&img.frames, Frame{canvas, max(k.z, 0) if k.z != 0 else DEFAULT_GAP})
	g.bytes += size
	return ""
}

// The image itself becomes frame 1 as soon as frames matter.
frame_edit :: proc(g: ^Graphics, img: ^Image) {
	if len(img.frames) == 0 do append(&img.frames, Frame{img.pixels, 0})
	g.animated = true
}

// a=a
kitty_animate :: proc(t: ^Term, k: ^Kitty_Ctrl, img: ^Image) -> string {
	frame_edit(&t.gfx, img)
	n := len(img.frames)
	if k.r < 0 || k.r > n || k.c < 0 || k.c > n do return "ENOENT:no such frame"
	if k.r > 0 && k.z != 0 do img.frames[k.r - 1].gap = max(k.z, 0)
	if k.c > 0 && k.c - 1 != img.cur {
		image_show_frame(img, k.c - 1)
		img.shown_at = 0
	}
	if k.v > 0 do img.loops = k.v - 1
	switch k.s {
	case 1:
		img.state, img.loop = .Stopped, 0
	case 2, 3:
		if img.state == .Stopped do img.shown_at = 0
		img.state = .Loading if k.s == 2 else .Running
	}
	return ""
}

// a=c: from frame r to frame c.
kitty_compose :: proc(t: ^Term, k: ^Kitty_Ctrl, img: ^Image) -> string {
	frame_edit(&t.gfx, img)
	n := len(img.frames)
	if k.r < 1 || k.r > n || k.c < 1 || k.c > n do return "ENOENT:no such frame"
	w, h := k.w if k.w != 0 else img.w, k.h if k.h != 0 else img.h
	sx, sy, dx, dy := k.X, int(k.Y), k.x, k.y
	inside :: proc(at, len, all: int) -> bool {return at >= 0 && len > 0 && at + len <= all}
	if !inside(sx, w, img.w) || !inside(dx, w, img.w) || !inside(sy, h, img.h) || !inside(dy, h, img.h) do return "EINVAL:outside the image"
	if k.r == k.c && abs(sx - dx) < w && abs(sy - dy) < h do return "EINVAL:the rectangles overlap"
	pixels_compose(img.frames[k.c - 1].pixels, img.w, img.h, img.frames[k.r - 1].pixels, img.w, sx, sy, dx, dy, w, h, k.C == 1)
	if k.c - 1 == img.cur do img.version += 1
	return ""
}

// a=d,d=f: removes frame r (the first one by default). False: the image has only one.
kitty_delete_frame :: proc(g: ^Graphics, k: ^Kitty_Ctrl, img: ^Image) -> bool {
	if len(img.frames) < 2 do return false
	i := clamp(k.r, 1, len(img.frames)) - 1
	f := img.frames[i]
	ordered_remove(&img.frames, i)
	if img.cur > i || img.cur == len(img.frames) do img.cur -= 1
	image_show_frame(img, img.cur)
	g.bytes -= len(f.pixels)
	delete(f.pixels)
	return true
}

// ---------- relative placements ----------

MAX_CHAIN :: 16 // parents of parents; the protocol asks for 8 or more

place_key :: proc(img, pid: u32) -> u64 {return u64(img) << 32 | u64(pid)}

place_index :: proc(g: ^Graphics) -> map[u64]int {
	idx := make(map[u64]int, 0, context.temp_allocator)
	for p, i in g.placements do idx[place_key(p.img, p.pid)] = i
	return idx
}

// Where a placement is, following its parents. virt: the image whose placeholder cells row and col count from (0: none).
place_resolve :: proc(g: ^Graphics, idx: map[u64]int, p: Placement) -> (row: i64, col: int, virt: u32, ok: bool) {
	p := p
	for _ in 0 ..= MAX_CHAIN {
		row, col = row + p.abs_row, col + p.col
		if p.parent == 0 do return row, col, 0, true
		if i, found := idx[place_key(p.parent, p.parent_pid)]; found {p = g.placements[i]; continue}
		img, has := g.images[p.parent]
		return row, col, p.parent, has && img.virt
	}
	return
}

// Checks P= and Q= of a new placement and fills in its parent.
place_relate :: proc(g: ^Graphics, k: ^Kitty_Ctrl, p: ^Placement) -> string {
	parent, ok := g.images[k.P]
	if !ok do return "ENOPARENT:no such image"
	idx := place_index(g)
	pid := k.Q
	if _, found := idx[place_key(k.P, pid)]; !found && !parent.virt {
		if k.Q != 0 do return "ENOPARENT:no such placement"
		ok = false
		for e in g.placements do if e.img == k.P {pid, ok = e.pid, true; break}
		if !ok do return "ENOPARENT:the image has no placement"
	}
	self := place_key(p.img, p.pid)
	at := place_key(k.P, pid)
	for depth := 1; ; depth += 1 {
		if at == self do return "ECYCLE:relative to itself"
		if depth > MAX_CHAIN do return "ETOODEEP:too many parents"
		i, found := idx[at]
		if !found || g.placements[i].parent == 0 do break
		at = place_key(g.placements[i].parent, g.placements[i].parent_pid)
	}
	p.parent, p.parent_pid = k.P, pid
	p.abs_row, p.col = i64(k.V), k.H // from the parent's top left cell
	return ""
}

// Relative placements go when their parent is gone, and take their image along when it is shown nowhere else.
gfx_prune :: proc(g: ^Graphics) {
	any := false
	for p in g.placements do if p.parent != 0 {any = true; break}
	if !any do return
	idx := place_index(g)
	lost := make([dynamic]int, context.temp_allocator)
	for p, i in g.placements do if _, _, _, ok := place_resolve(g, idx, p); !ok do append(&lost, i)
	if len(lost) == 0 do return
	imgs := make(map[u32]bool, 0, context.temp_allocator)
	#reverse for i in lost {
		imgs[g.placements[i].img] = true
		unordered_remove(&g.placements, i)
	}
	for p in g.placements do delete_key(&imgs, p.img)
	for id in imgs do if img, ok := g.images[id]; ok && !img.virt do image_free(g, id)
}

// ---------- feature queries ----------

// a=q,e=ACTION: answers with the keys of the query that mean something for that action. Does nothing else.
kitty_features :: proc(t: ^Term, k: ^Kitty_Ctrl, ctrl: string) {
	LOAD :: "ftsvSOo"
	PLACE :: "pcrCUzPQHVxywhXYk"
	keys: string
	switch k.e {
	case 't', 'q': keys = LOAD
	case 'T': keys = LOAD + PLACE
	case 'p': keys = PLACE
	case 'f': keys = LOAD + "xycrzXY"
	case 'a': keys = "srzcv"
	case 'c': keys = "crxywhXYC"
	case 'd': keys = "dpzr"
	}
	b := strings.builder_make(context.temp_allocator)
	if keys != "" {
		fmt.sbprintf(&b, ",e=%c", rune(k.e))
		for kv in strings.split(ctrl, ",", context.temp_allocator) {
			if len(kv) < 3 || kv[1] != '=' || strings.index_byte(keys, kv[0]) < 0 do continue
			// Only values made of our own letters and numbers go back: the reply is typed into the program.
			ok: bool
			switch v := kv[2:]; kv[0] {
			case 't': ok = v == "f" || v == "t" || v == "s"
			case 'o': ok = v == "z"
			case 'd': ok = len(v) == 1 && strings.index_byte("AiIcCzZfFnN", v[0]) >= 0
			case 'f': ok = v == "24" || v == "100"
			case 'k': ok = v == "1" || v == "2"
			case 'C', 'U', 'X': ok = v == "1"
				if kv[0] == 'X' && k.e != 'f' do ok = kitty_number(v)
			case: ok = kitty_number(v)
			}
			if ok do fmt.sbprintf(&b, ",%s", kv)
		}
	}
	if k.i != 0 && k.q < 2 do reply(t, fmt.tprintf("\x1b_Gi=%d%s;OK\x1b\\", k.i, strings.to_string(b)))
}

kitty_number :: proc(s: string) -> bool {
	for c, i in transmute([]u8)s do if (c < '0' || c > '9') && !(i == 0 && c == '-') do return false
	n, ok := strconv.parse_i64(s)
	return ok && n != 0
}
