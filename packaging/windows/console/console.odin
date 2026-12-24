// kuraokami.com: starts kuraokami.exe from a command line. A shell looks for .com before .exe, and only a
// console program is waited for and can hand its console on. Windows opened from here are not waited for.
package console

import win "core:sys/windows"

buf: [1024]u16
line: [40000]u16 // not on the stack: a frame over 4 KB needs a helper of the C library

main :: proc() {
	n := int(win.GetModuleFileNameW(nil, &buf[0], 1000))
	if n < 4 do win.ExitProcess(1)
	line[0] = '"'
	copy(line[1:], buf[:n])
	copy(line[n - 2:], []u16{'e', 'x', 'e', '"'}) // .com -> .exe
	end := n + 2
	// The rest of our command line as it is: nothing is quoted twice.
	cmd := cast([^]u16)win.GetCommandLineW()
	i, quoted := 0, false
	for cmd[i] != 0 && (quoted || (cmd[i] != ' ' && cmd[i] != '\t')) {
		if cmd[i] == '"' do quoted = !quoted
		i += 1
	}
	rest := i
	for cmd[rest] == ' ' || cmd[rest] == '\t' do rest += 1
	word: [16]u8
	k := 0
	for cmd[rest + k] > ' ' && cmd[rest + k] < 128 && k < len(word) {word[k] = u8(cmd[rest + k]); k += 1}
	command := false
	switch string(word[:k]) { 	// the list of main.odin
	case "ctl", "ssh", "agent-state", "claude-status", "agy-status", "--shell", "-h", "--help", "-v", "--version": command = true
	}
	for cmd[i] != 0 && end < len(line) - 1 {line[end] = cmd[i]; end += 1; i += 1}

	si := win.STARTUPINFOW{cb = size_of(win.STARTUPINFOW)}
	if command { 	// what was redirected stays redirected
		si.dwFlags = win.STARTF_USESTDHANDLES
		si.hStdInput = win.GetStdHandle(win.STD_INPUT_HANDLE)
		si.hStdOutput = win.GetStdHandle(win.STD_OUTPUT_HANDLE)
		si.hStdError = win.GetStdHandle(win.STD_ERROR_HANDLE)
	}
	pi: win.PROCESS_INFORMATION
	if !win.CreateProcessW(nil, cast(cstring16)&line[0], nil, nil, win.BOOL(command), 0, nil, nil, &si, &pi) do win.ExitProcess(127)
	if !command do win.ExitProcess(0)
	win.SetConsoleCtrlHandler(proc "system" (win.DWORD) -> win.BOOL {return true}, true) // Ctrl+C is for the program
	win.WaitForSingleObject(pi.hProcess, win.INFINITE)
	code: win.DWORD
	win.GetExitCodeProcess(pi.hProcess, &code)
	win.ExitProcess(code)
}
