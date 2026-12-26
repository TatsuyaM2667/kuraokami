package kuraokami

import "core:encoding/base64"
import "core:fmt"
import "core:strings"
import "core:sync"
import sdl "vendor:sdl3"

// XDG activation: on Wayland a new window gets the keyboard only with a token from the window in use. A
// program in a pane asks for one with OSC 5524 (kitty 1.0) and hands it to what it starts. The Wayland half is
// activation_linux.odin. Every request gets exactly one reply.

TOKEN_INPUT :: 10 // seconds: a key or button pressed in the pane before that does not count
TOKEN_WAIT :: 5 // seconds for the compositor

activation_id :: proc(id: string) -> bool {
	if len(id) < 1 || len(id) > 64 do return false
	for c in transmute([]u8)id do switch c {
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_', '-', '+', '.':
	case: return false
	}
	return true
}

activation_error :: proc(id, code: string) -> string {return fmt.tprintf("\x1b]5524;i=%s:e=%s\x1b\\", id, code)}

// OSC 5524 ; i=id[:p=?]. Caller holds t.mu; the UI thread answers a request (activation_serve).
activation_command :: proc(t: ^Term, s: string) {
	meta, id, query := s, "", false
	if i := strings.index_byte(s, ';'); i >= 0 do meta = s[:i]
	for part in strings.split_iterator(&meta, ":") {
		i := strings.index_byte(part, '=')
		if i < 0 do return
		switch part[:i] {
		case "i": id = part[i + 1:]
		case "p":
			if part[i + 1:] != "?" do return
			query = true
		}
	}
	if !activation_id(id) do return
	switch {
	case query: reply(t, fmt.tprintf("\x1b]5524;i=%s:p=?;ok\x1b\\", id))
	case t.token_id != "": reply(t, activation_error(id, "EFAILED")) // one at a time
	case: t.token_id = strings.clone(id)
	}
}

// Why a pane may not have a token now, or "".
activation_refusal :: proc(focused: bool, since_input: f64) -> string {
	if !focused do return "ENOTFOCUSED"
	if since_input > TOKEN_INPUT do return "ENOINPUT"
	return ""
}

@(private = "file")
refusal_of :: proc(t: ^Term) -> string {
	since := app.now - t.pressed if t.pressed > 0 else max(f64)
	return activation_refusal(t == focused() && sdl.GetKeyboardFocus() == app.window, since)
}

@(private = "file")
answer :: proc(t: ^Term, token, err: string) {
	sync.mutex_lock(&t.mu)
	id := strings.clone(t.token_id, context.temp_allocator)
	delete(t.token_id)
	t.token_id = ""
	sync.mutex_unlock(&t.mu)
	if t == app.token_term do app.token_term = nil
	msg := activation_error(id, err)
	if err == "" do msg = fmt.tprintf("\x1b]5524;i=%s;%s\x1b\\", id, base64.encode(transmute([]u8)token, allocator = context.temp_allocator))
	pty_write(t, transmute([]u8)msg)
}

// A pane has asked.
activation_serve :: proc(t: ^Term) {
	if t == app.token_term do return
	err := refusal_of(t)
	if err == "" do err = "EFAILED" if app.token_term != nil else token_request(app.window)
	if err != "" {answer(t, "", err); return}
	app.token_term, app.token_since = t, app.now
	activation_tick()
}

// Milliseconds until the compositor's answer should be looked for again, or -1.
activation_tick :: proc() -> i32 {
	token, done := token_poll()
	t := app.token_term
	if t == nil do return -1
	if !done {
		if app.now - app.token_since < TOKEN_WAIT do return 50
		token_drop()
		answer(t, "", "ETIMEDOUT")
		return -1
	}
	err := refusal_of(t) // the user may have gone elsewhere meanwhile
	if err == "" && token == "" do err = "EFAILED"
	answer(t, token, err)
	return -1
}

// The pane closes.
activation_forget :: proc(t: ^Term) {
	if t != app.token_term do return
	token_drop()
	app.token_term = nil
}
