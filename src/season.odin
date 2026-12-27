package kuraokami

import "core:c/libc"
import "core:math"
import sdl "vendor:sdl3"

// Seasonal ASCII animation: characters drift down (fireflies: up) behind the text, one cell at a time.
// Every particle is a pure function of the time, so there is no state to update, and ten redraws a
// second are enough. It stops after season-effect-seconds, so an idle window still sleeps.

Season :: enum u8 {
	Off,
	Auto,
	Snow,
	Christmas,
	Sakura,
	Fireflies,
	Momiji,
}

SEASON_NAMES := [Season]string {
	.Off       = "off",
	.Auto      = "auto",
	.Snow      = "snow",
	.Christmas = "christmas",
	.Sakura    = "sakura",
	.Fireflies = "fireflies",
	.Momiji    = "momiji",
}

SEASON_STEP_MS :: 100
SEASON_FADE :: 3.0 // seconds

Season_Style :: struct {
	glyphs: string, // shown one after another while falling
	colors: []u32,
	speed:  f32, // cells per second, the slowest; the fastest is twice that
	sway:   f32, // cells
	area:   int, // one particle per this many cells
}

season_style :: proc(s: Season) -> Season_Style {
	@(static, rodata) snow := [?]u32{0xffffff, 0xcfe3ff, 0xa9c4ee}
	@(static, rodata) xmas := [?]u32{0xffffff, 0xcfe3ff, 0xff5c5c, 0x5fd38a, 0xffd166}
	@(static, rodata) pink := [?]u32{0xffb3cf, 0xff85b0, 0xffd3e2}
	@(static, rodata) glow := [?]u32{0xd8f26b, 0xf5f59a, 0xa6e36a}
	@(static, rodata) leaf := [?]u32{0xe8502f, 0xf08a32, 0xf2bf3f, 0xc23b2e}
	#partial switch s {
	case .Snow: return {"", snow[:], 2, 1.5, 32}
	case .Christmas: return {"", xmas[:], 2, 1.5, 32}
	case .Sakura: return {"*,o'", pink[:], 1.8, 4, 32}
	case .Fireflies: return {".*o* .  ", glow[:], 0.5, 3, 60}
	case .Momiji: return {"v>^<", leaf[:], 2, 5, 45}
	}
	return {}
}

// Seasons of the northern hemisphere, as in Japan. month: 1-12.
season_of :: proc(month, day: int) -> Season {
	switch month {
	case 3 ..= 5: return .Sakura
	case 6 ..= 8: return .Fireflies
	case 9 ..= 11: return .Momiji
	case 12: return .Christmas if day <= 25 else .Snow
	}
	return .Snow
}

season_now :: proc() -> Season {
	if cfg.season != .Auto do return cfg.season
	now := libc.time(nil)
	tm := libc.localtime(&now)
	return season_of(int(tm.tm_mon) + 1, int(tm.tm_mday)) if tm != nil else .Off
}

season_playing :: proc() -> bool {
	if cfg.season == .Off || !cfg.animation || app.quick_hidden do return false
	return cfg.season_seconds == 0 || app.now - app.season_start < cfg.season_seconds
}

// Milliseconds until the next step, -1 when nothing moves.
season_tick :: proc() -> i32 {
	if !season_playing() do return -1
	if cfg.season_seconds == 0 && sdl.GetKeyboardFocus() != app.window do return -1 // endless: only while in use
	return SEASON_STEP_MS
}

// Repeatable pseudo-random number, 0 ..< 1.
hash01 :: proc(a, b: int) -> f32 {
	h := (u32(a) * 0x9e3779b1) ~ (u32(b) * 0x85ebca77)
	h = (h ~ (h >> 15)) * 0x2c1b3c6d
	h = (h ~ (h >> 12)) * 0x297a2d39
	return f32((h ~ (h >> 15)) & 0xffff) / 65536
}

Flake :: struct {
	x, y:  int,
	ch:    rune,
	color: u32,
	alpha: f32,
}

// Particle i at `s` seconds in a cols x rows grid. ok is false while it is still above the screen.
season_flake :: proc(kind: Season, st: Season_Style, i: int, s: f64, cols, rows: int) -> (f: Flake, ok: bool) {
	hash :: hash01
	near := hash(i, 1) // 0 far, 1 near: near ones are faster and brighter
	speed := f64(st.speed * (1 + near))
	path := s * speed - f64(hash(i, 2)) * f64(rows)
	if kind == .Fireflies do path += f64(rows) // slow: already all over the place at the start
	if path < 0 do return
	lap := int(path) / rows
	f.y = int(path) % rows
	if kind == .Fireflies do f.y = rows - 1 - f.y
	x := hash(i, 3 + lap) * f32(cols) + math.sin(f32(s) * (0.5 + near * 0.7) + hash(i, 0) * math.TAU) * st.sway
	f.x = int(math.floor(x)) %% cols
	if st.glyphs == "" do f.ch = '.' if near < 0.45 else '+' if near < 0.7 else '*'
	else do f.ch = rune(st.glyphs[(int(s * 2.5) + i) % len(st.glyphs)])
	f.color = st.colors[int(hash(i, 5) * f32(len(st.colors)))]
	f.alpha = 0.45 + 0.5 * near
	return f, true
}

// Into the background layer, so text always stays on top; cells that hold anything are left alone.
draw_season :: proc(s: ^Snap, r: Rect) {
	if !season_playing() || s.cols <= 0 || s.rows <= 0 do return
	kind := season_now()
	st := season_style(kind)
	if st.area == 0 do return
	age := app.now - app.season_start
	fade := f32(1)
	if cfg.season_seconds > 0 do fade = f32(clamp((cfg.season_seconds - age) / SEASON_FADE, 0, 1))
	light := light_bg()
	for i in 0 ..< min(s.cols * s.rows / st.area, 400) {
		f, ok := season_flake(kind, st, i, age, s.cols, s.rows)
		if !ok || f.ch == ' ' || (f.y == s.cy && f.x == s.cx) do continue
		line := s.lines[f.y - s.y0]
		if f.x < len(line) {
			c := line[f.x]
			if c.ch > ' ' || c.wide == 2 || snap_resolve(s, c.bg) != s.bg do continue
		}
		col := mix(f.color, 0x000000, 0.4) if light else f.color
		y := f32(r.y) + (f32(f.y) + s.frac) * f32(fonts.cell_h)
		glyph_quad(&ren.bg, f.ch, 0, f32(r.x + f.x * fonts.cell_w), y, rgba(col, u8(255 * f.alpha * fade)))
	}
}
