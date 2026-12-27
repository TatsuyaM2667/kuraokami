package kuraokami

import "core:math"
import "core:math/linalg"
import "core:testing"

@(test)
test_brain :: proc(t: ^testing.T) {
	// The maker of the model decides, then the provider, then the tool.
	testing.expect_value(t, brain_style(.Opencode, "openrouter", "anthropic/claude-sonnet").base, u32(CLAUDE_ORANGE))
	testing.expect_value(t, brain_style(.Antigravity, "", "Claude Opus").base, u32(CLAUDE_ORANGE))
	testing.expect_value(t, brain_style(.Opencode, "google", "").base, u32(GEMINI_BLUE))
	testing.expect_value(t, brain_style(.Opencode, "opencode", "big-pickle").base, u32(OPENCODE_PEACH))
	testing.expect(t, brain_style(.Codex, "", "").base != brain_style(.Gemini, "", "").base)

	brain_init()
	for v in brain.verts {
		r := linalg.length(v.p)
		testing.expect(t, r > 0.2 && r < 1.2)
		testing.expect(t, abs(linalg.length(v.n) - 1) < 0.01 && linalg.dot(v.n, v.p) >= 0)
	}
	for &l, i in brain.links do for to, k in l {
		testing.expect(t, to != i && to >= 0 && to < BRAIN_NEURONS)
		for other in l[:k] do testing.expect(t, other != to)
	}
	for i in 0 ..< BRAIN_SIGNALS do for clock in ([?]f64{0, 1.7, 1e5}) {
		path, hops := brain_signal(i, clock)
		testing.expect(t, hops >= 0 && hops <= BRAIN_HOPS + BRAIN_REST / BRAIN_HOP_TIME + 0.01)
		for k in 0 ..< BRAIN_HOPS {
			linked := false
			for to in brain.links[path[k]] do if to == path[k + 1] do linked = true
			testing.expect(t, linked)
		}
	}

	// From every side the picture stays inside its place.
	list: [dynamic]Vertex
	defer delete(list)
	for turn in 0 ..< 8 {
		clear(&list)
		brain.clock = f64(turn) * math.TAU / 8 / BRAIN_TURN
		draw_brain(&list, {500, 400}, 100, 1, brain_style(.Claude, "", ""))
		testing.expect(t, len(list) > 10_000 && len(list) % 3 == 0)
		for v in list do testing.expect(t, abs(v.x - 500) < 140 && abs(v.y - 400) < 140)
	}
}
