package kuraokami

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

// `kuraokami ctl ...`: send args to $KURAOKAMI_SOCKET and print the reply.
ctl_client :: proc(args: []string) -> int {
	path := os.get_env("KURAOKAMI_SOCKET", context.temp_allocator)
	if path == "" {
		fmt.eprintln("kuraokami ctl: KURAOKAMI_SOCKET is not set (run this inside a kuraokami pane)")
		return 2
	}
	if len(args) > 0 && args[0] == "run" do return ctl_run(path, args[1:])
	reply, ok := ctl_request(path, args)
	if !ok {
		fmt.eprintln("kuraokami ctl: cannot connect to", path)
		return 2
	}
	if strings.has_prefix(reply, "error:") {
		fmt.eprint(reply)
		return 1
	}
	fmt.print(reply)
	return 0
}

// The options of `ctl run`, as the request the window takes: run, pane, directory, where, seconds, PATH, command...
ctl_run_request :: proc(args: []string) -> (req: []string, ok: bool) {
	where_, secs := "right", "0"
	rest := args
	for len(rest) > 0 && strings.has_prefix(rest[0], "--") {
		o := rest[0]
		rest = rest[1:]
		switch {
		case o == "--": break
		case o == "--right" || o == "--down" || o == "--tab": where_ = o[2:]; continue
		case strings.has_prefix(o, "--timeout="):
			secs = o[len("--timeout="):]
			if v, num := strconv.parse_f64(secs); !num || v <= 0 do return
			continue
		case: return
		}
		break
	}
	if len(rest) == 0 do return
	cwd, _ := os.get_working_directory(context.temp_allocator)
	out := make([dynamic]string, context.temp_allocator)
	append(&out, "run", os.get_env("KURAOKAMI_PANE_ID", context.temp_allocator), cwd, where_, secs, os.get_env("PATH", context.temp_allocator))
	append(&out, ..rest)
	return out[:], true
}

ctl_run :: proc(path: string, args: []string) -> int {
	req, good := ctl_run_request(args)
	if !good {
		fmt.eprintln("usage: kuraokami ctl run [--right|--down|--tab] [--timeout=secs] <command...>")
		return 125
	}
	reply, ok := ctl_request(path, req)
	if !ok {
		fmt.eprintln("kuraokami ctl: cannot connect to", path)
		return 125
	}
	nl := strings.index_byte(reply, '\n')
	if nl >= 0 && strings.has_prefix(reply, "exit ") {
		if code, num := strconv.parse_int(reply[5:nl]); num {
			fmt.print(reply[nl + 1:])
			return code
		}
	}
	fmt.eprint(reply if reply != "" else "error: the window was closed\n")
	return 124 if strings.has_prefix(reply, "error: timeout") else 125
}

// `kuraokami agent-state <working|blocked|idle|done|clear> [detail]`: report the state of the agent
// running in this terminal (OSC 7700).
agent_state_cli :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln("usage: kuraokami agent-state <working|blocked|idle|done|clear> [detail]")
		return 2
	}
	detail := strings.join(args[1:], " ", context.temp_allocator)
	clean, _ := strings.replace_all(detail, "\x07", "", context.temp_allocator)
	clean, _ = strings.replace_all(clean, "\x1b", "", context.temp_allocator)
	seq := fmt.tprintf("\x1b]7700;%s;%s\x07", args[0], clean)
	if !tty_write(seq) {
		fmt.eprintln("kuraokami agent-state: no terminal")
		return 1
	}
	return 0
}
