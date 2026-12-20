package kuraokami

import "core:compress/deflate"
import "core:encoding/base64"
import "core:fmt"
import "core:image/png"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"

Image :: struct {
	id:      u32,
	w, h:    int,
	pixels:  []u8, // RGBA
	tex:     u32,
	version: u32, // bumped when pixels change; renderer re-uploads when it differs
	tex_ver: u32,
	src:     string, // file it was loaded from (t=f), lets the fetch-logo animator find it
	virt:    bool, // has a virtual placement (U=1): drawn where Unicode placeholder cells name it
	vcols:   int, // cells the virtual placement covers (0: from the image size)
	vrows:   int,
}

Placement :: struct {
	img:        u32,
	pid:        u32,
	abs_row:    i64,
	col:        int,
	cols, rows: int,
	z:          i32,
}

Kitty_Ctrl :: struct {
	a, t, o, d: u8,
	f:          int,
	s, v:       int,
	i, p:       u32,
	c, r:       int,
	m, q:       int,
	C:          int,
	z:          i32,
	S, O:       int,
	U:          int,
}

Graphics :: struct {
	images:       map[u32]^Image,
	placements:   [dynamic]Placement,
	pending:      [dynamic]u8,
	pending_ctrl: Kitty_Ctrl,
	chunking:     bool,
	next_id:      u32,
	dead_tex:     [dynamic]u32, // textures to delete on the GL thread
	bytes:        int,
}

IMAGE_BUDGET :: 320 * 1024 * 1024

gfx_destroy :: proc(g: ^Graphics) {
	for _, img in g.images {
		delete(img.pixels)
		delete(img.src)
		free(img)
	}
	delete(g.images)
	delete(g.placements)
	delete(g.pending)
	delete(g.dead_tex)
}

gfx_clear_placements :: proc(g: ^Graphics) {
	clear(&g.placements)
}

// Move the placements that start in rows [top, bot] of the visible screen by delta rows (negative = up),
// for scrolls that move text without moving the absolute base: the alternate screen, scroll regions,
// IL/DL, CSI S/T. A placement that leaves the region entirely is dropped, as kitty does.
gfx_shift_rows :: proc(t: ^Term, top, bot, delta: int) {
	g := &t.gfx
	if len(g.placements) == 0 do return
	lo := screen_top_abs(t) + i64(top)
	hi := lo + i64(bot - top)
	for i := len(g.placements) - 1; i >= 0; i -= 1 {
		p := &g.placements[i]
		if p.abs_row < lo || p.abs_row > hi do continue
		p.abs_row += i64(delta)
		if p.abs_row + i64(p.rows) <= lo || p.abs_row > hi do unordered_remove(&g.placements, i)
	}
}

gfx_clear_visible :: proc(g: ^Graphics, first_abs: i64, rows: int) {
	for i := len(g.placements) - 1; i >= 0; i -= 1 {
		p := g.placements[i]
		if p.abs_row + i64(p.rows) > first_abs && p.abs_row < first_abs + i64(rows) do unordered_remove(&g.placements, i)
	}
}

image_free :: proc(g: ^Graphics, id: u32) {
	img, ok := g.images[id]
	if !ok do return
	if img.tex != 0 do append(&g.dead_tex, img.tex)
	g.bytes -= len(img.pixels)
	delete(img.pixels)
	delete(img.src)
	free(img)
	delete_key(&g.images, id)
}

cursor_abs :: proc(t: ^Term) -> i64 {
	return t.total_pushed + i64(t.cy) if !t.use_alt else i64(t.cy) - 1 << 40
}

parse_kitty_ctrl :: proc(s: string, k: ^Kitty_Ctrl) {
	for kv in strings.split(s, ",", context.temp_allocator) {
		if len(kv) < 3 || kv[1] != '=' do continue
		val := kv[2:]
		n, _ := strconv.parse_int(val)
		n = clamp(n, -(1 << 30), 1 << 30) // untrusted: keep products below int overflow
		switch kv[0] {
		case 'a':
			k.a = val[0]
		case 't':
			k.t = val[0]
		case 'o':
			k.o = val[0]
		case 'd':
			k.d = val[0]
		case 'f':
			k.f = n
		case 's':
			k.s = n
		case 'v':
			k.v = n
		case 'i':
			k.i = u32(n)
		case 'p':
			k.p = u32(n)
		case 'c':
			k.c = n
		case 'r':
			k.r = n
		case 'm':
			k.m = n
		case 'q':
			k.q = n
		case 'C':
			k.C = n
		case 'z':
			k.z = i32(n)
		case 'S':
			k.S = n
		case 'O':
			k.O = n
		case 'U':
			k.U = n
		}
	}
}

kitty_reply :: proc(t: ^Term, k: ^Kitty_Ctrl, msg: string) {
	if k.i == 0 do return
	if k.q >= 2 || (k.q == 1 && msg == "OK") do return
	reply(t, fmt.tprintf("\x1b_Gi=%d;%s\x1b\\", k.i, msg))
}

kitty_command :: proc(t: ^Term, s: []u8) {
	str := string(s)
	semi := strings.index_byte(str, ';')
	ctrl_s := str if semi < 0 else str[:semi]
	payload := "" if semi < 0 else str[semi + 1:]
	g := &t.gfx

	if g.chunking {
		// Continuation chunk: only m (and q) are meaningful.
		k: Kitty_Ctrl
		parse_kitty_ctrl(ctrl_s, &k)
		append(&g.pending, payload)
		if len(g.pending) > 400 * 1024 * 1024 {g.chunking = false; clear(&g.pending); return}
		if k.m == 1 do return
		g.chunking = false
		kitty_execute(t, &g.pending_ctrl, g.pending[:])
		clear(&g.pending)
		return
	}
	k := Kitty_Ctrl {
		a = 't',
		t = 'd',
		f = 32,
	}
	parse_kitty_ctrl(ctrl_s, &k)
	if k.m == 1 {
		g.chunking = true
		g.pending_ctrl = k
		clear(&g.pending)
		append(&g.pending, payload)
		return
	}
	kitty_execute(t, &k, transmute([]u8)payload)
}

kitty_load :: proc(t: ^Term, k: ^Kitty_Ctrl, b64: []u8) -> (pixels: []u8, w, h: int, err: string) {
	raw, derr := base64.decode(string(b64))
	if derr != nil do return nil, 0, 0, "EINVAL:bad base64"
	defer if raw != nil do delete(raw)
	data := raw
	owned: []u8
	defer if owned != nil do delete(owned)
	switch k.t {
	case 'f', 't':
		path := string(raw)
		if e := kitty_file_allowed(path, k.t == 't'); e != "" do return nil, 0, 0, e
		bytes, rerr := read_image_file(path)
		if rerr != "" do return nil, 0, 0, rerr
		owned = bytes
		data = bytes
		if k.O > 0 && k.O < len(data) do data = data[k.O:]
		if k.S > 0 && k.S < len(data) do data = data[:k.S]
		if k.t == 't' do remove_file(path)
	case 's':
		size := k.S
		if size <= 0 do size = k.s * k.v * (3 if k.f == 24 else 4)
		if size <= 0 || size > 400 * 1024 * 1024 do return nil, 0, 0, "EINVAL:shm size"
		buf, ok := shm_read(string(raw), size)
		if !ok do return nil, 0, 0, "ENOENT:shm"
		owned = buf
		data = owned
	}
	if k.o == 'z' {
		out: [dynamic]u8 // capped by COMPRESS_OUTPUT_ALLOCATE_MAX (256 MiB, set in build.sh)
		if deflate.inflate_zlib(&out, data) != nil {delete(out); return nil, 0, 0, "EINVAL:zlib"}
		inflated := out[:]
		if owned != nil do delete(owned)
		owned = inflated
		data = inflated
	}
	switch k.f {
	case 100:
		img, err := png.load_from_bytes(data, {.alpha_add_if_missing})
		if err != nil do return nil, 0, 0, "EBADPNG:decode failed"
		defer png.destroy(img)
		src := image_bytes(img)
		n := img.width * img.height
		if img.channels != 4 || len(src) < n * 4 * (img.depth / 8) do return nil, 0, 0, "EBADPNG:format"
		out := make([]u8, n * 4)
		if img.depth == 16 { 	// keep the high byte of each big-endian 16-bit sample
			for i in 0 ..< n * 4 do out[i] = src[i * 2 + 1] if ODIN_ENDIAN == .Little else src[i * 2]
		} else do copy(out, src[:n * 4])
		return out, img.width, img.height, ""
	case 24, 32:
		bpp := 3 if k.f == 24 else 4
		if k.s <= 0 || k.v <= 0 || k.s > MAX_IMAGE_DIM || k.v > MAX_IMAGE_DIM || len(data) < k.s * k.v * bpp do return nil, 0, 0, "EINVAL:size"
		out := make([]u8, k.s * k.v * 4)
		if bpp == 4 do copy(out, data[:len(out)])
		else do for i in 0 ..< k.s * k.v {
			out[i * 4], out[i * 4 + 1], out[i * 4 + 2], out[i * 4 + 3] = data[i * 3], data[i * 3 + 1], data[i * 3 + 2], 255
		}
		return out, k.s, k.v, ""
	}
	return nil, 0, 0, "EINVAL:format"
}

MAX_IMAGE_FILE :: 400 * 1024 * 1024

// Escape sequences can come from untrusted output (ssh, cat of a file): only plain, bounded,
// non-system files may be read, and t=t may only delete marked files directly inside a temp dir.
// Rules on the path as given. read_image_file applies system_path again after resolving symlinks.
kitty_file_allowed :: proc(path: string, temp: bool) -> string {
	if !filepath.is_abs(path) do return "EPERM:path must be absolute"
	clean, _ := filepath.clean(path, context.temp_allocator)
	if e := system_path(clean); e != "" do return e
	if temp {
		if !strings.contains(filepath.base(clean), "tty-graphics-protocol") do return "EPERM:temp file name"
		dir := filepath.dir(clean)
		tmp := os.get_env("TMPDIR", context.temp_allocator)
		tmp_clean, _ := filepath.clean(tmp, context.temp_allocator)
		if dir != "/tmp" && dir != "/dev/shm" && (tmp == "" || dir != tmp_clean) do return "EPERM:not in a temp dir"
	}
	return ""
}

// Kernel and device files: readable, but never image data an attacker should be able to make us show.
system_path :: proc(clean: string) -> string {
	for p in ([?]string{"/proc/", "/sys/", "/dev/"}) do if strings.has_prefix(clean, p) && !strings.has_prefix(clean, "/dev/shm/") do return "EPERM:system path"
	return ""
}

MAX_IMAGE_DIM :: 16384
MAX_PLACE_CELLS :: 1000

kitty_place :: proc(t: ^Term, k: ^Kitty_Ctrl, img: ^Image) {
	g := &t.gfx
	if k.U == 1 {
		// Virtual placement: nothing at the cursor, the cursor does not move.
		img.virt, img.vcols, img.vrows = true, clamp(k.c, 0, MAX_PLACE_CELLS), clamp(k.r, 0, MAX_PLACE_CELLS)
		return
	}
	cols, rows := clamp(k.c, 0, MAX_PLACE_CELLS), clamp(k.r, 0, MAX_PLACE_CELLS)
	cw, ch := max(t.cell_w, 1), max(t.cell_h, 1)
	if cols == 0 && rows == 0 {
		cols = (img.w + cw - 1) / cw
		rows = (img.h + ch - 1) / ch
	} else if cols == 0 {
		cols = max(1, (rows * ch * img.w / max(img.h, 1) + cw - 1) / cw)
	} else if rows == 0 {
		rows = max(1, (cols * cw * img.h / max(img.w, 1) + ch - 1) / ch)
	}
	cols, rows = clamp(cols, 1, MAX_PLACE_CELLS), clamp(rows, 1, MAX_PLACE_CELLS)
	p := Placement {
		img     = img.id,
		pid     = k.p,
		abs_row = cursor_abs(t),
		col     = t.cx,
		cols    = cols,
		rows    = rows,
		z       = k.z,
	}
	replaced := false
	for &e in g.placements {
		if e.img == img.id && e.pid == k.p {e = p; replaced = true; break}
	}
	if !replaced do append(&g.placements, p)
	if k.C != 1 {
		for _ in 0 ..< rows - 1 do linefeed(t)
		t.cx = min(t.cx + cols, t.cols - 1)
	}
}

kitty_execute :: proc(t: ^Term, k: ^Kitty_Ctrl, payload: []u8) {
	g := &t.gfx
	switch k.a {
	case 'q':
		_, _, _, err := kitty_load(t, k, payload)
		kitty_reply(t, k, "OK" if err == "" else err)
	case 't', 'T':
		px, w, h, err := kitty_load(t, k, payload)
		if err != "" {kitty_reply(t, k, err); return}
		if k.i == 0 {
			g.next_id += 1
			k.i = 0x40000000 | g.next_id
		}
		img, exists := g.images[k.i]
		if exists {
			g.bytes -= len(img.pixels)
			delete(img.pixels)
		} else {
			img = new(Image)
			img.id = k.i
			g.images[k.i] = img
		}
		img.pixels, img.w, img.h = px, w, h
		if k.t == 'f' {
			if raw, e := base64.decode(string(payload), allocator = context.temp_allocator);
			   e == nil {
				p, _ := filepath.clean(string(raw), context.temp_allocator)
				delete(img.src)
				img.src = strings.clone(p)
			}
		}
		img.version += 1
		g.bytes += len(px)
		gfx_evict(g)
		if k.a == 'T' do kitty_place(t, k, img)
		if !exists && img.id & 0x40000000 != 0 do return // client gave no id: spec says no reply
		kitty_reply(t, k, "OK")
	case 'p':
		img, ok := g.images[k.i]
		if !ok {kitty_reply(t, k, "ENOENT:no image"); return}
		kitty_place(t, k, img)
		kitty_reply(t, k, "OK")
	case 'd':
		d := k.d if k.d != 0 else 'a'
		for i := len(g.placements) - 1; i >= 0; i -= 1 {
			p := g.placements[i]
			hit := false
			switch d {
			case 'a', 'A':
				hit = true
			case 'i', 'I':
				hit = p.img == k.i && (k.p == 0 || p.pid == k.p)
			case 'z', 'Z':
				hit = p.z == k.z
			case 'c', 'C':
				abs := cursor_abs(t)
				hit =
					abs >= p.abs_row &&
					abs < p.abs_row + i64(p.rows) &&
					t.cx >= p.col &&
					t.cx < p.col + p.cols
			}
			if hit do unordered_remove(&g.placements, i)
		}
		switch d {
		case 'a', 'A':
			for _, img in g.images do img.virt = false
		case 'i', 'I':
			if img, ok := g.images[k.i]; ok do img.virt = false
		}
		if d == 'A' || d == 'I' {
			ids := make([dynamic]u32, context.temp_allocator)
			for id in g.images do if d == 'A' || id == k.i do append(&ids, id)
			for id in ids do image_free(g, id)
		}
	}
}

// Drop images with no placement first when over budget.
gfx_evict :: proc(g: ^Graphics) {
	if g.bytes <= IMAGE_BUDGET do return
	ids := make([dynamic]u32, context.temp_allocator)
	outer: for id in g.images {
		for p in g.placements do if p.img == id do continue outer
		if g.images[id].virt do continue // placeholder cells may name it at any time
		append(&ids, id)
	}
	for id in ids {
		image_free(g, id)
		if g.bytes <= IMAGE_BUDGET do return
	}
}

// ---------- sixel ----------

sixel_decode :: proc(t: ^Term, s: []u8) {
	pal: [256]u32
	vt340 := [16]u32 {
		0x000000,
		0x3333cc,
		0xcc2121,
		0x33cc33,
		0xcc33cc,
		0x33cccc,
		0xcccc33,
		0x878787,
		0x424242,
		0x545499,
		0x994242,
		0x549954,
		0x995499,
		0x549999,
		0x999954,
		0xcccccc,
	}
	for i in 0 ..< 16 do pal[i] = vt340[i]
	for i in 16 ..< 256 do pal[i] = 0x808080
	W, H := 0, 0
	px := make([dynamic]u32) // 0 = transparent
	defer delete(px)
	ensure :: proc(px: ^[dynamic]u32, W, H: ^int, w, h: int) {
		if w <= W^ && h <= H^ do return
		nw, nh := max(W^, w, 64), max(H^, h)
		if nw > W^ do nw = max(nw, W^ * 2)
		np := make([dynamic]u32, nw * nh)
		for y in 0 ..< H^ do copy(np[y * nw:y * nw + W^], px[y * W^:(y + 1) * W^])
		delete(px^)
		px^ = np
		W^, H^ = nw, nh
	}
	x, y, color := 0, 0, u32(0)
	maxx, maxy := 0, 0
	i := 0
	read_num :: proc(s: []u8, i: ^int) -> int {
		n := 0
		for i^ < len(s) &&
		    s[i^] >= '0' &&
		    s[i^] <= '9' {n = min(n * 10 + int(s[i^] - '0'), 100000); i^ += 1}
		return n
	}
	color = pal[0]
	for i < len(s) {
		b := s[i]
		i += 1
		switch b {
		case '"':
			read_num(s, &i); if i < len(s) && s[i] == ';' do i += 1
			read_num(s, &i); if i < len(s) && s[i] == ';' do i += 1
			pw := read_num(s, &i); if i < len(s) && s[i] == ';' do i += 1
			ph := read_num(s, &i)
			if pw > 0 && ph > 0 && pw <= 8192 && ph <= 8192 do ensure(&px, &W, &H, pw, ph)
		case '#':
			n := read_num(s, &i) & 255
			if i < len(s) && s[i] == ';' {
				i += 1
				kind := read_num(s, &i); i += 1
				a := read_num(s, &i); i += 1
				bb := read_num(s, &i); i += 1
				c := read_num(s, &i)
				if kind == 2 {
					pal[n] =
						u32(a * 255 / 100) << 16 | u32(bb * 255 / 100) << 8 | u32(c * 255 / 100)
				} else if kind == 1 {
					pal[n] = hls_to_rgb(a, bb, c)
				}
			}
			color = pal[n]
		case '!':
			n := read_num(s, &i)
			if i < len(s) {
				ch := s[i]
				i += 1
				if ch >= '?' && ch <= '~' {
					sixel_put(&px, &W, &H, x, y, int(ch - '?'), n, color, ensure)
					x += n
				}
			}
		case '$':
			x = 0
		case '-':
			x = 0; y += 6
		case '?' ..= '~':
			sixel_put(&px, &W, &H, x, y, int(b - '?'), 1, color, ensure)
			x += 1
		}
		if x > maxx do maxx = x
		if y + 6 > maxy do maxy = y + 6
		if W * H > 8192 * 8192 do break
	}
	w, h := min(W, maxx), min(H, maxy)
	if w <= 0 || h <= 0 do return
	out := make([]u8, w * h * 4)
	for yy in 0 ..< h do for xx in 0 ..< w {
		c := px[yy * W + xx]
		o := (yy * w + xx) * 4
		if c == 0 do continue
		out[o], out[o + 1], out[o + 2], out[o + 3] = u8(c >> 16), u8(c >> 8), u8(c), 255
	}
	g := &t.gfx
	g.next_id += 1
	img := new(Image)
	img.id = 0x40000000 | g.next_id
	img.pixels, img.w, img.h = out, w, h
	img.version = 1
	g.images[img.id] = img
	g.bytes += len(out)
	k := Kitty_Ctrl {
		C = 1,
	}
	kitty_place(t, &k, img)
	rows := (h + max(t.cell_h, 1) - 1) / max(t.cell_h, 1)
	for _ in 0 ..< rows do linefeed(t)
	gfx_evict(g)
}

sixel_put :: proc(
	px: ^[dynamic]u32,
	W, H: ^int,
	x, y, bits, n: int,
	color: u32,
	ensure: proc(_: ^[dynamic]u32, _: ^int, _: ^int, _: int, _: int),
) {
	if bits == 0 do return
	if x + n > 8192 || y + 6 > 8192 do return
	ensure(px, W, H, x + n, y + 6)
	c := color | 0xff000000 // nonzero marks opaque, even for black
	for bit in 0 ..< 6 {
		if bits & (1 << uint(bit)) == 0 do continue
		base := (y + bit) * W^
		for k in 0 ..< n do px[base + x + k] = c
	}
}

hls_to_rgb :: proc(h, l, s: int) -> u32 {
	hf, lf, sf := f32((h + 240) % 360) / 360, f32(l) / 100, f32(s) / 100
	hue :: proc(p, q, t: f32) -> f32 {
		t := t
		if t < 0 do t += 1
		if t > 1 do t -= 1
		if t < 1.0 / 6 do return p + (q - p) * 6 * t
		if t < 0.5 do return q
		if t < 2.0 / 3 do return p + (q - p) * (2.0 / 3 - t) * 6
		return p
	}
	if sf == 0 {v := u32(lf * 255); return v << 16 | v << 8 | v}
	q := lf * (1 + sf) if lf < 0.5 else lf + sf - lf * sf
	p := 2 * lf - q
	r, g, b := hue(p, q, hf + 1.0 / 3), hue(p, q, hf), hue(p, q, hf - 1.0 / 3)
	return u32(r * 255) << 16 | u32(g * 255) << 8 | u32(b * 255)
}
