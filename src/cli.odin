package kuraokami

import "core:fmt"
import "core:os"
import "core:strings"

// `kuraokami ctl ...`: send args to $KURAOKAMI_SOCKET and print the reply.
ctl_client :: proc(args: []string) -> int {
	path := os.get_env("KURAOKAMI_SOCKET", context.temp_allocator)
	if path == "" {
		fmt.eprintln("kuraokami ctl: KURAOKAMI_SOCKET is not set (run this inside a kuraokami pane)")
		return 2
	}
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
