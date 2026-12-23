package kuraokami

import "core:c"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sys/posix"

@(private = "file")
proc_read :: proc(path: string) -> string {
	fd := posix.open(strings.clone_to_cstring(path, context.temp_allocator), {.CLOEXEC})
	if fd < 0 do return ""
	defer posix.close(fd)
	out := make([dynamic]u8, context.temp_allocator)
	buf: [8192]u8
	for {
		n := posix.read(fd, &buf[0], len(buf))
		if n <= 0 do break
		append(&out, ..buf[:n])
	}
	return string(out[:])
}

@(private = "file")
proc_names :: proc(path: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	d := posix.opendir(strings.clone_to_cstring(path, context.temp_allocator))
	if d == nil do return nil
	defer posix.closedir(d)
	for e := posix.readdir(d); e != nil; e = posix.readdir(d) {
		name := string(cstring(&e.d_name[0]))
		if name != "" && name[0] >= '0' && name[0] <= '9' do append(&out, strings.clone(name, context.temp_allocator))
	}
	return out[:]
}

// Fills in the TCP ports that processes started from each pane listen on. Runs on its own thread.
ports_scan :: proc(panes: []Ports_Pane) {
	defer free_all(context.temp_allocator)
	for &p in panes do p.ports = {}
	listening := make(map[int]u16, context.temp_allocator) // socket inode -> port
	for file in ([?]string{"/proc/net/tcp", "/proc/net/tcp6"}) {
		text := proc_read(file)
		for line in strings.split_lines_iterator(&text) {
			f := strings.fields(line, context.temp_allocator)
			if len(f) < 10 || f[3] != "0A" do continue
			port, ok1 := strconv.parse_uint(f[1][strings.last_index_byte(f[1], ':') + 1:], 16)
			inode, ok2 := strconv.parse_int(f[9], 10)
			if ok1 && ok2 && inode != 0 do listening[inode] = u16(port)
		}
	}
	if len(listening) == 0 do return
	Proc :: struct {
		parent, session: int,
	}
	procs := make(map[int]Proc, context.temp_allocator)
	for name in proc_names("/proc") {
		pid, _ := strconv.parse_int(name, 10)
		s := proc_read(fmt.tprintf("/proc/%s/stat", name))
		i := strings.last_index_byte(s, ')') // the command name may contain anything
		if i < 0 do continue
		f := strings.fields(s[i + 1:], context.temp_allocator)
		if len(f) < 4 do continue
		parent, _ := strconv.parse_int(f[1], 10)
		session, _ := strconv.parse_int(f[3], 10)
		procs[pid] = {parent, session}
	}
	for pid, pr in procs do for &pane in panes {
		// Same session as the pane's shell, or a descendant that made its own.
		mine := pr.session == pane.pid
		for q, depth := pid, 0; !mine && q > 1 && depth < 64; depth += 1 {
			if q == pane.pid do mine = true
			q = procs[q].parent
		}
		if !mine do continue
		for fd in proc_names(fmt.tprintf("/proc/%d/fd", pid)) {
			buf: [64]u8
			n := posix.readlink(fmt.ctprintf("/proc/%d/fd/%s", pid, fd), raw_data(buf[:]), c.size_t(len(buf)))
			if n <= 9 || string(buf[:8]) != "socket:[" do continue
			inode, _ := strconv.parse_int(string(buf[8:n - 1]), 10)
			if port, ok := listening[inode]; ok do ports_add(&pane.ports, port)
		}
		break
	}
}
