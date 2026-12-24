package kuraokami

import "core:fmt"
import "core:strings"
import "core:sync"

// follow-container: a split or a new tab of a pane that is inside a container goes into the same container.
// The command is typed into a normal shell, like the one that opened the first container.

// Only letters that mean nothing to a shell. The command line a pane reports can be forged by any program in
// it, so nothing of it is typed again except names that pass this.
plain_word :: proc(s: string) -> bool {
	if s == "" || s[0] == '-' || len(s) > 128 do return false
	for c in s do switch c {
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_', '.', '-', ':', '/':
	case: return false
	}
	return true
}

// The command that opens a shell in the container cmd went into, or "" if that cannot be told for sure.
container_entry :: proc(cmd: string) -> string {
	w := strings.fields(cmd, context.temp_allocator)
	if len(w) < 2 || len(cmd) >= 200 do return "" // cut off when it was reported
	tool, verb := w[0], w[1]
	w = w[2:]
	// The next word, as the value of an option.
	take :: proc(w: []string, i: ^int, ok: ^bool) -> string {
		i^ += 1
		if i^ < len(w) && plain_word(w[i^]) do return w[i^]
		ok^ = false
		return ""
	}
	user, name, namespace, part: string
	ok := true
	switch tool {
	case "distrobox", "toolbox":
		if verb != "enter" do return ""
		for i := 0; i < len(w); i += 1 {
			if w[i] == "--" || w[i] == "-e" do break
			if w[i] == "-n" || w[i] == "--name" || w[i] == "-c" || w[i] == "--container" do name = take(w, &i, &ok)
			else if plain_word(w[i]) && name == "" do name = w[i]
			else do return ""
		}
		return "" if !ok else strings.trim_space(fmt.tprintf("%s enter %s", tool, name))
	case "docker", "podman", "nerdctl", "kubectl":
	case: return ""
	}
	if verb == "run" && tool != "kubectl" {
		for i := 0; i < len(w); i += 1 {
			if strings.has_prefix(w[i], "--name=") do name = w[i][7:]
			else if w[i] == "--name" do name = take(w, &i, &ok)
		}
		if !ok || !plain_word(name) do return ""
		return fmt.tprintf("%s exec -it %s sh", tool, name)
	}
	if verb != "exec" do return ""
	i := 0
	loop: for ; i < len(w); i += 1 {
		switch w[i] {
		case "-i", "-t", "-it", "-ti", "--interactive", "--tty", "--stdin", "--privileged":
		case "-u", "--user": user = take(w, &i, &ok)
		case "-n", "--namespace": namespace = take(w, &i, &ok)
		case "-c", "--container": part = take(w, &i, &ok)
		case "-w", "--workdir", "-e", "--env": i += 1
		case: break loop // the name, or an option that may point somewhere else
		}
	}
	if !ok || i >= len(w) || !plain_word(w[i]) do return ""
	name = w[i]
	shell := "sh"
	for x in w[i + 1:] do if x != "--" {
		switch x[strings.last_index_byte(x, '/') + 1:] {
		case "bash", "zsh", "fish", "ash", "dash", "ksh": if plain_word(x) do shell = x
		}
		break
	}
	if tool == "kubectl" {
		if user != "" || (i + 1 < len(w) && w[i + 1] != "--") do return "" // an option after the name: which container?
		ns := fmt.tprintf("-n %s ", namespace) if namespace != "" else ""
		c := fmt.tprintf("-c %s ", part) if part != "" else ""
		return fmt.tprintf("kubectl exec -it %s%s%s -- %s", ns, c, name, shell)
	}
	if namespace != "" || part != "" do return ""
	return fmt.tprintf("%s exec -it %s%s %s", tool, fmt.tprintf("-u %s ", user) if user != "" else "", name, shell)
}

// `to` was opened from `from`.
follow_container :: proc(from, to: ^Term) {
	if !cfg.follow_container || from == nil || to == nil do return
	sync.mutex_lock(&from.mu)
	place := place_update(from)
	entry := ""
	// Only while that container is the innermost place: inside it, someone may have gone further.
	if n := len(from.contexts); n > 0 && from.contexts[n - 1].id == OWN_CONTEXT do entry = strings.clone(from.container, context.temp_allocator)
	sync.mutex_unlock(&from.mu)
	if place.kind != .Container do return
	if entry == "" {show_toast("このコンテナへの入り方が分からないので、外側で開きました"); return}
	// shortcut: line editors turn on bracketed paste when they start to read; bash before 5.1 does not, and stays outside.
	sync.mutex_lock(&to.mu)
	defer sync.mutex_unlock(&to.mu)
	line := fmt.tprintf(" %s\r", entry) // the space keeps it out of the history where that is set
	if to.bracketed do reply(to, line)
	else do to.typed = strings.clone(line)
}
