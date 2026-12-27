package kuraokami

import "core:math"
import "core:math/linalg"
import "core:strings"
import sdl "vendor:sdl3"

// A turning 3D brain with signals running through its neurons, at the bottom of the agent panel while
// the agent works. The shape is computed once; each frame turns it on the CPU and draws it back to
// front as plain triangles, so it needs no shader, depth buffer or model file.

BRAIN_SLICES :: 112
BRAIN_STACKS :: 60
BRAIN_NEURONS :: 96
BRAIN_LINKS :: 3 // to the nearest neighbours
BRAIN_SIGNALS :: 24
BRAIN_HOPS :: 8 // neurons a signal passes
BRAIN_HOP_TIME :: 0.2
BRAIN_REST :: 0.8 // its trail fades
BRAIN_FRAME_MS :: 33
BRAIN_TURN :: 0.6 // radians per second
BRAIN_TILT :: 0.3

Vec3 :: [3]f32

Brain_Vert :: struct {
	p, n, base: Vec3, // base: normal without the folds
	fold:       f32, // 0 in a furrow, 1 on a ridge
}

Brain :: struct {
	ready: bool,
	shown: f32, // 0 hidden .. 1
	clock: f64, // runs only while drawn, never jumps
	last:  f64,
	verts: [(BRAIN_STACKS + 1) * BRAIN_SLICES]Brain_Vert,
	cells: [BRAIN_NEURONS]Brain_Vert,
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
		q := Vec3{abs(p.x), p.y, p.z} * 6.2
		if p.x < 0 do q += 17 // the two sides differ
		q += Vec3{noise(q * 0.7, 1), noise(q * 0.7, 2), noise(q * 0.7, 3)} * 1.6
		fold = smooth(0, 0.11, abs(noise(q, 4)))
	}
	fold *= smooth(0, 0.07, base - second)
	return base, base * (1 - depth * (1 - fold)), fold
}

brain_init :: proc() {
	if brain.ready do return
	brain.ready = true
	N :: (BRAIN_STACKS + 1) * BRAIN_SLICES
	plain := make([]Vec3, N, context.temp_allocator)
	for i in 0 ..= BRAIN_STACKS do for j in 0 ..< BRAIN_SLICES {
		lat, lon := math.PI * f32(i) / BRAIN_STACKS, math.TAU * f32(j) / BRAIN_SLICES
		d := Vec3{math.sin(lat) * math.sin(lon), math.cos(lat), math.sin(lat) * math.cos(lon)}
		base, r, fold := brain_radius(d)
		k := i * BRAIN_SLICES + j
		plain[k] = d * base
		brain.verts[k].p, brain.verts[k].fold = d * r, fold
	}
	outward :: proc(u, v, p: Vec3) -> Vec3 {
		n := linalg.normalize0(linalg.cross(u, v))
		if n == 0 do return linalg.normalize0(p)
		return n if linalg.dot(n, p) >= 0 else -n
	}
	for i in 0 ..= BRAIN_STACKS do for j in 0 ..< BRAIN_SLICES {
		k := i * BRAIN_SLICES + j
		l, r := i * BRAIN_SLICES + (j + BRAIN_SLICES - 1) % BRAIN_SLICES, i * BRAIN_SLICES + (j + 1) % BRAIN_SLICES
		u, d := max(i - 1, 0) * BRAIN_SLICES + j, min(i + 1, BRAIN_STACKS) * BRAIN_SLICES + j
		v := &brain.verts[k]
		v.n = outward(brain.verts[r].p - brain.verts[l].p, brain.verts[d].p - brain.verts[u].p, v.p)
		v.base = outward(plain[r] - plain[l], plain[d] - plain[u], plain[k])
	}
	// Neurons: spread evenly (golden angle), then nudged so that no pattern shows.
	for &c, i in brain.cells {
		y := 1 - 2 * (f32(i) + 0.5) / BRAIN_NEURONS
		a := f32(i) * 2.399963 + hash01(i, 7) * 0.5
		s := math.sqrt(1 - y * y)
		d := linalg.normalize(Vec3{s * math.sin(a), y + (hash01(i, 8) - 0.5) * 0.12, s * math.cos(a)})
		base, _, _ := brain_radius(d)
		c.p = d * base * 1.01
		c.base = linalg.normalize(d * {1, 1, 0.6})
	}
	for i in 0 ..< BRAIN_NEURONS {
		best := [BRAIN_LINKS]f32{0 ..< BRAIN_LINKS = 1e9}
		for j in 0 ..< BRAIN_NEURONS do if j != i {
			dist := linalg.length(brain.cells[i].p - brain.cells[j].p)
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
	return cfg.agent_brain && cfg.animation && cp.term != nil && cp.term.agent.shown == .Working && agent_panel_w() > 0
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

// A line with soft edges.
@(private = "file")
soft_seg :: proc(list: ^[dynamic]Vertex, a, b: [2]f32, w: f32, ca, cb: [4]u8) {
	d := b - a
	l := linalg.length(d)
	if l <= 0 do return
	n := [2]f32{-d.y, d.x} / l * w
	ea, eb := [4]u8{ca.r, ca.g, ca.b, 0}, [4]u8{cb.r, cb.g, cb.b, 0}
	for side in ([2]f32{-1, 1}) {
		p, q := a + n * side, b + n * side
		append(list, Vertex{a.x, a.y, 0, 0, ca, 0}, Vertex{b.x, b.y, 0, 0, cb, 0}, Vertex{q.x, q.y, 0, 0, eb, 0})
		append(list, Vertex{a.x, a.y, 0, 0, ca, 0}, Vertex{q.x, q.y, 0, 0, eb, 0}, Vertex{p.x, p.y, 0, 0, ea, 0})
	}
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

draw_brain :: proc(list: ^[dynamic]Vertex, c: [2]f32, size, alpha: f32, st: Brain_Style) {
	brain_init()
	yaw := f32(math.mod(brain.clock * BRAIN_TURN, math.TAU))
	sy, cy := math.sincos(yaw)
	st_, ct := math.sincos(f32(BRAIN_TILT))
	// Rows of the rotation: screen right, up, towards the viewer.
	R := [3]Vec3{{cy, 0, sy}, {sy * st_, ct, -cy * st_}, {-sy * ct, st_, cy * ct}}
	View :: struct {
		r:    [3]Vec3,
		c:    [2]f32,
		size: f32,
	}
	view := View{R, c, size}
	project :: proc(v: View, p: Vec3) -> (s: [2]f32, z: f32) {
		z = linalg.dot(v.r[2], p)
		k := v.size / (1 - 0.16 * z)
		return {v.c.x + linalg.dot(v.r[0], p) * k, v.c.y - linalg.dot(v.r[1], p) * k}, z
	}
	light := light_bg()
	low := mix(st.base, 0x000000, 0.35) if light else mix(cfg.bg, st.base, 0.06)
	high := mix(st.base, 0xFFFFFF, 0.45) if light else mix(cfg.bg, st.base, 0.80)
	glow(list, c, size * 1.35, fade(st.base, alpha * (0.10 if light else 0.14)))

	// Signals light up the links and neurons they have passed.
	Lit :: struct {
		v:     f32,
		color: u32,
	}
	links: [BRAIN_NEURONS][BRAIN_LINKS]Lit
	cells: [BRAIN_NEURONS]Lit
	Head :: struct {
		from, to: int,
		f:        f32,
		color:    u32,
	}
	heads: [BRAIN_SIGNALS]Head
	n_heads := 0
	for i in 0 ..< BRAIN_SIGNALS {
		path, hops := brain_signal(i, brain.clock)
		col := st.sparks[i % len(st.sparks)]
		for k in 0 ..= BRAIN_HOPS {
			ago := hops - f32(k)
			if ago < 0 do break
			v := math.exp(-ago * 0.75) * (1 - smooth(BRAIN_HOPS, BRAIN_HOPS + BRAIN_REST / BRAIN_HOP_TIME, hops))
			if v > cells[path[k]].v do cells[path[k]] = {v, col}
			if k == BRAIN_HOPS do break
			if ago < 1 {
				heads[n_heads] = {path[k], path[k + 1], ago, col}
				n_heads += 1
			} else do for to, l in brain.links[path[k]] do if to == path[k + 1] && v > links[path[k]][l].v do links[path[k]][l] = {v, col}
		}
	}

	// Drawn twice: the far side before the surface, the near side on top of it.
	network :: proc(list: ^[dynamic]Vertex, v: View, near: bool, alpha: f32, st: Brain_Style, links: ^[BRAIN_NEURONS][BRAIN_LINKS]Lit, cells: ^[BRAIN_NEURONS]Lit, heads: []Head) {
		pos: [BRAIN_NEURONS][2]f32
		vis: [BRAIN_NEURONS]f32
		for &n, i in brain.cells {
			pos[i], _ = project(v, n.p)
			facing := linalg.dot(v.r[2], n.base)
			vis[i] = (smooth(-0.05, 0.4, facing) if near else 0.6 * smooth(0.05, -0.4, facing)) * alpha
		}
		idle := mix(st.base, 0xFFFFFF, 0.3)
		u := v.size / 100
		for i in 0 ..< BRAIN_NEURONS do for to, l in brain.links[i] {
			if vis[i] <= 0 && vis[to] <= 0 do continue
			lit := links[i][l]
			col := mix(idle, lit.color, min(lit.v * 2, 1)) if lit.v > 0 else idle
			a := 0.3 + 0.7 * lit.v
			soft_seg(list, pos[i], pos[to], u * (0.9 + 1.5 * lit.v), fade(col, a * vis[i]), fade(col, a * vis[to]))
		}
		for h in heads {
			a := min(vis[h.from], 1) * (1 - h.f) + vis[h.to] * h.f
			if a <= 0 do continue
			p := pos[h.from] + (pos[h.to] - pos[h.from]) * h.f
			soft_seg(list, pos[h.from], p, u * 2.2, fade(h.color, 0.5 * a), fade(h.color, a))
			glow(list, p, u * 11, fade(h.color, 0.6 * a), 16)
			glow(list, p, u * 3.2, fade(0xFFFFFF, a), 8)
		}
		for i in 0 ..< BRAIN_NEURONS {
			if vis[i] <= 0 do continue
			lit := cells[i]
			if lit.v > 0.05 do glow(list, pos[i], u * (4 + 6 * lit.v), fade(lit.color, 0.7 * lit.v * vis[i]), 12)
			glow(list, pos[i], u * (2.2 + 1.4 * lit.v), fade(mix(idle, 0xFFFFFF, 0.3 + 0.7 * lit.v), (0.65 + 0.35 * lit.v) * vis[i]), 8)
		}
	}
	network(list, view, false, alpha, st, &links, &cells, heads[:n_heads])

	// Surface.
	Point :: struct {
		s:   [2]f32,
		z:   f32,
		col: [4]u8,
	}
	pts := make([]Point, len(brain.verts), context.temp_allocator)
	lamp := linalg.normalize(R[0] * -0.45 + R[1] * 0.65 + R[2] * 0.6)
	for &v, i in brain.verts {
		pts[i].s, pts[i].z = project(view, v.p)
		facing := linalg.dot(R[2], v.base)
		lum := (0.2 + 0.8 * max(linalg.dot(lamp, v.n), 0)) * (0.35 + 0.65 * v.fold)
		col := mix(low, high, lum)
		if !light do col = mix(col, st.sparks[0] if st.base != GEMINI_BLUE else 0x8AB8FF, 0.55 * (1 - smooth(0, 0.65, facing)))
		pts[i].col = fade(col, alpha * 0.8 * smooth(-0.02, 0.22, facing))
	}
	// Back to front by counting sort: the lobes cover each other.
	BUCKETS :: 128
	Quad :: struct {
		a, b, c, d: i32,
		next:       i32,
	}
	first: [BUCKETS]i32
	for &f in first do f = -1
	quads := make([dynamic]Quad, 0, len(brain.verts), context.temp_allocator)
	for i in 0 ..< BRAIN_STACKS do for j in 0 ..< BRAIN_SLICES {
		a, b := i32(i * BRAIN_SLICES + j), i32(i * BRAIN_SLICES + (j + 1) % BRAIN_SLICES)
		e, f := b + BRAIN_SLICES, a + BRAIN_SLICES
		u, w := pts[e].s - pts[a].s, pts[f].s - pts[b].s
		if u.x * w.y - u.y * w.x <= 0 do continue // faces away
		if pts[a].col.a | pts[b].col.a | pts[e].col.a | pts[f].col.a == 0 do continue
		z := (pts[a].z + pts[e].z) / 2
		k := clamp(int((z + 1.2) / 2.4 * BUCKETS), 0, BUCKETS - 1)
		append(&quads, Quad{a, b, e, f, first[k]})
		first[k] = i32(len(quads) - 1)
	}
	reserve(list, len(list) + len(quads) * 6)
	for k in first do for q := k; q >= 0; q = quads[q].next {
		for idx in ([6]i32{quads[q].a, quads[q].b, quads[q].c, quads[q].a, quads[q].c, quads[q].d}) {
			p := &pts[idx]
			append(list, Vertex{p.s.x, p.s.y, 0, 0, p.col, 0})
		}
	}
	network(list, view, true, alpha, st, &links, &cells, heads[:n_heads])
}
