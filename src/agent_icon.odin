package kuraokami

import "core:image/png"
import "core:math"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

// The logos of the AI agents (assets/logos), used in the tab bar, the collapsed sidebar rail and the
// launch animations, plus a state badge: working agents get a
// dot that circles the icon, two steps a second (agent_tick schedules the redraws).

Agent_Kind :: enum u8 {Other, Claude, Gemini, Codex, Opencode, Antigravity}

agent_kind :: proc(name: string) -> (Agent_Kind, rune) {
	initial, _ := utf8.decode_rune_in_string(name)
	initial = unicode.to_upper(initial)
	switch strings.to_lower(name, context.temp_allocator) {
	case "claude":
		return .Claude, initial
	case "gemini":
		return .Gemini, initial
	case "codex":
		return .Codex, initial
	case "opencode":
		return .Opencode, initial
	case "agy", "antigravity":
		return .Antigravity, 'A'
	}
	return .Other, initial
}

tri :: proc(list: ^[dynamic]Vertex, a, b, c: [2]f32, col: [4]u8) {
	append(list, Vertex{a.x, a.y, 0, 0, col, 0}, Vertex{b.x, b.y, 0, 0, col, 0}, Vertex{c.x, c.y, 0, 0, col, 0})
}

// A line of width w from a to b.
seg :: proc(list: ^[dynamic]Vertex, a, b: [2]f32, w: f32, col: [4]u8) {
	d := b - a
	l := math.sqrt(d.x * d.x + d.y * d.y)
	if l <= 0 do return
	n := [2]f32{-d.y, d.x} / l * (w / 2)
	tri(list, a + n, b + n, b - n, col)
	tri(list, a + n, b - n, a - n, col)
}

polar :: proc(c: [2]f32, r, deg: f32) -> [2]f32 {
	a := deg * math.PI / 180
	return c + {r * math.cos(a), r * math.sin(a)}
}

disc :: proc(list: ^[dynamic]Vertex, c: [2]f32, r: f32, col: [4]u8) {
	rounded_rect(list, c.x - r, c.y - r, c.x + r, c.y + r, r, col)
}

// 192 x 192 each. opencode's is white: it takes the foreground color, like its own site does.
LOGO_PNG := #partial [Agent_Kind][]u8 {
	.Claude      = #load("../assets/logos/claude.png"),
	.Gemini      = #load("../assets/logos/gemini.png"),
	.Codex       = #load("../assets/logos/codex.png"),
	.Opencode    = #load("../assets/logos/opencode.png"),
	.Antigravity = #load("../assets/logos/antigravity.png"),
}

// Box-filter src (sw x sh RGBA) down to n x n. Colors are weighted by alpha, and transparent pixels take
// the average color, so neither shrinking nor the GPU's filtering darkens the edges.
logo_shrink :: proc(src: []u8, sw, sh, n: int) -> []u8 {
	out := make([]u8, n * n * 4, context.temp_allocator)
	total: [4]int
	for y in 0 ..< n do for x in 0 ..< n {
		sum: [4]int // premultiplied rgb, alpha
		cnt := 0
		for sy in y * sh / n ..< max((y + 1) * sh / n, y * sh / n + 1) do for sx in x * sw / n ..< max((x + 1) * sw / n, x * sw / n + 1) {
			p := src[(sy * sw + sx) * 4:]
			a := int(p[3])
			sum += {int(p[0]) * a, int(p[1]) * a, int(p[2]) * a, a}
			cnt += 1
		}
		total += sum
		o := out[(y * n + x) * 4:]
		if sum[3] > 0 do for k in 0 ..< 3 do o[k] = u8(sum[k] / sum[3])
		o[3] = u8(sum[3] / cnt)
	}
	if total[3] > 0 do for i in 0 ..< n * n do if out[i * 4 + 3] == 0 do for k in 0 ..< 3 do out[i * 4 + k] = u8(total[k] / total[3])
	return out
}

// The logo at n x n pixels, cached in the glyph atlas.
logo_glyph :: proc(kind: Agent_Kind, n: int) -> Glyph {
	key := u64(0xFFFFFF00 | u32(kind)) << 32 | u64(n) // no font face has such an index
	if g, ok := fonts.glyphs[key]; ok do return g
	g: Glyph
	if img, err := png.load_from_bytes(LOGO_PNG[kind], {.alpha_add_if_missing}, context.temp_allocator); err == nil && img.channels == 4 && img.depth == 8 {
		uv, fits := atlas_put(logo_shrink(img.pixels[:], img.width, img.height, n), n, n)
		if !fits do return g
		g = {u0 = uv[0], v0 = uv[1], u1 = uv[2], v1 = uv[3], w = f32(n), h = f32(n), color = kind != .Opencode, ok = true}
	}
	fonts.glyphs[key] = g
	return g
}

// The logo in a box of half-size r around c. rot (degrees) and scale move the finished bitmap, and cut
// {x0, y0, x1, y1} (0..1) shows only that part of it, so an animation needs one bitmap, not one per frame.
draw_logo :: proc(list: ^[dynamic]Vertex, kind: Agent_Kind, c: [2]f32, r, a: f32, rot: f32 = 0, scale: f32 = 1, cut := [4]f32{0, 0, 1, 1}) {
	n := int(2 * r + 0.5)
	if n < 1 || a <= 0 do return
	g := logo_glyph(kind, n)
	if !g.ok do return
	o := c
	if rot == 0 && scale == 1 do o = {math.round(c.x - g.w / 2), math.round(c.y - g.h / 2)} + g.w / 2 // sharp: texels on pixels
	alpha := u8(clamp(a, 0, 1) * 255)
	col := [4]u8{255, 255, 255, alpha} if g.color else rgba(cfg.fg, alpha)
	sn, cs := math.sincos(rot * math.PI / 180)
	v: [4]Vertex
	for &p, i in v {
		fx, fy := cut[0] if i == 0 || i == 3 else cut[2], cut[1] if i < 2 else cut[3]
		d := [2]f32{fx - 0.5, fy - 0.5} * g.w * scale
		p = {o.x + d.x * cs - d.y * sn, o.y + d.x * sn + d.y * cs, g.u0 + (g.u1 - g.u0) * fx, g.v0 + (g.v1 - g.v0) * fy, col, 2 if g.color else 1}
	}
	append(list, v[0], v[1], v[2], v[0], v[2], v[3])
}

// Draw the icon of an agent centered at c with radius r. a is the opacity (0..1).
draw_agent_mark :: proc(list: ^[dynamic]Vertex, kind: Agent_Kind, initial: rune, c: [2]f32, r: f32, a: f32) {
	if kind != .Other {
		draw_logo(list, kind, c, r * 1.1, a)
		return
	}
	col :: proc(rgb: u32, a: f32) -> [4]u8 {return rgba(rgb, u8(clamp(a, 0, 1) * 255))}
	disc(list, c, r, col(cfg.fg, a * 0.18))
	buf, n := utf8.encode_rune(initial)
	s := string(buf[:n])
	draw_ui_text(list, c.x - ui_text_width(s) / 2, c.y - f32(fonts.ui_h) / 2, s, col(cfg.fg, a))
}

CLAUDE_ORANGE :: 0xD97757
OPENCODE_PEACH :: 0xFAB283
CODEX_BLUE :: 0x7A9DFF
GEMINI_BLUE :: 0x3186FF

// Google's blue -> green -> yellow -> red, t in 0..1.
google_color :: proc(t: f32) -> u32 {
	stops := [4]u32{GEMINI_BLUE, 0x08B962, 0xFBBC04, 0xF94543}
	x := clamp(t, 0, 1) * 3
	i := min(int(x), 2)
	return mix(stops[i], stops[i + 1], x - f32(i))
}

// State badge at the icon's lower right, and for a working agent a dot circling the icon.
draw_agent_badge :: proc(list: ^[dynamic]Vertex, state: Agent_State, c: [2]f32, r: f32) {
	sc := agent_color(state)
	if state == .Working {
		phase := f32(int(app.now * 2) % 8) * 45 - 90
		disc(list, polar(c, r * 1.35, phase), r * 0.27, rgba(sc, 255))
		disc(list, polar(c, r * 1.35, phase - 45), r * 0.2, rgba(sc, 110))
		return
	}
	b := c + {r * 0.8, r * 0.8}
	disc(list, b, r * 0.42, rgba(cfg.bg, 230)) // cut-out ring so the badge reads on top of the icon
	disc(list, b, r * 0.3, rgba(sc, 255))
}
