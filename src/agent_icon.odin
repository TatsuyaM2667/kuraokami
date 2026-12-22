package kuraokami

import "core:math"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

// Small icons for AI agents in the tab bar and the collapsed sidebar rail. They are drawn from simple
// shapes in each tool's colors (no bitmap logos are shipped), plus a state badge: working agents get a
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

// Draw the icon of an agent centered at c with radius r. a is the opacity (0..1).
draw_agent_mark :: proc(list: ^[dynamic]Vertex, kind: Agent_Kind, initial: rune, c: [2]f32, r: f32, a: f32) {
	col :: proc(rgb: u32, a: f32) -> [4]u8 {return rgba(rgb, u8(clamp(a, 0, 1) * 255))}
	switch kind {
	case .Claude:
		draw_claude_burst(list, c, r, 0, a)
	case .Gemini:
		// A four-pointed sparkle.
		w := r * 0.26
		for k in 0 ..< 4 {
			tip := polar(c, r, f32(k) * 90 - 90)
			tri(list, c, tip, polar(c, w, f32(k) * 90 - 45), col(0x5B8DEF, a))
			tri(list, c, tip, polar(c, w, f32(k) * 90 - 135), col(0x5B8DEF, a))
		}
	case .Codex:
		// A hexagon ring.
		for k in 0 ..< 6 {
			seg(list, polar(c, r * 0.86, f32(k) * 60 - 90), polar(c, r * 0.86, f32(k + 1) * 60 - 90), r * 0.22, col(cfg.fg, a))
			disc(list, polar(c, r * 0.86, f32(k) * 60 - 90), r * 0.11, col(cfg.fg, a)) // round the corners
		}
	case .Opencode:
		draw_opencode_frame(list, c, r, 1, a)
	case .Antigravity:
		draw_antigravity_arch(list, c, r, 1, a)
	case .Other:
		disc(list, c, r, col(cfg.fg, a * 0.18))
		buf, n := utf8.encode_rune(initial)
		s := string(buf[:n])
		draw_ui_text(list, c.x - ui_text_width(s) / 2, c.y - f32(fonts.ui_h) / 2, s, col(cfg.fg, a))
	}
}

CLAUDE_ORANGE :: 0xD97757

// A burst of rays, alternating long and short, turned by rot degrees.
draw_claude_burst :: proc(list: ^[dynamic]Vertex, c: [2]f32, r, rot, a: f32) {
	for k in 0 ..< 12 {
		outer := r if k % 2 == 0 else r * 0.72
		deg := f32(k) * 30 - 90 + rot
		seg(list, polar(c, r * 0.22, deg), polar(c, outer, deg), r * 0.2, rgba(CLAUDE_ORANGE, u8(clamp(a, 0, 1) * 255)))
	}
}

OPENCODE_PEACH :: 0xFAB283

// A tall square-cornered frame with its lower half filled. g (0..1) draws it: the outline in one stroke
// from the upper left, then the fill rises.
draw_opencode_frame :: proc(list: ^[dynamic]Vertex, c: [2]f32, r, g, a: f32) {
	w := max(r * 0.36, 1)
	x0, y0, x1, y1 := c.x - r * 0.8, c.y - r, c.x + r * 0.8, c.y + r
	ink := rgba(cfg.fg, u8(clamp(a, 0, 1) * 255))
	part :: proc(g: f32, k: int) -> f32 {return clamp(g * 5 - f32(k), 0, 1)} // four sides, then the fill
	// The sides meet without overlapping, so a fading frame has no darker corners.
	if p := part(g, 0); p > 0 do quad(list, x0, y0, x0 + (x1 - x0) * p, y0 + w, ink)
	if p := part(g, 1); p > 0 do quad(list, x1 - w, y0 + w, x1, y0 + w + (y1 - y0 - w) * p, ink)
	if p := part(g, 2); p > 0 do quad(list, x1 - w - (x1 - w - x0) * p, y1 - w, x1 - w, y1, ink)
	if p := part(g, 3); p > 0 do quad(list, x0, y1 - w - (y1 - y0 - 2 * w) * p, x0 + w, y1 - w, ink)
	if p := part(g, 4); p > 0 do quad(list, x0 + w, y1 - w - (y1 - w - c.y) * p, x1 - w, y1 - w, rgba(OPENCODE_PEACH, u8(clamp(a, 0, 1) * 200)))
}

ANTIGRAVITY_BLUE :: 0x4285F4

// Blue -> green -> yellow -> red, t in 0..1.
antigravity_color :: proc(t: f32) -> u32 {
	stops := [4]u32{ANTIGRAVITY_BLUE, 0x34A853, 0xFBBC04, 0xEA4335}
	x := clamp(t, 0, 1) * 3
	i := min(int(x), 2)
	return mix(stops[i], stops[i + 1], x - f32(i))
}

// A rainbow arch. g (0..1) draws it: both legs grow from the feet and meet at the top.
draw_antigravity_arch :: proc(list: ^[dynamic]Vertex, c: [2]f32, r, g, a: f32) {
	if g <= 0 do return
	N :: 16 // pieces per leg
	at :: proc(c: [2]f32, r, u: f32) -> (inner, outer: [2]f32) { 	// u: -1 left foot, 0 top, 1 right foot
		p := c + {u * r * 0.8, r * (1.55 * u * u - 0.72)}
		t := [2]f32{0.8, 3.1 * u} // tangent
		n := [2]f32{t.y, -t.x} / math.sqrt(t.x * t.x + t.y * t.y) * (r * (0.2 - 0.05 * abs(u)))
		return p - n, p + n
	}
	for side in ([2]f32{-1, 1}) {
		for k in 0 ..< N {
			u0 := side * (1 - g * f32(k) / N)
			u1 := side * (1 - g * f32(k + 1) / N)
			i0, o0 := at(c, r, u0)
			i1, o1 := at(c, r, u1)
			// Pieces share their edge: no seams or double-blended joints while it fades.
			ca := rgba(antigravity_color((u0 + 1) / 2), u8(clamp(a, 0, 1) * 255))
			cb := rgba(antigravity_color((u1 + 1) / 2), u8(clamp(a, 0, 1) * 255))
			append(list, Vertex{i0.x, i0.y, 0, 0, ca, 0}, Vertex{o0.x, o0.y, 0, 0, ca, 0}, Vertex{o1.x, o1.y, 0, 0, cb, 0})
			append(list, Vertex{i0.x, i0.y, 0, 0, ca, 0}, Vertex{o1.x, o1.y, 0, 0, cb, 0}, Vertex{i1.x, i1.y, 0, 0, cb, 0})
		}
	}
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
