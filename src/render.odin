package kuraokami

import "core:c"
import "core:fmt"
import "core:hash"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:unicode/utf8"
import gl "vendor:OpenGL"

Glyph :: struct {
	u0, v0, u1, v1:  f32,
	w, h, left, top: f32, // in pixels, already scaled
	adv:             f32, // horizontal advance in pixels (proportional UI text)
	color:           bool,
	ok:              bool,
}

Shaped_Glyph :: struct {
	gid:  u32,
	cell: u16, // cell offset within the run
	x, y: f32, // pixel offset from that cell's origin (intra-cluster advance + hb offsets)
}

Fonts :: struct {
	px:                     int,
	faces:                  [dynamic]rawptr, // 0..3 = regular, bold, italic, bold-italic; then fallbacks
	paths:                  [dynamic]string,
	fb_cache:               map[rune]int, // -1 = nothing covers it
	cell_w, cell_h, ascent: int,
	glyphs:                 map[u64]Glyph,
	shaped:                 map[u64][]Shaped_Glyph,
	atlas:                  u32,
	atlas_size:             int,
	ax, ay, arow:           int,
	atlas_reset:            bool,
	ui_face:                int, // proportional UI font (tab bar); -1 if none
	ui_ascent, ui_h:        int,
	title_face:             int, // large serif for the agent launch animation; -1 if none
	title_ascent, title_h:  int,
	greet_face:             int, // large face with Japanese for the greeting; 0 until first used, -1 if none
	greet_ascent, greet_h:  int,
}

Vertex :: struct {
	x, y, u, v: f32,
	col:        [4]u8,
	mode:       f32,
}

Renderer :: struct {
	prog:               u32,
	vao, vbo:           u32,
	u_screen, u_offset: i32,
	bg, fg, ov:         [dynamic]Vertex,
	width, height:      int,
	ox:                 f32, // horizontal translation (tab slide animation)
	// custom shader post-processing
	post:               u32,
	post_events:        bool, // the shader looks at the bell or at commands
	fbo, fbo_tex:       u32,
	fbo_w, fbo_h:       int,
	frame:              i32,
	gles:               bool, // running on OpenGL ES 3.0 (shaders get an ES header)
}

fonts: Fonts
ren: Renderer

find_font :: proc(
	family: string,
	bold, italic: bool,
	cp: u32 = 0,
	strict := false,
	mono := true,
) -> string {
	buf: [1024]u8
	fam := strings.clone_to_cstring(family, context.temp_allocator)
	if kf_find(fam, c.int(bold), c.int(italic), cp, &buf[0], len(buf), strict, mono) == 0 do return ""
	return strings.clone(string(cstring(&buf[0])))
}

fonts_load :: proc(px: int) {
	closed := make(map[rawptr]bool, context.temp_allocator)
	for f in fonts.faces do if f != nil && !closed[f] {kf_close(f); closed[f] = true}
	for p in fonts.paths do delete(p)
	clear(&fonts.faces)
	clear(&fonts.paths)
	clear(&fonts.fb_cache)
	fonts.greet_face = 0
	fonts.px = px
	for i in 0 ..< 4 {
		path := find_family_list(cfg.font_family, i & 1 != 0, i & 2 != 0)
		f: rawptr
		if path != "" {
			f = kf_open(strings.clone_to_cstring(path, context.temp_allocator), c.int(px))
			delete(path)
		}
		if f == nil do f = fonts.faces[0] if i > 0 else nil
		if f == nil {
			fmt.eprintln("kuraokami: no usable font found")
			os.exit(1)
		}
		append(&fonts.faces, f)
		append(&fonts.paths, "")
	}
	adv, asc, desc, h: c.int
	kf_metrics(fonts.faces[0], &adv, &asc, &desc, &h)
	fonts.cell_w, fonts.cell_h, fonts.ascent = int(adv), int(h), int(asc)
	// Proportional UI font for the tab bar (browser-like), a bit smaller than the terminal text.
	fonts.ui_face = -1
	if ui := find_family_list(cfg.ui_font, false, false, false); ui != "" {
		uf := kf_open(
			strings.clone_to_cstring(ui, context.temp_allocator),
			c.int(f32(px) * cfg.ui_font_scale + 0.5),
		)
		delete(ui)
		if uf != nil {
			append(&fonts.faces, uf)
			append(&fonts.paths, "")
			fonts.ui_face = len(fonts.faces) - 1
			ua, uasc, udesc, uh: c.int
			kf_metrics(uf, &ua, &uasc, &udesc, &uh)
			fonts.ui_ascent, fonts.ui_h = int(uasc), int(uh)
		}
	}
	if fonts.ui_face < 0 do fonts.ui_ascent, fonts.ui_h = fonts.ascent, fonts.cell_h
	fonts.title_face, fonts.title_ascent, fonts.title_h = fonts.ui_face, fonts.ui_ascent, fonts.ui_h
	if cfg.agent_splash {
		if tf := find_family_list(cfg.agent_splash_font, false, false, false); tf != "" {
			f := kf_open(strings.clone_to_cstring(tf, context.temp_allocator), c.int(f32(px) * 2.4 + 0.5))
			delete(tf)
			if f != nil {
				append(&fonts.faces, f)
				append(&fonts.paths, "")
				fonts.title_face = len(fonts.faces) - 1
				ta, tasc, tdesc, th: c.int
				kf_metrics(f, &ta, &tasc, &tdesc, &th)
				fonts.title_ascent, fonts.title_h = int(tasc), int(th)
			}
		}
	}
	atlas_clear()
}

shape_cache_clear :: proc() {
	for _, v in fonts.shaped do delete(v)
	clear(&fonts.shaped)
}

atlas_clear :: proc() {
	clear(&fonts.glyphs)
	shape_cache_clear()
	fonts.ax, fonts.ay, fonts.arow = 1, 1, 0
	if fonts.atlas == 0 {
		gl.GenTextures(1, &fonts.atlas)
		fonts.atlas_size = 1024
	}
	gl.BindTexture(gl.TEXTURE_2D, fonts.atlas)
	gl.TexImage2D(
		gl.TEXTURE_2D,
		0,
		gl.RGBA8,
		i32(fonts.atlas_size),
		i32(fonts.atlas_size),
		0,
		gl.RGBA,
		gl.UNSIGNED_BYTE,
		nil,
	)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)
}

is_emoji :: #force_inline proc(cp: rune) -> bool {
	return cp >= 0x1F000 || (cp >= 0x2600 && cp < 0x2800 && rune_width(cp) == 2)
}

// Drawn as a character of the text or as a color emoji? Default: whatever cp usually is.
Presentation :: enum {Default, Text, Emoji}

// The variation selector for text decides, and a narrow character that takes two cells became an emoji (mode 2027).
presentation :: proc(c: Cell, first: rune, text: string) -> Presentation {
	if c.ch < CLUSTER_BASE do return .Default
	if strings.has_prefix(text[utf8.rune_size(first):], "\uFE0E") do return .Text
	return .Emoji if c.wide == 1 && first < 0xFF00 && rune_width(first) == 1 else .Default // from U+FF00: halfwidth kana
}

// Face index for what is in a cell, or BOX_FACE.
cell_face :: proc(s: ^Snap, c: Cell, style: int) -> int {
	if is_box(c.ch) do return BOX_FACE
	buf: [4]u8
	text := snap_text(s, c.ch, &buf)
	first, _ := utf8_first(text)
	return max(face_for(first, style, presentation(c, first, text)), 0)
}

// Face index that can render cp (wide pictographs prefer a color emoji font).
face_for :: proc(cp: rune, style: int, want := Presentation.Default) -> int {
	if cp < 0x80 && want != .Emoji do return style
	emoji := want == .Emoji || (want == .Default && is_emoji(cp))
	if !emoji {
		if kf_has(fonts.faces[style], u32(cp)) != 0 do return style
		if kf_has(fonts.faces[0], u32(cp)) != 0 do return 0
	}
	key := cp | rune(want) << 24
	if idx, ok := fonts.fb_cache[key]; ok do return idx
	if !emoji && want != .Text do for i in 4 ..< len(fonts.faces) {
		if i == fonts.ui_face || i == fonts.title_face || i == fonts.greet_face do continue // different pixel size: never a terminal fallback
		if kf_has(fonts.faces[i], u32(cp)) != 0 {fonts.fb_cache[cp] = i; return i}
	}
	path := find_font("emoji" if emoji else "", false, false, u32(cp))
	idx := -1
	if path != "" {
		for p, i in fonts.paths do if p == path {idx = i; break}
		if idx < 0 {
			face := kf_open(
				strings.clone_to_cstring(path, context.temp_allocator),
				c.int(fonts.px),
			)
			if face != nil && kf_has(face, u32(cp)) != 0 {
				append(&fonts.faces, face)
				append(&fonts.paths, path)
				idx = len(fonts.faces) - 1
				path = ""
			} else if face != nil do kf_close(face)
		}
		if path != "" do delete(path)
	}
	if idx < 0 && want != .Default do idx = face_for(cp, style) // no such font: better the other look than none
	fonts.fb_cache[key] = idx
	return idx
}

// Copy RGBA pixels into the atlas. Not ok when it is full: it grows and is rebuilt on the next frame.
atlas_put :: proc(px: []u8, w, h: int) -> (uv: [4]f32, ok: bool) {
	sz := fonts.atlas_size
	if fonts.ax + w + 1 >= sz {
		fonts.ax = 1
		fonts.ay += fonts.arow + 1
		fonts.arow = 0
	}
	if fonts.ay + h + 1 >= sz {
		if fonts.atlas_size < 4096 do fonts.atlas_size *= 2
		fonts.atlas_reset = true
		return
	}
	gl.BindTexture(gl.TEXTURE_2D, fonts.atlas)
	gl.PixelStorei(gl.UNPACK_ALIGNMENT, 1)
	gl.TexSubImage2D(gl.TEXTURE_2D, 0, i32(fonts.ax), i32(fonts.ay), i32(w), i32(h), gl.RGBA, gl.UNSIGNED_BYTE, raw_data(px))
	uv = [4]f32{f32(fonts.ax), f32(fonts.ay), f32(fonts.ax + w), f32(fonts.ay + h)} / f32(sz)
	fonts.ax += w + 1
	fonts.arow = max(fonts.arow, h)
	return uv, true
}

get_glyph :: proc(face: int, gid: u32) -> Glyph {
	key := u64(face) << 32 | u64(gid)
	if g, ok := fonts.glyphs[key]; ok do return g
	if face == BOX_FACE {
		g := box_glyph(rune(gid))
		if g.ok do fonts.glyphs[key] = g
		return g
	}
	g: Glyph
	w, h, left, top, pitch, color: c.int
	scale, adv: f32
	buf: [^]u8
	rendered :=
		kf_render_glyph(
			fonts.faces[face],
			gid,
			c.int(fonts.px),
			&w,
			&h,
			&left,
			&top,
			&pitch,
			&color,
			&scale,
			&buf,
			&adv,
		) !=
		0
	if rendered do g.adv = adv * scale
	if rendered && w > 0 && h > 0 {
		px := make([]u8, int(w) * int(h) * 4, context.temp_allocator)
		for y in 0 ..< int(h) {
			src := buf[y * int(pitch):]
			for x in 0 ..< int(w) {
				o := (y * int(w) + x) * 4
				if color != 0 {
					b, gg, r, a := src[x * 4], src[x * 4 + 1], src[x * 4 + 2], src[x * 4 + 3]
					if a > 0 && a < 255 { 	// FreeType BGRA is premultiplied
						r = u8(min(255, int(r) * 255 / int(a)))
						gg = u8(min(255, int(gg) * 255 / int(a)))
						b = u8(min(255, int(b) * 255 / int(a)))
					}
					px[o], px[o + 1], px[o + 2], px[o + 3] = r, gg, b, a
				} else {
					px[o], px[o + 1], px[o + 2], px[o + 3] = 255, 255, 255, src[x]
				}
			}
		}
		uv, fits := atlas_put(px, int(w), int(h))
		if !fits do return g
		g = Glyph {
			u0    = uv[0],
			v0    = uv[1],
			u1    = uv[2],
			v1    = uv[3],
			w     = f32(w) * scale,
			h     = f32(h) * scale,
			left  = f32(left) * scale,
			top   = f32(top) * scale,
			color = color != 0,
			ok    = true,
			adv   = adv * scale,
		}
		// Bitmap emoji are sized for a much larger ppem: fit them into the cell height.
		if color != 0 && g.h > f32(fonts.cell_h) {
			k := f32(fonts.cell_h) / g.h
			g.w *= k; g.h *= k; g.left *= k; g.top *= k; g.adv *= k
		}
	}
	fonts.glyphs[key] = g
	return g
}

// Shape a run with HarfBuzz (cached). cells[i] = cell offset of codepoint i.
shape_run :: proc(face: int, cps: []u32, cells: []u16) -> []Shaped_Glyph {
	h := hash.fnv64a(slice.to_bytes(cps))
	h = hash.fnv64a(slice.to_bytes(cells), h)
	key := h ~ u64(face) * 0x9E3779B97F4A7C15
	if s, ok := fonts.shaped[key]; ok do return s
	if len(fonts.shaped) > 8192 do shape_cache_clear()
	max_g := len(cps) * 2 + 8
	gids := make([]u32, max_g, context.temp_allocator)
	cl := make([]u32, max_g, context.temp_allocator)
	xadv := make([]c.int, max_g, context.temp_allocator)
	xoff := make([]c.int, max_g, context.temp_allocator)
	yoff := make([]c.int, max_g, context.temp_allocator)
	n := int(
		kf_shape(
			fonts.faces[face],
			raw_data(cps),
			c.int(len(cps)),
			c.int(cfg.ligatures),
			raw_data(gids),
			raw_data(cl),
			raw_data(xadv),
			raw_data(xoff),
			raw_data(yoff),
			c.int(max_g),
		),
	)
	out := make([]Shaped_Glyph, n)
	pen: f32
	cluster_start: f32
	cur := u32(max(u32))
	for i in 0 ..< n {
		ci := min(int(cl[i]), len(cells) - 1)
		if cl[i] != cur {
			cur = cl[i]
			// the sound mark of a halfwidth kana goes next to it, although both are in one cell (mode 2027)
			if !(i > 0 && cells[ci] == out[i - 1].cell && (cps[ci] == 0xFF9E || cps[ci] == 0xFF9F)) do cluster_start = pen
		}
		out[i] = {gids[i], cells[ci], pen - cluster_start + f32(xoff[i]) / 64, f32(yoff[i]) / 64}
		pen += f32(xadv[i]) / 64
	}
	fonts.shaped[key] = out
	return out
}

VS :: `#version 330 core
layout(location=0) in vec2 pos;
layout(location=1) in vec2 uv;
layout(location=2) in vec4 col;
layout(location=3) in float mode;
uniform vec2 screen;
uniform vec2 offset;
out vec2 v_uv; out vec4 v_col; flat out float v_mode;
void main() {
	vec2 p = pos + offset;
	gl_Position = vec4(p.x / screen.x * 2.0 - 1.0, 1.0 - p.y / screen.y * 2.0, 0.0, 1.0);
	v_uv = uv; v_col = col; v_mode = mode;
}`

FS :: `#version 330 core
in vec2 v_uv; in vec4 v_col; flat in float v_mode;
uniform sampler2D tex;
out vec4 o;
void main() {
	vec4 t = texture(tex, v_uv);
	if (v_mode < 0.5) o = v_col;
	else if (v_mode < 1.5) o = vec4(v_col.rgb, v_col.a * t.a);
	else if (v_mode < 2.5) o = vec4(t.rgb, t.a * v_col.a);
	else {
		// mode 3: antialiased disc (uv = offset from the center, 1 = radius) for rounded corners
		float d = length(v_uv);
		float aa = max(fwidth(d), 1e-4);
		o = vec4(v_col.rgb, v_col.a * (1.0 - smoothstep(1.0 - aa, 1.0, d)));
	}
}`

POST_VS :: `#version 330 core
void main() {
	vec2 p = vec2((gl_VertexID << 1) & 2, gl_VertexID & 2);
	gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}`

// Ghostty/shadertoy-compatible prelude: user shaders define mainImage().
POST_PRELUDE :: `#version 330 core
uniform vec3 iResolution;
uniform float iTime;
uniform float iTimeDelta;
uniform int iFrame;
uniform vec4 iMouse;
uniform sampler2D iChannel0;
uniform vec4 iCurrentCursor;
uniform vec4 iPreviousCursor;
uniform vec4 iCurrentCursorColor;
uniform vec4 iPreviousCursorColor;
uniform float iTimeCursorChange;
uniform float iTimeBell;
uniform float iTimeCommandStart;
uniform float iTimeCommandEnd;
uniform int iCommandRunning;
uniform int iCommandStatus;
out vec4 _kuraokami_out;
`

POST_MAIN :: `
void main() { mainImage(_kuraokami_out, gl_FragCoord.xy); }
`

renderer_init :: proc() -> bool {
	prog, ok := gl.load_shaders_source(glsl(VS), glsl(FS))
	if !ok do return false
	ren.prog = prog
	ren.u_screen = gl.GetUniformLocation(prog, "screen")
	ren.u_offset = gl.GetUniformLocation(prog, "offset")
	gl.GenVertexArrays(1, &ren.vao)
	gl.GenBuffers(1, &ren.vbo)
	gl.BindVertexArray(ren.vao)
	gl.BindBuffer(gl.ARRAY_BUFFER, ren.vbo)
	st := i32(size_of(Vertex))
	gl.EnableVertexAttribArray(0)
	gl.VertexAttribPointer(0, 2, gl.FLOAT, false, st, 0)
	gl.EnableVertexAttribArray(1)
	gl.VertexAttribPointer(1, 2, gl.FLOAT, false, st, 8)
	gl.EnableVertexAttribArray(2)
	gl.VertexAttribPointer(2, 4, gl.UNSIGNED_BYTE, true, st, 16)
	gl.EnableVertexAttribArray(3)
	gl.VertexAttribPointer(3, 1, gl.FLOAT, false, st, 20)
	gl.Enable(gl.BLEND)
	gl.BlendFuncSeparate(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, gl.ONE, gl.ONE_MINUS_SRC_ALPHA)
	return true
}

// Load (or unload with "") the custom post-processing shader. Returns an error message.
post_shader_load :: proc(spec: string) -> string {
	if ren.post != 0 {gl.DeleteProgram(ren.post); ren.post = 0}
	if spec == "" do return ""
	src: string
	if strings.has_prefix(spec, "builtin:") {
		name := spec[8:]
		for b in BUILTIN_SHADERS do if b.name == name do src = b.src
		if src == "" do return fmt.tprintf("unknown builtin shader %q", name)
	} else {
		path := spec
		if strings.has_prefix(path, "~/") do path = fmt.tprintf("%s/%s", home_dir(), path[2:])
		data, err := os.read_entire_file_from_path(path, context.temp_allocator)
		if err != nil do return fmt.tprintf("cannot read shader %s", path)
		src = string(data)
	}
	fs := strings.concatenate({POST_PRELUDE, src, POST_MAIN}, context.temp_allocator)
	prog, ok := gl.load_shaders_source(glsl(POST_VS), glsl(fs))
	if !ok do return "custom shader failed to compile"
	ren.post = prog
	ren.post_events = false
	for name in ([?]cstring{"iTimeBell", "iTimeCommandStart", "iTimeCommandEnd"}) do ren.post_events |= gl.GetUniformLocation(prog, name) >= 0
	return ""
}

rgba :: #force_inline proc(c: u32, a: u8 = 255) -> [4]u8 {
	return {u8(c >> 16), u8(c >> 8), u8(c), a}
}

quad :: proc(
	list: ^[dynamic]Vertex,
	x0, y0, x1, y1: f32,
	col: [4]u8,
	mode: f32 = 0,
	u0: f32 = 0,
	v0: f32 = 0,
	u1: f32 = 0,
	v1: f32 = 0,
) {
	append(
		list,
		Vertex{x0, y0, u0, v0, col, mode},
		Vertex{x1, y0, u1, v0, col, mode},
		Vertex{x1, y1, u1, v1, col, mode},
		Vertex{x0, y0, u0, v0, col, mode},
		Vertex{x1, y1, u1, v1, col, mode},
		Vertex{x0, y1, u0, v1, col, mode},
	)
}

glyph_at :: proc(list: ^[dynamic]Vertex, g: Glyph, x, baseline: f32, fg: [4]u8) {
	if !g.ok do return
	gx := x + g.left
	gy := baseline - g.top
	if g.color do quad(list, gx, gy, gx + g.w, gy + g.h, {255, 255, 255, fg[3]}, 2, g.u0, g.v0, g.u1, g.v1)
	else do quad(list, gx, gy, gx + g.w, gy + g.h, fg, 1, g.u0, g.v0, g.u1, g.v1)
}

// Single codepoint, unshaped (UI text).
glyph_quad :: proc(list: ^[dynamic]Vertex, cp: rune, style: int, x, y: f32, fg: [4]u8) {
	f := BOX_FACE if is_box(cp) else max(face_for(cp, style), 0)
	glyph_at(
		list,
		get_glyph(f, glyph_index(f, u32(cp))),
		x,
		y + f32(fonts.ascent),
		fg,
	)
}

flush :: proc(list: ^[dynamic]Vertex, tex: u32) {
	if len(list) == 0 do return
	gl.BindTexture(gl.TEXTURE_2D, tex)
	gl.BufferData(gl.ARRAY_BUFFER, len(list) * size_of(Vertex), raw_data(list^), gl.STREAM_DRAW)
	gl.DrawArrays(gl.TRIANGLES, 0, i32(len(list)))
	clear(list)
}

Rect :: struct {
	x, y, w, h: int,
}

Selection :: struct {
	active: bool,
	a, b:   [2]i64, // {abs_line, col}
	block:  bool, // the rectangle between a and b
	term:   ^Term,
}

in_selection :: proc(s: ^Selection, abs: i64, x: int) -> bool {
	if !s.active do return false
	a, b := s.a, s.b
	if a[0] > b[0] || (a[0] == b[0] && a[1] > b[1]) do a, b = b, a
	p := [2]i64{abs, i64(x)}
	if p[0] < a[0] || p[0] > b[0] do return false
	if s.block do return p[1] >= min(a[1], b[1]) && p[1] <= max(a[1], b[1])
	if p[0] == a[0] && p[1] < a[1] do return false
	if p[0] == b[0] && p[1] > b[1] do return false
	return true
}

light_bg :: proc() -> bool {return light_color(cfg.bg)}

light_color :: proc(col: u32) -> bool {
	c := rgba(col)
	return int(c[0]) * 299 + int(c[1]) * 587 + int(c[2]) * 114 > 128 * 1000
}

// Opacity of the black tint behind the bars and panels: a light background turns muddy gray much sooner.
shade :: proc(a: f32) -> [4]u8 {return rgba(0x000000, u8((a * 0.25 if light_bg() else a) * 255))}

mix :: proc(a, b: u32, t: f32) -> u32 {
	ca, cb := rgba(a), rgba(b)
	r := u32(f32(ca[0]) * (1 - t) + f32(cb[0]) * t)
	g := u32(f32(ca[1]) * (1 - t) + f32(cb[1]) * t)
	bl := u32(f32(ca[2]) * (1 - t) + f32(cb[2]) * t)
	return r << 16 | g << 8 | bl
}

image_texture :: proc(img: ^Image) -> u32 {
	if img.tex == 0 {
		gl.GenTextures(1, &img.tex)
		gl.BindTexture(gl.TEXTURE_2D, img.tex)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)
	}
	if img.tex_ver != img.version {
		gl.BindTexture(gl.TEXTURE_2D, img.tex)
		gl.PixelStorei(gl.UNPACK_ALIGNMENT, 1)
		gl.TexImage2D(
			gl.TEXTURE_2D,
			0,
			gl.RGBA8,
			i32(img.w),
			i32(img.h),
			0,
			gl.RGBA,
			gl.UNSIGNED_BYTE,
			raw_data(img.pixels),
		)
		img.tex_ver = img.version
	}
	return img.tex
}

draw_images :: proc(t: ^Term, s: ^Snap, r: Rect, neg: bool, idx: map[u64]int, phs: map[u32][2]f32) {
	g := &t.gfx
	view, frac := view_of(t, s.off), s.frac
	cw, ch := f32(fonts.cell_w), f32(fonts.cell_h)
	for p in g.placements {
		if (p.z < 0) != neg do continue
		row, col, virt, found := place_resolve(g, idx, p)
		if !found do continue
		y, shown := view_y(view, row)
		if virt == 0 && (!shown || y + i64(p.rows) <= -1 || y >= i64(t.rows) || region_owner(t, s.shifted, row, col, p) != s.part) do continue
		img, ok := g.images[p.img]
		if !ok do continue
		x0 := f32(r.x) + f32(col) * cw
		y0 := f32(r.y) + (f32(y) + frac) * ch
		if virt != 0 { 	// from the top left placeholder cell of the parent
			from := phs[virt] or_continue
			x0, y0 = from.x + f32(col) * cw, from.y + f32(row) * ch
		}
		src := source_rect(img.w, img.h, p.src) or_continue // sent again, now smaller
		x0, y0 = x0 + p.off.x * cw, y0 + p.off.y * ch
		image_quad(&ren.ov, {x0, y0, x0 + f32(p.cols) * cw * p.fill.x, y0 + f32(p.rows) * ch * p.fill.y}, src, {img.w, img.h}, p.sample)
		image_flush(&ren.ov, img, p.sample)
	}
}

image_quad :: proc(list: ^[dynamic]Vertex, dst: [4]f32, src: [4]int, size: [2]int, sample: Sampling) {
	w, h := f32(size.x), f32(size.y)
	u0, v0 := f32(src.x) / w, f32(src.y) / h
	u1, v1 := f32(src.x + src[2]) / w, f32(src.y + src[3]) / h
	white := [4]u8{255, 255, 255, 255}
	if sample != .Linear_Inside || (src[2] == size.x && src[3] == size.y) {
		quad(list, dst[0], dst[1], dst[2], dst[3], white, 2, u0, v0, u1, v1)
		return
	}
	// The outer half pixel all around keeps the color of the edge, so nothing is blended in from outside.
	du, dv := 0.5 / w, 0.5 / h
	dx, dy := (dst[2] - dst[0]) / f32(src[2]) / 2, (dst[3] - dst[1]) / f32(src[3]) / 2
	xs, us := [4]f32{dst[0], dst[0] + dx, dst[2] - dx, dst[2]}, [4]f32{u0 + du, u0 + du, u1 - du, u1 - du}
	ys, vs := [4]f32{dst[1], dst[1] + dy, dst[3] - dy, dst[3]}, [4]f32{v0 + dv, v0 + dv, v1 - dv, v1 - dv}
	for j in 0 ..< 3 do for i in 0 ..< 3 do quad(list, xs[i], ys[j], xs[i + 1], ys[j + 1], white, 2, us[i], vs[j], us[i + 1], vs[j + 1])
}

image_flush :: proc(list: ^[dynamic]Vertex, img: ^Image, sample: Sampling) {
	tex := image_texture(img)
	if sample == .Nearest {
		gl.BindTexture(gl.TEXTURE_2D, tex)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST)
	}
	flush(list, tex)
	if sample == .Nearest { 	// other placements of the image are smooth
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
	}
}

Ph_Draw :: struct {
	p:      Placeholder,
	x, y:   f32,
}

// Draw the image slices named by placeholder cells (caller holds t.mu). Consecutive cells of one image share a flush.
draw_placeholders :: proc(t: ^Term, phs: []Ph_Draw) {
	cw, ch := fonts.cell_w, fonts.cell_h
	cur: ^Image
	for d in phs {
		img, ok := t.gfx.images[d.p.img]
		if !ok || !img.virt do continue
		if cur != nil && img != cur do image_flush(&ren.ov, cur, cur.vsample)
		cur = img
		dst, uv, vis := placeholder_slice(img.w, img.h, img.vcols, img.vrows, d.p.row, d.p.col, cw, ch)
		if !vis do continue
		quad(&ren.ov, d.x + dst[0], d.y + dst[1], d.x + dst[2], d.y + dst[3], {255, 255, 255, 255}, 2, uv[0], uv[1], uv[2], uv[3])
	}
	if cur != nil do image_flush(&ren.ov, cur, cur.vsample)
}

Draw_Opts :: struct {
	focused:        bool,
	sel:            ^Selection,
	preedit:        string,
	view_vis:       f32, // animated scrollback offset in lines
	cursor:         [2]f32, // animated cursor position (pixels, relative to rect)
	trail:          [2]f32, // lagging trail position
	cursor_alpha:   f32,
	cursor_arrived: bool,
	search:         []rune,
	search_cur:     [2]i64,
}

Cell_Paint :: struct {
	fg:    u32,
	style: int,
	draw:  bool,
}

scissor :: proc(x, y, w, h: int) {
	gl.Scissor(i32(f32(x) + ren.ox), i32(ren.height - y - h), i32(w), i32(h))
}

// Immutable copy of what one frame needs, taken under t.mu so shaping/drawing never blocks the PTY reader.
Snap :: struct {
	cols, rows:     int,
	lines:          [][]Cell,
	abs:            []i64,
	hl:             [][]u8, // search highlight per line (nil when no search)
	clusters:       map[rune]string,
	links:          map[u16]Link, // of the cells on screen; the uri may be stale, only its presence counts
	palette:        [256]u32,
	fg, bg, cursor: u32,
	reverse:        bool,
	cx, cy:         int,
	cursor_hidden:  bool,
	cursor_shape:   int,
	extra:          map[u32]u8, // extra cursors
	extra_fg, extra_bg: Cursor_Color,
	off:            int,
	frac, vis:      f32,
	y0:             int,
	top:            i64, // line of the first row of the screen
	shifted:        []Region, // drawn on their own, moved by some pixels
	part:           int, // 0: the pane, else 1 + index in shifted
	cursor_here:    bool,
}

snap_take :: proc(t: ^Term, o: Draw_Opts) -> Snap {
	s := Snap {
		cols          = t.cols,
		rows          = t.rows,
		palette       = t.palette,
		fg            = t.fg_color,
		bg            = t.bg_color,
		cursor        = t.cursor_color,
		reverse       = t.reverse,
		cx            = t.cx,
		cy            = cursor_row(t),
		top           = screen_top_abs(t),
		cursor_here   = true,
		cursor_hidden = t.cursor_hidden,
		cursor_shape  = t.cursor_shape,
		extra_fg      = t.cursors_fg,
		extra_bg      = t.cursors_bg,
	}
	if len(t.cursors) > 0 {
		s.extra = make(map[u32]u8, len(t.cursors), context.temp_allocator)
		for k, v in t.cursors do s.extra[k] = v
	}
	s.vis = clamp(o.view_vis, 0, f32(view_max(t)))
	s.off = int(math.floor(s.vis))
	s.frac = s.vis - f32(s.off)
	s.y0 = -1 if s.frac > 0 else 0
	n := t.rows - s.y0
	s.lines = make([][]Cell, n, context.temp_allocator)
	s.abs = make([]i64, n, context.temp_allocator)
	s.hl = make([][]u8, n, context.temp_allocator)
	s.clusters = make(map[rune]string, 0, context.temp_allocator)
	s.links = make(map[u16]Link, 0, context.temp_allocator)
	ms := make([dynamic][2]int, context.temp_allocator)
	view := view_of(t, s.off)
	for i in 0 ..< n {
		y := s.y0 + i
		line := view_line_at(t, s.off, y)
		if line == nil do continue
		s.lines[i] = slice_clone_temp(line)
		s.abs[i] = view_line_no(view, y)
		snap_names(t, &s, line)
		if len(o.search) > 0 {
			hl := make([]u8, t.cols, context.temp_allocator)
			clear(&ms)
			line_matches(t, line, o.search, &ms)
			for m in ms {
				v := u8(2) if s.abs[i] == o.search_cur[0] && i64(m[0]) == o.search_cur[1] else 1
				for x in m[0] ..= min(m[1], t.cols - 1) do hl[x] = v
			}
			s.hl[i] = hl
		}
	}
	return s
}

// Clusters and links the cells of a line refer to.
snap_names :: proc(t: ^Term, s: ^Snap, line: []Cell) {
	for c in line do if c.ch >= CLUSTER_BASE && c.ch not_in s.clusters {
		buf: [4]u8
		s.clusters[c.ch] = strings.clone(cell_text(t, c.ch, &buf), context.temp_allocator)
	}
	last := u16(0)
	for c in line do if id := cell_link(c); id != last {
		last = id
		if id != 0 && int(id) < len(t.links) do s.links[id] = t.links[id]
	}
}

slice_clone_temp :: proc(l: []Cell) -> []Cell {
	out := make([]Cell, len(l), context.temp_allocator)
	copy(out, l)
	return out
}

snap_text :: proc(s: ^Snap, ch: rune, buf: ^[4]u8) -> string {
	if ch >= CLUSTER_BASE do return s.clusters[ch]
	b, n := utf8.encode_rune(ch)
	buf^ = b
	return string(buf[:n])
}

snap_resolve :: #force_inline proc(s: ^Snap, c: u32) -> u32 {
	if c & DEF == DEF do return s.fg if c & 1 == 0 else s.bg
	if c & PAL != 0 do return s.palette[c & 0xff]
	return c
}

// Draw one terminal into rect r (pixels). Takes t.mu itself, only while copying state and drawing images.
draw_term :: proc(t: ^Term, r: Rect, o: Draw_Opts) {
	sync.mutex_lock(&t.mu)
	for tex in t.gfx.dead_tex {tex := tex; gl.DeleteTextures(1, &tex)}
	clear(&t.gfx.dead_tex)
	s := snap_take(t, o)
	parts := regions_snap(t, &s)
	t.dirty = false
	sync.mutex_unlock(&t.mu)

	scissor(r.x, r.y, r.w, r.h)
	draw_snap(t, &s, r, o)
	for &p in parts {
		a := p.shifted[p.part - 1]
		scissor(r.x + a.x * fonts.cell_w, r.y + a.y * fonts.cell_h, a.w * fonts.cell_w, a.h * fonts.cell_h)
		draw_snap(t, &p, r, o)
	}
	if len(parts) > 0 do scissor(r.x, r.y, r.w, r.h)
}

@(private = "file")
draw_snap :: proc(t: ^Term, s: ^Snap, r: Rect, o: Draw_Opts) {
	cw, ch := fonts.cell_w, fonts.cell_h
	bgdef := s.bg
	vis, off, frac := s.vis, s.off, s.frac
	show_cursor := !s.cursor_hidden && vis < 0.999 && s.cursor_here
	shape := s.cursor_shape if s.cursor_shape != 0 else cfg.cursor_style
	block := shape <= 2
	sel_on := o.sel.active && o.sel.term == t
	paint := make([]Cell_Paint, s.cols, context.temp_allocator)
	cps := make([dynamic]u32, context.temp_allocator)
	cmap := make([dynamic]u16, context.temp_allocator)
	match_bg, cur_bg := s.palette[3], s.palette[1]
	phs := make([dynamic]Ph_Draw, context.temp_allocator) // Unicode placeholder cells: image slices drawn below
	cell_alpha := u8(cfg.opacity * 255) if cfg.opacity_cells else 255
	for line, i in s.lines {
		if line == nil do continue
		tint := trigger_tint(s, line) if len(cfg.triggers) > 0 else nil
		y := s.y0 + i
		abs := s.abs[i]
		hl := s.hl[i]
		py := f32(r.y) + (f32(y) + frac) * f32(ch)
		n := min(s.cols, len(line))
		ph_prev: Placeholder
		for x in 0 ..< n {
			cell := line[x]
			paint[x] = {}
			if cell.wide == 2 do continue
			if cell.ch == PLACEHOLDER || cell.ch >= CLUSTER_BASE {
				buf: [4]u8
				if p := placeholder_decode(snap_text(s, cell.ch, &buf), cell.fg, ph_prev); p.ok {
					append(&phs, Ph_Draw{p, f32(r.x + x * cw), py})
					ph_prev = p
					continue
				}
			}
			ph_prev = {}
			fg := snap_resolve(s, cell.fg)
			bg := snap_resolve(s, cell.bg)
			attr := attrs(cell)
			if .Bold in attr && cell.fg & DEF == PAL && cell.fg & 0xff < 8 do fg = s.palette[(cell.fg & 0xff) + 8]
			inv := .Inverse in attr
			if s.reverse do inv = !inv
			if inv do fg, bg = bg, fg
			is_default_bg := bg == bgdef && !inv
			if tint != nil && tint[x] != NO_COLOR do bg, is_default_bg = mix(bgdef, tint[x], 0.4), false
			if sel_on && in_selection(o.sel, abs, x) {
				bg = cfg.selection_bg
				if cfg.selection_fg != NO_COLOR do fg = cfg.selection_fg
				is_default_bg = false
			}
			if hl != nil && hl[x] != 0 {
				bg = cur_bg if hl[x] == 2 else match_bg
				fg = bgdef
				is_default_bg = false
			}
			if show_cursor &&
			   o.focused &&
			   block &&
			   o.cursor_arrived &&
			   o.cursor_alpha > 0.5 &&
			   off == 0 &&
			   y == s.cy &&
			   x == s.cx {
				fg = bg
			}
			extra := u8(0)
			extra_color := s.cursor
			if len(s.extra) > 0 && vis < 0.999 && abs >= s.top do if v, has := s.extra[cursor_key(x, int(abs - s.top))]; has {
				extra = v if v != 29 else 1 if shape <= 2 else 3 if shape <= 4 else 2
				switch s.extra_bg.space {
				case 1: extra_color = fg
				case 2, 5: extra_color = snap_resolve(s, s.extra_bg.c)
				}
				if extra == 1 && o.focused && o.cursor_alpha > 0.5 {
					fg = bg
					if s.extra_bg.space != 1 && (s.extra_fg.space == 2 || s.extra_fg.space == 5) do fg = snap_resolve(s, s.extra_fg.c)
				}
			}
			if .Dim in attr do fg = mix(fg, bg, 0.4)
			px := f32(r.x + x * cw)
			wcells := 2 if cell.wide == 1 else 1
			if !is_default_bg do quad(&ren.bg, px, py, px + f32(cw * wcells), py + f32(ch), rgba(bg, cell_alpha))
			if extra != 0 && o.cursor_alpha > 0.01 do draw_cursor(px, py, f32(cw), f32(ch), extra, !o.focused, rgba(extra_color, u8(o.cursor_alpha * 255)))
			if cell.ch > ' ' && .Hidden not_in attr {
				paint[x] = {
					fg,
					(1 if .Bold in attr else 0) | (2 if .Italic in attr else 0),
					true,
				}
			}
			if id := cell_link(cell); .Underline in attr || id != 0 {
				link := s.links[id] if id != 0 else Link{}
				if .Underline in attr || link.uri != "" {
					ul := link.ul if .Underline in attr else .Single
					uc := snap_resolve(s, link.ul_color) if ul != .None && link.ul_color != DEF_FG && .Underline in attr else fg
					draw_underline(&ren.fg, px, py, f32(cw * wcells), ul, rgba(uc))
				}
			}
			if .Strike in attr {
				sy := py + f32(ch) / 2
				quad(&ren.fg, px, sy, px + f32(cw * wcells), sy + 1, rgba(fg))
			}
		}
		// Glyphs: group cells into runs with the same face, shape each run (ligatures, clusters).
		baseline := py + f32(fonts.ascent)
		x := 0
		for x < n {
			if !paint[x].draw {x += 1; continue}
			buf: [4]u8
			face := cell_face(s, line[x], paint[x].style)
			start := x
			clear(&cps)
			clear(&cmap)
			needs_shape := line[x].ch >= CLUSTER_BASE
			for x < n && paint[x].draw && len(cps) < 512 {
				if cell_face(s, line[x], paint[x].style) != face do break
				for rr in snap_text(s, line[x].ch, &buf) {
					append(&cps, u32(rr))
					append(&cmap, u16(x - start))
					// Ligatures live among symbols; complex scripts need shaping. Plain alnum/CJK runs skip HarfBuzz.
					if cfg.ligatures && face != BOX_FACE && ((rr < 0x80 && strings.contains_rune(LIGATURE_CHARS, rr)) || (rr >= 0x80 && line[x].wide == 0)) do needs_shape = true
				}
				if line[x].ch >= CLUSTER_BASE do needs_shape = true
				x += 2 if line[x].wide == 1 else 1
			}
			if needs_shape {
				for sg in shape_run(face, cps[:], cmap[:]) {
					cx := start + int(sg.cell)
					g := get_glyph(face, sg.gid)
					glyph_at(
						&ren.fg,
						g,
						f32(r.x + cx * cw) + sg.x + (narrow_shift(g) if line[cx].wide == 1 && !halfwidth_kana(s, line[cx].ch) else 0),
						baseline - sg.y,
						rgba(paint[cx].fg),
					)
				}
			} else {
				for cp, k in cps {
					cx := start + int(cmap[k])
					g := get_glyph(face, glyph_index(face, cp))
					glyph_at(
						&ren.fg,
						g,
						f32(r.x + cx * cw) + (narrow_shift(g) if line[cx].wide == 1 else 0),
						baseline,
						rgba(paint[cx].fg),
					)
				}
			}
		}
	}
	if s.part == 0 do draw_season(s, r)
	// Cursor (animated position, blink alpha, smear trail).
	if show_cursor && o.preedit == "" && o.cursor_alpha > 0.01 {
		px := f32(r.x) + o.cursor[0]
		py := f32(r.y) + o.cursor[1] + vis * f32(ch)
		a := u8(o.cursor_alpha * 255)
		cc := rgba(s.cursor, a)
		cwf, chf := f32(cw), f32(ch)
		if o.focused && cfg.cursor_trail && !o.cursor_arrived {
			tx := f32(r.x) + o.trail[0]
			ty := f32(r.y) + o.trail[1] + vis * f32(ch)
			quad(
				&ren.bg,
				min(px, tx),
				min(py, ty),
				max(px, tx) + cwf,
				max(py, ty) + chf,
				rgba(s.cursor, a / 3),
			)
		}
		draw_cursor(px, py, cwf, chf, 1 if block else 3 if shape <= 4 else 2, !o.focused, cc)
	}
	if o.preedit != "" && o.focused && s.cursor_here {
		px := f32(r.x + s.cx * cw)
		py := f32(r.y + s.cy * ch)
		fg := cfg.preedit_fg if cfg.preedit_fg != NO_COLOR else s.fg
		bg := cfg.preedit_bg if cfg.preedit_bg != NO_COLOR else mix(s.bg, s.fg, 0.15)
		w := draw_text(&ren.ov, px, py, o.preedit, fg, bg)
		if cfg.preedit_ul != .None do for x := f32(0); x < w; x += f32(cw) do draw_underline(&ren.ov, px + x, py, f32(cw), cfg.preedit_ul, rgba(fg))
	}
	flush(&ren.bg, fonts.atlas)
	if len(t.gfx.placements) > 0 || len(phs) > 0 { 	// racy peek is fine: only skips taking the lock
		sync.mutex_lock(&t.mu)
		idx := place_index(&t.gfx)
		from := make(map[u32][2]f32, 0, context.temp_allocator)
		for d in phs {
			p := from[d.p.img] or_else {d.x, d.y}
			from[d.p.img] = {min(p.x, d.x), min(p.y, d.y)}
		}
		draw_images(t, s, r, true, idx, from)
		flush(&ren.fg, fonts.atlas)
		draw_images(t, s, r, false, idx, from)
		draw_placeholders(t, phs[:])
		sync.mutex_unlock(&t.mu)
	} else do flush(&ren.fg, fonts.atlas)
	flush(&ren.ov, fonts.atlas)
}

// With its sound mark in one cluster (mode 2027) it fills two cells by itself.
halfwidth_kana :: proc(s: ^Snap, ch: rune) -> bool {
	if ch < CLUSTER_BASE do return false
	first, _ := utf8_first(s.clusters[ch])
	return first >= 0xFF61 && first < 0xFFA0
}

// Centers a one-cell glyph in two cells (ambiguous-width = wide with a Western font).
narrow_shift :: proc(g: Glyph) -> f32 {
	cw := f32(fonts.cell_w)
	return (2 * cw - g.adv) / 2 if g.adv > 0 && g.adv < cw * 1.25 else 0
}

// kind: 1 block, 2 bar, 3 underline.
draw_cursor :: proc(x, y, w, h: f32, kind: u8, hollow: bool, c: [4]u8) {
	switch {
	case hollow:
		quad(&ren.ov, x, y, x + w, y + 1, c)
		quad(&ren.ov, x, y + h - 1, x + w, y + h, c)
		quad(&ren.ov, x, y, x + 1, y + h, c)
		quad(&ren.ov, x + w - 1, y, x + w, y + h, c)
	case kind == 1: quad(&ren.bg, x, y, x + w, y + h, c)
	case kind == 3: quad(&ren.ov, x, y + h - 2, x + w, y + h, c)
	case: quad(&ren.ov, x, y, x + 2, y + h, c)
	}
}

// Drawn with plain quads in the pattern of the pixel column, so neighboring cells join without a seam.
draw_underline :: proc(list: ^[dynamic]Vertex, x, y, w: f32, style: Underline_Style, col: [4]u8) {
	th := max(1, math.round(f32(fonts.cell_h) / 18))
	uy := y + f32(fonts.ascent) + 2
	low := y + f32(fonts.cell_h) - th // never into the next line
	switch style {
	case .None, .Single:
		quad(list, x, uy, x + w, uy + 1, col)
	case .Double:
		uy = min(uy, low - 2 * th)
		quad(list, x, uy, x + w, uy + th, col)
		quad(list, x, uy + 2 * th, x + w, uy + 3 * th, col)
	case .Curly:
		amp := max(1, f32(fonts.cell_h) / 14)
		mid := min(uy + amp, low - amp)
		period := f32(fonts.cell_w)
		for i := f32(0); i < w; i += 1 {
			cy := mid + math.sin((x + i) / period * math.TAU) * amp
			quad(list, x + i, cy, x + i + 1, cy + th, col)
		}
	case .Dotted:
		for i := f32(0); i < w; i += 1 do if int((x + i) / th) % 3 == 0 do quad(list, x + i, uy, x + i + 1, uy + th, col)
	case .Dashed:
		q := w / 4 if w <= f32(fonts.cell_w) else w / 8 // half of each cell, centered on the seams
		for i := f32(0); i < w; i += 4 * q {
			quad(list, x + i, uy, x + i + q, uy + th, col)
			quad(list, x + i + 3 * q, uy, x + i + 4 * q, uy + th, col)
		}
	}
}

LIGATURE_CHARS :: "!#$%&*+-./:;<=>?@\\^_|~[](){}'\"`,"

utf8_first :: proc(s: string) -> (rune, bool) {
	for r in s do return r, true
	return ' ', false
}

// Returns width in pixels.
draw_text :: proc(
	list: ^[dynamic]Vertex,
	x, y: f32,
	s: string,
	fg, bg: u32,
	alpha: u8 = 255,
) -> f32 {
	cx := x
	for ch in s {
		w := rune_width(ch)
		if w == 0 do continue
		cwp := f32(fonts.cell_w * w)
		quad(list, cx, y, cx + cwp, y + f32(fonts.cell_h), rgba(bg, alpha))
		cx += cwp
	}
	cx = x
	for ch in s {
		w := rune_width(ch)
		if w == 0 do continue
		glyph_quad(list, ch, 0, cx, y, rgba(fg, alpha))
		cx += f32(fonts.cell_w * w)
	}
	return cx - x
}

frame_begin :: proc(w, h: int) {
	ren.width, ren.height = w, h
	if ren.post != 0 {
		if ren.fbo == 0 do gl.GenFramebuffers(1, &ren.fbo)
		if ren.fbo_tex == 0 || ren.fbo_w != w || ren.fbo_h != h {
			if ren.fbo_tex == 0 do gl.GenTextures(1, &ren.fbo_tex)
			gl.BindTexture(gl.TEXTURE_2D, ren.fbo_tex)
			gl.TexImage2D(
				gl.TEXTURE_2D,
				0,
				gl.RGBA8,
				i32(w),
				i32(h),
				0,
				gl.RGBA,
				gl.UNSIGNED_BYTE,
				nil,
			)
			gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
			gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
			gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
			gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)
			gl.BindFramebuffer(gl.FRAMEBUFFER, ren.fbo)
			gl.FramebufferTexture2D(
				gl.FRAMEBUFFER,
				gl.COLOR_ATTACHMENT0,
				gl.TEXTURE_2D,
				ren.fbo_tex,
				0,
			)
			ren.fbo_w, ren.fbo_h = w, h
		}
		gl.BindFramebuffer(gl.FRAMEBUFFER, ren.fbo)
	} else {
		gl.BindFramebuffer(gl.FRAMEBUFFER, 0)
	}
	gl.Viewport(0, 0, i32(w), i32(h))
	gl.Disable(gl.SCISSOR_TEST)
	bg := rgba(cfg.bg)
	a := cfg.opacity
	gl.ClearColor(f32(bg[0]) / 255 * a, f32(bg[1]) / 255 * a, f32(bg[2]) / 255 * a, a)
	gl.Clear(gl.COLOR_BUFFER_BIT)
	gl.UseProgram(ren.prog)
	gl.Uniform2f(ren.u_screen, f32(w), f32(h))
	set_offset(0)
	gl.BindVertexArray(ren.vao)
	gl.BindBuffer(gl.ARRAY_BUFFER, ren.vbo)
	gl.ActiveTexture(gl.TEXTURE0)
	gl.Enable(gl.SCISSOR_TEST)
}

set_offset :: proc(ox: f32) {
	ren.ox = ox
	gl.Uniform2f(ren.u_offset, ox, 0)
}

Post_Uniforms :: struct {
	time, dt:      f32,
	cursor, prev:  [4]f32, // x, y(top, from bottom), w, h
	cursor_color:  u32,
	cursor_change: f32,
	mouse:         [2]f32,
	bell, cmd_start, cmd_end: f32, // of the focused pane, on the clock of `time`
	cmd_running:   bool,
	cmd_status:    int,
}

// Run the custom shader over the offscreen frame into the window.
frame_post :: proc(u: Post_Uniforms) {
	if ren.post == 0 do return
	gl.BindFramebuffer(gl.FRAMEBUFFER, 0)
	gl.Disable(gl.SCISSOR_TEST)
	gl.Disable(gl.BLEND)
	gl.Viewport(0, 0, i32(ren.width), i32(ren.height))
	p := ren.post
	gl.UseProgram(p)
	gl.ActiveTexture(gl.TEXTURE0)
	gl.BindTexture(gl.TEXTURE_2D, ren.fbo_tex)
	gl.Uniform1i(gl.GetUniformLocation(p, "iChannel0"), 0)
	gl.Uniform3f(gl.GetUniformLocation(p, "iResolution"), f32(ren.width), f32(ren.height), 1)
	gl.Uniform1f(gl.GetUniformLocation(p, "iTime"), u.time)
	gl.Uniform1f(gl.GetUniformLocation(p, "iTimeDelta"), u.dt)
	gl.Uniform1i(gl.GetUniformLocation(p, "iFrame"), ren.frame)
	gl.Uniform4f(
		gl.GetUniformLocation(p, "iMouse"),
		u.mouse[0],
		f32(ren.height) - u.mouse[1],
		0,
		0,
	)
	gl.Uniform4f(
		gl.GetUniformLocation(p, "iCurrentCursor"),
		u.cursor[0],
		u.cursor[1],
		u.cursor[2],
		u.cursor[3],
	)
	gl.Uniform4f(
		gl.GetUniformLocation(p, "iPreviousCursor"),
		u.prev[0],
		u.prev[1],
		u.prev[2],
		u.prev[3],
	)
	cc := rgba(u.cursor_color)
	gl.Uniform4f(
		gl.GetUniformLocation(p, "iCurrentCursorColor"),
		f32(cc[0]) / 255,
		f32(cc[1]) / 255,
		f32(cc[2]) / 255,
		1,
	)
	gl.Uniform4f(
		gl.GetUniformLocation(p, "iPreviousCursorColor"),
		f32(cc[0]) / 255,
		f32(cc[1]) / 255,
		f32(cc[2]) / 255,
		1,
	)
	gl.Uniform1f(gl.GetUniformLocation(p, "iTimeCursorChange"), u.cursor_change)
	gl.Uniform1f(gl.GetUniformLocation(p, "iTimeBell"), u.bell)
	gl.Uniform1f(gl.GetUniformLocation(p, "iTimeCommandStart"), u.cmd_start)
	gl.Uniform1f(gl.GetUniformLocation(p, "iTimeCommandEnd"), u.cmd_end)
	gl.Uniform1i(gl.GetUniformLocation(p, "iCommandRunning"), i32(u.cmd_running))
	gl.Uniform1i(gl.GetUniformLocation(p, "iCommandStatus"), i32(u.cmd_status))
	gl.BindVertexArray(ren.vao)
	gl.DrawArrays(gl.TRIANGLES, 0, 3)
	gl.Enable(gl.BLEND)
	ren.frame += 1
}

// ---------- built-in shaders (shadertoy/ghostty format) ----------

Builtin_Shader :: struct {
	name, src: string,
}

BUILTIN_SHADERS := [?]Builtin_Shader {
	{
		"crt",
		`
void mainImage(out vec4 fragColor, in vec2 fragCoord) {
	vec2 uv = fragCoord / iResolution.xy;
	vec2 c = uv - 0.5;
	uv = 0.5 + c * (1.0 + 0.04 * dot(c, c) * 4.0);
	if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) { fragColor = vec4(0.0, 0.0, 0.0, 1.0); return; }
	float ab = 0.0012;
	vec3 col = vec3(texture(iChannel0, uv + vec2(ab, 0.0)).r, texture(iChannel0, uv).g, texture(iChannel0, uv - vec2(ab, 0.0)).b);
	float scan = 0.88 + 0.12 * sin(fragCoord.y * 3.14159 + iTime * 6.0);
	float vig = smoothstep(0.85, 0.25, length(c));
	float flicker = 0.985 + 0.015 * sin(iTime * 50.0);
	fragColor = vec4(col * scan * vig * flicker, texture(iChannel0, uv).a);
}`,
	},
	{
		"aurora",
		`
float h(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float n(vec2 p) { vec2 i = floor(p), f = fract(p); f = f * f * (3.0 - 2.0 * f);
	return mix(mix(h(i), h(i + vec2(1, 0)), f.x), mix(h(i + vec2(0, 1)), h(i + vec2(1, 1)), f.x), f.y); }
void mainImage(out vec4 fragColor, in vec2 fragCoord) {
	vec2 uv = fragCoord / iResolution.xy;
	vec4 term = texture(iChannel0, uv);
	vec4 bg = texture(iChannel0, vec2(0.999, 0.001));
	float t = iTime * 0.08;
	float band = n(vec2(uv.x * 3.0 + t, uv.y * 1.5 - t)) + 0.5 * n(vec2(uv.x * 7.0 - t * 2.0, uv.y * 3.0));
	vec3 aur = mix(vec3(0.1, 0.9, 0.6), vec3(0.5, 0.3, 1.0), uv.x + 0.3 * sin(t * 3.0));
	aur *= smoothstep(0.6, 1.3, band) * (0.25 + 0.35 * uv.y);
	float isbg = 1.0 - smoothstep(0.02, 0.12, distance(term.rgb, bg.rgb));
	fragColor = vec4(term.rgb + aur * isbg, term.a);
}`,
	},
	{
		"cursor-glow",
		`
void mainImage(out vec4 fragColor, in vec2 fragCoord) {
	vec2 uv = fragCoord / iResolution.xy;
	vec4 term = texture(iChannel0, uv);
	vec2 cc = iCurrentCursor.xy + vec2(iCurrentCursor.z, -iCurrentCursor.w) * 0.5;
	float d = length(fragCoord - cc);
	float since = iTime - iTimeCursorChange;
	float pulse = 1.0 + 0.6 * exp(-since * 6.0);
	float glow = exp(-d / (iCurrentCursor.w * 1.6 * pulse)) * 0.35;
	fragColor = vec4(term.rgb + iCurrentCursorColor.rgb * glow, term.a);
}`,
	},
	{
		"signals",
		`
// Shakes on the bell; the edge lights up red after a failed command, green after one that took 3 seconds or more.
void mainImage(out vec4 fragColor, in vec2 fragCoord) {
	float bell = exp(-max(iTime - iTimeBell, 0.0) * 8.0);
	vec2 shake = vec2(sin(iTime * 95.0), cos(iTime * 80.0)) * bell * 6.0;
	vec4 term = texture(iChannel0, clamp((fragCoord + shake) / iResolution.xy, 0.0, 1.0));
	float edge = min(min(fragCoord.x, iResolution.x - fragCoord.x), min(fragCoord.y, iResolution.y - fragCoord.y));
	float light = exp(-max(iTime - iTimeCommandEnd, 0.0) * 3.0) * exp(-edge / 28.0) * 0.8;
	bool failed = iCommandStatus != 0;
	if (iCommandRunning != 0 || (!failed && iTimeCommandEnd - iTimeCommandStart < 3.0)) light = 0.0;
	fragColor = vec4(mix(term.rgb, failed ? vec3(1.0, 0.3, 0.35) : vec3(0.35, 0.95, 0.55), light), max(term.a, light));
}`,
	},
}

// font-family may be a comma-separated list: the first family that is really installed wins
// (the last entry, or "monospace", is accepted as whatever fontconfig substitutes).
find_family_list :: proc(list: string, bold, italic: bool, mono := true) -> string {
	names := strings.split(list, ",", context.temp_allocator)
	for name, i in names {
		n := strings.trim_space(name)
		if n == "" do continue
		last := i == len(names) - 1 || n == "monospace" || n == "sans-serif"
		if p := find_font(n, bold, italic, 0, !last, mono); p != "" do return p
	}
	return find_font("monospace" if mono else "sans-serif", bold, italic, 0, false, mono)
}

// Shaders are written for GL 3.3 core; on OpenGL ES 3.0 only the header differs.
glsl :: proc(src: string) -> string {
	if !ren.gles do return src
	s, _ := strings.replace(
		src,
		"#version 330 core",
		"#version 300 es\nprecision highp float;\nprecision highp int;",
		1,
		context.temp_allocator,
	)
	return s
}

// Rounded rectangle from plain quads + four antialiased quarter discs (mode 3).
// top_only: square bottom corners (tabs that join the content below).
rounded_rect :: proc(
	list: ^[dynamic]Vertex,
	x0, y0, x1, y1, radius: f32,
	col: [4]u8,
	top_only := false,
) {
	r := min(radius, (x1 - x0) / 2, (y1 - y0) / 2)
	if r <= 0.5 {quad(list, x0, y0, x1, y1, col); return}
	rb := f32(0) if top_only else r
	quad(list, x0 + r, y0, x1 - r, y1, col) // center column
	quad(list, x0, y0 + r, x0 + r, y1 - rb, col) // left strip
	quad(list, x1 - r, y0 + r, x1, y1 - rb, col) // right strip
	quad(list, x0, y0, x0 + r, y0 + r, col, 3, -1, -1, 0, 0)
	quad(list, x1 - r, y0, x1, y0 + r, col, 3, 0, -1, 1, 0)
	if !top_only {
		quad(list, x0, y1 - r, x0 + r, y1, col, 3, -1, 0, 0, 1)
		quad(list, x1 - r, y1 - r, x1, y1, col, 3, 0, 0, 1, 1)
	}
}

// Text without a background box (for translucent UI). Returns width in pixels.
draw_label :: proc(list: ^[dynamic]Vertex, x, y: f32, s: string, fg: [4]u8) -> f32 {
	cx := x
	for ch in s {
		w := rune_width(ch)
		if w == 0 do continue
		glyph_quad(list, ch, 0, cx, y, fg)
		cx += f32(fonts.cell_w * w)
	}
	return cx - x
}

// ---------- proportional UI text (tab bar) ----------

ui_glyph :: proc(r: rune) -> (Glyph, bool) {
	if fonts.ui_face >= 0 && kf_has(fonts.faces[fonts.ui_face], u32(r)) != 0 {
		return get_glyph(fonts.ui_face, kf_glyph_index(fonts.faces[fonts.ui_face], u32(r))), true
	}
	f := face_for(r, 0)
	if f < 0 do f = 0
	return get_glyph(f, kf_glyph_index(fonts.faces[f], u32(r))), false
}

ui_advance :: proc(r: rune) -> f32 {
	g, _ := ui_glyph(r)
	if g.adv > 0 do return g.adv
	return f32(fonts.cell_w * max(rune_width(r), 1))
}

ui_text_width :: proc(s: string) -> f32 {
	w: f32
	for r in s do w += ui_advance(r)
	return w
}

// Fit s into max_w pixels, ending with "…" when cut.
ui_truncate :: proc(s: string, max_w: f32) -> string {
	if ui_text_width(s) <= max_w do return s
	ell := ui_advance('…')
	w: f32
	for r, i in s {
		a := ui_advance(r)
		if w + a + ell > max_w do return fmt.tprintf("%s…", s[:i])
		w += a
	}
	return s
}

// Glyph from a given face, falling back like UI text when the face lacks the character.
face_glyph :: proc(face: int, r: rune) -> Glyph {
	if face >= 0 && kf_has(fonts.faces[face], u32(r)) != 0 do return get_glyph(face, kf_glyph_index(fonts.faces[face], u32(r)))
	g, _ := ui_glyph(r)
	return g
}

// Opened on first use, so agents that are never started cost nothing at launch.
open_greet_face :: proc() {
	if fonts.greet_face != 0 do return
	fonts.greet_face = -1
	path := find_font("serif", false, false, u32('お'), mono = false)
	if path == "" do return
	defer delete(path)
	f := kf_open(strings.clone_to_cstring(path, context.temp_allocator), c.int(f32(fonts.px) * 1.9 + 0.5))
	if f == nil do return
	append(&fonts.faces, f)
	append(&fonts.paths, "")
	fonts.greet_face = len(fonts.faces) - 1
	adv, asc, desc, h: c.int
	kf_metrics(f, &adv, &asc, &desc, &h)
	fonts.greet_ascent, fonts.greet_h = int(asc), int(h)
}

face_text_width :: proc(face: int, s: string) -> f32 {
	w: f32
	for r in s do w += face_glyph(face, r).adv
	return w
}

// Draw UI text with y = top of the line box (ui_h tall). Returns width.
draw_ui_text :: proc(list: ^[dynamic]Vertex, x, y: f32, s: string, fg: [4]u8) -> f32 {
	cx := x
	baseline := y + f32(fonts.ui_ascent)
	for r in s {
		g, _ := ui_glyph(r)
		glyph_at(list, g, cx, baseline, fg)
		cx += g.adv if g.adv > 0 else f32(fonts.cell_w * max(rune_width(r), 1))
	}
	return cx - x
}
