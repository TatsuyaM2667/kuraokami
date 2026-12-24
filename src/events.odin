package kuraokami

import "core:fmt"
import "core:strings"

// event-command: runs a program when a pane changes its directory or closes:
//   <command> cwd <pane id> <directory>
//   <command> close <pane id> exit|closed|window
// The values are arguments, never shell text. KURAOKAMI_SOCKET is set, so `kuraokami ctl` works in it.

CWD_EVENT_EVERY :: 0.25 // seconds, per pane: OSC 7 in a loop must not start a program each time

event_argv :: proc(args: ..string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	// On Windows the control pipe is in our own environment (main): there is no `env` program.
	when ODIN_OS != .Windows do append(&out, "env", fmt.tprintf("KURAOKAMI_SOCKET=%s", app.ctl_path))
	for w, i in command_words(cfg.event_command) do append(&out, expand_home(w) if i == 0 else w)
	append(&out, ..args)
	return out[:]
}

event_close :: proc(n: ^Node, reason: string) {
	if cfg.event_command != "" do spawn_detached(event_argv("close", fmt.tprint(n.term.pane_id), reason))
}

// The directory of n as of now. The first one is where the pane started, no change.
event_cwd :: proc(n: ^Node, cwd: string) {
	if cwd == "" || cwd == n.cwd_told do return
	if n.cwd_told != "" && cfg.event_command != "" {
		if left := n.cwd_time + CWD_EVENT_EVERY - app.now; left > 0 {
			app.event_wait = min(app.event_wait, left) // come back for the last one of a burst
			return
		}
		n.cwd_time = app.now
		spawn_detached(event_argv("cwd", fmt.tprint(n.term.pane_id), cwd))
	}
	delete(n.cwd_told)
	n.cwd_told = strings.clone(cwd)
}

// Milliseconds until a held back event is due, or -1.
event_tick :: proc() -> i32 {return -1 if app.event_wait > CWD_EVENT_EVERY else i32(app.event_wait * 1000) + 1}
