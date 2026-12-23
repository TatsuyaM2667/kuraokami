#+build linux, darwin, freebsd, openbsd, netbsd
package kuraokami

import "core:c"
import "core:c/libc"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:thread"

when ODIN_OS == .Darwin {
	foreign import libc_ "system:System"
	TIOCSWINSZ :: 0x80087467
} else when ODIN_OS == .Linux {
	foreign import libc_ "system:c"
	TIOCSWINSZ :: 0x5414
} else {
	// BSDs: forkpty lives in libutil; ioctl numbers follow the BSD encoding.
	foreign import libc_ {"system:c", "system:util"}
	TIOCSWINSZ :: 0x80087467
}

@(default_calling_convention = "c")
foreign libc_ {
	forkpty :: proc(amaster: ^c.int, name: cstring, termp: rawptr, winp: rawptr) -> c.int ---
	ioctl :: proc(fd: c.int, req: c.ulong, #c_vararg args: ..any) -> c.int ---
	execvp :: proc(file: cstring, argv: [^]cstring) -> c.int ---
	setenv :: proc(name, value: cstring, overwrite: c.int) -> c.int ---
	unsetenv :: proc(name: cstring) -> c.int ---
	chdir :: proc(path: cstring) -> c.int ---
	_exit :: proc(code: c.int) -> ! ---
	read :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
	write :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
	close :: proc(fd: c.int) -> c.int ---
	kill :: proc(pid: c.int, sig: c.int) -> c.int ---
	unlink :: proc(path: cstring) -> c.int ---
	readlink :: proc(path: cstring, buf: [^]u8, n: c.size_t) -> c.ssize_t ---
	fork :: proc() -> c.int ---
	waitpid :: proc(pid: c.int, status: ^c.int, options: c.int) -> c.int ---
}

Winsize :: struct {
	row, col, xpixel, ypixel: u16,
}

Pty :: struct {
	fd:  i32,
	pid: i32,
}

platform_init :: proc() {
	libc.setlocale(.ALL, "") // xkb compose / dead keys need the user's locale
	posix.signal(.SIGCHLD, auto_cast posix.SIG_IGN) // auto-reap shells and helpers
}

pty_spawn :: proc(t: ^Term, cwd: string, argv_s: []string, env: [][2]string = nil) -> bool {
	ws := Winsize{u16(t.rows), u16(t.cols), u16(t.cols * t.cell_w), u16(t.rows * t.cell_h)}
	// Everything the child needs is prepared before fork (no allocation after fork).
	argv: [64]cstring
	n := 0
	for part in argv_s {
		if n >= len(argv) - 1 do break
		argv[n] = strings.clone_to_cstring(part, context.temp_allocator)
		n += 1
	}
	if n == 0 do return false
	cwd_c := strings.clone_to_cstring(cwd, context.temp_allocator) if cwd != "" else nil
	env_c := make([][2]cstring, len(env), context.temp_allocator)
	for e, i in env do env_c[i] = {strings.clone_to_cstring(e[0], context.temp_allocator), strings.clone_to_cstring(e[1], context.temp_allocator)}
	fd: c.int
	pid := forkpty(&fd, nil, nil, &ws)
	if pid < 0 do return false
	if pid == 0 {
		posix.signal(.SIGCHLD, auto_cast posix.SIG_DFL) // shells need default SIGCHLD for job control
		setenv("TERM", "xterm-256color", 1)
		setenv("COLORTERM", "truecolor", 1)
		setenv("TERM_PROGRAM", "kuraokami", 1)
		setenv("TERM_PROGRAM_VERSION", VERSION, 1)
		unsetenv("TERMINFO")
		for e in env_c do setenv(e[0], e[1], 1)
		if cwd_c != nil do chdir(cwd_c)
		execvp(argv[0], &argv[0])
		_exit(127)
	}
	cloexec(fd)
	t.pty = {fd, pid}
	return true
}

// Whether there is something to read (or the end) within `ms`.
pty_wait :: proc(t: ^Term, ms: i32) -> bool {
	p := posix.pollfd{fd = posix.FD(t.pty.fd), events = {.IN}}
	return posix.poll(&p, 1, ms) != 0 // an error counts: read reports it
}

pty_read :: proc(t: ^Term, buf: []u8) -> int {
	return int(read(t.pty.fd, raw_data(buf), uint(len(buf))))
}

pty_resize :: proc(t: ^Term) {
	ws := Winsize{u16(t.rows), u16(t.cols), u16(t.cols * t.cell_w), u16(t.rows * t.cell_h)}
	ioctl(t.pty.fd, TIOCSWINSZ, &ws)
}

// Blocking write; only the per-pane writer thread calls this (see pty_queue.odin).
pty_write_raw :: proc(t: ^Term, data: []u8) -> bool {
	d := data
	for len(d) > 0 {
		n := write(t.pty.fd, raw_data(d), uint(len(d)))
		if n <= 0 do return false
		d = d[n:]
	}
	return true
}

// Called once every thread is done with the Term: only then may the fd number be reused.
pty_free :: proc(t: ^Term) {
	close(t.pty.fd)
}

// Hang up the session (shell + foreground job). The fd stays open until pty_free so that the
// reader/writer threads can never touch a reused fd number.
pty_close :: proc(t: ^Term) {
	if t.exited do return // exited pids are auto-reaped and may be reused
	fg := posix.tcgetpgrp(posix.FD(t.pty.fd))
	if fg > 0 && i32(fg) != t.pty.pid do kill(-i32(fg), 1)
	kill(t.pty.pid, 1)
}

// Current directory of the shell (fallback when OSC 7 is not emitted).
pty_cwd :: proc(t: ^Term) -> string {
	when ODIN_OS == .Linux {
		buf: [4096]u8
		link := fmt.ctprintf("/proc/%d/cwd", t.pty.pid)
		n := readlink(link, &buf[0], len(buf))
		if n > 0 do return strings.clone(string(buf[:n]), context.temp_allocator)
	}
	return ""
}

// A program (not the shell) owns the terminal right now.
pty_busy :: proc(t: ^Term) -> bool {
	if t.exited do return false
	fg := i32(posix.tcgetpgrp(posix.FD(t.pty.fd)))
	return fg > 0 && fg != t.pty.pid
}

// Current directory of the foreground job: after `cd dir && claude` the shell has not reported dir yet.
pty_job_cwd :: proc(t: ^Term) -> string {
	when ODIN_OS == .Linux {
		buf: [4096]u8
		n := readlink(fmt.ctprintf("/proc/%d/cwd", i32(posix.tcgetpgrp(posix.FD(t.pty.fd)))), &buf[0], len(buf))
		if n > 0 do return strings.clone(string(buf[:n]), context.temp_allocator)
	}
	return ""
}

// Fire-and-forget helper process (notify-send, osascript). Arguments go to execvp as argv, never through a
// shell. Double fork: the middle child exits at once and is reaped here, the helper is adopted by init,
// so finished helpers do not stay around as zombies for the life of the terminal.
spawn_detached :: proc(args: []string) {
	argv: [16]cstring
	for a, i in args[:min(len(args), 15)] do argv[i] = strings.clone_to_cstring(a, context.temp_allocator)
	pid := fork()
	if pid == 0 {
		if fork() == 0 do execvp(argv[0], &argv[0])
		_exit(0)
	}
	if pid > 0 {
		st: c.int
		for waitpid(pid, &st, 0) < 0 && posix.errno() == .EINTR {}
	}
}

// Notification text can come from any program's output (OSC 9 / 777), so it is data, never code: on macOS
// it is passed as an argument of the AppleScript, not pasted into its source; notify-send gets the body
// with its markup characters escaped.
notify :: proc(title, body: string) {
	when ODIN_OS == .Darwin {
		spawn_detached({"osascript", "-e", "on run argv", "-e", "display notification (item 2 of argv) with title (item 1 of argv)", "-e", "end run", title, body})
	} else {
		spawn_detached({"notify-send", "--", title, notify_markup_escape(body)})
	}
}

notify_markup_escape :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for r in s {
		switch r {
		case '&': strings.write_string(&b, "&amp;")
		case '<': strings.write_string(&b, "&lt;")
		case '>': strings.write_string(&b, "&gt;")
		case: strings.write_rune(&b, r)
		}
	}
	return strings.to_string(b)
}

shm_read :: proc(name: string, size: int) -> ([]u8, bool) {
	cname := strings.clone_to_cstring(name, context.temp_allocator)
	when ODIN_OS == .Darwin do fd := posix.shm_open(cname, {})
	else do fd := posix.shm_open(cname, {}, {})
	if fd < 0 do return nil, false
	// Mapping past the end of the object would SIGBUS the whole terminal: trust only its real size.
	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK || int(st.st_size) < size || !posix.S_ISREG(st.st_mode) {
		close(i32(fd))
		return nil, false
	}
	ptr := posix.mmap(nil, uint(size), {.READ}, {.SHARED}, fd, 0)
	close(i32(fd))
	posix.shm_unlink(cname)
	if ptr == posix.MAP_FAILED do return nil, false
	out := make([]u8, size)
	copy(out, ([^]u8)(ptr)[:size])
	posix.munmap(ptr, uint(size))
	return out, true
}

// Reads an image file named by a kitty graphics command (t=f / t=t), which any program's output can send.
// The system-path rule is applied to the path with symlinks resolved, and the checks after that are made
// on the opened descriptor, so a symlink in /tmp to /proc/self/environ, or a file swapped between the
// check and the read, cannot get past them. O_NONBLOCK keeps a FIFO from blocking the reader thread.
read_image_file :: proc(path: string) -> ([]u8, string) {
	real := posix.realpath(strings.clone_to_cstring(path, context.temp_allocator))
	if real == nil do return nil, "ENOENT:cannot read file"
	resolved := strings.clone(string(real), context.temp_allocator)
	libc.free(rawptr(real))
	if e := system_path(resolved); e != "" do return nil, e
	fd := posix.open(strings.clone_to_cstring(resolved, context.temp_allocator), {.NOFOLLOW, .NONBLOCK, .CLOEXEC})
	if fd < 0 do return nil, "ENOENT:cannot read file"
	defer posix.close(fd)
	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK || !posix.S_ISREG(st.st_mode) do return nil, "EPERM:not a regular file"
	size := int(st.st_size)
	if size > MAX_IMAGE_FILE do return nil, "EFBIG:file too large"
	buf := make([]u8, size)
	n := 0
	for n < size {
		k := posix.read(fd, raw_data(buf[n:]), uint(size - n))
		if k < 0 && posix.errno() == .EINTR do continue
		if k <= 0 do break
		n += int(k)
	}
	return buf[:n], ""
}

remove_file :: proc(path: string) {
	unlink(strings.clone_to_cstring(path, context.temp_allocator))
}


// ---------- quick terminal IPC (unix socket in XDG_RUNTIME_DIR) ----------

quick_socket_path :: proc() -> string {
	dir := os.get_env("XDG_RUNTIME_DIR", context.temp_allocator)
	if dir == "" do return fmt.tprintf("/tmp/kuraokami-quick-%d.sock", posix.getuid())
	return fmt.tprintf("%s/kuraokami-quick.sock", dir)
}

quick_addr :: proc() -> (addr: posix.sockaddr_un, ok: bool) {
	p := quick_socket_path()
	if len(p) >= len(addr.sun_path) do return addr, false
	addr.sun_family = .UNIX
	for i in 0 ..< len(p) do addr.sun_path[i] = c.char(p[i])
	return addr, true
}

// Ask a running quick terminal to toggle. Returns false if none is running.
quick_send_toggle :: proc() -> bool {
	addr, ok := quick_addr()
	if !ok do return false
	fd := posix.socket(.UNIX, .STREAM)
	if fd < 0 do return false
	defer posix.close(fd)
	if posix.connect(fd, (^posix.sockaddr)(&addr), size_of(addr)) != .OK do return false
	msg := "toggle\n"
	write(i32(fd), raw_data(msg), uint(len(msg)))
	return true
}

// Become the quick terminal: accept toggle requests in a background thread.
quick_listen :: proc(on_toggle: proc()) -> bool {
	addr, ok := quick_addr()
	if !ok do return false
	_ = posix.unlink(strings.clone_to_cstring(quick_socket_path(), context.temp_allocator)) // stale socket from a crash
	fd := posix.socket(.UNIX, .STREAM)
	if fd < 0 do return false
	cloexec(i32(fd))
	if posix.bind(fd, (^posix.sockaddr)(&addr), size_of(addr)) != .OK ||
	   posix.listen(fd, 4) != .OK {
		posix.close(fd)
		return false
	}
	thread.create_and_start_with_poly_data2(fd, on_toggle, proc(fd: posix.FD, on_toggle: proc()) {
			for {
				c := posix.accept(fd, nil, nil)
				if c >= 0 do cloexec(i32(c))
				if c < 0 do continue
				buf: [16]u8
				n := read(i32(c), &buf[0], len(buf))
				posix.close(c)
				if n > 0 do on_toggle()
			}
		}, self_cleanup = true)
	return true
}

quick_cleanup :: proc() {
	_ = posix.unlink(strings.clone_to_cstring(quick_socket_path(), context.temp_allocator))
}

// Run a helper (no shell) and return its stdout, at most `limit` bytes. Used for ffmpeg.
run_capture :: proc(args: []string, limit: int) -> ([]u8, bool) {
	fd, pid, ok := spawn_piped(args)
	if !ok do return nil, false
	defer posix.close(fd)
	out := make([dynamic]u8)
	buf: [65536]u8
	for {
		n := read(i32(fd), &buf[0], len(buf))
		if n <= 0 do break
		if len(out) + int(n) > limit {kill(pid, 9); delete(out); return nil, false}
		append(&out, ..buf[:n])
	}
	return out[:], len(out) > 0
}

// The same, line by line while the program runs.
run_lines :: proc(args: []string, data: rawptr, on_line: proc(data: rawptr, line: string)) {
	fd, _, ok := spawn_piped(args)
	if !ok do return
	defer posix.close(fd)
	line := make([dynamic]u8, context.temp_allocator)
	buf: [256]u8
	for {
		n := read(i32(fd), &buf[0], len(buf))
		if n <= 0 do break
		for c in buf[:n] {
			if c == '\n' {
				on_line(data, string(line[:]))
				clear(&line)
			} else if len(line) < 4096 do append(&line, c)
		}
	}
}

NOTES_INTERACTIVE :: ODIN_OS != .Darwin // notify-send reports clicks, osascript does not

// shortcut: closing through dbus-send; without it a program cannot take its notification back.
note_close :: proc(os_id: int) {
	spawn_detached({"dbus-send", "--session", "--type=method_call", "--dest=org.freedesktop.Notifications", "/org/freedesktop/Notifications", "org.freedesktop.Notifications.CloseNotification", fmt.tprintf("uint32:%d", os_id)})
}

@(private = "file")
spawn_piped :: proc(args: []string) -> (out: posix.FD, child: i32, ok: bool) {
	if len(args) == 0 do return
	argv := make([]cstring, len(args) + 1, context.temp_allocator)
	for a, i in args do argv[i] = strings.clone_to_cstring(a, context.temp_allocator)
	fds: [2]posix.FD
	if posix.pipe(&fds) != .OK do return
	posix.fcntl(fds[0], .SETFD, i32(posix.FD_CLOEXEC)) // shells started meanwhile must not hold it
	posix.fcntl(fds[1], .SETFD, i32(posix.FD_CLOEXEC))
	pid := fork()
	if pid < 0 {posix.close(fds[0]); posix.close(fds[1]); return}
	if pid == 0 {
		posix.dup2(fds[1], 1)
		posix.close(fds[0])
		posix.close(fds[1])
		execvp(argv[0], raw_data(argv))
		_exit(127)
	}
	posix.close(fds[1])
	return fds[0], pid, true
}

// Replace this process with the shell (used by --shell).
exec_shell :: proc(args: []string, env: [][2]string) {
	if len(args) == 0 do os.exit(1)
	for e in env {
		setenv(strings.clone_to_cstring(e[0], context.temp_allocator), strings.clone_to_cstring(e[1], context.temp_allocator), 1)
	}
	argv := make([]cstring, len(args) + 1, context.temp_allocator)
	for a, i in args do argv[i] = strings.clone_to_cstring(a, context.temp_allocator)
	execvp(argv[0], raw_data(argv))
	fmt.eprintln("kuraokami --shell: cannot start", args[0])
	os.exit(127)
}

// ---------- control socket (`kuraokami ctl`) ----------

ctl_socket_path :: proc() -> string {
	dir := os.get_env("XDG_RUNTIME_DIR", context.temp_allocator)
	if dir == "" do return fmt.tprintf("/tmp/kuraokami-%d-%d.sock", posix.getuid(), posix.getpid())
	return fmt.tprintf("%s/kuraokami-%d.sock", dir, posix.getpid())
}

// Accept requests (NUL-separated args, sender shuts down its write side) and hand them to the UI thread.
ctl_serve :: proc(path: string) -> bool {
	addr: posix.sockaddr_un
	if len(path) >= len(addr.sun_path) do return false
	addr.sun_family = .UNIX
	for i in 0 ..< len(path) do addr.sun_path[i] = c.char(path[i])
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	_ = posix.unlink(cpath)
	fd := posix.socket(.UNIX, .STREAM)
	if fd < 0 do return false
	cloexec(i32(fd))
	if posix.bind(fd, (^posix.sockaddr)(&addr), size_of(addr)) != .OK || posix.listen(fd, 8) != .OK {
		posix.close(fd)
		return false
	}
	_ = posix.chmod(cpath, {.IRUSR, .IWUSR}) // owner only: other users must not drive our panes
	thread.create_and_start_with_poly_data(fd, proc(fd: posix.FD) {
		for {
			conn := posix.accept(fd, nil, nil)
			if conn >= 0 do cloexec(i32(conn))
			if conn < 0 do continue
			payload := make([dynamic]u8)
			buf: [4096]u8
			for len(payload) < 1 << 20 {
				n := read(i32(conn), &buf[0], len(buf))
				if n <= 0 do break
				append(&payload, ..buf[:n])
			}
			ctl_enqueue(i32(conn), payload[:])
			delete(payload)
		}
	}, self_cleanup = true)
	return true
}

ctl_write :: proc(fd: i32, s: string) {
	d := transmute([]u8)s
	for len(d) > 0 {
		n := write(fd, raw_data(d), uint(len(d)))
		if n <= 0 do return
		d = d[n:]
	}
}

ctl_close :: proc(fd: i32) {posix.close(posix.FD(fd))}

ctl_cleanup :: proc(path: string) {
	if path != "" do _ = posix.unlink(strings.clone_to_cstring(path, context.temp_allocator))
}

ctl_request :: proc(path: string, args: []string) -> (reply: string, ok: bool) {
	addr: posix.sockaddr_un
	if len(path) >= len(addr.sun_path) do return
	addr.sun_family = .UNIX
	for i in 0 ..< len(path) do addr.sun_path[i] = c.char(path[i])
	fd := posix.socket(.UNIX, .STREAM)
	if fd < 0 do return
	defer posix.close(fd)
	if posix.connect(fd, (^posix.sockaddr)(&addr), size_of(addr)) != .OK do return
	msg := strings.join(args, "\x00", context.temp_allocator)
	ctl_write(i32(fd), msg)
	_ = posix.shutdown(fd, .WR)
	out := make([dynamic]u8, context.temp_allocator)
	buf: [4096]u8
	for {
		n := read(i32(fd), &buf[0], len(buf))
		if n <= 0 do break
		append(&out, ..buf[:n])
	}
	return string(out[:]), true
}

// Asks the running instances to show the window they closed (detach.odin). True: one did.
attach_running :: proc() -> bool {
	own := ctl_socket_path()
	dir := own[:strings.last_index_byte(own, '/')]
	d := posix.opendir(strings.clone_to_cstring(dir, context.temp_allocator))
	if d == nil do return false
	defer posix.closedir(d)
	for e := posix.readdir(d); e != nil; e = posix.readdir(d) {
		name := string(cstring(&e.d_name[0]))
		if !strings.has_prefix(name, "kuraokami-") || !strings.has_suffix(name, ".sock") || strings.contains(name, "quick") do continue
		if r, ok := ctl_request(fmt.tprintf("%s/%s", dir, name), {"attach"}); ok && r == "ok\n" do return true
	}
	return false
}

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
// running in this terminal (OSC 7700). Works from agent hooks: it writes to /dev/tty.
agent_state_cli :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln("usage: kuraokami agent-state <working|blocked|idle|done|clear> [detail]")
		return 2
	}
	detail := strings.join(args[1:], " ", context.temp_allocator)
	clean, _ := strings.replace_all(detail, "\x07", "", context.temp_allocator)
	clean, _ = strings.replace_all(clean, "\x1b", "", context.temp_allocator)
	seq := fmt.tprintf("\x1b]7700;%s;%s\x07", args[0], clean)
	fd := posix.open("/dev/tty", {.WRONLY})
	if fd < 0 {
		fmt.eprintln("kuraokami agent-state: no terminal (/dev/tty)")
		return 1
	}
	defer posix.close(fd)
	ctl_write(i32(fd), seq)
	return 0
}

// Child processes must not inherit our descriptors: a shell holding another pane's PTY master or a
// `ctl` connection would keep it open (no hang-up, clients waiting forever for EOF).
cloexec :: proc(fd: i32) {
	FD_CLOEXEC :: 1
	posix.fcntl(posix.FD(fd), .SETFD, c.int(FD_CLOEXEC))
}

// Name in an OSC 7 URL: ours, or that of a machine whose directories mean nothing here.
own_host :: proc(name: string) -> bool {
	if name == "" || name == "localhost" do return true
	buf: [256]u8
	if posix.gethostname(raw_data(buf[:]), len(buf) - 1) != .OK do return true
	return name == string(cstring(&buf[0]))
}
