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
		// A square frame.
		s := r * 0.78
		p := [4][2]f32{c + {-s, -s}, c + {s, -s}, c + {s, s}, c + {-s, s}}
		for k in 0 ..< 4 {
			seg(list, p[k], p[(k + 1) % 4], r * 0.24, col(cfg.fg, a))
			disc(list, p[k], r * 0.12, col(cfg.fg, a))
		}
	case .Antigravity:
		// An upward chevron.
		seg(list, c + {-r * 0.85, r * 0.65}, c + {0, -r * 0.75}, r * 0.3, col(0x7C8CF8, a))
		seg(list, c + {0, -r * 0.75}, c + {r * 0.85, r * 0.65}, r * 0.3, col(0x7C8CF8, a))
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
