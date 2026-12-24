package kuraokami

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

// Shell scripts are embedded in the binary and written to the data dir at startup.
ZSH_ENV :: #load("../shell/zshenv", string)
ZSH_INTEG :: #load("../shell/kuraokami.zsh", string)
BASH_INTEG :: #load("../shell/kuraokami.bash", string)
PWSH_INTEG :: #load("../shell/kuraokami.ps1", string)
FISH_INTEG :: #load("../shell/fish/vendor_conf.d/kuraokami.fish", string)

integration_dir :: proc() -> string {
	when ODIN_OS == .Windows do return fmt.tprintf("%s/shell", config_dir())
	else {
		if x := os.get_env("XDG_DATA_HOME", context.temp_allocator); x != "" do return fmt.tprintf("%s/kuraokami/shell", x)
		return fmt.tprintf("%s/.local/share/kuraokami/shell", home_dir())
	}
}

integration_ready: bool

// Writes the scripts (only when changed). Integration is disabled if this fails.
install_shell_integration :: proc() {
	dir := integration_dir()
	if dir == "" || !cfg.shell_integration do return
	when ODIN_OS == .Windows { 	// Git Bash and PowerShell
		sub := dir
		files := [?][2]string{{"kuraokami.bash", BASH_INTEG}, {"kuraokami.ps1", PWSH_INTEG}}
	} else {
		sub := fmt.tprintf("%s/xdg/fish/vendor_conf.d", dir)
		files := [?][2]string {
			{".zshenv", ZSH_ENV},
			{"kuraokami.zsh", ZSH_INTEG},
			{"kuraokami.bash", BASH_INTEG},
			{"xdg/fish/vendor_conf.d/kuraokami.fish", FISH_INTEG},
		}
	}
	if err := os.make_directory_all(sub); err != nil && err != os.General_Error.Exist do return // Exist = already there
	for f in files {
		path := fmt.tprintf("%s/%s", dir, f[0])
		if old, err := os.read_entire_file_from_path(path, context.temp_allocator); err == nil && string(old) == f[1] do continue
		// Rename into place: a shell of another window starting right now must not read half a script.
		tmp := fmt.tprintf("%s.%d", path, os.get_pid())
		if os.write_entire_file(tmp, transmute([]u8)f[1]) != nil || os.rename(tmp, path) != nil {
			_ = os.remove(tmp)
			return
		}
	}
	integration_ready = true
}

// Adds shell integration: zsh via ZDOTDIR injection, bash via --rcfile, PowerShell via -Command, cmd via PROMPT.
integrate :: proc(argv: []string) -> ([]string, [][2]string) {
	if !integration_ready || len(argv) == 0 do return argv, nil
	env := make([dynamic][2]string, context.temp_allocator)
	dir := integration_dir()
	append(&env, [2]string{"KURAOKAMI_SHELL_PRESET", "1" if cfg.shell_preset else "0"})
	append(&env, [2]string{"KURAOKAMI_SHELL_DIR", dir})
	when ODIN_OS == .Windows {
		switch strings.trim_suffix(filepath.base(argv[0]), ".exe") {
		case "bash":
			if len(argv) == 1 { 	// only plain interactive bash; explicit args are left alone
				out := make([]string, 3, context.temp_allocator)
				out[0], out[1], out[2] = argv[0], "--rcfile", fmt.tprintf("%s/kuraokami.bash", dir)
				return out, env[:]
			}
		case "powershell", "pwsh":
			if len(argv) == 1 { 	// as text, not as a file: Windows refuses to run script files by default
				out := make([]string, 4, context.temp_allocator)
				out[0], out[1], out[2] = argv[0], "-NoExit", "-Command"
				out[3] = ". ([ScriptBlock]::Create((Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $env:KURAOKAMI_SHELL_DIR 'kuraokami.ps1'))))"
				return out, env[:]
			}
		case "cmd":
			prompt := os.get_env("PROMPT", context.temp_allocator)
			append(&env, [2]string{"PROMPT", fmt.tprintf("$e]9;9;$P$e\\$e]133;A$e\\%s", prompt if prompt != "" else "$P$G")})
			return argv, env[:]
		}
	} else {
		switch filepath.base(argv[0]) {
		case "zsh":
			if orig, ok := os.lookup_env("ZDOTDIR", context.temp_allocator); ok do append(&env, [2]string{"KURAOKAMI_ORIG_ZDOTDIR", orig})
			append(&env, [2]string{"ZDOTDIR", dir})
			return argv, env[:]
		case "bash":
			if len(argv) == 1 { 	// only plain interactive bash; explicit args are left alone
				out := make([]string, 3, context.temp_allocator)
				out[0], out[1], out[2] = argv[0], "--rcfile", fmt.tprintf("%s/kuraokami.bash", dir)
				return out, env[:]
			}
		case "fish":
			// fish reads vendor_conf.d from every XDG_DATA_DIRS entry; the script removes ours again.
			data := os.get_env("XDG_DATA_DIRS", context.temp_allocator)
			if data == "" do data = "/usr/local/share:/usr/share"
			append(&env, [2]string{"XDG_DATA_DIRS", fmt.tprintf("%s/xdg:%s", dir, data)})
			return argv, env[:]
		}
	}
	return argv, nil
}

@(private)
_keep_strings :: strings.Builder
