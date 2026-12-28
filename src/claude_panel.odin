package kuraokami

// AI agents, dressed up: a launch animation when an AI agent starts in a pane, and a panel on the right for the focused Claude Code pane (model, effort, tokens, context, tasks, edited files, commands, past
// sessions). Everything the panel shows comes from files Claude Code already writes:
//   ~/.claude/projects/<cwd with non-alphanumerics as '-'>/<session>.jsonl   the transcript
//   ~/.claude/settings.json, <cwd>/.claude/settings(.local).json            model / effortLevel
// and, while an answer is being written, from the token counter on its screen.
// Buttons type into the pane like the user would (/model, /effort, /resume ...); nothing else is touched.

import "base:runtime"
import "core:c"
import "core:c/libc"
import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:time"
import "core:unicode/utf8"
import sdl "vendor:sdl3"

// ---------- launch animation ----------

// Seconds from the start. The name starts at SPLASH_NAME and can be read until SPLASH_HELLO.
SPLASH_LEN :: 8.4
SPLASH_WIPE :: 0.6 // the backdrop is there
SPLASH_SLIDE :: 1.7 // the logo makes room for the name
SPLASH_NAME := #partial [Agent_Kind]f32{.Claude = 2.1, .Opencode = 2.5, .Codex = 2.4, .Antigravity = 2.4}
SPLASH_NAME_IN :: 1.1
SPLASH_HELLO :: 6.1 // name out, greeting in

// Phase 0..1 (eased) of a step starting at start and lasting dur.
@(private = "file")
ph :: proc(s, start, dur: f32) -> f32 {return ease_out(f64((s - start) / dur))}

// The same, but it starts slowly too: for movements meant to be watched.
@(private = "file")
io :: proc(s, start, dur: f32) -> f32 {
	t := clamp((s - start) / dur, 0, 1)
	return t * t * (3 - 2 * t)
}

fade :: proc(c: u32, a: f32) -> [4]u8 {return rgba(c, u8(clamp(a, 0, 1) * 255))}

draw_splashes :: proc() {
	if len(app.tabs) == 0 do return
	for_visible(proc(n: ^Node, _: rawptr) {
		if o := front_float(); o != nil && !contains_leaf(o.root, n) do return // drawn last, it would cover it
		if n.splash > 0 && app.now - n.splash < SPLASH_LEN do draw_splash(n)
	}, nil)
}

// A disc that fades from col at the center to transparent at the rim.
glow :: proc(list: ^[dynamic]Vertex, c: [2]f32, r: f32, col: [4]u8, sides := 48) {
	rim := [4]u8{col.r, col.g, col.b, 0}
	step := 360 / f32(sides)
	for k in 0 ..< sides {
		a, b := polar(c, r, f32(k) * step), polar(c, r, f32(k + 1) * step)
		append(list, Vertex{c.x, c.y, 0, 0, col, 0}, Vertex{a.x, a.y, 0, 0, rim, 0}, Vertex{b.x, b.y, 0, 0, rim, 0})
	}
}

SPLASH_KINDS :: bit_set[Agent_Kind]{.Claude, .Opencode, .Antigravity, .Codex}

// The logo's entrance and rest at time s: c is its place, box the pane, a the opacity.
@(private = "file")
splash_logo :: proc(list: ^[dynamic]Vertex, kind: Agent_Kind, c: [2]f32, r, a, s: f32, box: [4]f32, light: bool) {
	w, h := box[2] - box[0], box[3] - box[1]
	#partial switch kind {
	case .Claude: // rays from outside the pane turn into the center and focus into the mark
		far := math.sqrt(w * w + h * h) / 2
		for k in 0 ..< 12 {
			q := io(s, f32(k % 4) * 0.06, 1.12)
			if q <= 0 || q >= 1 do continue
			deg := f32(k) * 30 + 150 * (1 - q)
			d := far * (1 - q)
			seg(list, polar(c, d, deg), polar(c, d + far * 0.35 * (1 - q) + r * 0.3, deg - 6 * (1 - q)), 1.5, fade(CLAUDE_ORANGE, a * min(q * 4, 1)))
		}
		if f := io(s, 0.9, 0.4) * (1 - io(s, 1.3, 0.7)); f > 0 {
			white := u32(CLAUDE_ORANGE if light else 0xFFFFFF)
			glow(list, c, r * 2.6, fade(white, 0.7 * f * a))
			glow(list, c, r * 1.1, fade(white, 0.9 * f * a))
		}
		q := ph(s, 1.2, 0.7)
		if q >= 1 do draw_logo(list, kind, c, r, a)
		else if q > 0 do draw_logo(list, kind, c, r, a * min(q * 2, 1), scale = 1.35 - 0.35 * q)
	case .Opencode: // a window: the frame in one stroke, clockwise from the upper left, then gray rises in it like water
		if s >= 1.6 {
			draw_logo(list, kind, c, r, a)
			return
		}
		g := clamp((s - 0.1) / 1.0, 0, 1) * 14 // the mark is 4 x 5 squares, 14 of them the frame
		order := [14][2]f32{{0, 0}, {1, 0}, {2, 0}, {3, 0}, {3, 1}, {3, 2}, {3, 3}, {3, 4}, {2, 4}, {1, 4}, {0, 4}, {0, 3}, {0, 2}, {0, 1}}
		for q, k in order {
			f := clamp(g - f32(k), 0, 1)
			if f <= 0 do break
			x0, y0 := (4.5 + 4 * q.x) / 25, (2.5 + 4 * q.y) / 25
			x1, y1 := x0 + 0.16, y0 + 0.16
			switch {
			case k < 4: x1 = x0 + 0.16 * f
			case k < 8: y1 = y0 + 0.16 * f
			case k < 11: x0 = x1 - 0.16 * f
			case: y0 = y1 - 0.16 * f
			}
			draw_logo(list, kind, c, r, a, cut = {x0, y0, x1, y1})
		}
		if f := io(s, 1.1, 0.5); f > 0 do draw_logo(list, kind, c, r, a, cut = {8.5 / 25, (18.5 - 8 * f) / 25, 16.5 / 25, 18.5 / 25})
	case .Codex: // puffs of cloud gather, the mark springs out of them
		for k in 0 ..< 14 {
			q := io(s, f32(k * 5 % 14) * 0.02, 0.92)
			if q <= 0 do continue
			p := polar(c, r * (6 - 5.4 * q) * (0.7 + 0.1 * f32(k % 5)), f32(k) * 25.7 + 80 * (1 - q))
			glow(list, p, r * (0.5 + 0.12 * f32(k % 4)), fade(mix(0xB1A7FF, 0x3941FF, f32(k) / 13), 0.6 * a * min(q * 3, 1) * (1 - io(s, 1.2, 0.5))))
		}
		t := s - 0.9
		if t <= 0 do return
		if t > 1.6 {
			draw_logo(list, kind, c, r, a)
			return
		}
		up := math.exp(-4.5 * t) * math.cos(9 * t)
		sy := 1 + 0.3 * math.exp(-3.5 * t) * math.sin(11 * t)
		draw_logo(list, kind, c + {0, up * r * 1.8}, r, a * min(t * 5, 1), scale = {1 / sy, sy})
	case .Antigravity: // floats in from below the pane and keeps drifting
		q := io(s, 0.1, 2.0)
		from := box[3] + r * 1.2
		y := from + (c.y - from) * q + math.sin((s - 2.1) * 1.8) * r * 0.08 * io(s, 2.1, 0.8)
		draw_logo(list, kind, {c.x, y}, r, a, scale = 1.0001) // drawn between pixels: rounding would make a slow drift jump
	}
}

// "opencode" in square pixels, like its own banner: 4 x 7 per letter, one hex digit per row.
OPENCODE_PIXELS := [8][7]u8 {
	{0, 15, 9, 9, 9, 15, 0}, // o
	{0, 15, 9, 9, 9, 15, 8}, // p
	{0, 15, 9, 15, 8, 15, 0}, // e
	{0, 15, 9, 9, 9, 9, 0}, // n
	{0, 15, 8, 8, 8, 15, 0}, // c
	{0, 15, 9, 9, 9, 15, 0}, // o
	{1, 15, 9, 9, 9, 15, 0}, // d
	{0, 15, 9, 15, 8, 15, 0}, // e
}

// The faint squares inside those letters.
OPENCODE_SHADOW := [8][7]u8 {
	{3 = 6, 4 = 6}, {3 = 6, 4 = 6}, {4 = 7}, {3 = 6, 4 = 6, 5 = 6}, {3 = 7, 4 = 7}, {3 = 6, 4 = 6}, {3 = 6, 4 = 6}, {4 = 7},
}

// Wipe -> the logo draws itself -> its name appears beside it and stays -> particles -> greeting -> fade.
draw_splash :: proc(n: ^Node) {
	kind := n.splash_kind
	named := SPLASH_NAME[kind]
	title, accent := "Claude Code", u32(CLAUDE_ORANGE)
	#partial switch kind {
	case .Opencode: title, accent = "opencode", OPENCODE_PEACH
	case .Antigravity: title, accent = "Antigravity", GEMINI_BLUE
	case .Codex: title, accent = "Codex", CODEX_BLUE
	}
	s := f32(app.now - n.splash)
	r := n.rect
	x0, y0, x1, y1 := f32(r.x), f32(r.y), f32(r.x + r.w), f32(r.y + r.h)
	c := [2]f32{(x0 + x1) / 2, (y0 + y1) / 2}
	list := &ren.ov
	flush(list, fonts.atlas)
	scissor(r.x, r.y, r.w, r.h)
	defer {flush(list, fonts.atlas); scissor(0, 0, ren.width, ren.height)}

	out := 1 - io(s, SPLASH_LEN - 0.6, 0.6) // the whole overlay fades at the end
	// Dark themes get a darker backdrop with bright ink, light themes a whiter one with dark ink.
	light := light_bg()
	bg := mix(cfg.bg, 0xFFFFFF if light else 0x000000, 0.35)
	ink_end := u32(0x000000 if light else 0xFFFFFF)
	accent_ink := mix(accent, 0x000000, 0.35) if light else accent // readable as text and thin lines
	if s < SPLASH_WIPE && kind == .Opencode {
		// Blocks flip in from the left, each a little early or late: peach first, then the backdrop.
		b := f32(fonts.cell_h) * 2
		p := s / SPLASH_WIPE * 1.5
		for by, j := y0, 0; by < y1; by, j = by + b, j + 1 {
			for bx, i := x0, 0; bx < x1; bx, i = bx + b, i + 1 {
				q := p - (bx - x0) / (x1 - x0) - f32((i * 7 + j * 13) % 10) * 0.03
				if q > 0 do quad(list, bx, by, min(bx + b, x1), min(by + b, y1), rgba(accent if q < 0.12 else bg))
			}
		}
	} else if s < SPLASH_WIPE && kind == .Codex {
		// The backdrop opens up and down from the middle like a screen turning on, between two bright edges.
		h := io(s, 0, SPLASH_WIPE) * (y1 - y0) / 2 * 1.1
		e := (y1 - y0) * 0.05
		quad(list, x0, c.y - h, x1, c.y + h, rgba(bg))
		quad(list, x0, c.y - h - e, x1, c.y - h, rgba(0xB1A7FF))
		quad(list, x0, c.y + h, x1, c.y + h + e, rgba(0x3941FF))
	} else if s < SPLASH_WIPE {
		// A colored band leads, the dark backdrop follows: diagonally from the lower left, or straight up.
		u := [2]f32{0, -1} if kind == .Antigravity else [2]f32{0.7071, -0.7071}
		v := [2]f32{-u.y, u.x}
		half := (abs(u.x) * (x1 - x0) + abs(u.y) * (y1 - y0)) / 2 // the rectangle's extent along u
		wide := (x1 - x0 + y1 - y0) / 2
		band := half * 0.5
		f := -half + io(s, 0, SPLASH_WIPE) * (2 * half + band)
		strip :: proc(list: ^[dynamic]Vertex, c, u, v: [2]f32, p0, p1, l: f32, col: [4]u8) {
			if p1 <= p0 do return
			tri(list, c + u * p0 - v * l, c + u * p1 - v * l, c + u * p1 + v * l, col)
			tri(list, c + u * p0 - v * l, c + u * p1 + v * l, c + u * p0 + v * l, col)
		}
		strip(list, c, u, v, -half - 1, f - band, wide, rgba(bg))
		if kind == .Antigravity {
			for k in 0 ..< 4 do strip(list, c, u, v, f - band * f32(k + 1) / 4, f - band * f32(k) / 4, wide, rgba(google_color(f32(k) / 3)))
		} else do strip(list, c, u, v, f - band, f, wide, rgba(accent))
	} else do quad(list, x0, y0, x1, y1, fade(bg, out))

	// Dust drifting up behind everything; for Antigravity a stream of blue and gold.
	if da := io(s, SPLASH_WIPE * 0.5, 1.2) * out; da > 0 do for k in 0 ..< 40 {
		w, h := x1 - x0, y1 - y0
		up := kind == .Antigravity
		u := math.mod(f32(k) * 0.618, 1)
		v := math.mod(f32(k) * 0.377 + s * (0.012 + 0.004 * f32(k % 5)) * (7 if up else 1), 1)
		tw := 0.5 + 0.5 * math.sin(s * (0.8 + 0.2 * f32(k % 4)) + f32(k) * 2.1)
		col := accent_ink
		if up do col = 0xFBBC04 if k % 3 == 0 else GEMINI_BLUE
		disc(list, {x0 + u * w, y1 - v * h}, (2.2 if up else 1) + 0.4 * f32(k % 3), fade(col, ((1 - v) if up else 0.35 * tw) * da))
	}

	// Layout of the logo + title.
	R := f32(fonts.title_h) * 0.5
	gap := R * 0.6
	px := max(f32(int(R * 2 / 9)), 2) // opencode's title pixel
	tw := px * (5 * 8 - 1) if kind == .Opencode else face_text_width(fonts.title_face, title)
	total := 2 * R + gap + tw
	lx_end := c.x - total / 2 + R
	lx := c.x + (lx_end - c.x) * io(s, SPLASH_SLIDE, 0.7)
	gone := 1 - io(s, SPLASH_HELLO, 0.6) // logo and title fade before the greeting

	// Glow around the logo, breathing slowly. The GPU interpolates the alpha, so it keeps its hue even when faint
	// (stacked faint discs round to a pure primary in an 8-bit framebuffer).
	if s > 0.6 {
		ga := io(s, 0.6, 1.2) * (1 - 0.6 * io(s, SPLASH_HELLO, 0.8)) * out * (0.85 + 0.15 * math.sin(s * 2.2))
		gr := min(x1 - x0, y1 - y0) * 0.45
		glow(list, {lx, c.y}, gr, fade(accent, 0.12 * ga))
		glow(list, {lx, c.y}, gr * 0.55, fade(accent, 0.12 * ga))
	}
	if gone > 0 do splash_logo(list, kind, {lx, c.y}, R, gone * out, s, {x0, y0, x1, y1}, light)

	// Title: the letters start one after the other, each in the manner of its agent, and stay to be read
	// while a band of light passes over them.
	if s > named && gone > 0 {
		LETTER :: 0.5 // seconds for one letter
		x := lx + R + gap // follows the logo, so they never overlap
		x_start := x
		base := c.y - f32(fonts.title_h) / 2 + f32(fonts.title_ascent)
		ink := mix(cfg.fg, ink_end, 0.3)
		band := x_start - tw * 0.3 + tw * 1.6 * io(s, named + SPLASH_NAME_IN + 0.4, 1.3)
		letter :: proc(s: f32, i, n: int) -> f32 { // s from the start of the name
			return clamp((s - (SPLASH_NAME_IN - LETTER) * f32(i) / f32(max(n - 1, 1))) / LETTER, 0, 1)
		}
		shine :: proc(x, band, w: f32) -> f32 {return max(0, 1 - abs(x - band) / w)}
		if kind == .Opencode {
			for rows, i in OPENCODE_PIXELS do for bits, j in rows do for k in 0 ..< 4 {
				bit := u8(8) >> uint(k)
				shade := OPENCODE_SHADOW[i][j] & bit != 0
				if !shade && bits & bit == 0 do continue
				// The pixels rain into place, the lower ones first.
				q := clamp((s - named - f32(6 - j) * 0.05 - f32((i * 11 + j * 3 + k * 7) % 13) * 0.02) / 0.45, 0, 1)
				if q <= 0 do continue
				qx := x + px * f32(i * 5 + k)
				qy := c.y + px * (f32(j) - 3.5) - (1 - q * q) * R * 5
				col := mix(cfg.fg, bg, 0.45) if i < 4 else ink // "open" dim, "code" strong
				col = mix(mix(col, accent_ink, 1 - q), accent_ink, 0.8 * shine(qx, band, tw * 0.2))
				quad(list, qx, qy, qx + px, qy + px, fade(col, (0.25 if shade else 1) * min(q * 2, 1) * gone * out))
			}
		} else do for ch, i in title {
			q := letter(s - named, i, len(title))
			g := face_glyph(fonts.title_face, ch)
			at, a := [2]f32{x, base}, min(q * 2.5, 1)
			#partial switch kind {
			case .Claude: // the whole name slides out from behind the logo
				q = ph(s, named, 1.0)
				at.x -= (tw + gap) * (1 - q)
				a = clamp((at.x - lx - R) / (R * 0.5), 0, 1)
			case .Codex: at.y += (1 - ease_out(f64(q))) * R * 0.5
			case .Antigravity: at.y += (1 - ease_out(f64(q))) * R * 1.4
			}
			if a > 0 {
				col := mix(mix(ink, accent_ink, 1 - q * q), accent_ink, 0.8 * shine(x + g.adv / 2, band, tw * 0.2))
				glyph_at(list, g, at.x, at.y, fade(col, a * gone * out))
			}
			x += g.adv
		}
	}

	// As the title goes: streaks fly outward, pixels scatter, or sparks rise.
	if s > SPLASH_HELLO && s < SPLASH_HELLO + 1.3 {
		q := ph(s, SPLASH_HELLO, 1.3)
		far := min(x1 - x0, y1 - y0) * 0.6
		for k in 0 ..< 14 {
			deg := f32(k) * 25.7 + f32(k * k % 7) * 9
			d := R * 1.2 + q * far * (0.6 + 0.06 * f32(k % 7))
			#partial switch kind {
			case .Opencode:
				p := polar(c, d, deg)
				p = {f32(int(p.x / px)) * px, f32(int(p.y / px)) * px} // stays on the pixel grid
				quad(list, p.x, p.y, p.x + px, p.y + px, fade(accent_ink if k % 2 == 0 else cfg.fg, (1 - q) * 0.8))
			case .Antigravity:
				t := f32(k) / 13
				p := [2]f32{c.x + (t - 0.5) * total * 1.2, c.y + R - q * far * (0.5 + 0.1 * f32(k * 5 % 7))}
				seg(list, p, p + {0, far * 0.06}, 2.5, fade(google_color(t), (1 - q) * 0.9))
			case .Codex:
				// Lines of text shooting off to both sides.
				side := f32(1) if k % 2 == 0 else -1
				p := [2]f32{c.x + side * (total * 0.3 + q * far * (0.6 + 0.1 * f32(k % 5))), c.y + (f32(k) - 6.5) * R * 0.3}
				seg(list, p, p + {side * far * (0.06 + 0.03 * f32(k % 4)), 0}, 2.5, fade(mix(0xB1A7FF, 0x3941FF, f32(k) / 13), (1 - q) * 0.9))
			case:
				seg(list, polar(c, d, deg), polar(c, d + far * 0.12, deg), 1.5, fade(mix(accent, ink_end, 0.4), (1 - q) * 0.8))
			}
		}
	}

	// Greeting.
	if a := io(s, SPLASH_HELLO + 0.35, 0.6) * out; a > 0 {
		greet, name := splash_greeting()
		open_greet_face()
		face, asc, h := fonts.greet_face, f32(fonts.greet_ascent), f32(fonts.greet_h)
		width :: proc(face: int, h: f32, greet, name: string) -> f32 {return h * 1.2 + face_text_width(face, greet) + face_text_width(face, name)}
		w := width(face, h, greet, name)
		if face < 0 || w > (x1 - x0) * 0.95 { 	// no such font, or a narrow pane: the small UI font
			face, asc, h = fonts.ui_face, f32(fonts.ui_ascent), f32(fonts.ui_h)
			w = width(face, h, greet, name)
		}
		x := c.x - w / 2
		y := c.y - h / 2 + (1 - a) * h * 0.5
		draw_logo(list, kind, {x + h * 0.4, y + h / 2}, h * 0.4, a)
		x += h * 1.2
		for part, i in ([2]string{greet, name}) do for r in part {
			g := face_glyph(face, r)
			glyph_at(list, g, x, y + asc, fade(accent_ink if i == 1 else cfg.fg, a))
			x += g.adv
		}
	}
}

splash_greeting :: proc() -> (greet, name: string) {
	now := libc.time(nil)
	hour := 12
	if tm := libc.localtime(&now); tm != nil do hour = int(tm.tm_hour)
	greet = "おはようございます" if hour >= 5 && hour < 11 else "こんにちは" if hour >= 11 && hour < 18 else "こんばんは"
	name = cfg.agent_splash_name
	if name == "" do name = os.get_env("USER", context.temp_allocator)
	if name == "" do name = os.get_env("USERNAME", context.temp_allocator)
	if name != "" do greet = fmt.tprintf("%s、", greet)
	return
}

// ---------- panel data ----------

Todo :: struct {
	id, text, status: string,
}

Claude_Session :: struct {
	id, title, model: string,
	mtime:            time.Time,
}

Panel_Act :: enum u8 {Page, Menu, Model, Effort, Command, Resume}

Named_Window :: struct {
	name:         string,
	using window: Rate_Window,
}

Panel_Hit :: struct {
	x0, y0, x1, y1: f32,
	act:            Panel_Act,
	arg:            string,
	n:              int,
}

Claude_Panel :: struct {
	arena:          virtual.Arena, // everything below that is a string or slice lives here
	term:           ^Term, // pane shown (nil: panel hidden)
	kind:           Agent_Kind, // one of PANEL_KINDS
	cwd:            string,
	since:          time.Time, // when that Claude Code started (older transcripts are other sessions)
	path:           string, // transcript being followed (opencode, Antigravity: id of the session)
	offset:         i64,
	loading:        bool, // more of the transcript is waiting: keep reading, a piece per frame
	model:          string, // model of the latest answer
	last_id:        string,
	provider:       string, // opencode: of the model
	cost:           f64, // opencode: of the session, USD
	typing:         []string, // still to be typed, one piece at typing_at
	typing_at:      f64,
	last, sum:      [4]i64, // input, cache read, cache write, output
	turn_out:       i64, // sum's output when the running request was sent
	live:           i64, // output tokens of that request so far, as Claude Code shows them on screen
	next_live:      f64,
	seen_size:      i64, // of the transcript
	todos:          [dynamic]Todo,
	files:          [dynamic]string,
	set_model:      string, // from settings.json
	set_effort:     string,
	file_effort:    string, // what the settings files say
	picked_effort:  string, // chosen in the panel; shown until Claude Code reports its own
	picked_at:      time.Time,
	next_check:     f64,
	sessions:       []Claude_Session,
	sessions_at:    f64,
	page:           int, // 0 overview, 1 commands, 2 sessions
	menu:           int, // 0 closed, 1 model, 2 effort
	hits:           [dynamic]Panel_Hit,
	over:           bool,
	scroll:         f32, // pixels scrolled below the page switcher
	max_scroll:     f32,
	view_top:       f32,
	view_bottom:    f32, // the brain is below
	status:         Claude_Status, // from `kuraokami claude-status`
	status_at:      time.Time, // when it was saved
	status_on:      bool, // that command is registered in Claude Code's settings
	sess_arena:     virtual.Arena, // sessions; reloaded as a whole
}

cp: Claude_Panel

al :: proc() -> runtime.Allocator {return virtual.arena_allocator(&cp.arena)}

// The focused pane, if an agent the panel knows runs there and the panel is on.
agent_panel_term :: proc() -> (^Term, Agent_Kind, string, f64) {
	if !cfg.agent_panel || !app.agents_on || len(app.tabs) == 0 do return nil, .Other, "", 0
	t := focused()
	if app.dock_focus && t.agent.shown == .None do t = front_tab().focus.term // the panel stays while the dock is used
	sync.mutex_lock(&t.mu)
	defer sync.mutex_unlock(&t.mu)
	kind, _ := agent_kind(t.agent.name)
	if t.agent.name == "" || kind not_in PANEL_KINDS || t.agent.done do return nil, .Other, "", 0
	cwd := pty_job_cwd(t)
	if cwd == "" do cwd = strings.clone(t.cwd, context.temp_allocator)
	return t, kind, cwd, time.duration_seconds(time.tick_since(t.agent.started))
}

// Hidden when it would leave the terminal narrower than 50 columns.
agent_panel_w :: proc() -> int {
	if cp.term == nil do return 0
	w, h: c.int
	_ = sdl.GetWindowSizeInPixels(app.window, &w, &h)
	pw := 32 * fonts.cell_w
	rail := SIDEBAR_RAIL_CELLS * fonts.cell_w if agent_sidebar_visible() else 0
	return pw if int(w) - rail - pw >= 50 * fonts.cell_w else 0
}

// The expanded sidebar and the panel together would squeeze the terminal: fold the sidebar to its rail.
panel_folds_sidebar :: proc() -> bool {
	if agent_panel_w() == 0 do return false
	w, h: c.int
	_ = sdl.GetWindowSizeInPixels(app.window, &w, &h)
	return int(w) - 30 * fonts.cell_w - agent_panel_w() < 50 * fonts.cell_w
}

// Per agent_tick: follow the focus, re-read the transcript once a second.
agent_panel_tick :: proc() {
	t, kind, cwd, age := agent_panel_term()
	if t != cp.term || kind != cp.kind || cwd != cp.cwd {
		virtual.arena_free_all(&cp.arena)
		page := cp.page
		hits := cp.hits
		clear(&hits)
		arena, sess_arena := cp.arena, cp.sess_arena
		cp = {arena = arena, sess_arena = sess_arena, hits = hits, page = page, term = t, kind = kind}
		cp.cwd = strings.clone(cwd, al())
		cp.since = time.time_add(time.now(), -time.Duration(age * f64(time.Second)) - 5 * time.Second)
		cp.todos = make([dynamic]Todo, al())
		cp.files = make([dynamic]string, al())
		layout()
	}
	if t == nil do return
	if len(cp.typing) > 0 && app.now >= cp.typing_at {
		send(cp.typing[0])
		cp.typing = cp.typing[1:]
		cp.typing_at = app.now + 0.6
	}
	panel_live()
	if cp.loading && cp.kind != .Opencode {
		panel_read()
	} else {
		if app.now < cp.next_check && !cp.loading do return
		cp.next_check = app.now + 1
		panel_refresh()
	}
	app.redraw = true
}

claude_home :: proc() -> string {return fmt.tprintf("%s/.claude", home_dir())}

// Claude Code names a project's folder after its path with every non-alphanumeric byte as '-'.
claude_project_dir :: proc(cwd: string) -> string {
	b := transmute([]u8)strings.clone(cwd, context.temp_allocator)
	for &ch in b do if !(ch >= 'a' && ch <= 'z' || ch >= 'A' && ch <= 'Z' || ch >= '0' && ch <= '9') do ch = '-'
	return fmt.tprintf("%s/projects/%s", claude_home(), string(b))
}

jstr :: proc(o: json.Object, k: string) -> string {
	s, _ := o[k].(json.String)
	return s
}

jnum :: proc(o: json.Object, k: string) -> i64 {
	#partial switch x in o[k] {
	case json.Integer: return i64(x)
	case json.Float: return i64(x)
	}
	return 0
}

@(private = "file")
read_settings :: proc(path: string, id: string, model, effort: ^string) {
	data, err := os.read_entire_file_from_path(path, context.temp_allocator)
	if err != nil do return
	v, jerr := json.parse_string(string(data), allocator = context.temp_allocator)
	if jerr != nil do return
	o, ok := v.(json.Object)
	if !ok do return
	if m := jstr(o, "model"); m != "" do model^ = m
	if e := jstr(o, "effortLevel"); e != "" do effort^ = e
	// /effort saves its level per model.
	if ms, mok := o["modelSettings"].(json.Object); mok {
		if m, iok := ms[id].(json.Object); iok do if e := jstr(m, "effortLevel"); e != "" do effort^ = e
	}
	if sl, sok := o["statusLine"].(json.Object); sok do cp.status_on = strings.contains(jstr(sl, "command"), "claude-status")
}

// Copy into the arena only when the value changed (this runs every second).
keep :: proc(dst: ^string, v: string) {if dst^ != v do dst^ = strings.clone(v, al())}

// Transcripts (*.jsonl) of a folder, newest first.
jsonl_files :: proc(dir: string) -> []os.File_Info {
	fis, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil do return nil
	out := make([dynamic]os.File_Info, context.temp_allocator)
	for fi in fis do if fi.type == .Regular && strings.has_suffix(fi.name, ".jsonl") do append(&out, fi)
	slice.sort_by(out[:], proc(a, b: os.File_Info) -> bool {return time.diff(a.modification_time, b.modification_time) < 0})
	return out[:]
}

// Read this session file from now on.
panel_follow :: proc(path: string) {
	if path == cp.path do return
	cp.path = strings.clone(path, al())
	cp.loading = false
	cp.offset, cp.last_id, cp.last, cp.sum = 0, "", {}, {}
	cp.turn_out, cp.live, cp.seen_size = 0, 0, 0
	cp.status.ctx_size, cp.status.quota = 0, nil
	clear(&cp.todos)
	clear(&cp.files)
}

// While the agent works: four times a second, read the token counter off the screen, and look whether
// a file has news. The files themselves are read only when they have.
panel_live :: proc() {
	if cp.term.agent.shown != .Working || app.now < cp.next_live do return
	cp.next_live = app.now + 0.25
	if cp.kind == .Claude {
		if n, ok := live_tokens(pane_text(cp.term, cp.term.rows)); ok && n != cp.live {
			cp.live = n
			app.redraw = true
		}
		if id := claude_session_id(); id != "" {
			at, err := os.modification_time_by_path(fmt.tprintf("%s/%s.json", claude_status_dir(), id))
			if err == nil && at != cp.status_at do cp.next_check = 0
		}
	}
	if cp.kind == .Claude || cp.kind == .Codex || cp.kind == .Gemini {
		if fi, err := os.stat(cp.path, context.temp_allocator); err == nil && fi.size != cp.seen_size {
			cp.seen_size = fi.size
			cp.next_check = 0
		}
	}
}

// The counter in Claude Code's progress line, "✻ Baking… (7s · ↓ 1.2k tokens · thinking)".
live_tokens :: proc(screen: string) -> (n: i64, ok: bool) {
	rest := screen
	for line in strings.split_lines_iterator(&rest) {
		r, _ := utf8.decode_rune(line)
		if !strings.contains_rune("·✢✳✶✻✽*", r) do continue // the same text quoted in an answer is indented
		i := strings.index(line, "… (")
		if i < 0 do continue
		j := strings.index(line[i:], "↓ ")
		if j < 0 do continue
		num := line[i + j + len("↓ "):]
		k := strings.index(num, " tokens")
		if k <= 0 do continue
		num = num[:k]
		mul := 1.0
		switch num[len(num) - 1] {
		case 'k': mul, num = 1e3, num[:len(num) - 1]
		case 'm': mul, num = 1e6, num[:len(num) - 1]
		}
		if v, vok := strconv.parse_f64(num); vok && v >= 0 && v < 1e6 do n, ok = i64(v * mul + 0.5), true
	}
	return
}

// Output tokens on screen that the transcript does not have yet.
live_extra :: proc() -> i64 {return max(0, cp.turn_out + cp.live - cp.sum[3]) if cp.live > 0 else 0}

panel_refresh :: proc() {
	#partial switch cp.kind {
	case .Opencode:
		opencode_refresh(opencode_db())
		return
	case .Antigravity:
		agy_refresh()
		return
	case .Codex:
		codex_refresh()
		return
	case .Gemini:
		gemini_refresh()
		return
	}
	model, effort: string
	cp.status_on = false
	id := model_id(cp.model if cp.model != "" else cp.set_model)
	read_settings(fmt.tprintf("%s/settings.json", claude_home()), id, &model, &effort)
	read_settings(fmt.tprintf("%s/.claude/settings.json", cp.cwd), id, &model, &effort)
	read_settings(fmt.tprintf("%s/.claude/settings.local.json", cp.cwd), id, &model, &effort)
	ts := jsonl_files(claude_project_dir(cp.cwd))
	// The session of this Claude Code: the newest transcript written since it started (/clear starts a new one).
	if len(ts) > 0 && time.diff(cp.since, ts[0].modification_time) >= 0 && ts[0].fullpath != cp.path {
		panel_follow(ts[0].fullpath)
		cp.model = ""
	}
	if cp.page == 2 && app.now - cp.sessions_at > 5 do load_sessions(ts)
	read_status()
	if effort != cp.file_effort { 	// saved by a later /effort
		keep(&cp.file_effort, effort)
		cp.picked_effort = ""
	}
	if cp.status.effort != "" && time.diff(cp.picked_at, cp.status_at) > 0 {
		effort = cp.status.effort // what the session really uses
		cp.picked_effort = ""
	}
	if cp.picked_effort != "" do effort = cp.picked_effort
	cp.status.effort = "" // temp memory
	keep(&cp.set_model, model)
	keep(&cp.set_effort, effort)
	panel_read()
}

// `claude -c` resumes transcripts of hundreds of MB: read a piece per frame so the UI (and the launch
// animation) keeps moving.
PANEL_CHUNK :: 1 << 20

panel_read :: proc() {
	cp.loading = false
	if cp.path == "" do return
	f, err := os.open(cp.path)
	if err != nil do return
	defer os.close(f)
	size, _ := os.file_size(f)
	if size < cp.offset do cp.offset = 0
	if size == cp.offset do return
	data: string
	end := -1
	for want := i64(PANEL_CHUNK); end < 0; want *= 2 { 	// a line can be longer than a piece
		buf := make([]u8, min(size - cp.offset, want), context.temp_allocator)
		n, _ := os.read_at(f, buf, cp.offset)
		data = string(buf[:n])
		end = strings.last_index_byte(data, '\n')
		if end < 0 && (i64(n) < want || want >= 64 << 20) do return // wait for the line to be complete
	}
	rest := data[:end + 1]
	for line in strings.split_lines_iterator(&rest) {
		if len(line) == 0 do continue
		#partial switch cp.kind {
		case .Codex: codex_line(line)
		case .Gemini: gemini_line(line)
		case: panel_line(line)
		}
	}
	cp.offset += i64(end + 1)
	cp.loading = size - cp.offset >= PANEL_CHUNK
}

panel_line :: proc(line: string) {
	prompt := strings.contains(line, `"type":"user"`) && !strings.contains(line, `"tool_result"`)
	if !prompt && !strings.contains(line, `"type":"assistant"`) do return // most bytes are tool results: skip them unparsed
	v, err := json.parse_string(line, allocator = context.temp_allocator)
	if err != nil do return
	o, ok := v.(json.Object)
	if !ok do return
	if jstr(o, "type") == "user" { 	// a new request: the counter on screen starts over
		for k in ([?]string{"isMeta", "isSidechain", "isCompactSummary"}) do if b, _ := o[k].(json.Boolean); b do return
		if prompt do cp.turn_out, cp.live = cp.sum[3], 0
		return
	}
	if jstr(o, "type") != "assistant" do return
	msg, mok := o["message"].(json.Object)
	if !mok do return
	if m := jstr(msg, "model"); m != "" && m != "<synthetic>" && m != cp.model do cp.model = strings.clone(m, al())
	if u, uok := msg["usage"].(json.Object); uok {
		cur := [4]i64{jnum(u, "input_tokens"), jnum(u, "cache_read_input_tokens"), jnum(u, "cache_creation_input_tokens"), jnum(u, "output_tokens")}
		// A streamed answer is logged once per content block with the same id and usage: count it once.
		id := jstr(msg, "id")
		if id != "" && id == cp.last_id do cp.sum -= cp.last
		cp.sum += cur
		sidechain, _ := o["isSidechain"].(json.Boolean)
		if !sidechain do cp.last = cur
		if id != cp.last_id do cp.last_id = strings.clone(id, al())
	}
	content, _ := msg["content"].(json.Array)
	for item in content {
		it, iok := item.(json.Object)
		if !iok || jstr(it, "type") != "tool_use" do continue
		in_, _ := it["input"].(json.Object)
		switch jstr(it, "name") {
		case "TodoWrite":
			clear(&cp.todos)
			todos, _ := in_["todos"].(json.Array)
			for td in todos {
				tdo, tok := td.(json.Object)
				if tok do append(&cp.todos, Todo{"", strings.clone(jstr(tdo, "content"), al()), strings.clone(jstr(tdo, "status"), al())})
			}
		// shortcut: the newer task tools are followed by assuming ids count up from 1 per session, which is what Claude Code does today; read the tool results if that changes.
		case "TaskCreate":
			append(&cp.todos, Todo{fmt.aprintf("%d", len(cp.todos) + 1, allocator = al()), strings.clone(jstr(in_, "subject"), al()), "pending"})
		case "TaskUpdate":
			id, st := jstr(in_, "taskId"), jstr(in_, "status")
			for &td in cp.todos do if td.id == id && st != "" do td.status = strings.clone(st, al())
		case "Edit", "Write", "MultiEdit", "NotebookEdit":
			p := jstr(in_, "file_path")
			if p == "" do p = jstr(in_, "notebook_path")
			panel_file(p)
		}
	}
}

// A file the agent edited, relative to its folder.
panel_file :: proc(path: string) {
	p := path
	if p == "" do return
	if strings.has_prefix(p, cp.cwd) && len(p) > len(cp.cwd) do p = strings.trim_left(p[len(cp.cwd):], "/")
	if !slice.contains(cp.files[:], p) do append(&cp.files, strings.clone(p, al()))
}

// Types the pieces with pauses: opencode takes text and Enter that arrive together for a paste, and its
// lists need a moment to open.
type_slowly :: proc(first: string, rest: ..string) {
	send(first)
	cp.typing = slice.clone(rest, al())
	for &s in cp.typing do s = strings.clone(s, al())
	cp.typing_at = app.now + 0.25
}

// Past sessions of the project: title = the first thing the user typed.
@(private = "file")
load_sessions :: proc(ts: []os.File_Info) {
	cp.sessions_at = app.now
	clear(&cp.hits) // they point at the old ids
	virtual.arena_free_all(&cp.sess_arena)
	al := virtual.arena_allocator(&cp.sess_arena)
	buf := make([]u8, 512 << 10, context.temp_allocator) // hooks and attachments can push the first answer far down
	out := make([dynamic]Claude_Session, al)
	for fi in ts[:min(len(ts), 15)] {
		f, err := os.open(fi.fullpath)
		if err != nil do continue
		n, _ := os.read(f, buf)
		os.close(f)
		data := string(buf[:n])
		sess := Claude_Session{id = strings.clone(strings.trim_suffix(fi.name, ".jsonl"), al), mtime = fi.modification_time}
		for line in strings.split_lines_iterator(&data) {
			if sess.title != "" && sess.model != "" do break
			if !strings.contains(line, `"type":"user"`) && !strings.contains(line, `"type":"assistant"`) do continue
			v, jerr := json.parse_string(line, allocator = context.temp_allocator)
			if jerr != nil do continue
			o, _ := v.(json.Object)
			msg, _ := o["message"].(json.Object)
			switch jstr(o, "type") {
			case "user":
				t := strings.trim_space(jstr(msg, "content"))
				if sess.title == "" && t != "" && !strings.has_prefix(t, "<") && !strings.has_prefix(t, "Caveat:") {
					if i := strings.index_byte(t, '\n'); i >= 0 do t = t[:i]
					sess.title = strings.clone(t[:min(len(t), 200)], al)
				}
			case "assistant":
				if m := jstr(msg, "model"); sess.model == "" && m != "" && m != "<synthetic>" do sess.model = strings.clone(m, al)
			}
		}
		if sess.title == "" do sess.title = "（無題）"
		append(&out, sess)
	}
	cp.sessions = out[:]
}

// "claude-opus-5-6" -> "Opus 5.6", "sonnet[1m]" -> "Sonnet [1m]"
pretty_model :: proc(id: string) -> string {
	if id == "" do return "—"
	s := strings.trim_prefix(id, "claude-")
	parts := strings.split(s, "-", context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	for p, i in parts {
		if len(p) == 8 && strings.trim_left(p, "0123456789") == "" do continue // release date
		if i == 0 {
			strings.write_string(&b, strings.to_upper(p[:1], context.temp_allocator))
			strings.write_string(&b, p[1:])
		} else {
			strings.write_byte(&b, ' ' if i == 1 else '.')
			strings.write_string(&b, p)
		}
	}
	return strings.to_string(b)
}

commas :: proc(n: i64) -> string {
	if n < 1000 do return fmt.tprintf("%d", n)
	return fmt.tprintf("%s,%03d", commas(n / 1000), n % 1000)
}

tokens_str :: proc(n: i64) -> string {
	if n >= 1_000_000 do return fmt.tprintf("%.2fM", f64(n) / 1e6)
	if n >= 1000 do return fmt.tprintf("%.1fk", f64(n) / 1e3)
	return fmt.tprintf("%d", n)
}

// ---------- panel drawing ----------

// What /model takes: aliases that follow the newest release, then every version the Claude API serves
// (platform.claude.com, "Model deprecations"; newest first within a family). "" opens Claude Code's own
// picker, which also covers models released after this list.
MODELS := [?][3]string {
	{"default", "既定", "プランの標準"},
	{"fable", "Fable", "最新・最も高性能"},
	{"opus", "Opus", "最新・深い推論"},
	{"sonnet", "Sonnet", "最新・日常の主力"},
	{"haiku", "Haiku", "最新・速くて軽い"},
	{"opusplan", "Opus Plan", "計画 Opus・実行 Sonnet"},
	{"claude-fable-5-2", "Fable 5.2", ""},
	{"claude-fable-5-1", "Fable 5.1", ""},
	{"claude-fable-5", "Fable 5", ""},
	{"claude-opus-5-6", "Opus 5.6", ""},
	{"claude-opus-5-5", "Opus 5.5", ""},
	{"claude-opus-5", "Opus 5", ""},
	{"claude-opus-4-8", "Opus 4.8", ""},
	{"claude-opus-4-7", "Opus 4.7", ""},
	{"claude-opus-4-6", "Opus 4.6", ""},
	{"claude-opus-4-5", "Opus 4.5", "2027/1/22 終了"},
	{"claude-sonnet-5-6", "Sonnet 5.6", ""},
	{"claude-sonnet-5-5", "Sonnet 5.5", ""},
	{"claude-sonnet-5", "Sonnet 5", ""},
	{"claude-sonnet-4-6", "Sonnet 4.6", ""},
	{"claude-haiku-5-5", "Haiku 5.5", ""},
	{"claude-haiku-4-5", "Haiku 4.5", ""},
	{"", "その他…", "Claude Code の一覧"},
}
EFFORTS := [?][3]string {
	{"low", "低", "素早い応答"},
	{"medium", "中", "バランス"},
	{"high", "高", "丁寧"},
	{"xhigh", "特大", "さらに丁寧"},
	{"max", "最大", "全力"},
	{"auto", "自動", "モデルの標準"},
}

// "claude-opus-4-5-20251101", "claude-opus-4-6[1m]" -> the id without date or context size; an alias -> the
// newest model of that family.
model_id :: proc(name: string) -> string {
	s := strings.trim_suffix(name, "[1m]")
	if i := strings.last_index_byte(s, '-'); i >= 0 && len(s) - i == 9 && strings.trim_left(s[i + 1:], "0123456789") == "" do s = s[:i]
	if s == "" || strings.has_prefix(s, "claude-") do return s
	family := fmt.tprintf("claude-%s-", s)
	for m in MODELS do if strings.has_prefix(m[0], family) do return m[0]
	return s
}

effort_name :: proc(e: string) -> string {
	for x in EFFORTS do if x[0] == e do return x[1]
	if e == "default" do return "既定" // opencode
	return e if e != "" else "自動" if cp.kind == .Claude else "—"
}

COMMANDS := [?][2]string {
	{"/compact", "会話を要約して文脈を空ける"},
	{"/clear", "新しい会話を始める"},
	{"/resume", "以前の会話を再開する"},
	{"/rewind", "以前の時点に戻る"},
	{"/context", "文脈の内訳を見る"},
	{"/usage", "使用量とプランの上限"},
	{"/model", "モデルを切り替える"},
	{"/effort", "思考の深さを変える"},
	{"/review", "変更をレビューする"},
	{"/init", "CLAUDE.md を作る"},
	{"/memory", "記憶ファイルを編集する"},
	{"/agents", "サブエージェントを管理する"},
	{"/mcp", "MCP サーバーを管理する"},
	{"/permissions", "権限の設定"},
	{"/export", "会話を書き出す"},
}

effort_level :: proc(e: string) -> int {
	for x, i in EFFORTS do if x[0] == e && e != "auto" do return i + 1
	return 5 if e == "ultra" || e == "persistent" else 0 // Codex, above max
}

@(private = "file")
signal_bars :: proc(list: ^[dynamic]Vertex, x, y, h: f32, level: int, col: u32) {
	for i in 0 ..< 5 {
		bh := h * f32(i + 1) / 5
		bx := x + f32(i) * 4
		quad(list, bx, y + h - bh, bx + 3, y + h, fade(col if i < level else cfg.fg, 1 if i < level else 0.18))
	}
}

draw_agent_panel :: proc(w, h: int) {
	pw := f32(agent_panel_w())
	if pw <= 0 do return
	list := &ren.ov
	clear(&cp.hits)
	cw, uh := f32(fonts.cell_w), f32(fonts.ui_h)
	X0, X1 := f32(w) - pw, f32(w)
	top := f32(app.tabbar_h)
	mx, my := app.mouse_px.x, app.mouse_px.y
	quad(list, X0, top, X1, f32(h), shade(0.22))
	quad(list, X0, top, X0 + 1, f32(h), fade(cfg.fg, 0.08))
	x0, x1 := X0 + cw, X1 - cw
	y := top + 10
	hover :: proc(a, b, c, d, mx, my: f32) -> bool {return mx >= a && mx < c && my >= b && my < d}
	hit :: proc(a, b, c, d: f32, act: Panel_Act, arg := "", n := 0) {append(&cp.hits, Panel_Hit{a, b, c, d, act, arg, n})}
	dim := fade(cfg.fg, 0.7 if light_bg() else 0.5)
	strong := fade(cfg.fg, 0.95)
	card_bg := fade(cfg.fg, 0.06)

	name, accent := "Claude Code", u32(CLAUDE_ORANGE)
	#partial switch cp.kind {
	case .Opencode: name, accent = "opencode", OPENCODE_PEACH
	case .Antigravity: name, accent = "Antigravity", GEMINI_BLUE
	case .Codex: name, accent = "Codex", CODEX_BLUE
	case .Gemini: name, accent = "Gemini", GEMINI_BLUE
	}
	if (cp.kind == .Opencode || cp.kind == .Codex) && light_bg() do accent = mix(accent, 0x000000, 0.35) // too weak as text

	// Header: mark, name, folder.
	draw_logo(list, cp.kind, {x0 + uh * 0.4, y + uh / 2}, uh * 0.4, 1)
	tx := x0 + uh * 1.1
	tx += draw_ui_text(list, tx, y, name, strong)
	folder := cp.cwd[strings.last_index_byte(cp.cwd, '/') + 1:]
	draw_ui_text(list, tx + cw, y, ui_truncate(folder, x1 - tx - cw), dim)
	y += uh + 12

	// Page switcher.
	pages := [3]string{"概要", "コマンド", "履歴"}
	segw := (x1 - x0) / 3
	rounded_rect(list, x0, y, x1, y + uh + 10, 8, card_bg)
	for p, i in pages {
		a := x0 + segw * f32(i)
		if i == cp.page do rounded_rect(list, a + 2, y + 2, a + segw - 2, y + uh + 8, 7, fade(accent, 0.85))
		else if hover(a, y, a + segw, y + uh + 10, mx, my) do rounded_rect(list, a + 2, y + 2, a + segw - 2, y + uh + 8, 7, fade(cfg.fg, 0.08))
		draw_ui_text(list, a + (segw - ui_text_width(p)) / 2, y + 5, p, fade(cfg.bg, 1) if i == cp.page else strong)
		hit(a, y, a + segw, y + uh + 10, .Page, "", i)
	}
	y += uh + 20
	row_h := uh + 12

	// Below the page switcher the panel scrolls (mouse wheel); clip it to that area.
	view_top := y
	cp.view_top = view_top
	brain_h := brain_height(pw, f32(h) - view_top)
	cp.view_bottom = f32(h) - brain_h
	flush(list, fonts.atlas)
	scissor(int(X0), int(view_top), int(pw), max(0, int(cp.view_bottom - view_top)))
	y -= cp.scroll

	switch cp.page {
	case 0:
		// Model and effort: a line each that opens a list of choices.
		cur_model := cp.model if cp.model != "" else cp.set_model
		lines := [2]string{"モデル", "Effort"}
		vals := [2]string{pretty_model(cur_model) if cp.kind == .Claude || cur_model == "" else cur_model, effort_name(cp.set_effort)}
		models := MODELS[:]
		#partial switch cp.kind {
		case .Antigravity: models = agy_model_menu()
		case .Codex: models = codex_model_menu()
		case .Gemini: models = GEMINI_MODELS[:]
		}
		efforts := EFFORTS[:]
		if cp.kind != .Claude do efforts = EFFORTS[:5] // no "auto"
		if cp.kind == .Codex do efforts = codex_effort_menu()
		for i in 0 ..< (1 if cp.kind == .Gemini else 2) { 	// Gemini CLI has no effort levels
			open := cp.menu == i + 1
			hv := hover(x0, y, x1, y + row_h, mx, my)
			rounded_rect(list, x0, y, x1, y + row_h, 8, fade(accent, 0.25) if open else fade(cfg.fg, 0.1 if hv else 0.06))
			lx := x0 + cw * 0.8 + draw_ui_text(list, x0 + cw * 0.8, y + 6, lines[i], dim)
			draw_ui_text(list, lx + cw, y + 6, vals[i], fade(accent, 1) if i == 1 else strong)
			if i == 1 do signal_bars(list, x1 - cw * 2.5 - 20, y + 8, uh - 4, effort_level(cp.set_effort), accent)
			// opencode has its own lists: a click opens them there.
			draw_ui_text(list, x1 - cw * 1.6, y + 6, "›" if cp.kind == .Opencode else "▴" if open else "▾", dim)
			hit(x0, y, x1, y + row_h, .Menu, "", i + 1)
			y += row_h + 4
			if !open do continue
			n := len(models) if i == 0 else len(efforts)
			for k in 0 ..< n {
				key, name, desc := "", "", ""
				if i == 0 do key, name, desc = models[k][0], models[k][1], models[k][2]
				else do key, name, desc = efforts[k][0], efforts[k][1], efforts[k][2]
				// The alias in the settings and the version it stands for are both marked.
				sel := key != "" && (key == model_id(cur_model) || key == cp.set_model) if i == 0 else key == cp.set_effort || key == "auto" && cp.set_effort == ""
				if i == 0 && cp.kind == .Antigravity do sel = key != "" && name == cp.model
				if hover(x0, y, x1, y + row_h, mx, my) || sel do rounded_rect(list, x0 + 4, y, x1 - 4, y + row_h, 7, fade(accent, 0.22) if sel else fade(cfg.fg, 0.08))
				ix := x0 + cw
				if i == 1 {signal_bars(list, ix, y + 8, uh - 4, effort_level(key), accent); ix += 28}
				draw_ui_text(list, ix, y + 6, name, strong)
				draw_ui_text(list, x1 - cw - ui_text_width(desc), y + 6, desc, dim)
				hit(x0, y, x1, y + row_h, .Model if i == 0 else .Effort, key)
				y += row_h
			}
			y += 6
		}
		y += 6

		// Tasks (Antigravity does not hand them out, newer opencode versions have none).
		if cp.kind == .Claude || len(cp.todos) > 0 {
			draw_ui_text(list, x0 + cw * 0.8, y, "タスク", dim)
			if len(cp.todos) > 0 {
				done := 0
				for td in cp.todos do if td.status == "completed" do done += 1
				cnt := fmt.tprintf("%d / %d", done, len(cp.todos))
				draw_ui_text(list, x1 - cw * 0.8 - ui_text_width(cnt), y, cnt, dim)
			}
			y += uh + 6
			if len(cp.todos) == 0 {
				draw_ui_text(list, x0 + cw * 0.8, y, "Claude がタスクを作るとここに出ます", fade(cfg.fg, 0.4))
				y += uh + 6
			}
			for td in cp.todos {
				mark, col := "○", fade(cfg.fg, 0.75)
				switch td.status {
				case "completed": mark, col = "✓", fade(cfg.fg, 0.4)
				case "in_progress": mark, col = "▸", fade(accent, 1)
				}
				draw_ui_text(list, x0 + cw * 0.8, y, mark, col)
				draw_ui_text(list, x0 + cw * 3, y, ui_truncate(td.text, x1 - x0 - cw * 3.8), col)
				y += uh + 4
			}
			y += 10
		}

		// Tokens and context.
		card_top := y
		y += 8
		st := cp.status
		if cp.kind != .Opencode && cp.kind != .Gemini {
			draw_ui_text(list, x0 + cw * 0.8, y, "プランの使用量", dim)
			y += uh + 6
			if !st.five.ok && !st.week.ok && !st.spend.ok && len(st.quota) == 0 {
				msg := "最初の応答の後に表示されます" if st.ok || cp.status_on else "表示するには端末で次を実行:"
				draw_ui_text(list, x0 + cw * 0.8, y, msg, fade(cfg.fg, 0.4))
				y += uh + 4
				if !st.ok && !cp.status_on {
					draw_ui_text(list, x0 + cw * 0.8, y, "kuraokami agy-status --install" if cp.kind == .Antigravity else "kuraokami claude-status --install", fade(accent, 0.9))
					y += uh + 4
				}
			}
			wins := st.quota
			if cp.kind == .Claude do wins = {{"5 時間枠", st.five}, {"週（全モデル）", st.week}, {"利用上限", st.spend}}
			for wd, i in wins {
				if !wd.ok do continue
				left := wd.resets - time.time_to_unix(time.now())
				over := wd.resets > 0 && left <= 0 // the value is from before the reset
				pct := fmt.tprintf("%d%%", int(wd.pct + 0.5))
				if over do pct = ""
				else if i == 2 && st.limit > 0 do pct = fmt.tprintf("$%.0f / $%.0f", st.used_usd, st.limit)
				draw_ui_text(list, x0 + cw * 0.8, y, wd.name, strong)
				draw_ui_text(list, x1 - cw * 0.8 - ui_text_width(pct), y, pct, strong)
				y += uh + 4
				p := f32(clamp(wd.pct / 100, 0, 1)) if !over else 0
				bw := x1 - x0 - cw * 1.6
				rounded_rect(list, x0 + cw * 0.8, y, x1 - cw * 0.8, y + 6, 3, fade(cfg.fg, 0.12))
				bar := mix(0x8FA8FF, accent, p * 1.4) if p < 0.9 else 0xE5534B
				if p > 0 do rounded_rect(list, x0 + cw * 0.8, y, x0 + cw * 0.8 + max(bw * p, 6), y + 6, 3, fade(bar, 1))
				y += 10
				if wd.resets > 0 {
					draw_ui_text(list, x0 + cw * 0.8, y, "リセット済み（次の応答で更新）" if over else fmt.tprintf("リセット %s", reset_time(wd.resets)), fade(cfg.fg, 0.4))
					if !over {
						lt := time_left(left)
						draw_ui_text(list, x1 - cw * 0.8 - ui_text_width(lt), y, lt, fade(cfg.fg, 0.4))
					}
					y += uh + 2
				}
				y += 4
			}
			y += 4
			quad(list, x0 + cw * 0.8, y, x1 - cw * 0.8, y + 1, fade(cfg.fg, 0.08))
			y += 8
		}
		draw_ui_text(list, x0 + cw * 0.8, y, "トークン（このセッション）", dim)
		y += uh + 6
		if cp.path == "" {
			draw_ui_text(list, x0 + cw * 0.8, y, "最初の応答の後に表示されます", dim)
			y += uh + 6
		} else {
			kv := [4][2]string {
				{"入力", commas(cp.sum[0])},
				{"キャッシュ読み込み", commas(cp.sum[1])},
				{"キャッシュ書き込み", commas(cp.sum[2])},
				{"出力", commas(cp.sum[3] + live_extra())},
			}
			for e, i in kv {
				if cp.kind == .Antigravity && (i == 1 || i == 2) do continue // only the totals are known
				draw_ui_text(list, x0 + cw * 0.8, y, e[0], fade(cfg.fg, 0.75))
				draw_ui_text(list, x1 - cw * 0.8 - ui_text_width(e[1]), y, e[1], strong)
				y += uh + 4
			}
			if cp.cost > 0 {
				usd := fmt.tprintf("$%.2f", cp.cost)
				draw_ui_text(list, x0 + cw * 0.8, y, "料金", fade(cfg.fg, 0.75))
				draw_ui_text(list, x1 - cw * 0.8 - ui_text_width(usd), y, usd, strong)
				y += uh + 4
			}
		}
		y += 4
		used := cp.last[0] + cp.last[1] + cp.last[2] + cp.last[3] + live_extra()
		window := i64(1_000_000) if strings.contains(cp.set_model, "[1m]") || used > 200_000 else 200_000
		if cp.status.ctx_size > 0 || cp.kind != .Claude do window = cp.status.ctx_size
		pct := f32(used) / f32(window) if window > 0 else 0
		ptxt := fmt.tprintf("%d%%", int(pct * 100 + 0.5)) if window > 0 else ""
		draw_ui_text(list, x0 + cw * 0.8, y, "コンテキスト", dim)
		draw_ui_text(list, x1 - cw * 0.8 - ui_text_width(ptxt), y, ptxt, fade(accent, 1))
		y += uh + 6
		rounded_rect(list, x0 + cw * 0.8, y, x1 - cw * 0.8, y + 6, 3, fade(cfg.fg, 0.12))
		if pct > 0 do rounded_rect(list, x0 + cw * 0.8, y, x0 + cw * 0.8 + (x1 - x0 - cw * 1.6) * min(pct, 1), y + 6, 3, fade(mix(0x8FA8FF, accent, min(pct, 1)), 1))
		y += 12
		draw_ui_text(list, x0 + cw * 0.8, y, fmt.tprintf("%s / %s", commas(used), tokens_str(window)) if window > 0 else commas(used), strong)
		y += uh + 10
		rounded_rect(list, x0, card_top, x1, y, 8, card_bg)
		y += 10

		// Files the agent edited.
		if len(cp.files) > 0 {
			draw_ui_text(list, x0 + cw * 0.8, y, fmt.tprintf("編集したファイル  %d", len(cp.files)), dim)
			y += uh + 6
			for i := len(cp.files) - 1; i >= 0; i -= 1 {
				draw_ui_text(list, x0 + cw * 0.8, y, ui_truncate(cp.files[i], x1 - x0 - cw * 1.6), fade(cfg.fg, 0.8))
				y += uh + 4
			}
		}
	case 1:
		draw_ui_text(list, x0, y, "クリックで入力欄に入ります（Enter で実行）", fade(cfg.fg, 0.4))
		y += uh + 8
		commands := COMMANDS[:]
		#partial switch cp.kind {
		case .Opencode: commands = OPENCODE_COMMANDS[:]
		case .Antigravity: commands = AGY_COMMANDS[:]
		case .Codex: commands = CODEX_COMMANDS[:]
		case .Gemini: commands = GEMINI_COMMANDS[:]
		}
		for cmd in commands {
			hh := uh * 2 + 10
			rounded_rect(list, x0, y, x1, y + hh - 4, 8, fade(cfg.fg, 0.11 if hover(x0, y, x1, y + hh - 4, mx, my) else 0.05))
			draw_ui_text(list, x0 + cw * 0.8, y + 4, cmd[0], strong)
			draw_ui_text(list, x0 + cw * 0.8, y + 4 + uh, ui_truncate(cmd[1], x1 - x0 - cw * 1.6), dim)
			hit(x0, y, x1, y + hh - 4, .Command, cmd[0])
			y += hh
		}
	case 2:
		if len(cp.sessions) == 0 do draw_ui_text(list, x0, y, "このフォルダの履歴はまだありません", fade(cfg.fg, 0.4))
		for s in cp.sessions {
			hh := uh * 2 + 10
			current := cp.path != "" && strings.contains(cp.path, s.id)
			rounded_rect(list, x0, y, x1, y + hh - 4, 8, fade(accent, 0.2) if current else fade(cfg.fg, 0.11 if hover(x0, y, x1, y + hh - 4, mx, my) else 0.05))
			draw_ui_text(list, x0 + cw * 0.8, y + 4, ui_truncate(s.title, x1 - x0 - cw * 1.6), strong)
			draw_ui_text(list, x0 + cw * 0.8, y + 4 + uh, ui_truncate(fmt.tprintf("%s%s%s", ago(s.mtime), fmt.tprintf(" · %s", pretty_model(s.model) if cp.kind == .Claude else s.model) if s.model != "" else "", "  （表示中）" if current else ""), x1 - x0 - cw * 1.6), dim)
			if !current do hit(x0, y, x1, y + hh - 4, .Resume, s.id)
			y += hh
		}
	}

	// Content height decides how far it scrolls; a thin bar shows where we are.
	content := y + cp.scroll - view_top
	view := cp.view_bottom - view_top
	cp.max_scroll = max(0, content + 12 - view)
	cp.scroll = min(cp.scroll, cp.max_scroll)
	flush(list, fonts.atlas)
	scissor(0, 0, w, h)
	if cp.max_scroll > 0 {
		th := max(view * view / (content + 12), 24)
		ty := view_top + (view - th) * cp.scroll / cp.max_scroll
		rounded_rect(list, X1 - 5, ty, X1 - 2, ty + th, 1.5, fade(cfg.fg, 0.3 if cp.over else 0.15))
	}
	if brain_h > 0 {
		full := pw * 0.68
		flush(list, fonts.atlas)
		scissor(int(X0), int(cp.view_bottom), int(pw), int(brain_h))
		draw_brain(list, {X0 + pw / 2, cp.view_bottom + full * 0.47}, full * 0.44, brain.shown, brain_style(cp.kind, cp.provider, cp.model), cfg.agent_brain)
		flush(list, fonts.atlas)
		scissor(0, 0, w, h)
	}
}

// Wheel over the panel scrolls it. Returns false when the pointer is elsewhere.
agent_panel_wheel :: proc(px: int, dy: f32) -> bool {
	w, h: c.int
	_ = sdl.GetWindowSizeInPixels(app.window, &w, &h)
	if agent_panel_w() == 0 || px < int(w) - agent_panel_w() do return false
	cp.scroll = clamp(cp.scroll - dy * f32(fonts.ui_h) * 3, 0, cp.max_scroll)
	app.redraw = true
	return true
}

ago :: proc(t: time.Time) -> string {
	d := time.duration_seconds(time.since(t))
	switch {
	case d < 60: return "たった今"
	case d < 3600: return fmt.tprintf("%d分前", int(d / 60))
	case d < 86400: return fmt.tprintf("%d時間前", int(d / 3600))
	}
	return fmt.tprintf("%d日前", int(d / 86400))
}

// Click in the panel. Choices are typed into Claude Code; commands that change the conversation
// (/clear, /resume ...) are typed without Enter so the user confirms them.
agent_panel_click :: proc(px, py: int) -> bool {
	w, h: c.int
	_ = sdl.GetWindowSizeInPixels(app.window, &w, &h)
	if agent_panel_w() == 0 || f32(px) < f32(w) - f32(agent_panel_w()) || py < app.tabbar_h do return false
	x, y := f32(px), f32(py)
	for hh in cp.hits {
		if x < hh.x0 || x >= hh.x1 || y < hh.y0 || y >= hh.y1 do continue
		if hh.act != .Page && (y < cp.view_top || y >= cp.view_bottom) do continue // scrolled out of view
		switch hh.act {
		case .Page:
			cp.page, cp.menu, cp.scroll = hh.n, 0, 0
			if cp.page == 2 do cp.next_check, cp.sessions_at = 0, 0
		case .Menu:
			if cp.kind == .Opencode {
				type_slowly("/models" if hh.n == 1 else "/variants", "\r")
				break
			}
			cp.menu = 0 if cp.menu == hh.n else hh.n
			if cp.kind == .Antigravity && cp.menu == 1 || cp.kind == .Codex && cp.menu != 0 do models_load(cp.kind)
		case .Model:
			#partial switch cp.kind {
			case .Codex, .Gemini:
				// The space after Gemini's name closes its list of suggestions, which would take the Enter.
				type_slowly("/model" if hh.arg == "" else fmt.tprintf("/model %s", hh.arg) if cp.kind == .Codex else fmt.tprintf("/model set %s ", hh.arg), "\r")
				if hh.arg != "" do keep(&cp.model, hh.arg)
			case: send(fmt.tprintf("/model %s\r", hh.arg) if hh.arg != "" else "/model\r")
			}
			cp.menu, cp.scroll, cp.next_check = 0, 0, app.now + 0.5
			if cp.kind == .Claude && hh.arg != "" && hh.arg != "default" do keep(&cp.model, hh.arg) // the next answer confirms it
		case .Effort:
			if cp.kind == .Codex {
				// The level goes with a model; without a known one, open Codex's own list.
				type_slowly(fmt.tprintf("/model %s --reasoning=%s", cp.model, hh.arg) if cp.model != "" else "/model", "\r")
				cp.menu = 0
				if cp.model != "" do keep(&cp.set_effort, hh.arg)
				break
			}
			send(fmt.tprintf("/effort %s\r", hh.arg))
			cp.menu, cp.next_check = 0, app.now + 0.5
			cp.picked_effort, cp.picked_at = hh.arg, time.now()
			keep(&cp.set_effort, hh.arg)
		case .Command: send(hh.arg)
		case .Resume:
			if cp.kind == .Gemini {
				type_slowly("/resume", "\r") // its list has no way in from outside
				break
			}
			if cp.kind != .Opencode {
				send(fmt.tprintf("/resume %s", hh.arg))
				break
			}
			// opencode picks sessions by title only: open its list and filter it.
			for s in cp.sessions do if s.id == hh.arg do type_slowly("/sessions", "\r", s.title)
		}
		break
	}
	app.redraw = true
	return true
}

// ---------- plan usage via Claude Code's status line ----------
// The 5-hour and weekly limits live on Anthropic's side; Claude Code hands them to its statusLine
// command on stdin (rate_limits.five_hour / seven_day, percent 0..100, resets_at in epoch seconds).
// `kuraokami claude-status` is that command: it saves the JSON per session for the panel and prints
// a one-line status for Claude Code to show.

claude_status_dir :: proc() -> string {return fmt.tprintf("%s/claude-status", cache_dir())}

// Session ids become file names: letters, digits, '-' and '_' only.
valid_session_id :: proc(s: string) -> bool {
	if len(s) == 0 || len(s) > 128 do return false
	for ch in transmute([]u8)s do if !(ch >= 'a' && ch <= 'z' || ch >= 'A' && ch <= 'Z' || ch >= '0' && ch <= '9' || ch == '-' || ch == '_') do return false
	return true
}

Rate_Window :: struct {
	ok:       bool,
	pct:      f64,
	resets:   i64,
}

Claude_Status :: struct {
	ok:              bool,
	five, week:      Rate_Window,
	spend:           Rate_Window,
	used_usd, limit: f64,
	ctx_size:        i64,
	ctx_pct:         f64,
	effort:          string, // temp
	model:           string, // Antigravity from here on; temp
	quota:           []Named_Window,
	tokens:          [4]i64,
}

jfloat :: proc(o: json.Object, k: string) -> (f64, bool) {
	#partial switch x in o[k] {
	case json.Integer: return f64(x), true
	case json.Float: return f64(x), true
	}
	return 0, false
}

parse_claude_status :: proc(data: string) -> (st: Claude_Status, id: string) {
	v, err := json.parse_string(data, allocator = context.temp_allocator)
	if err != nil do return
	o, ok := v.(json.Object)
	if !ok do return
	st.ok = true
	id = jstr(o, "session_id")
	if rl, rok := o["rate_limits"].(json.Object); rok {
		win :: proc(rl: json.Object, k: string) -> (w: Rate_Window) {
			x, ok := rl[k].(json.Object)
			if !ok do return
			w.pct, w.ok = jfloat(x, "used_percentage")
			w.resets = jnum(x, "resets_at")
			return
		}
		st.five, st.week, st.spend = win(rl, "five_hour"), win(rl, "seven_day"), win(rl, "spend_limit")
		if sp, sok := rl["spend_limit"].(json.Object); sok {
			st.used_usd, _ = jfloat(sp, "used_usd")
			st.limit, _ = jfloat(sp, "limit_usd")
		}
	}
	if cw, cok := o["context_window"].(json.Object); cok {
		st.ctx_size = jnum(cw, "context_window_size")
		st.ctx_pct, _ = jfloat(cw, "used_percentage")
	}
	if ef, eok := o["effort"].(json.Object); eok do st.effort = jstr(ef, "level")
	return
}

status_save :: proc(path: string, data: []u8) {
	_ = os.make_directory_all(claude_status_dir(), {.Read_User, .Write_User, .Execute_User})
	tmp := fmt.tprintf("%s.%d.tmp", path, os.get_pid())
	// Write then rename: the panel never reads a half-written file.
	if os.write_entire_file(tmp, data, {.Read_User, .Write_User}) == nil do _ = os.rename(tmp, path)
}

claude_status_cli :: proc(args: []string) -> int {
	if len(args) > 0 && args[0] == "--install" do return status_install(claude_home(), "claude-status", "Claude Code")
	data, err := os.read_entire_file_from_file(os.stdin, context.allocator)
	if err != nil || len(data) > 4 << 20 do return 0 // print nothing rather than break Claude Code's screen
	st, id := parse_claude_status(string(data))
	if valid_session_id(id) {
		status_save(fmt.tprintf("%s/%s.json", claude_status_dir(), id), data)
	}
	// The line Claude Code shows under its prompt.
	v, _ := json.parse_string(string(data), allocator = context.temp_allocator)
	o, _ := v.(json.Object)
	m, _ := o["model"].(json.Object)
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, jstr(m, "display_name"))
	if st.effort != "" do fmt.sbprintf(&b, " · %s", st.effort)
	if st.ctx_size > 0 do fmt.sbprintf(&b, " · 文脈 %d%%", int(st.ctx_pct + 0.5))
	if st.five.ok do fmt.sbprintf(&b, " · 5時間 %d%%", int(st.five.pct + 0.5))
	if st.week.ok do fmt.sbprintf(&b, " · 週 %d%%", int(st.week.pct + 0.5))
	fmt.println(strings.trim_prefix(strings.to_string(b), " · "))
	return 0
}

// Add {"statusLine": kuraokami <command>} to the agent's settings.json in home, keeping the rest of the
// file byte for byte (the new key is inserted after the opening brace). Refuses to replace a
// status line the user already has.
status_install :: proc(home, command, agent: string) -> int {
	path := fmt.tprintf("%s/settings.json", home)
	data, rerr := os.read_entire_file_from_path(path, context.temp_allocator)
	if rerr != nil && os.exists(path) {
		fmt.eprintfln("kuraokami: could not read %s", path)
		return 1
	}
	text := string(data) if rerr == nil else "{}"
	v, jerr := json.parse_string(text, allocator = context.temp_allocator)
	o, ok := v.(json.Object)
	if jerr != nil || !ok {
		fmt.eprintfln("kuraokami: %s is not a JSON object; add the statusLine by hand:", path)
		fmt.eprintfln(`  "statusLine": {{"type": "command", "command": "kuraokami %s"}}`, command)
		return 1
	}
	if sl, sok := o["statusLine"].(json.Object); sok && strings.contains(jstr(sl, "command"), command) {
		fmt.printfln("%s already uses kuraokami's statusLine; nothing to do.", path)
		return 0
	}
	if "statusLine" in o {
		fmt.eprintfln("kuraokami: %s already has a statusLine; it was left as it is.", path)
		fmt.eprintfln(`To use kuraokami's, set it to {{"type": "command", "command": "kuraokami %s"}}`, command)
		return 1
	}
	exe, eerr := os.get_executable_path(context.temp_allocator)
	if eerr != nil do exe = "kuraokami"
	cmd, _ := json.marshal(fmt.tprintf("%s %s", exe, command), allocator = context.temp_allocator)
	entry := fmt.tprintf(`"statusLine": {{"type": "command", "command": %s}}`, string(cmd))
	brace := strings.index_byte(text, '{')
	out := fmt.tprintf("%s\n  %s%s%s", text[:brace + 1], entry, "," if len(o) > 0 else "\n", text[brace + 1:])
	_ = os.make_directory_all(home)
	// The file may hold keys (`env`): nobody else may read the copy, either.
	if rerr == nil do _ = os.write_entire_file(fmt.tprintf("%s.kuraokami-backup", path), data, {.Read_User, .Write_User})
	if !file_replace(path, out) {
		fmt.eprintfln("kuraokami: could not write %s", path)
		return 1
	}
	fmt.printfln("added the statusLine to %s (backup: %s.kuraokami-backup).", path, path)
	fmt.printfln("%s sessions started from now on report plan usage to kuraokami.", agent)
	return 0
}

@(private = "file")
// The session of the transcript being followed; "" before the first answer.
claude_session_id :: proc() -> string {
	id := strings.trim_suffix(cp.path[strings.last_index_byte(cp.path, '/') + 1:], ".jsonl")
	return id if valid_session_id(id) else ""
}

read_status :: proc() {
	cp.status, cp.status_at = {}, {}
	own := fmt.tprintf("%s.json", claude_session_id())
	path := fmt.tprintf("%s/%s", claude_status_dir(), own)
	data, err := os.read_entire_file_from_path(path, context.temp_allocator)
	if err == nil && len(data) <= 4 << 20 {
		cp.status, _ = parse_claude_status(string(data))
		cp.status_at, _ = os.modification_time_by_path(path)
	}
	st := &cp.status
	has := st.five.ok || st.week.ok || st.spend.ok
	if st.ctx_pct > 0 && !has do return // an API key: no plan
	// Plan limits belong to the account: another session may have heard newer ones.
	fis, _ := os.read_all_directory_by_path(claude_status_dir(), context.temp_allocator)
	slice.sort_by(fis, proc(a, b: os.File_Info) -> bool {return time.diff(b.modification_time, a.modification_time) > 0})
	for fi in fis[:min(len(fis), 5)] { 	// newest first
		if has && time.diff(cp.status_at, fi.modification_time) <= 0 do break
		if fi.name == own || strings.has_prefix(fi.name, "agy-") || !strings.has_suffix(fi.name, ".json") || fi.size > 4 << 20 do continue
		text, rerr := os.read_entire_file_from_path(fi.fullpath, context.temp_allocator)
		if rerr != nil do continue
		o, _ := parse_claude_status(string(text))
		if !o.five.ok && !o.week.ok && !o.spend.ok do continue
		st.five, st.week = newer_window(st.five, o.five), newer_window(st.week, o.week)
		if o.spend.ok do st.spend, st.used_usd, st.limit = o.spend, o.used_usd, o.limit
		break
	}
}

// b was saved later, but maybe only repeats an old value: within one window usage never goes down.
newer_window :: proc(a, b: Rate_Window) -> Rate_Window {
	if !b.ok || a.ok && a.resets == b.resets && a.pct > b.pct do return a
	return b
}

// "14:30" today, "12/27 10:00" otherwise.
time_left :: proc(s: i64) -> string {
	if s >= 86400 do return fmt.tprintf("あと %d日%d時間", s / 86400, s % 86400 / 3600)
	if s >= 3600 do return fmt.tprintf("あと %d時間%d分", s / 3600, s % 3600 / 60)
	if s >= 60 do return fmt.tprintf("あと %d分", s / 60)
	return fmt.tprintf("あと %d秒", s)
}

reset_time :: proc(at: i64) -> string {
	t := libc.time_t(at)
	tm := libc.localtime(&t)
	if tm == nil do return ""
	now := libc.time(nil)
	if at - i64(now) < 20 * 3600 do return fmt.tprintf("%02d:%02d", tm.tm_hour, tm.tm_min)
	return fmt.tprintf("%d/%d %02d:%02d", tm.tm_mon + 1, tm.tm_mday, tm.tm_hour, tm.tm_min)
}
