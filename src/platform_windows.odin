#+build windows
package kuraokami

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/windows"
import "core:thread"
import "core:unicode/utf16"
import sdl "vendor:sdl3"

win :: windows

// ConPTY and a few more entry points that are not in core:sys/windows.
HPCON :: distinct rawptr
foreign import kernel32 "system:Kernel32.lib"
@(default_calling_convention = "system")
foreign kernel32 {
	CreatePseudoConsole :: proc(size: win.COORD, hInput, hOutput: win.HANDLE, flags: win.DWORD, phPC: ^HPCON) -> win.HRESULT ---
	ResizePseudoConsole :: proc(hPC: HPCON, size: win.COORD) -> win.HRESULT ---
	ClosePseudoConsole :: proc(hPC: HPCON) ---
	InitializeProcThreadAttributeList :: proc(list: rawptr, count: win.DWORD, flags: win.DWORD, size: ^uint) -> win.BOOL ---
	UpdateProcThreadAttribute :: proc(list: rawptr, flags: win.DWORD, attr: uint, value: rawptr, size: uint, prev: rawptr, ret: ^uint) -> win.BOOL ---
	DeleteProcThreadAttributeList :: proc(list: rawptr) ---
	SetStdHandle :: proc(which: win.DWORD, h: win.HANDLE) -> win.BOOL ---
}
PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE :: 0x00020016

STARTUPINFOEXW :: struct {
	StartupInfo:     win.STARTUPINFOW,
	lpAttributeList: rawptr,
}

Pty :: struct {
	hpc:     HPCON, // nil once closed; guarded by mu
	mu:      sync.Mutex,
	in_w:    win.HANDLE, // we write keystrokes here
	out_r:   win.HANDLE, // we read output here
	process: win.HANDLE,
	waiter:  ^thread.Thread, // closes the console when the shell ends
	pid:     i32,
	attrs:   []u8,
}

platform_init :: proc() {}

wide :: proc(s: string) -> cstring16 {
	return cstring16(raw_data(utf16_encode(s)))
}

utf16_encode :: proc(s: string) -> []u16 {
	buf := make([]u16, len(s) * 2 + 1, context.temp_allocator)
	n := utf16.encode_string(buf, s)
	buf[n] = 0
	return buf[:n + 1]
}

// Text from outside in paths: only "C:/..." on this machine. A UNC path ("//host/share") in a program's
// output would make Windows log in to that host and hand it our credentials; "\\.\" names devices.
local_path :: proc(p: string) -> bool {
	return len(p) >= 3 && p[1] == ':' && (p[2] == '/' || p[2] == '\\') && ((p[0] | 0x20) >= 'a' && (p[0] | 0x20) <= 'z')
}

// A reported directory as "C:/dir", or "" when it is not one of this machine. Takes "/C:/dir" (URL),
// "C:\\dir" (cmd.exe) and "/c/dir" (Git Bash).
local_dir :: proc(dir: string) -> string {
	p, _ := strings.replace_all(dir, "\\", "/", context.temp_allocator)
	if len(p) >= 3 && p[0] == '/' && p[2] == '/' do p = fmt.tprintf("%c:%s", p[1], p[2:])
	else if len(p) > 0 && p[0] == '/' do p = p[1:]
	return p if local_path(p) else ""
}

// ---------- starting programs ----------

// Full name of a program: as given, or from PATH with the endings of PATHEXT. "" = not found.
find_program :: proc(name: string) -> string {
	exts := strings.split(os.get_env("PATHEXT", context.temp_allocator), ";", context.temp_allocator)
	try :: proc(base: string, exts: []string) -> string {
		lower := strings.to_lower(base, context.temp_allocator)
		for e in exts do if e != "" && strings.has_suffix(lower, strings.to_lower(e, context.temp_allocator)) && os.is_file(base) do return base
		for e in exts do if e != "" {
			if p := fmt.tprintf("%s%s", base, e); os.is_file(p) do return p
		}
		return ""
	}
	if name == "" do return ""
	if strings.contains_any(name, "/\\:") do return try(name, exts)
	for dir in strings.split(os.get_env("PATH", context.temp_allocator), ";", context.temp_allocator) {
		if dir == "" do continue
		if p := try(fmt.tprintf("%s\\%s", strings.trim_suffix(dir, "\\"), name), exts); p != "" do return p
	}
	return ""
}

// One command line out of arguments, the way CommandLineToArgvW and the C runtime take it apart.
command_line :: proc(args: []string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for a, i in args {
		if i > 0 do strings.write_byte(&b, ' ')
		plain := a != ""
		for c in transmute([]u8)a do switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_', '-', '.', '/', '\\', ':', 0x80 ..= 0xFF:
		case: plain = false
		}
		if plain {strings.write_string(&b, a); continue}
		strings.write_byte(&b, '"')
		slashes := 0
		for c in transmute([]u8)a {
			if c == '\\' {slashes += 1; continue}
			for _ in 0 ..< (slashes * 2 + 1 if c == '"' else slashes) do strings.write_byte(&b, '\\')
			slashes = 0
			strings.write_byte(&b, c)
		}
		for _ in 0 ..< slashes * 2 do strings.write_byte(&b, '\\')
		strings.write_byte(&b, '"')
	}
	return strings.to_string(b)
}

// Command line for CreateProcessW with the program looked up. Batch files (code.cmd, npm's claude.cmd) are
// read by cmd.exe, which looks for its own syntax even inside quotes: such arguments are refused.
program_line :: proc(args: []string) -> (line: string, ok: bool) {
	if len(args) == 0 do return
	out := make([]string, len(args), context.temp_allocator)
	copy(out, args)
	if p := find_program(args[0]); p != "" do out[0], _ = strings.replace_all(p, "/", "\\", context.temp_allocator)
	lower := strings.to_lower(out[0], context.temp_allocator)
	if strings.has_suffix(lower, ".cmd") || strings.has_suffix(lower, ".bat") {
		for a in out[1:] do if strings.contains_any(a, "\"%!\r\n") do return
	}
	return command_line(out), true
}

// Our environment plus `extra`, as CreateProcessW wants it.
environment_block :: proc(extra: [][2]string) -> []u16 {
	vars, _ := os.environ(context.temp_allocator)
	out := make([dynamic]u16, context.temp_allocator)
	next: for v in vars {
		i := strings.index_byte(v[min(1, len(v)):], '=') + 1 // "=C:=C:\dir" is a variable too
		for e in extra do if i > 0 && strings.equal_fold(v[:i], e[0]) do continue next
		append(&out, ..utf16_encode(v))
	}
	for e in extra do append(&out, ..utf16_encode(fmt.tprintf("%s=%s", e[0], e[1])))
	append(&out, 0)
	return out[:]
}

@(private = "file")
start_mu: sync.Mutex // an inheritable pipe end must not reach a program started by another thread

// Starts a helper without a console window. out: its standard output, read by us.
@(private = "file")
start :: proc(args: []string, piped := false) -> (process, out: win.HANDLE, ok: bool) {
	line := program_line(args) or_return
	si := win.STARTUPINFOW{cb = size_of(win.STARTUPINFOW)}
	pi: win.PROCESS_INFORMATION
	sync.mutex_lock(&start_mu)
	defer sync.mutex_unlock(&start_mu)
	w: win.HANDLE
	if piped {
		if !win.CreatePipe(&out, &w, nil, 0) do return
		win.SetHandleInformation(w, win.HANDLE_FLAG_INHERIT, win.HANDLE_FLAG_INHERIT)
		si.dwFlags, si.hStdOutput = win.STARTF_USESTDHANDLES, w
	}
	ok = bool(win.CreateProcessW(nil, wide(line), nil, nil, win.BOOL(piped), win.CREATE_NO_WINDOW, nil, nil, &si, &pi))
	if piped do win.CloseHandle(w)
	if !ok {
		if piped do win.CloseHandle(out)
		return nil, nil, false
	}
	win.CloseHandle(pi.hThread)
	return pi.hProcess, out, true
}

spawn_detached :: proc(args: []string) {
	if p, _, ok := start(args); ok do win.CloseHandle(p)
}

// Run a helper and return its stdout, at most `limit` bytes. Used for ffmpeg.
run_capture :: proc(args: []string, limit: int) -> ([]u8, bool) {
	p, r, ok := start(args, true)
	if !ok do return nil, false
	defer win.CloseHandle(p)
	defer win.CloseHandle(r)
	out := make([dynamic]u8)
	buf: [65536]u8
	n: win.DWORD
	for win.ReadFile(r, &buf[0], len(buf), &n, nil) && n > 0 {
		if len(out) + int(n) > limit {win.TerminateProcess(p, 1); delete(out); return nil, false}
		append(&out, ..buf[:n])
	}
	return out[:], len(out) > 0
}

run_lines :: proc(args: []string, data: rawptr, on_line: proc(data: rawptr, line: string)) {} // only for notify-send

// Runs the shell in this console and leaves with its exit code (--shell, ssh): Windows has no exec.
exec_shell :: proc(args: []string, env: [][2]string) {
	if len(args) == 0 do os.exit(1)
	for e in env do _ = os.set_env(e[0], e[1])
	win.SetConsoleCtrlHandler(proc "system" (win.DWORD) -> win.BOOL {return true}, true) // Ctrl+C is for the shell
	line, ok := program_line(args)
	si := win.STARTUPINFOW{cb = size_of(win.STARTUPINFOW)}
	pi: win.PROCESS_INFORMATION
	if !ok || !win.CreateProcessW(nil, wide(line), nil, nil, true, 0, nil, nil, &si, &pi) {
		fmt.eprintln("kuraokami: cannot start", args[0])
		os.exit(127)
	}
	win.WaitForSingleObject(pi.hProcess, win.INFINITE)
	code: win.DWORD
	win.GetExitCodeProcess(pi.hProcess, &code)
	os.exit(int(code))
}

// The program has no console of its own (a window must not open one). For the commands it takes the console
// of whoever started it: kuraokami.com (packaging/windows/console), which waits for us.
console_attach :: proc() {
	win.AttachConsole(~win.DWORD(0)) // the parent process
	win.SetConsoleOutputCP(.UTF8)
	// A handle of that console opened before we were in it does not work here. Files and pipes stay.
	sa := win.SECURITY_ATTRIBUTES{nLength = size_of(win.SECURITY_ATTRIBUTES), bInheritHandle = true} // for exec_shell
	Std :: struct {
		id:   win.DWORD,
		name: string,
		file: ^^os.File,
	}
	for s in ([?]Std{{win.STD_INPUT_HANDLE, "CONIN$", &os.stdin}, {win.STD_OUTPUT_HANDLE, "CONOUT$", &os.stdout}, {win.STD_ERROR_HANDLE, "CONOUT$", &os.stderr}}) {
		if t := win.GetFileType(win.GetStdHandle(s.id)); t == win.FILE_TYPE_DISK || t == win.FILE_TYPE_PIPE do continue
		h := win.CreateFileW(wide(s.name), win.GENERIC_READ | win.GENERIC_WRITE, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE, &sa, win.OPEN_EXISTING, 0, nil)
		if h == win.INVALID_HANDLE_VALUE do continue
		SetStdHandle(s.id, h)
		s.file^ = os.new_file(uintptr(h), s.name)
	}
}

// ---------- ConPTY ----------

pty_spawn :: proc(t: ^Term, cwd: string, argv: []string, env: [][2]string = nil) -> bool {
	line := program_line(argv) or_return
	vars := make([dynamic][2]string, context.temp_allocator)
	append(&vars, [2]string{"TERM", "xterm-256color"}, [2]string{"COLORTERM", "truecolor"})
	append(&vars, [2]string{"TERM_PROGRAM", "kuraokami"}, [2]string{"TERM_PROGRAM_VERSION", VERSION})
	append(&vars, ..env)
	block := environment_block(vars[:])

	in_r, in_w, out_r, out_w: win.HANDLE
	if !win.CreatePipe(&in_r, &in_w, nil, 0) do return false
	if !win.CreatePipe(&out_r, &out_w, nil, 0) {
		win.CloseHandle(in_r)
		win.CloseHandle(in_w)
		return false
	}
	hpc: HPCON
	hr := CreatePseudoConsole({i16(t.cols), i16(t.rows)}, in_r, out_w, 0, &hpc)
	win.CloseHandle(in_r)
	win.CloseHandle(out_w)
	if hr < 0 {
		win.CloseHandle(in_w)
		win.CloseHandle(out_r)
		return false
	}
	size: uint
	InitializeProcThreadAttributeList(nil, 1, 0, &size)
	attrs := make([]u8, size)
	si: STARTUPINFOEXW
	si.StartupInfo.cb = size_of(STARTUPINFOEXW)
	// Empty handles on purpose: without this the shell would write to our own redirected output, not to the console.
	si.StartupInfo.dwFlags = win.STARTF_USESTDHANDLES
	si.lpAttributeList = raw_data(attrs)
	pi: win.PROCESS_INFORMATION
	dir: cstring16
	if cwd != "" && os.is_dir(cwd) { 	// a directory that is gone must not keep the shell from starting
		native, _ := strings.replace_all(cwd, "/", "\\", context.temp_allocator)
		dir = wide(native)
	}
	ok := InitializeProcThreadAttributeList(raw_data(attrs), 1, 0, &size) &&
		UpdateProcThreadAttribute(raw_data(attrs), 0, PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, rawptr(hpc), size_of(HPCON), nil, nil) &&
		win.CreateProcessW(nil, wide(line), nil, nil, false, win.EXTENDED_STARTUPINFO_PRESENT | win.CREATE_UNICODE_ENVIRONMENT, raw_data(block), dir, &si.StartupInfo, &pi)
	if !ok {
		ClosePseudoConsole(hpc)
		win.CloseHandle(in_w)
		win.CloseHandle(out_r)
		delete(attrs)
		return false
	}
	win.CloseHandle(pi.hThread)
	t.pty.hpc, t.pty.in_w, t.pty.out_r = hpc, in_w, out_r
	t.pty.process, t.pty.pid, t.pty.attrs = pi.hProcess, i32(pi.dwProcessId), attrs
	// The console outlives its shell and keeps the pipe open: close it when the shell ends, so that the
	// reader sees the end. pty_free joins this thread, so the Term is still there.
	t.pty.waiter = thread.create_and_start_with_poly_data(t, proc(t: ^Term) {
		win.WaitForSingleObject(t.pty.process, win.INFINITE)
		console_close(t)
	})
	return true
}

@(private = "file")
console_close :: proc(t: ^Term) {
	sync.mutex_lock(&t.pty.mu)
	hpc := t.pty.hpc
	t.pty.hpc = nil
	sync.mutex_unlock(&t.pty.mu)
	if hpc != nil do ClosePseudoConsole(hpc) // ends every program in it; may wait until the reader took the rest
}

// shortcut: always "ready", so the scrollback is not packed on Windows; needs overlapped pipe reads.
pty_wait :: proc(t: ^Term, ms: i32) -> bool {return true}

run_argv :: proc(path: string, args: []string) -> []string {return args}

pty_exit_code :: proc(t: ^Term) -> (code: int, ended: bool) {
	c: win.DWORD
	ended = t.exited && bool(win.GetExitCodeProcess(t.pty.process, &c))
	return int(c), ended
}

pty_read :: proc(t: ^Term, buf: []u8) -> int {
	n: win.DWORD
	if !win.ReadFile(t.pty.out_r, raw_data(buf), win.DWORD(len(buf)), &n, nil) do return -1
	return int(n)
}

pty_write_raw :: proc(t: ^Term, data: []u8) -> bool {
	return write_all(t.pty.in_w, data)
}

@(private = "file")
write_all :: proc(h: win.HANDLE, data: []u8) -> bool {
	d := data
	for len(d) > 0 {
		n: win.DWORD
		if !win.WriteFile(h, raw_data(d), win.DWORD(len(d)), &n, nil) || n == 0 do return false
		d = d[n:]
	}
	return true
}

pty_resize :: proc(t: ^Term) {
	sync.mutex_lock(&t.pty.mu)
	defer sync.mutex_unlock(&t.pty.mu)
	if t.pty.hpc != nil do ResizePseudoConsole(t.pty.hpc, {i16(t.cols), i16(t.rows)})
}

// Ends the shell; the waiter then closes the console, off the UI thread.
pty_close :: proc(t: ^Term) {
	win.TerminateProcess(t.pty.process, 1)
}

// Called once every other thread is done with the Term.
pty_free :: proc(t: ^Term) {
	thread.join(t.pty.waiter)
	thread.destroy(t.pty.waiter)
	win.CloseHandle(t.pty.in_w)
	win.CloseHandle(t.pty.out_r)
	win.CloseHandle(t.pty.process)
	DeleteProcThreadAttributeList(raw_data(t.pty.attrs))
	delete(t.pty.attrs)
}

pty_cwd :: proc(t: ^Term) -> string {return ""} // the shell integration reports it (OSC 7)
pty_job_cwd :: proc(t: ^Term) -> string {return ""}
pty_busy :: proc(t: ^Term) -> bool {return t.cmd_running}

// ---------- notifications, files ----------

NOTES_INTERACTIVE :: false
note_close :: proc(os_id: int) {}

NOTE_SECONDS :: 10

// A tray icon with a balloon, which Windows 10 and 11 show as a toast.
// shortcut: a click only closes it; focusing the pane needs a window procedure of our own.
notify :: proc(title, body: string) {
	@(static) last_id: u32
	Note :: struct {
		data: win.NOTIFYICONDATAW,
	}
	n := new(Note)
	d := &n.data
	d.cbSize = size_of(win.NOTIFYICONDATAW)
	d.hWnd = win.HWND(sdl.GetPointerProperty(sdl.GetWindowProperties(app.window), sdl.PROP_WINDOW_WIN32_HWND_POINTER, nil))
	d.uID = sync.atomic_add(&last_id, 1) + 1
	d.uFlags = win.NIF_ICON | win.NIF_TIP | win.NIF_INFO
	d.hIcon = win.LoadIconW(win.HINSTANCE(win.GetModuleHandleW(nil)), transmute(win.LPCWSTR)uintptr(1))
	if d.hIcon == nil do d.hIcon = win.LoadIconW(nil, transmute(win.LPCWSTR)uintptr(32512)) // the stock application icon
	put :: proc(dst: []u16, s: string) { 	// cut to size, not in the middle of a character
		src := utf16_encode(s)
		n := min(len(src) - 1, len(dst) - 1)
		if n > 0 && src[n - 1] >= 0xD800 && src[n - 1] < 0xDC00 do n -= 1
		copy(dst, src[:n])
	}
	put(d.szTip[:], "kuraokami")
	put(d.szInfoTitle[:], title)
	put(d.szInfo[:], body if body != "" else " ") // an empty text shows nothing
	thread.create_and_start_with_poly_data(n, proc(n: ^Note) {
		if win.Shell_NotifyIconW(win.NIM_ADD, &n.data) {
			win.Sleep(NOTE_SECONDS * 1000)
			win.Shell_NotifyIconW(win.NIM_DELETE, &n.data)
		}
		free(n)
	}, self_cleanup = true)
}

// Named shared memory of the kitty graphics protocol. The sender keeps its handle until we answered.
shm_read :: proc(name: string, size: int) -> ([]u8, bool) {
	h := win.OpenFileMappingW(win.FILE_MAP_READ, false, wide(name))
	if h == nil do return nil, false
	defer win.CloseHandle(h)
	p := win.MapViewOfFile(h, win.FILE_MAP_READ, 0, 0, 0)
	if p == nil do return nil, false
	defer win.UnmapViewOfFile(p)
	// Reading past the end would crash the whole terminal: trust only the real size.
	info: win.MEMORY_BASIC_INFORMATION
	if win.VirtualQuery(p, &info, size_of(info)) == 0 || int(info.RegionSize) < size do return nil, false
	out := make([]u8, size)
	copy(out, ([^]u8)(p)[:size])
	return out, true
}

remove_file :: proc(path: string) {_ = os.remove(path)}

// shortcut: symlinks are not resolved first; making one needs administrator or developer mode.
read_image_file :: proc(path: string) -> ([]u8, string) {
	if !local_path(path) do return nil, "EPERM:not a local file"
	fi, err := os.stat(path, context.temp_allocator)
	if err != nil do return nil, "ENOENT:cannot read file"
	if fi.type != .Regular do return nil, "EPERM:not a regular file"
	if fi.size > MAX_IMAGE_FILE do return nil, "EFBIG:file too large"
	data, rerr := os.read_entire_file_from_path(path, context.allocator)
	if rerr != nil do return nil, "ENOENT:cannot read file"
	return data, ""
}

// What tells this machine from others (dnd.odin); never leaves it as it is.
machine_id :: proc() -> string {
	buf: [128]u16
	size := win.DWORD(size_of(buf))
	RRF_RT_REG_SZ, RRF_SUBKEY_WOW6464KEY :: 0x2, 0x10000
	if win.RegGetValueW(win.HKEY_LOCAL_MACHINE, wide(`SOFTWARE\Microsoft\Cryptography`), wide("MachineGuid"), RRF_RT_REG_SZ | RRF_SUBKEY_WOW6464KEY, nil, &buf[0], &size) != 0 do return ""
	s, _ := win.wstring_to_utf8(cstring16(&buf[0]), -1, context.temp_allocator)
	return s
}

// Name in an OSC 7 URL: ours, or that of a machine whose directories mean nothing here.
own_host :: proc(name: string) -> bool {
	return name == "" || name == "localhost" || strings.equal_fold(name, os.get_env("COMPUTERNAME", context.temp_allocator))
}

// ---------- named pipes: `kuraokami ctl` and the quick terminal ----------
//
// A request is its length (4 bytes) and the arguments with NULs between; the answer ends with the pipe.
// The default access list lets only this user and administrators write, so nobody else can drive our panes.

PIPE :: `\\.\pipe\`

@(private = "file")
pipe_create :: proc(path: string, first: bool) -> win.HANDLE {
	open: win.DWORD = win.PIPE_ACCESS_DUPLEX | (win.FILE_FLAG_FIRST_PIPE_INSTANCE if first else 0)
	return win.CreateNamedPipeW(wide(path), open, win.PIPE_TYPE_BYTE | win.PIPE_REJECT_REMOTE_CLIENTS, 255, 65536, 65536, 0, nil)
}

@(private = "file")
read_full :: proc(h: win.HANDLE, buf: []u8) -> bool {
	d := buf
	for len(d) > 0 {
		n: win.DWORD
		if !win.ReadFile(h, raw_data(d), win.DWORD(len(d)), &n, nil) || n == 0 do return false
		d = d[n:]
	}
	return true
}

@(private = "file")
pipe_serve :: proc(path: string, on_request: proc(h: win.HANDLE, payload: []u8)) -> bool {
	Server :: struct {
		path:       string,
		h:          win.HANDLE,
		on_request: proc(h: win.HANDLE, payload: []u8),
	}
	h := pipe_create(path, true)
	if h == win.INVALID_HANDLE_VALUE do return false
	thread.create_and_start_with_poly_data(Server{strings.clone(path), h, on_request}, proc(s: Server) {
		h := s.h
		for h != win.INVALID_HANDLE_VALUE {
			connected := win.ConnectNamedPipe(h, nil) || win.GetLastError() == win.ERROR_PIPE_CONNECTED
			next := pipe_create(s.path, false) // before the answer: a client must always find the pipe
			size: u32
			served := false
			if connected && read_full(h, ([^]u8)(&size)[:4]) && size <= 1 << 20 {
				payload := make([]u8, size)
				if read_full(h, payload) {
					s.on_request(h, payload) // closes h
					served = true
				}
				delete(payload)
			}
			if !served do win.CloseHandle(h)
			h = next
			free_all(context.temp_allocator)
		}
	}, self_cleanup = true)
	return true
}

@(private = "file")
pipe_request :: proc(path: string, args: []string) -> (reply: string, ok: bool) {
	if !strings.has_prefix(path, PIPE) do return // $KURAOKAMI_SOCKET must not name a file or another machine
	h: win.HANDLE
	for try in 0 ..< 20 {
		// IDENTIFICATION: whoever serves the pipe learns who we are but cannot act as us.
		h = win.CreateFileW(wide(path), win.GENERIC_READ | win.GENERIC_WRITE, 0, nil, win.OPEN_EXISTING, win.SECURITY_SQOS_PRESENT | (1 << 16), nil)
		if h != win.INVALID_HANDLE_VALUE do break
		if win.GetLastError() != win.ERROR_PIPE_BUSY do return
		win.Sleep(10)
	}
	if h == win.INVALID_HANDLE_VALUE do return
	defer win.CloseHandle(h)
	msg := strings.join(args, "\x00", context.temp_allocator)
	size := u32(len(msg))
	if !write_all(h, ([^]u8)(&size)[:4]) || !write_all(h, transmute([]u8)msg) do return
	out := make([dynamic]u8, context.temp_allocator)
	buf: [4096]u8
	n: win.DWORD
	for win.ReadFile(h, &buf[0], len(buf), &n, nil) && n > 0 do append(&out, ..buf[:n])
	return string(out[:]), true
}

@(private = "file")
quick_pipe :: proc() -> string {
	return fmt.tprintf("%skuraokami-quick-%s", PIPE, os.get_env("USERNAME", context.temp_allocator))
}

quick_send_toggle :: proc() -> bool {
	_, ok := pipe_request(quick_pipe(), {"toggle"})
	return ok
}

@(private = "file")
quick_toggle_proc: proc(token: string)

quick_listen :: proc(on_toggle: proc(token: string)) -> bool {
	quick_toggle_proc = on_toggle
	return pipe_serve(quick_pipe(), proc(h: win.HANDLE, payload: []u8) {
		win.CloseHandle(h)
		quick_toggle_proc("")
	})
}
quick_cleanup :: proc() {}

ctl_socket_path :: proc() -> string {return fmt.tprintf("%skuraokami-%d", PIPE, os.get_pid())}

ctl_serve :: proc(path: string) -> bool {
	return pipe_serve(path, proc(h: win.HANDLE, payload: []u8) {
		ctl_enqueue(i32(uintptr(h)), payload) // handles have 32 significant bits
	})
}
ctl_write :: proc(fd: i32, s: string) {write_all(win.HANDLE(uintptr(fd)), transmute([]u8)s)}
ctl_close :: proc(fd: i32) {win.CloseHandle(win.HANDLE(uintptr(fd)))} // the client still gets what was written
ctl_cleanup :: proc(path: string) {}

// Asks the running instances to show the window they closed (detach.odin). True: one did.
attach_running :: proc() -> bool {
	d: win.WIN32_FIND_DATAW
	h := win.FindFirstFileW(wide(PIPE + "*"), &d)
	if h == win.INVALID_HANDLE_VALUE do return false
	defer win.FindClose(h)
	for {
		name, _ := win.wstring_to_utf8(cstring16(&d.cFileName[0]), -1, context.temp_allocator)
		if strings.has_prefix(name, "kuraokami-") && !strings.contains(name, "quick") {
			if r, ok := pipe_request(fmt.tprintf("%s%s", PIPE, name), {"attach"}); ok && r == "ok\n" do return true
		}
		if !win.FindNextFileW(h, &d) do return false
	}
}

ctl_request :: proc(path: string, args: []string) -> (string, bool) {return pipe_request(path, args)}

// The console of the pane, for `kuraokami agent-state`.
tty_write :: proc(seq: string) -> bool {
	h := win.CreateFileW(wide("CONOUT$"), win.GENERIC_READ | win.GENERIC_WRITE, win.FILE_SHARE_WRITE, nil, win.OPEN_EXISTING, 0, nil)
	if h == win.INVALID_HANDLE_VALUE do return false
	defer win.CloseHandle(h)
	mode: win.DWORD
	win.GetConsoleMode(h, &mode)
	win.SetConsoleMode(h, mode | win.ENABLE_PROCESSED_OUTPUT | win.ENABLE_VIRTUAL_TERMINAL_PROCESSING)
	return write_all(h, transmute([]u8)seq)
}
