#+build windows
package kuraokami

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

@(test)
test_windows_command_line :: proc(tt: ^testing.T) {
	cases := [?]struct {
		args: []string,
		want: string,
	} {
		{{"a.exe", "plain", "C:\\dir\\x"}, `a.exe plain C:\dir\x`},
		{{"a.exe", "two words", ""}, `a.exe "two words" ""`},
		{{"a.exe", `say "hi"`}, `a.exe "say \"hi\""`},
		{{"a.exe", `C:\my dir\`}, `a.exe "C:\my dir\\"`},
		{{"a.exe", `a\"b`}, `a.exe "a\\\"b"`},
		{{"a.exe", "a&b"}, `a.exe "a&b"`},
	}
	for c in cases do testing.expect_value(tt, command_line(c.args), c.want)
}

@(test)
test_windows_paths :: proc(tt: ^testing.T) {
	testing.expect_value(tt, local_dir("/C:/Users/a b"), "C:/Users/a b")
	testing.expect_value(tt, local_dir("C:\\Users\\a"), "C:/Users/a")
	testing.expect_value(tt, local_dir("/c/Users/a"), "c:/Users/a")
	// Never another machine or a device: Windows would log in there with the user's credentials.
	for p in ([?]string{"//evil/share", "\\\\evil\\share", "\\\\.\\pipe\\x", "/home/a", "relative", "", "/"}) {
		testing.expect_value(tt, local_dir(p), "")
		testing.expect_value(tt, resolve_path(p, {}), "")
		if p != "" do testing.expect(tt, kitty_file_allowed(p, false) != "")
	}
	for u in ([?]string{"file://evil/share/a.txt", "file:////evil/share", "file:///C:/windows/system32/cmd.exe", "file:///C:/windows/win.ini"}) {
		testing.expect(tt, !url_allowed(u), u)
	}
	testing.expect(tt, url_allowed("file:///C:/windows"))
}

@(test)
test_windows_programs :: proc(tt: ^testing.T) {
	testing.expect(tt, find_program("cmd") != "")
	testing.expect(tt, find_program("cmd.exe") != "")
	testing.expect(tt, find_program("no-such-program") == "")
	// cmd.exe reads the arguments of a batch file again: quotes and %VAR% must not get there.
	bat := fmt.tprintf("%s\\ko-test-%d.cmd", os.get_env("TEMP", context.temp_allocator), os.get_pid())
	testing.expect(tt, os.write_entire_file(bat, transmute([]u8)string("@echo off\r\necho [%1]\r\n")) == nil)
	defer os.remove(bat)
	_, ok := program_line({bat, `x" & calc "`})
	testing.expect(tt, !ok)
	out, ran := run_capture({bat, "a&b"}, 1000)
	defer delete(out)
	testing.expect(tt, ran && strings.contains(string(out), `["a&b"]`), string(out))
}

// A shell in a pseudo console: gets the variables, answers, and its end ends the reader.
@(test)
test_windows_pty :: proc(tt: ^testing.T) {
	t := new(Term)
	term_init(t, 80, 24)
	testing.expect(tt, pty_spawn(t, "C:/no/such/dir", {"cmd.exe", "/c", "echo", "ko=%KO_TEST%=%TERM_PROGRAM%"}, {{"KO_TEST", "42"}}))
	all := make([dynamic]u8)
	defer delete(all)
	buf: [4096]u8
	for {
		n := pty_read(t, buf[:])
		if n <= 0 do break
		append(&all, ..buf[:n])
	}
	testing.expect(tt, strings.contains(string(all[:]), "ko=42=kuraokami"), string(all[:]))
	pty_resize(t) // after the end: must not touch the closed console
	pty_close(t)
	pty_free(t)
	term_destroy(t)
	free(t)
}

@(test)
test_windows_pipe :: proc(tt: ^testing.T) {
	path := ctl_socket_path()
	testing.expect(tt, ctl_serve(path))
	// Taken: nobody can put a pipe of the same name beside ours. (Wine lets them.)
	wine := win.GetProcAddress(win.GetModuleHandleW(wide("ntdll.dll")), "wine_get_version") != nil
	testing.expect(tt, wine || !ctl_serve(path))
	testing.expect(tt, !quick_send_toggle()) // nobody there
	_, ok := pipe_request_test("C:\\windows\\win.ini")
	testing.expect(tt, !ok)
	hit := false
	@(static) toggled: ^bool
	toggled = &hit
	defer toggled = nil
	testing.expect(tt, quick_listen(proc(token: string) {toggled^ = true}))
	testing.expect(tt, quick_send_toggle())
	for _ in 0 ..< 100 do if !hit do time.sleep(10 * time.Millisecond)
	testing.expect(tt, hit)
}

@(private = "file")
pipe_request_test :: proc(path: string) -> (string, bool) {return ctl_request(path, {"x"})}
