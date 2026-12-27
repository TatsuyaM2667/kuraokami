package kuraokami

import "core:math"
import "core:math/linalg"
import "core:strings"
import sdl "vendor:sdl3"

// A turning 3D brain with signals running through its neurons, at the bottom of the agent panel while
// the agent works: a cloud of particles, or characters like the old spinning ASCII donut. The shape is
// computed once; each frame turns its points on the CPU, so it needs no shader, depth buffer or model file.

Brain_Look :: enum u8 {
	Off,
	Particles,
	Ascii,
}

BRAIN_DOTS :: 8000
BRAIN_NEURONS :: 96
BRAIN_LINKS :: 3 // to the nearest neighbours
BRAIN_SIGNALS :: 24
BRAIN_HOPS :: 8 // neurons a signal passes
BRAIN_HOP_TIME :: 0.2
BRAIN_REST :: 0.8 // its trail fades
BRAIN_STEPS :: 6 // points of a trail per hop
BRAIN_FRAME_MS :: 33
BRAIN_TURN :: 0.6 // radians per second
BRAIN_TILT :: 0.2
BRAIN_RAMP :: ".,:;=+*#%@" // faint to dense
BRAIN_ASCII_SCALE :: 0.5 // of the terminal's characters

Vec3 :: [3]f32

Brain_Dot :: struct {
	p, n, base: Vec3, // base: normal without the folds
	fold:       f32, // 0 in a furrow, 1 on a ridge
}

Brain :: struct {
	ready: bool,
	shown: f32, // 0 hidden .. 1
	clock: f64, // runs only while drawn, never jumps
	last:  f64,
	dots:  [BRAIN_DOTS]Brain_Dot,
	cells: [BRAIN_NEURONS]Vec3,
	links: [BRAIN_NEURONS][BRAIN_LINKS]int,
}

brain: Brain

// ---------- color ----------

Brain_Style :: struct {
	base:   u32,
	sparks: [4]u32, // of the signals, by turns
}

// The company behind the model decides, not the tool: opencode and Antigravity run models of several.
brain_style :: proc(kind: Agent_Kind, provider, model: string) -> Brain_Style {
	Maker :: struct {
		names: string,
		color: u32,
	}
	@(static, rodata) makers := [?]Maker {
		{"claude anthropic", CLAUDE_ORANGE},
		{"gemini gemma google", GEMINI_BLUE},
		{"gpt codex openai", 0x8F7CFF},
		{"grok xai", 0xB4C0D0},
		{"deepseek", 0x22B8F0},
		{"qwen alibaba", 0xC05CFF},
		{"mistral devstral codestral", 0xFFB000},
		{"kimi moonshot", 0x2DD4BF},
		{"glm zai zhipu", 0x4ADE80},
		{"minimax", 0xF0437C},
	}
	color := u32(0)
	search: for s in ([?]string{model, provider}) {
		low := strings.to_lower(s, context.temp_allocator)
		for m in makers {
			names := m.names
			for n in strings.split_iterator(&names, " ") do if strings.contains(low, n) {color = m.color; break search}
		}
	}
	if color == 0 {
		#partial switch kind {
		case .Claude: color = CLAUDE_ORANGE
		case .Codex: color = 0x8F7CFF
		case .Gemini, .Antigravity: color = GEMINI_BLUE
		case: color = OPENCODE_PEACH
		}
	}
	if color == GEMINI_BLUE do return {color, {0x8AB8FF, 0x4BE38C, 0xFFD54A, 0xFF7A6B}} // Google's four
	s := mix(color, 0xFFFFFF, 0.65)
	return {color, {s, s, s, s}}
}

// ---------- shape ----------

// Smooth noise around 0.
@(private = "file")
noise :: proc(p: Vec3, seed: int) -> f32 {
	f := linalg.floor(p)
	t := p - f
	t = t * t * (3 - 2 * t)
	v := f32(0)
	for k in 0 ..< 8 {
		o := [3]int{k & 1, k >> 1 & 1, k >> 2}
		w := f32(1)
		for a in 0 ..< 3 do w *= t[a] if o[a] == 1 else 1 - t[a]
		v += w * hash01(int(f.x) + o.x + (int(f.y) + o.y) * 57 + (int(f.z) + o.z) * 3251, seed)
	}
	return v - 0.5
}

@(private = "file")
smooth :: proc(a, b, x: f32) -> f32 {
	t := clamp((x - a) / (b - a), 0, 1)
	return t * t * (3 - 2 * t)
}

// Distance from the center to the surface in direction d, without and with folds.
// x: right, y: up, z: forehead. The outermost of a few ellipsoids; where two meet there is a furrow.
brain_radius :: proc(d: Vec3) -> (base, r, fold: f32) {
	Part :: struct {
		c, r: Vec3,
	}
	parts := [6]Part {
		{{0.25, 0.10, 0}, {0.50, 0.62, 0.98}}, // hemispheres
		{{-0.25, 0.10, 0}, {0.50, 0.62, 0.98}},
		{{0.40, -0.25, 0.16}, {0.30, 0.28, 0.58}}, // temporal lobes
		{{-0.40, -0.25, 0.16}, {0.30, 0.28, 0.58}},
		{{0, -0.40, -0.56}, {0.54, 0.27, 0.36}}, // cerebellum
		{{0, -0.62, -0.22}, {0.13, 0.42, 0.15}}, // stem
	}
	second, which := f32(0), 0
	for q, i in parts {
		dr, cr := d / q.r, q.c / q.r
		a, b, c := linalg.dot(dr, dr), linalg.dot(dr, cr), linalg.dot(cr, cr) - 1
		disc := b * b - a * c
		if disc < 0 do continue
		t := (b + math.sqrt(disc)) / a
		if t > base do second, base, which = base, t, i
		else if t > second do second = t
	}
	p := d * base
	depth := f32(0.09)
	switch which {
	case 4: fold, depth = smooth(0, 0.7, abs(math.sin(p.y * 24 + 2 * noise(p * 3, 9)))), 0.03
	case 5: fold = 1
	case:
		q := Vec3{abs(p.x), p.y, p.z} * 4.4
		if p.x < 0 do q += 17 // the two sides differ
		q += Vec3{noise(q * 0.7, 1), noise(q * 0.7, 2), noise(q * 0.7, 3)} * 1.6
		fold = smooth(0.02, 0.13, abs(noise(q, 4)))
	}
	fold *= smooth(0.01, 0.1, base - second)
	return base, base * (1 - depth * (1 - fold)), fold
}

// Point i of n spread evenly over a sphere (golden angle).
@(private = "file")
spread :: proc(i, n: int, nudge: f32) -> Vec3 {
	y := 1 - 2 * (f32(i) + 0.5) / f32(n)
	s := math.sqrt(1 - y * y)
	a := f32(math.mod(f64(i) * 2.39996323, math.TAU)) + (hash01(i, 7) - 0.5) * nudge / max(s, 0.1)
	return linalg.normalize(Vec3{s * math.sin(a), y + (hash01(i, 8) - 0.5) * nudge, s * math.cos(a)})
}

brain_init :: proc() {
	if brain.ready do return
	brain.ready = true
	for &v, i in brain.dots {
		d := spread(i, BRAIN_DOTS, 0.05)
		side := linalg.normalize(linalg.cross(d, Vec3{0, 1, 0} if abs(d.y) < 0.9 else Vec3{1, 0, 0}))
		around := [3]Vec3{d, linalg.normalize(d + side * 0.02), linalg.normalize(d + linalg.cross(d, side) * 0.02)}
		p, q: [3]Vec3 // with folds, without
		for a, k in around {
			base, r, fold := brain_radius(a)
			p[k], q[k] = a * r, a * base
			if k == 0 do v.fold = fold
		}
		outward :: proc(p: [3]Vec3) -> Vec3 {
			n := linalg.normalize0(linalg.cross(p[1] - p[0], p[2] - p[0]))
			return n if linalg.dot(n, p[0]) >= 0 else -n
		}
		v.p, v.n, v.base = p[0], outward(p), outward(q)
	}
	for &c, i in brain.cells {
		d := spread(i, BRAIN_NEURONS, 0.12)
		base, _, _ := brain_radius(d)
		c = d * base * 1.01
	}
	for i in 0 ..< BRAIN_NEURONS {
		best := [BRAIN_LINKS]f32{0 ..< BRAIN_LINKS = 1e9}
		for j in 0 ..< BRAIN_NEURONS do if j != i {
			dist := linalg.length(brain.cells[i] - brain.cells[j])
			at := j
			for k in 0 ..< BRAIN_LINKS do if dist < best[k] {
				best[k], dist = dist, best[k]
				brain.links[i][k], at = at, brain.links[i][k]
			}
		}
	}
}

// ---------- frames ----------

brain_wanted :: proc() -> bool {
	return cfg.agent_brain != .Off && cfg.animation && cp.term != nil && cp.term.agent.shown == .Working && agent_panel_w() > 0
}

// Milliseconds until the next frame, -1 when there is none. Without the keyboard focus it moves only
// when the panel is redrawn anyway (four times a second), so a window in the background costs nothing more.
brain_tick :: proc() -> i32 {
	if app.quick_hidden || !brain_wanted() && brain.shown == 0 do return -1
	return BRAIN_FRAME_MS if sdl.GetKeyboardFocus() == app.window || !brain_wanted() else -1
}

// Advances the clock; returns how much of the panel's height it takes now.
brain_height :: proc(pw, room: f32) -> f32 {
	full := pw * 0.68
	dt := clamp(app.now - brain.last, 0, 0.1)
	brain.last = app.now
	if room < full + 10 * f32(fonts.ui_h) || agent_panel_w() == 0 || !cfg.animation do brain.shown = 0 // the numbers come first
	else do brain.shown = clamp(brain.shown + f32(dt) * (2.5 if brain_wanted() else -2.5), 0, 1)
	if brain.shown == 0 do return 0
	brain.clock += dt
	return math.round(full * smooth(0, 1, brain.shown))
}

// Where signal i is at `clock`: the neurons on its way and how many hops it has made.
brain_signal :: proc(i: int, clock: f64) -> (path: [BRAIN_HOPS + 1]int, hops: f32) {
	period := f64(BRAIN_HOPS * BRAIN_HOP_TIME + BRAIN_REST)
	t := clock + f64(hash01(i, 11)) * period
	lap := int(t / period)
	seed := i + lap * BRAIN_SIGNALS
	at, from := int(hash01(seed, 12) * BRAIN_NEURONS), -1
	path[0] = at
	for k in 1 ..= BRAIN_HOPS {
		pick := int(hash01(seed, 13 + k) * BRAIN_LINKS)
		if brain.links[at][pick] == from do pick = (pick + 1) % BRAIN_LINKS // onwards, not back
		at, from = brain.links[at][pick], at
		path[k] = at
	}
	return path, f32((t - f64(lap) * period) / BRAIN_HOP_TIME)
}

// A point of a signal's trail; the first one of each signal is its head.
Brain_Spark :: struct {
	p:     Vec3,
	v:     f32, // brightness
	color: u32,
	head:  bool,
}

brain_sparks :: proc(clock: f64, st: Brain_Style) -> []Brain_Spark {
	out := make([dynamic]Brain_Spark, 0, BRAIN_SIGNALS * BRAIN_HOPS * BRAIN_STEPS, context.temp_allocator)
	for i in 0 ..< BRAIN_SIGNALS {
		path, hops := brain_signal(i, clock)
		end := 1 - smooth(BRAIN_HOPS, BRAIN_HOPS + BRAIN_REST / BRAIN_HOP_TIME, hops)
		for k in 0 ..< BRAIN_HOPS * BRAIN_STEPS {
			at := min(hops, BRAIN_HOPS) - f32(k) / BRAIN_STEPS
			v := math.exp((at - hops) * 0.8) * end
			if at < 0 || v < 0.03 do break
			hop := min(int(at), BRAIN_HOPS - 1)
			a, b := brain.cells[path[hop]], brain.cells[path[hop + 1]]
			append(&out, Brain_Spark{a + (b - a) * (at - f32(hop)), v, st.sparks[i % len(st.sparks)], k == 0 && hops <= BRAIN_HOPS})
		}
	}
	return out[:]
}

Brain_View :: struct {
	r:    [3]Vec3, // rows of the rotation: screen right, up, towards the viewer
	c:    [2]f32,
	size: f32,
	lamp: Vec3,
}

brain_view :: proc(clock: f64, c: [2]f32, size: f32) -> Brain_View {
	sy, cy := math.sincos(f32(math.mod(clock * BRAIN_TURN, math.TAU)))
	st, ct := math.sincos(f32(BRAIN_TILT))
	r := [3]Vec3{{cy, 0, sy}, {sy * st, ct, -cy * st}, {-sy * ct, st, cy * ct}}
	return {r, c, size, linalg.normalize(r[0] * -0.45 + r[1] * 0.65 + r[2] * 0.6)}
}

@(private = "file")
project :: proc(v: Brain_View, p: Vec3) -> (s: [2]f32, z: f32) {
	z = linalg.dot(v.r[2], p)
	k := v.size / (1 - 0.16 * z)
	return {v.c.x + linalg.dot(v.r[0], p) * k, v.c.y - linalg.dot(v.r[1], p) * k}, z
}

// How much a point outside the surface (neuron, trail) is turned to the viewer.
@(private = "file")
turned :: proc(v: Brain_View, p: Vec3) -> f32 {return linalg.dot(v.r[2], linalg.normalize(p * {1, 1, 0.6}))}

@(private = "file")
dot_light :: proc(v: Brain_View, d: ^Brain_Dot) -> f32 {
	return (0.2 + 0.8 * max(linalg.dot(v.lamp, d.n), 0)) * (0.2 + 0.8 * d.fold)
}

draw_brain :: proc(list: ^[dynamic]Vertex, c: [2]f32, size, shown: f32, st: Brain_Style, look: Brain_Look) {
	brain_init()
	v := brain_view(brain.clock, c, size)
	sparks := brain_sparks(brain.clock, st)
	glow(list, c, size * 1.35, fade(st.base, shown * 0.10))
	if look == .Ascii do draw_brain_ascii(list, v, shown, st, sparks)
	else do draw_brain_particles(list, v, shown, st, sparks)
}

// ---------- particles ----------

// They fly together when the brain appears and apart when it goes.
@(private = "file")
draw_brain_particles :: proc(list: ^[dynamic]Vertex, v: Brain_View, shown: f32, st: Brain_Style, sparks: []Brain_Spark) {
	speck :: proc(list: ^[dynamic]Vertex, p: [2]f32, r: f32, col: [4]u8) {quad(list, p.x - r, p.y - r, p.x + r, p.y + r, col, 3, -1, -1, 1, 1)}
	light := light_bg()
	u := v.size / 100
	low := mix(st.base, 0xFFFFFF, 0.35) if light else mix(cfg.bg, st.base, 0.6)
	high := mix(st.base, 0x000000, 0.35) if light else mix(st.base, 0xFFFFFF, 0.2)
	bright := mix(st.base, 0x000000, 0.6) if light else u32(0xFFFFFF)
	heads := make([dynamic]Brain_Spark, 0, BRAIN_SIGNALS, context.temp_allocator)
	for s in sparks do if s.head && turned(v, s.p) > -0.2 do append(&heads, s)
	t := f32(math.mod(brain.clock, 1000))
	reserve(list, len(list) + BRAIN_DOTS * 4)
	for &d, i in brain.dots {
		facing := linalg.dot(v.r[2], d.base)
		if facing < 0 && i % 4 != 0 do continue // the far side shines through a little
		a := 0.15 + 0.85 * smooth(-0.1, 0.4, facing)
		lum := (0.45 + 0.55 * max(linalg.dot(v.lamp, d.n), 0)) * d.fold
		if lum < 0.04 do continue // furrows stay empty
		p := d.p * (1 + 0.012 * math.sin(t * 2 + f32(i)))
		if shown < 1 {
			g := smooth(0, 1, shown * 1.6 - 0.6 * hash01(i, 21))
			p *= 1 + (1 - g) * (0.4 + 1.6 * hash01(i, 22))
			a *= g
		}
		col, r := mix(low, high, lum), u * (0.8 + 0.75 * lum)
		if facing > 0 do for h in heads { 	// a passing signal lights up the particles around it
			q := h.p - d.p
			if abs(q.x) > 0.142 || abs(q.y) > 0.142 do continue
			near := 1 - linalg.dot(q, q) / 0.02
			if near > 0 {
				col = mix(col, h.color if !light else st.base, near)
				a, r, lum = max(a, near), r + u * 0.5 * near, max(lum, near)
			}
		}
		s, _ := project(v, p)
		speck(list, s, r, fade(col, a * min(0.06 + 1.3 * lum, 1)))
	}
	// The circuit: dotted links and the neurons.
	idle := mix(st.base, bright, 0.45)
	for c, i in brain.cells {
		f := smooth(-0.05, 0.4, turned(v, c)) * shown * shown
		if f <= 0 do continue
		s, _ := project(v, c)
		speck(list, s, u * 1.9, fade(idle, 0.9 * f))
		for to in brain.links[i] do for k in 1 ..< 8 {
			q, _ := project(v, c + (brain.cells[to] - c) * f32(k) / 8)
			speck(list, q, u * 0.8, fade(idle, 0.65 * f))
		}
	}
	for s in sparks {
		f := smooth(-0.05, 0.3, turned(v, s.p)) * shown * shown
		if f <= 0 do continue
		p, _ := project(v, s.p)
		if s.head do glow(list, p, u * 11, fade(s.color if !light else st.base, 0.6 * f), 16)
		speck(list, p, u * (1.1 + 1.7 * s.v), fade(mix(s.color, bright, 0.8 if s.head else 0.2) if !light else bright, (0.3 + 0.7 * s.v) * f))
	}
}

// ---------- characters ----------

Brain_Char :: struct {
	ch:    u8, // 0: empty
	color: u32,
	z:     f32,
}

// The picture as cols x rows characters of cw x ch pixels; v.c is relative to the grid's corner.
brain_ascii :: proc(v: Brain_View, cols, rows: int, cw, ch: f32, st: Brain_Style, sparks: []Brain_Spark) -> []Brain_Char {
	grid := make([]Brain_Char, cols * rows, context.temp_allocator)
	ramp := string(BRAIN_RAMP)
	light := light_bg()
	low := mix(st.base, 0xFFFFFF, 0.25) if light else mix(cfg.bg, st.base, 0.4)
	high := mix(st.base, 0x000000, 0.45) if light else mix(st.base, 0xFFFFFF, 0.15)
	at :: proc(v: Brain_View, p: Vec3, cols, rows: int, cw, ch: f32) -> (int, f32) {
		s, z := project(v, p)
		x, y := int(math.floor(s.x / cw)), int(math.floor(s.y / ch))
		return y * cols + x if x >= 0 && x < cols && y >= 0 && y < rows else -1, z
	}
	for &d in brain.dots {
		if linalg.dot(v.r[2], d.base) < 0 do continue
		i, z := at(v, d.p, cols, rows, cw, ch)
		if i < 0 || grid[i].ch != 0 && grid[i].z >= z do continue // something is in front of it
		lum := clamp(dot_light(v, &d), 0, 1)
		grid[i] = {ramp[min(int(lum * f32(len(ramp))), len(ramp) - 1)], mix(low, high, lum), z}
	}
	// The points are scattered: a character none of them fell on takes its neighbour's.
	for y in 0 ..< rows do for x in 1 ..< cols - 1 {
		i := y * cols + x
		if grid[i].ch == 0 && grid[i - 1].ch != 0 && grid[i + 1].ch != 0 do grid[i] = grid[i - 1]
	}
	top := u32(0x000000) if light else u32(0xFFFFFF)
	for c in brain.cells {
		if turned(v, c) < 0.1 do continue
		if i, z := at(v, c, cols, rows, cw, ch); i >= 0 do grid[i] = {'o', mix(st.base, top, 0.5), z}
	}
	#reverse for s in sparks { 	// heads last
		if turned(v, s.p) < 0.05 || s.v < 0.12 do continue
		if i, z := at(v, s.p, cols, rows, cw, ch); i >= 0 {
			grid[i] = {'@' if s.head else '*' if s.v > 0.5 else '+', mix(st.base, top if s.head || light else s.color, 0.3 + 0.7 * s.v), z}
		}
	}
	return grid
}

@(private = "file")
draw_brain_ascii :: proc(list: ^[dynamic]Vertex, v: Brain_View, shown: f32, st: Brain_Style, sparks: []Brain_Spark) {
	K :: BRAIN_ASCII_SCALE
	cw, ch := f32(fonts.cell_w) * K, f32(fonts.cell_h) * K
	cols, rows := int(v.size * 2.3 / cw), int(v.size * 2.1 / ch)
	corner := v.c - {f32(cols) * cw, f32(rows) * ch} / 2
	in_grid := v
	in_grid.c = v.c - corner
	for c, i in brain_ascii(in_grid, cols, rows, cw, ch, st, sparks) {
		if c.ch == 0 || hash01(i, 23) >= shown do continue // characters come and go one by one
		f := max(face_for(rune(c.ch), 0), 0)
		g := get_glyph(f, glyph_index(f, u32(c.ch)))
		if !g.ok do continue
		x := corner.x + f32(i % cols) * cw + g.left * K
		y := corner.y + f32(i / cols) * ch + (f32(fonts.ascent) - g.top) * K
		quad(list, x, y, x + g.w * K, y + g.h * K, fade(c.color, 1), 1, g.u0, g.v0, g.u1, g.v1)
	}
}
