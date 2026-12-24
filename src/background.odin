package kuraokami

import "core:fmt"
import "core:image"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import gl "vendor:OpenGL"

// background-image: a still picture between the background color and the text. Decoded on its own thread
// (a 4K JPEG takes longer than the whole startup) and kept only as a texture.

Bg_Fit :: enum u8 {Cover, Contain, Stretch}
BG_FITS := [Bg_Fit]string{.Cover = "cover", .Contain = "contain", .Stretch = "stretch"}

BG_MAX :: 3840 // larger pictures are scaled down: no screen shows more

@(private = "file")
Loaded :: struct {
	path:   string,
	px:     []u8,
	w, h:   int,
	failed: bool,
}
@(private = "file")
mu: sync.Mutex
@(private = "file")
loaded: ^Loaded // handed over by the decoder thread
@(private = "file")
want: string // the picture asked for last
@(private = "file")
tex: u32
@(private = "file")
tex_w, tex_h: int

// Follows the config; called at startup and after every reload.
background_load :: proc() {
	path := expand_home(cfg.background_image) if cfg.background_image != "" else ""
	if path == want do return
	delete(want)
	want = strings.clone(path)
	if tex != 0 {
		gl.DeleteTextures(1, &tex)
		tex = 0
	}
	if path == "" do return
	thread.create_and_start_with_poly_data(strings.clone(path), proc(path: string) {
		r := new(Loaded)
		r.path, r.failed = path, true
		defer {
			sync.mutex_lock(&mu)
			old := loaded
			loaded = r
			sync.mutex_unlock(&mu)
			loaded_free(old)
			free_all(context.temp_allocator)
			push_wake()
		}
		data, err := os.read_entire_file_from_path(path, context.allocator)
		if err != nil do return
		defer delete(data)
		img, ierr := image.load_from_bytes(data, {.alpha_add_if_missing})
		if ierr != nil do return
		defer image.destroy(img)
		if img.channels != 4 || img.depth != 8 do return
		px, w, h := downscale_rgba(image_bytes(img), img.width, img.height, BG_MAX, BG_MAX)
		r.px = make([]u8, len(px))
		copy(r.px, px)
		r.w, r.h, r.failed = w, h, false
	}, self_cleanup = true)
}

@(private = "file")
loaded_free :: proc(l: ^Loaded) {
	if l == nil do return
	delete(l.path)
	delete(l.px)
	free(l)
}

// UI thread: take a finished picture and make it a texture.
background_take :: proc() {
	sync.mutex_lock(&mu)
	l := loaded
	loaded = nil
	sync.mutex_unlock(&mu)
	if l == nil do return
	defer loaded_free(l)
	if l.path != want do return // the config changed meanwhile
	if l.failed {show_toast(fmt.tprintf("背景画像を読めません: %s", l.path)); return}
	img := Image {
		w       = l.w,
		h       = l.h,
		pixels  = l.px,
		version = 1,
	}
	tex = image_texture(&img)
	tex_w, tex_h = l.w, l.h
	app.redraw = true
}

// Quad and texture coordinates {x0, y0, x1, y1} for a picture in a w x h window.
background_rects :: proc(w, h, iw, ih: f32, fit: Bg_Fit) -> (at, uv: [4]f32) {
	at, uv = {0, 0, w, h}, {0, 0, 1, 1}
	switch fit {
	case .Stretch:
	case .Contain:
		k := min(w / iw, h / ih)
		x, y := (w - iw * k) / 2, (h - ih * k) / 2
		at = {x, y, x + iw * k, y + ih * k}
	case .Cover:
		k := max(w / iw, h / ih)
		cx, cy := w / (iw * k) / 2, h / (ih * k) / 2 // half of the visible part
		uv = {0.5 - cx, 0.5 - cy, 0.5 + cx, 0.5 + cy}
	}
	return
}

draw_background :: proc(w, h: int) {
	if tex == 0 do return
	at, uv := background_rects(f32(w), f32(h), f32(tex_w), f32(tex_h), cfg.background_fit)
	scissor(0, 0, w, h)
	quad(&ren.bg, at[0], at[1], at[2], at[3], {255, 255, 255, u8(cfg.background_image_opacity * 255)}, 2, uv[0], uv[1], uv[2], uv[3])
	flush(&ren.bg, tex)
}

// Box-filter downscale to fit within maxw x maxh (no-op if already small).
downscale_rgba :: proc(px: []u8, w, h, maxw, maxh: int) -> ([]u8, int, int) {
	k := max(1, max((w + maxw - 1) / maxw, (h + maxh - 1) / maxh))
	if k == 1 do return px, w, h
	nw, nh := w / k, h / k
	out := make([]u8, nw * nh * 4, context.temp_allocator)
	for y in 0 ..< nh do for x in 0 ..< nw {
		sum: [4]int
		for dy in 0 ..< k do for dx in 0 ..< k {
			o := ((y * k + dy) * w + (x * k + dx)) * 4
			for c in 0 ..< 4 do sum[c] += int(px[o + c])
		}
		for c in 0 ..< 4 do out[(y * nw + x) * 4 + c] = u8(sum[c] / (k * k))
	}
	return out, nw, nh
}
