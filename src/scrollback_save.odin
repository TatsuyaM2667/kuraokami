package kuraokami

import "core:encoding/base64"
import "core:fmt"
import "core:strings"
import "core:sync"

// save-scrollback: a session file (session.odin) then also holds what its panes showed, as text with
// colors, in one "scroll BASE64" line after the pane's "leaf" line. A new pane is fed that text before its
// shell starts. Off by default: what a terminal showed can hold passwords and keys.

SCROLL_SAVE_LINES :: 10_000 // per pane, the newest ones
SCROLL_SAVE_BYTES :: 8 << 20

// The primary screen with its history: term_feed of this text shows it again, at any width.
// Links, images and underline styles are left out. Caller holds t.mu.
term_dump :: proc(t: ^Term) -> string {
	r := &t.primary
	n := r.count
	blank :: proc(l: []Cell) -> bool {for c in l do if c != BLANK do return false; return true}
	for n > 0 && blank(ring_line(r, n - 1)) do n -= 1
	b := strings.builder_make(context.temp_allocator)
	pen := BLANK
	for i in max(0, n - SCROLL_SAVE_LINES) ..< n {
		ln := ring_ln(r, i)
		wrapped := ln.wrapped && i + 1 < n
		end := len(ln.cells)
		if !wrapped do for end > 0 && ln.cells[end - 1] == BLANK do end -= 1
		for c in ln.cells[:end] {
			if c.wide >= 2 do continue // the second half of a wide character, or the gap before one
			if c.fg != pen.fg || c.bg != pen.bg || c.attr_bits != pen.attr_bits {
				sgr_write(&b, c)
				pen = c
			}
			buf: [4]u8
			s := cell_text(t, c.ch, &buf)
			if c.ch < ' ' || (c.ch >= 0x7f && c.ch < 0xa0) || strings.has_prefix(s, "\U0010EEEE") do s = " "
			strings.write_string(&b, s)
		}
		if wrapped do continue
		if pen.fg != DEF_FG || pen.bg != DEF_BG || pen.attr_bits != 0 do strings.write_string(&b, "\x1b[m")
		pen = BLANK
		strings.write_string(&b, "\r\n")
	}
	s := strings.to_string(b)
	if len(s) > SCROLL_SAVE_BYTES {
		s = s[len(s) - SCROLL_SAVE_BYTES:]
		s = s[strings.index_byte(s, '\n') + 1:]
	}
	return s
}

sgr_write :: proc(b: ^strings.Builder, c: Cell) {
	CODES := [Attr]int{.Bold = 1, .Dim = 2, .Italic = 3, .Underline = 4, .Blink = 5, .Inverse = 7, .Hidden = 8, .Strike = 9}
	strings.write_string(b, "\x1b[0")
	for code, a in CODES do if a in attrs(c) do fmt.sbprintf(b, ";%d", code)
	color :: proc(b: ^strings.Builder, c: u32, base: int) {
		if c & DEF == DEF do return
		if c & PAL != 0 do fmt.sbprintf(b, ";%d;5;%d", base, c & 0xff)
		else do fmt.sbprintf(b, ";%d;2;%d;%d;%d", base, c >> 16 & 0xff, c >> 8 & 0xff, c & 0xff)
	}
	color(b, c.fg, 38)
	color(b, c.bg, 48)
	strings.write_byte(b, 'm')
}

scroll_write :: proc(b: ^strings.Builder, t: ^Term) {
	sync.mutex_lock(&t.mu)
	s := term_dump(t)
	sync.mutex_unlock(&t.mu)
	if s == "" do return
	e, _ := base64.encode(transmute([]u8)s, allocator = context.temp_allocator)
	fmt.sbprintf(b, "scroll %s\n", e)
}

// Shows saved output in a terminal whose shell has not started yet.
scroll_feed :: proc(t: ^Term, line: string) {
	s, err := base64.decode(line, allocator = context.temp_allocator)
	if err != nil do return
	term_feed(t, s)
	term_feed(t, transmute([]u8)string("\x1b[m\x1b[2m── ここまで前回の表示 ──\x1b[m\r\n"))
	// ConPTY starts by clearing the screen: move everything up into the scrollback first.
	when ODIN_OS == .Windows do for _ in 0 ..< t.rows do term_feed(t, []u8{'\n'})
	t.dirty = true
}

// A session without what its panes showed. Same text when there is none.
scroll_strip :: proc(text: string) -> string {
	if !strings.contains(text, "\nscroll ") do return text
	b := strings.builder_make(context.temp_allocator)
	rest := text
	for line in strings.split_lines_iterator(&rest) do if !strings.has_prefix(line, "scroll ") {
		strings.write_string(&b, line)
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}
