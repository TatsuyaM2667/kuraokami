package kuraokami

import "core:math"
import "core:math/linalg"
import "core:strings"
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
	for v in brain.dots {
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

	// From every side the picture stays inside its place, in both looks.
	list: [dynamic]Vertex
	defer delete(list)
	st := brain_style(.Claude, "", "")
	for turn in 0 ..< 8 {
		clear(&list)
		brain.clock = f64(turn) * math.TAU / 8 / BRAIN_TURN
		draw_brain(&list, {500, 400}, 100, 1, st, .Particles)
		testing.expect(t, len(list) > 10_000 && len(list) % 3 == 0)
		for v in list do testing.expect(t, abs(v.x - 500) < 140 && abs(v.y - 400) < 140)

		COLS, ROWS :: 40, 20
		grid := brain_ascii(brain_view(brain.clock, {100, 100}, 85), COLS, ROWS, 5, 10, st, brain_sparks(brain.clock, st))
		used := 0
		for y in 0 ..< ROWS {
			first, last := -1, -1
			for x in 0 ..< COLS do if grid[y * COLS + x].ch != 0 {
				used += 1
				last = x
				if first < 0 do first = x
			}
			if y == ROWS / 2 do for x in first ..= last do testing.expect(t, grid[y * COLS + x].ch != 0) // no holes
		}
		testing.expect(t, used > 200 && used < 600)
	}
	free_all(context.temp_allocator)

}

@(test)
test_brain_config :: proc(t: ^testing.T) {
	old := cfg.agent_brain // only this: the tests share cfg and run at the same time
	defer cfg.agent_brain = old
	errs: [dynamic]string
	defer delete(errs)
	for want in ([?]struct {
			v:    string,
			look: Brain_Look,
		}{{"ascii", .Ascii}, {"off", .Off}, {"particles", .Particles}, {"false", .Off}, {"true", .Particles}}) {
		config_apply_text(strings.concatenate({"agent-brain = ", want.v, "\n"}, context.temp_allocator), &errs)
		testing.expect(t, len(errs) == 0 && cfg.agent_brain == want.look)
	}
}
