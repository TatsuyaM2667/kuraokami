package kuraokami

import "core:encoding/hex"
import "core:fmt"
import "core:strings"

// XTGETTCAP (DCS + q NAMES ST): what this terminal can do beyond the terminfo entry of its TERM.
// Neovim, tmux, fish and others ask, mostly over ssh, where the variables of the local side are missing.

TERMCAPS := [?][2]string {
	{"TN", "xterm-256color"},
	{"name", "xterm-256color"},
	{"Co", "256"},
	{"colors", "256"},
	{"RGB", "8/8/8"},
	{"Tc", ""}, // true color
	{"setrgbf", "\x1b[38;2;%p1%d;%p2%d;%p3%dm"},
	{"setrgbb", "\x1b[48;2;%p1%d;%p2%d;%p3%dm"},
	{"Su", ""}, // underline styles
	{"Smulx", "\x1b[4:%p1%dm"},
	{"Setulc", "\x1b[58:2::%p1%{65536}%/%d:%p1%{256}%/%{255}%&%d:%p1%{255}%&%dm"},
	{"smxx", "\x1b[9m"},
	{"rmxx", "\x1b[29m"},
	{"Ss", "\x1b[%p1%d q"}, // cursor shape
	{"Se", "\x1b[0 q"},
	{"Cs", "\x1b]12;%p1%s\x07"}, // cursor color
	{"Cr", "\x1b]112\x07"},
	{"Ms", "\x1b]52;%p1%s;%p2%s\x07"}, // clipboard
	{"Sync", "\x1b[?2026%?%p1%{1}%-%tl%eh%;"},
	{"indn", "\x1b[%p1%dS"},
	{"rin", "\x1b[%p1%dT"},
}

MAX_TERMCAPS :: 64 // names answered per request

xtgettcap :: proc(t: ^Term, names: string) {
	rest := names
	n := 0
	for enc in strings.split_iterator(&rest, ";") {
		if n += 1; n > MAX_TERMCAPS do return
		// Only hexadecimal text goes back into the reply: it is typed into the program.
		raw, ok := hex.decode(transmute([]u8)enc, context.temp_allocator)
		if !ok || len(raw) == 0 {reply(t, "\x1bP0+r\x1b\\"); continue}
		found := false
		for c in TERMCAPS do if c[0] == string(raw) && !(c[0] == "Ms" && !cfg.clipboard_write) {
			found = true
			reply(t, fmt.tprintf("\x1bP1+r%s%s%s\x1b\\", enc, "=" if c[1] != "" else "", string(hex.encode(transmute([]u8)c[1], context.temp_allocator))))
		}
		if !found do reply(t, fmt.tprintf("\x1bP0+r%s\x1b\\", enc))
	}
}
