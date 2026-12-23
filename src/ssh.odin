package kuraokami

import "core:encoding/base64"
import "core:fmt"
import "core:os"
import "core:strings"

// `kuraokami ssh [options] host`: ssh, with the shell integration (directory, prompt marks, exit codes) on the
// far end. The scripts travel inside the remote command and land in ~/.cache/kuraokami/shell over there; the
// user's own shell files are not touched. Anything but a plain login goes to ssh unchanged.

SSH_VALUED :: "BbcDEeFIiJLlmOopQRSWwP" // ssh options that are followed by a value

// Runs on the far end under sh. {…} are filled in by ssh_bootstrap.
@(private = "file")
SCRIPT_HEAD :: `d=${XDG_CACHE_HOME:-$HOME/.cache}/kuraokami/shell
s=${SHELL:-/bin/sh}
o=$(umask); umask 077
put() { cat > "$d/$1.$$" && mv -f "$d/$1.$$" "$d/$1"; }
if mkdir -p "$d/xdg/fish/vendor_conf.d" 2>/dev/null; then
`
@(private = "file")
SCRIPT_TAIL :: `umask "$o"
export TERM_PROGRAM=kuraokami COLORTERM=truecolor KURAOKAMI_SHELL_DIR="$d" KURAOKAMI_SHELL_PRESET=0
case ${s##*/} in
zsh) [ -n "${ZDOTDIR+x}" ] && export KURAOKAMI_ORIG_ZDOTDIR="$ZDOTDIR"
	export ZDOTDIR="$d"; exec "$s" -l ;;
bash) exec "$s" -lc 'exec "$0" --rcfile "$KURAOKAMI_SHELL_DIR/kuraokami.bash" -i' "$s" ;;
fish) export XDG_DATA_DIRS="$d/xdg:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"; exec "$s" -l ;;
esac
fi
umask "$o"
exec "$s" -l
`

ssh_script :: proc() -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, SCRIPT_HEAD)
	files := [?][2]string{{".zshenv", ZSH_ENV}, {"kuraokami.zsh", ZSH_INTEG}, {"kuraokami.bash", BASH_INTEG}, {"xdg/fish/vendor_conf.d/kuraokami.fish", FISH_INTEG}}
	for f in files do fmt.sbprintf(&b, "put %s <<'KURAOKAMI_EOF'\n%s\nKURAOKAMI_EOF\n", f[0], f[1])
	strings.write_string(&b, SCRIPT_TAIL)
	return strings.to_string(b)
}

// One word for the login shell over there, whichever it is (fish and csh too): no quotes, newlines or "!" inside.
ssh_bootstrap :: proc() -> string {
	enc, _ := base64.encode(transmute([]u8)ssh_script(), allocator = context.temp_allocator)
	return fmt.tprintf("exec sh -c 'k=%s; eval \"$(printf %%s \"$k\" | base64 -d 2>/dev/null || printf %%s \"$k\" | openssl base64 -d -A)\"'", enc)
}

// Arguments for ssh: with the bootstrap when this is a plain interactive login.
ssh_args :: proc(args: []string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	append(&out, "ssh")
	i, _ := skip_options(args, SSH_VALUED)
	plain := i == len(args) - 1 // a host and no command
	for a in args[:min(i, len(args))] do if len(a) >= 2 && a[0] == '-' do for ch in a[1:] {
		if strings.contains_rune("NTWfsGVQO", ch) do plain = false // no shell on the far end
		if strings.contains_rune(SSH_VALUED, ch) do break
	}
	if plain do append(&out, "-t")
	append(&out, ..args)
	if plain do append(&out, ssh_bootstrap())
	return out[:]
}

ssh_cli :: proc(args: []string) {
	if len(args) == 0 {
		fmt.eprintln("usage: kuraokami ssh [ssh options] [user@]host")
		os.exit(2)
	}
	exec_shell(ssh_args(args), nil)
}
