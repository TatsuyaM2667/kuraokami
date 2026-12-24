package kuraokami

import "core:c"
import "core:math"
import sdl "vendor:sdl3"

// Touch screens: a tap is a click, a moving finger scrolls (and the view runs on when it is lifted), a finger
// that rests before it moves selects. On the tab bar, sidebars and dividers a finger is simply the mouse.
// shortcut: one finger; others are ignored. Pinch to zoom would go here.

TOUCH_SLOP :: 10 // points a finger may move and still tap
TOUCH_HOLD :: 0.4 // seconds of rest before a move selects
FLING_TAU :: 0.33 // how fast the run-on slows down
FLING_MIN :: 2 // lines per second at which it stops

Touch_Mode :: enum u8 {None, Pending, Scroll, Mouse}

touch: struct {
	mode:        Touch_Mode,
	finger:      sdl.FingerID,
	start, at:   [2]f32, // window coordinates
	since, last: f64,
	speed:       f32, // lines per second, smoothed
	accum:       f32,
	clicks:      u8,
	tap_at:      [2]f32,
	tap_time:    f64,
}

touch_event :: proc(e: sdl.TouchFingerEvent) {
	if e.type != .FINGER_DOWN && (touch.mode == .None || e.fingerID != touch.finger) do return
	w, h: c.int
	_ = sdl.GetWindowSize(app.window, &w, &h)
	touch_at(e.type, e.fingerID, {e.x * f32(w), e.y * f32(h)})
}

touch_at :: proc(type: sdl.EventType, finger: sdl.FingerID, p: [2]f32) {
	#partial switch type {
	case .FINGER_DOWN:
		if touch.mode != .None do return
		running := abs(touch.speed) > 0
		touch.speed, touch.accum = 0, 0 // a finger stops the run-on
		touch.finger, touch.start, touch.at = finger, p, p
		touch.since, touch.last = app.now, app.now
		touch.mode = .Pending
		app.last_input = app.now
		if touch_on_controls(p) {
			touch.mode = .Mouse
			touch_button(true, p)
		} else if running do touch.mode = .Scroll // stopping is no tap
	case .FINGER_MOTION:
		d := p - touch.start
		if touch.mode == .Pending && math.sqrt(d.x * d.x + d.y * d.y) >= TOUCH_SLOP {
			if app.now - touch.since >= TOUCH_HOLD {
				touch.mode = .Mouse
				touch.clicks = 0
				touch_button(true, touch.start)
			} else do touch.mode = .Scroll
			touch.at = p // the slop is not scrolled
			touch.last = app.now
		}
		if touch.mode == .Mouse {
			m: sdl.MouseMotionEvent
			m.state, m.x, m.y = {.LEFT}, p.x, p.y
			on_mouse_motion(m)
		} else if touch.mode == .Scroll {
			lines := (p.y - touch.at.y) * app.density / f32(fonts.cell_h)
			dt := f32(max(app.now - touch.last, 0.001))
			touch.speed += (lines / dt - touch.speed) * min(dt / 0.05, 1)
			touch_scroll(lines)
			touch.at, touch.last = p, app.now
		}
	case .FINGER_UP, .FINGER_CANCELED:
		mode := touch.mode
		touch.mode = .None
		if mode == .Mouse do touch_button(false, p)
		if mode == .Pending && type == .FINGER_UP {
			d := p - touch.tap_at
			again := app.now - touch.tap_time < 0.4 && abs(d.x) + abs(d.y) < 3 * TOUCH_SLOP
			touch.clicks = touch.clicks % 3 + 1 if again else 1
			touch.tap_at, touch.tap_time = p, app.now
			touch_button(true, p)
			touch_button(false, p)
		}
		if mode != .Scroll || type == .FINGER_CANCELED || !cfg.animation || app.now - touch.last > 0.1 do touch.speed = 0
		app.mouse_px = {-1, -1} // nothing hovers once the finger is gone
		app.redraw = true
	}
}

touch_button :: proc(down: bool, p: [2]f32) {
	e: sdl.MouseButtonEvent
	e.button, e.down, e.clicks, e.x, e.y = 1, down, max(touch.clicks, 1), p.x, p.y
	app.mouse_px = p * app.density
	on_mouse_button(e)
}

// Where a finger drags or presses something other than text.
touch_on_controls :: proc(p: [2]f32) -> bool {
	px, py := int(p.x * app.density), int(p.y * app.density)
	n := pane_at(px, py)
	return app.palette_on || n == nil || on_dock_divider(px, py) || pane_divider_at(px, py) != nil
}

// Moves the pane under the first touch by whole steps, as the wheel does: programs that read the mouse
// expect a notch for about three lines.
touch_scroll :: proc(lines: f32) {
	n := pane_at(int(touch.start.x * app.density), int(touch.start.y * app.density))
	if n == nil do return
	step := f32(3) if n.term.mouse_mode != 0 else 1
	touch.accum += lines
	k := math.trunc(touch.accum / step)
	if k == 0 do return
	touch.accum -= k * step
	e: sdl.MouseWheelEvent
	e.mouse_x, e.mouse_y, e.y = touch.start.x, touch.start.y, k * step / 3
	on_wheel(e)
}

// The run-on after a finger was lifted; true while it moves.
touch_fling :: proc(dt: f64) -> bool {
	if touch.mode != .None || touch.speed == 0 do return false
	touch_scroll(touch.speed * f32(dt))
	touch.speed *= f32(math.exp(-dt / FLING_TAU))
	if abs(touch.speed) < FLING_MIN do touch.speed = 0
	return touch.speed != 0
}
