package kuraokami

import "base:runtime"
import "core:fmt"
import "core:c"
import "core:sync"
import "core:testing"
import "core:strings"
import "core:encoding/base64"
import sdl "vendor:sdl3"
import "core:image/png"
import "core:bytes"
import "core:os"
import "core:unicode/utf8"

line_text :: proc(t: ^Term, y: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	for c in row(t, y) {
		buf: [4]u8
		if c.wide != 2 do strings.write_string(&b, cell_text(t, c.ch, &buf))
	}
	return strings.trim_right(strings.to_string(b), " ")
}

mk_once: sync.Once

mk :: proc(cols, rows: int) -> ^Term {
	// Only the fields the core reads, and only once: tests run in parallel, and writing cfg on every call
	// (the fuzzers make thousands of terminals) would race with test_keybinds, which loads a palette.
	sync.once_do(&mk_once, proc() {cfg.palette, cfg.scrollback, cfg.fg, cfg.bg = DEFAULT_PALETTE, 10000, 0xc5c8c6, 0x1d1f21})
	t := new(Term)
	t.cell_w, t.cell_h = 10, 20
	term_init(t, cols, rows)
	return t
}

feed :: proc(t: ^Term, s: string) {term_feed(t, transmute([]u8)s)}

@(init) // the tests run side by side: none may count on what another one has set
test_config_defaults :: proc "contextless" () {
	cfg.agent_commands = "claude, opencode, agy, codex, gemini"
}

@(test)
test_basic :: proc(tt: ^testing.T) {
	t := mk(10, 3)
	defer {term_destroy(t); free(t)}
	feed(t, "hello\r\nworld")
	testing.expect_value(tt, line_text(t, 0), "hello")
	testing.expect_value(tt, line_text(t, 1), "world")
	feed(t, "\x1b[1;1H\x1b[2K\x1b[31mX")
	testing.expect_value(tt, line_text(t, 0), "X")
	testing.expect_value(tt, row(t, 0)[0].fg, PAL | 1)
	feed(t, "\x1b[38;2;1;2;3mY\x1b[38:2::4:5:6mZ")
	testing.expect_value(tt, row(t, 0)[1].fg, u32(0x010203))
	testing.expect_value(tt, row(t, 0)[2].fg, u32(0x040506))
}

@(test)
test_wrap_scroll_wide :: proc(tt: ^testing.T) {
	t := mk(4, 2)
	defer {term_destroy(t); free(t)}
	feed(t, "abcdefgh\r\nij")
	testing.expect_value(tt, line_text(t, 0), "efgh")
	testing.expect_value(tt, line_text(t, 1), "ij")
	testing.expect_value(tt, t.primary.count, 3)
	testing.expect_value(tt, t.total_pushed, i64(1))
	feed(t, "\x1b[2J\x1b[H日本x")
	testing.expect_value(tt, line_text(t, 0), "日本")
	testing.expect_value(tt, row(t, 0)[1].wide, u8(2))
	testing.expect_value(tt, line_text(t, 1), "x")
}

@(test)
test_alt_and_region :: proc(tt: ^testing.T) {
	t := mk(5, 4)
	defer {term_destroy(t); free(t)}
	feed(t, "1\r\n2\r\n3\r\n4")
	feed(t, "\x1b[?1049h")
	testing.expect_value(tt, line_text(t, 0), "")
	feed(t, "\x1b[2;3r\x1b[3;1Hz\n")
	testing.expect_value(tt, line_text(t, 1), "z")
	feed(t, "\x1b[?1049l")
	testing.expect_value(tt, line_text(t, 3), "4")
	testing.expect_value(tt, t.cy, 3)
	feed(t, "\x1b[6n")
	testing.expect_value(tt, string(t.reply[:]), "\x1b[4;2R")
}

@(test)
test_resize :: proc(tt: ^testing.T) {
	t := mk(10, 4)
	defer {term_destroy(t); free(t)}
	feed(t, "a\r\nb\r\nc\r\nd")
	term_resize(t, 6, 2)
	testing.expect_value(tt, line_text(t, 0), "c")
	testing.expect_value(tt, line_text(t, 1), "d")
	testing.expect_value(tt, t.cy, 1)
	term_resize(t, 12, 5)
	testing.expect_value(tt, line_text(t, 3), "d")
	testing.expect_value(tt, t.cy, 3)
}

@(test)
test_kitty_and_sixel :: proc(tt: ^testing.T) {
	t := mk(20, 10)
	defer {term_destroy(t); free(t)}
	px := [12]u8{255, 0, 0, 0, 255, 0, 0, 0, 255, 9, 9, 9}
	b64, _ := base64.encode(px[:], allocator = context.temp_allocator)
	// chunked transmit + place: 2x2 RGB image
	half := len(b64) / 2
	feed(t, strings.concatenate({"\x1b_Ga=T,f=24,s=2,v=2,i=7,m=1;", b64[:half], "\x1b\\\x1b_Gm=0;", b64[half:], "\x1b\\"}, context.temp_allocator))
	img, ok := t.gfx.images[7]
	testing.expect(tt, ok)
	if ok {
		testing.expect_value(tt, img.w, 2)
		testing.expect_value(tt, img.pixels[4], u8(0))
		testing.expect_value(tt, img.pixels[5], u8(255))
	}
	testing.expect_value(tt, len(t.gfx.placements), 1)
	testing.expect_value(tt, string(t.reply[:]), "\x1b_Gi=7;OK\x1b\\")
	feed(t, "\x1b_Ga=d,d=A\x1b\\")
	testing.expect_value(tt, len(t.gfx.placements), 0)
	testing.expect_value(tt, len(t.gfx.images), 0)
	// zlib-compressed transfer (o=z), and a corrupt stream
	feed(t, "\x1b_Ga=t,f=24,s=2,v=2,o=z,i=20;eJz7z8DA8B+EOTk5ARgqAxk=\x1b\\")
	if zi, zok := t.gfx.images[20]; zok do testing.expect_value(tt, zi.pixels[4], u8(0)) // second pixel: green, as RGBA
	else do testing.expect(tt, false)
	clear(&t.reply)
	feed(t, "\x1b_Ga=t,f=24,s=2,v=2,o=z,i=21;AAAAAAAA\x1b\\")
	testing.expect_value(tt, string(t.reply[:]), "\x1b_Gi=21;EINVAL:zlib\x1b\\")
	feed(t, "\x1b_Ga=d,d=A\x1b\\")
	// TUIs (ratatui etc.) draw images on the alternate screen and erase them with ED 2
	feed(t, "\x1b[?1049h")
	feed(t, strings.concatenate({"\x1b_Ga=T,f=24,s=2,v=2,i=8;", b64, "\x1b\\"}, context.temp_allocator))
	testing.expect_value(tt, len(t.gfx.placements), 1)
	feed(t, "\x1b[2J")
	testing.expect_value(tt, len(t.gfx.placements), 0)
	// an image left on the alternate screen must not come back when the next program enters it
	feed(t, strings.concatenate({"\x1b_Ga=T,f=24,s=2,v=2,i=9;", b64, "\x1b\\"}, context.temp_allocator))
	feed(t, "\x1b[?1049l\x1b[?1049h")
	testing.expect_value(tt, len(t.gfx.placements), 0)
	// images scroll with the text on the alternate screen and leave when scrolled out
	feed(t, "\x1b[2J\x1b[3;1H")
	feed(t, strings.concatenate({"\x1b_Ga=T,f=24,s=2,v=2,i=10;", b64, "\x1b\\"}, context.temp_allocator))
	row0 := t.gfx.placements[0].abs_row
	feed(t, "\x1b[2S") // scroll up 2
	testing.expect_value(tt, t.gfx.placements[0].abs_row, row0 - 2)
	feed(t, "\x1b[1;1H\x1b[2L") // insert 2 lines at the top: back where it was
	testing.expect_value(tt, t.gfx.placements[0].abs_row, row0)
	feed(t, "\x1b[50S")
	testing.expect_value(tt, len(t.gfx.placements), 0)
	feed(t, "\x1b[?1049l\x1b_Ga=d,d=A\x1b\\")
	// primary screen, inside a scroll region
	feed(t, "\x1b[2J\x1b[2;8r\x1b[4;1H")
	feed(t, strings.concatenate({"\x1b_Ga=T,f=24,s=2,v=2,i=11;", b64, "\x1b\\"}, context.temp_allocator))
	row0 = t.gfx.placements[0].abs_row
	feed(t, "\x1b[2;1H\x1b[M") // delete the region's first line: everything below moves up
	testing.expect_value(tt, t.gfx.placements[0].abs_row, row0 - 1)
	feed(t, "\x1b[r\x1b_Ga=d,d=A\x1b\\")
	// sixel: one red column 6px tall, 3 wide
	feed(t, "\x1bPq#1;2;100;0;0#1!3~\x1b\\")
	testing.expect_value(tt, len(t.gfx.images), 1)
	for _, im in t.gfx.images {
		testing.expect_value(tt, im.w, 3)
		testing.expect_value(tt, im.h, 6)
		testing.expect_value(tt, im.pixels[0], u8(255))
	}
}

@(test)
test_osc :: proc(tt: ^testing.T) {
	t := mk(20, 3)
	defer {term_destroy(t); free(t)}
	feed(t, "\x1b]2;my title\x07\x1b]8;;https://x.y\x1b\\L\x1b]8;;\x1b\\\x1b]52;c;aGk=\x07\x1b]133;A\x07")
	testing.expect_value(tt, t.title, "my title")
	testing.expect(tt, cell_link(row(t, 0)[0]) != 0)
	testing.expect_value(tt, t.clipboard_set, "hi")
	testing.expect_value(tt, len(t.marks), 1)
	feed(t, "\x1b]11;?\x1b\\")
	testing.expect(tt, strings.has_prefix(string(t.reply[:]), "\x1b]11;rgb:"))
}

@(test)
test_reflow :: proc(tt: ^testing.T) {
	t := mk(10, 3)
	defer {term_destroy(t); free(t)}
	feed(t, "abcdefghijKLMNO\r\nxy")
	testing.expect_value(tt, line_text(t, 0), "abcdefghij")
	testing.expect(tt, row_ln(t, 0).wrapped)
	term_resize(t, 20, 3)
	testing.expect_value(tt, line_text(t, 0), "abcdefghijKLMNO")
	testing.expect_value(tt, line_text(t, 1), "xy")
	testing.expect_value(tt, t.cy, 1)
	testing.expect_value(tt, t.cx, 2)
	term_resize(t, 5, 3)
	// 15 chars -> 3 rows of 5, plus "xy" = 4 lines; screen shows the last 3
	testing.expect_value(tt, line_text(t, 0), "fghij")
	testing.expect_value(tt, line_text(t, 1), "KLMNO")
	testing.expect_value(tt, line_text(t, 2), "xy")
	testing.expect_value(tt, t.cx, 2)
	// wide chars never split across rows
	feed(t, "\x1b[2J\x1b[H")
	feed(t, "ab日本")
	term_resize(t, 3, 3)
	testing.expect_value(tt, line_text(t, 0), "ab")
	testing.expect_value(tt, line_text(t, 1), "日")
}

@(test)
test_graphemes :: proc(tt: ^testing.T) {
	t := mk(10, 2)
	defer {term_destroy(t); free(t)}
	feed(t, "éx👨‍👩‍👧🇯🇵")
	testing.expect_value(tt, line_text(t, 0), "éx👨‍👩‍👧🇯🇵")
	testing.expect_value(tt, t.cx, 6) // é(1) x(1) family(2) flag(2)
}

@(test)
test_kitty_keyboard :: proc(tt: ^testing.T) {
	t := mk(10, 2)
	defer {term_destroy(t); free(t)}
	feed(t, "\x1b[>1u\x1b[?u")
	testing.expect_value(tt, string(t.reply[:]), "\x1b[?1u")
	testing.expect_value(tt, kb_flags(t), u8(1))
	feed(t, "\x1b[<u")
	testing.expect_value(tt, kb_flags(t), u8(0))
	testing.expect_value(tt, kitty_encode(1, sdl.K_ESCAPE, 0, 1, 0), "\x1b[27u")
	testing.expect_value(tt, kitty_encode(1, sdl.K_A, MOD_CTRL, 1, 0), "\x1b[97;5u")
	testing.expect_value(tt, kitty_encode(1, sdl.K_A, 0, 1, 0), "")
	testing.expect_value(tt, kitty_encode(1, sdl.K_1, MOD_SHIFT, 1, 0), "") // Shift+1 types "!"
	testing.expect_value(tt, kitty_encode(1, sdl.K_A, MOD_SHIFT, 1, 0), "") // Shift+a types "A"
	testing.expect_value(tt, kitty_encode(1, sdl.K_1, MOD_SHIFT | MOD_CTRL, 1, 0), "\x1b[49;6u")
	testing.expect_value(tt, kitty_encode(1, sdl.K_UP, MOD_SHIFT, 1, 0), "\x1b[1;2A")
	testing.expect_value(tt, kitty_encode(1, sdl.K_UP, 0, 1, 0), "\x1b[A")
	testing.expect_value(tt, kitty_encode(10, sdl.K_A, 0, 3, 0), "\x1b[97;1:3u")
	testing.expect_value(tt, kitty_encode(24, sdl.K_A, MOD_SHIFT, 1, 'A'), "\x1b[97;2;65u")
}

@(test)
test_keybinds :: proc(tt: ^testing.T) {
	old := cfg
	defer cfg = old
	config_defaults()
	b, ok := find_bind(sdl.K_T, sdl.KMOD_LCTRL | sdl.KMOD_LSHIFT)
	testing.expect(tt, ok && b.action == .New_Tab)
	testing.expect(tt, bind_add("ctrl+shift+t=split_down"))
	b, ok = find_bind(sdl.K_T, sdl.KMOD_LCTRL | sdl.KMOD_LSHIFT)
	testing.expect(tt, ok && b.action == .Split_Down)
	testing.expect(tt, bind_add("alt+3=goto_tab:3"))
	b, ok = find_bind(sdl.K_3, sdl.KMOD_LALT)
	testing.expect(tt, ok && b.action == .Goto_Tab && b.arg == 3)
	testing.expect(tt, bind_add("ctrl+equal=unbind"))
	testing.expect(tt, bind_add("ctrl+a>c=new_tab") && bind_add("ctrl+a>shift+5=split_right") && !bind_add("ctrl+a>=copy"))
	b, ok = find_bind(sdl.K_C, {}, {MOD_CTRL, sdl.K_A})
	testing.expect(tt, ok && b.action == .New_Tab && is_prefix({MOD_CTRL, sdl.K_A}))
	_, ok = find_bind(sdl.K_C, {})
	testing.expect(tt, !ok)
	_, ok = find_bind(sdl.K_EQUALS, sdl.KMOD_LCTRL)
	testing.expect(tt, !ok)
	testing.expect(tt, !bind_add("ctrl+nosuchkey=copy"))
	testing.expect(tt, !bind_add("ctrl+a=nosuchaction"))
	context.allocator = runtime.heap_allocator() // a test running beside this one may still read these strings
	errs := make([dynamic]string, context.temp_allocator)
	config_apply_text("theme = dracula\nbackground = #000001 # navy\nrestore-session = true    # 日本語\nbogus = 1\nfont-size = x", &errs)
	testing.expect_value(tt, cfg.bg, u32(1))
	testing.expect(tt, cfg.restore_session)
	testing.expect_value(tt, cfg.palette[1], u32(0xff5555))
	testing.expect_value(tt, len(errs), 2)
	triggers_checks(tt)
	clear(&errs)
	for s in SETTINGS { 	// what the settings list offers is accepted
		if s.def != "" do config_apply_text(fmt.tprintf("%s = %s", s.key, s.def), &errs)
		if s.choices != "" do for c in strings.split(s.choices, "|", context.temp_allocator) do config_apply_text(fmt.tprintf("%s = %s", s.key, c), &errs)
	}
	testing.expect(tt, len(errs) == 0, strings.join(errs[:], " / ", context.temp_allocator))
	delete(cfg.triggers)
	cfg.triggers = {}
	delete(cfg.binds)
	cfg.binds = {}
}

@(test)
test_search :: proc(tt: ^testing.T) {
	t := mk(10, 3)
	defer {term_destroy(t); free(t)}
	feed(t, "foo\r\nbar Foo\r\nbaz\r\nqux\r\nend")
	needle := []rune{'f', 'o', 'o'}
	pos, ok := search(t, needle, {t.total_pushed + 3, 0}, -1)
	testing.expect(tt, ok)
	testing.expect_value(tt, pos, [2]i64{1, 4})
	pos, ok = search(t, needle, pos, -1)
	testing.expect_value(tt, pos, [2]i64{0, 0})
	_, ok = search(t, needle, pos, -1)
	testing.expect(tt, !ok)
}

@(test)
test_shell_integration :: proc(tt: ^testing.T) {
	integration_ready = true // no restore: tests run in parallel and a restore would race the other test using it
	argv, env := integrate({"/usr/bin/zsh"})
	testing.expect_value(tt, len(argv), 1)
	found := false
	for e in env do if e[0] == "ZDOTDIR" do found = true
	testing.expect_value(tt, found, ODIN_OS != .Windows) // the Windows build leaves zsh and fish out
	argv, env = integrate({"/bin/bash"})
	testing.expect_value(tt, len(argv), 3)
	testing.expect_value(tt, argv[1], "--rcfile")
	argv, env = integrate({"/bin/bash", "-c", "true"}) // explicit args: untouched
	testing.expect_value(tt, len(argv), 3)
	testing.expect(tt, env == nil)
}

@(test)
test_prompt_resets_crashed_tui :: proc(tt: ^testing.T) {
	t := mk(20, 5)
	defer {term_destroy(t); free(t)}
	feed(t, "\x1b[?1049h\x1b[?1000h\x1b[?1006h\x1b[?25l\x1b[?2004h") // a TUI that is killed or forgets to undo its modes
	feed(t, "\x1b]133;A\x07") // still on the alternate screen (tmux etc.): nothing is reset
	testing.expect_value(tt, t.mouse_mode, 1000)
	feed(t, "\x1b[?1049l\x1b]133;A\x07") // it restored the screen but not the modes
	testing.expect_value(tt, t.mouse_mode, 0)
	testing.expect_value(tt, t.cursor_hidden, false)
	testing.expect_value(tt, t.bracketed, true) // the shell's own mode is kept
}

@(test)
test_freetype_layout :: proc(tt: ^testing.T) {
	// Offsets measured from the system FreeType headers (x86_64 LP64).
	when ODIN_OS == .Linux && ODIN_ARCH == .amd64 {
		testing.expect_value(tt, offset_of(FT_FaceRec, face_flags), uintptr(16))
		testing.expect_value(tt, offset_of(FT_FaceRec, num_fixed_sizes), uintptr(56))
		testing.expect_value(tt, offset_of(FT_FaceRec, available_sizes), uintptr(64))
		testing.expect_value(tt, offset_of(FT_FaceRec, units_per_EM), uintptr(136))
		testing.expect_value(tt, offset_of(FT_FaceRec, glyph), uintptr(152))
		testing.expect_value(tt, offset_of(FT_FaceRec, size), uintptr(160))
		testing.expect_value(tt, offset_of(FT_SizeRec, metrics), uintptr(24))
		testing.expect_value(tt, offset_of(FT_Size_Metrics, ascender), uintptr(24))
		testing.expect_value(tt, offset_of(FT_GlyphSlotRec, advance), uintptr(128))
		testing.expect_value(tt, offset_of(FT_GlyphSlotRec, bitmap), uintptr(152))
		testing.expect_value(tt, offset_of(FT_GlyphSlotRec, bitmap_left), uintptr(192))
		testing.expect_value(tt, offset_of(FT_Bitmap, buffer), uintptr(16))
		testing.expect_value(tt, offset_of(FT_Bitmap, pixel_mode), uintptr(26))
		testing.expect_value(tt, size_of(FT_Bitmap_Size), 32)
	}
}

@(test)
test_png_roundtrip :: proc(tt: ^testing.T) {
	px := [12]u8{255, 0, 0, 0, 255, 0, 0, 0, 255, 9, 8, 7} // 2x2, bottom-up
	data := png_encode_rgb(px[:], 2, 2)
	img, err := png.load_from_bytes(data)
	testing.expect(tt, err == nil)
	if err == nil {
		defer png.destroy(img)
		b := image_bytes(img)
		testing.expect_value(tt, img.width, 2)
		testing.expect_value(tt, b[0], u8(0)) // top-left = last row of input = (0,0,255)
		testing.expect_value(tt, b[2], u8(255))
	}
}

@(test)
test_security_kitty_files :: proc(tt: ^testing.T) {
	t := mk(20, 5)
	defer {term_destroy(t); free(t)}
	b64 :: proc(s: string) -> string {e, _ := base64.encode(transmute([]u8)s, allocator = context.temp_allocator); return e}
	// Device files must be refused (reading /dev/zero would never end).
	feed(t, strings.concatenate({"\x1b_Ga=t,t=f,f=100,i=1;", b64("/dev/zero"), "\x1b\\"}, context.temp_allocator))
	testing.expect(tt, strings.contains(string(t.reply[:]), "EPERM"))
	clear(&t.reply)
	// t=t outside a temp dir must neither be read nor deleted.
	victim := "./tty-graphics-protocol-victim.txt"
	_ = os.write_entire_file(victim, transmute([]u8)string("keep me"))
	defer os.remove(victim)
	abs, _ := os.get_absolute_path(victim, context.temp_allocator)
	feed(t, strings.concatenate({"\x1b_Ga=t,t=t,f=100,i=2;", b64(abs), "\x1b\\"}, context.temp_allocator))
	testing.expect(tt, strings.contains(string(t.reply[:]), "EPERM"))
	testing.expect(tt, os.exists(victim))
	clear(&t.reply)
	// Relative paths are refused.
	feed(t, strings.concatenate({"\x1b_Ga=t,t=f,f=100,i=3;", b64("etc/passwd"), "\x1b\\"}, context.temp_allocator))
	testing.expect(tt, strings.contains(string(t.reply[:]), "EPERM"))
}

@(test)
test_security_limits :: proc(tt: ^testing.T) {
	t := mk(20, 5)
	defer {term_destroy(t); free(t)}
	// A huge placement must not loop for 2^30 lines.
	px := [3]u8{1, 2, 3}
	e, _ := base64.encode(px[:], allocator = context.temp_allocator)
	feed(t, strings.concatenate({"\x1b_Ga=T,f=24,s=1,v=1,i=9,r=999999999,c=999999999;", e, "\x1b\\"}, context.temp_allocator))
	testing.expect(tt, len(t.gfx.placements) == 1 && t.gfx.placements[0].rows <= MAX_PLACE_CELLS)
	// Oversized dimensions are rejected instead of overflowing.
	feed(t, "\x1b_Ga=t,f=32,s=99999999999,v=99999999999,i=10;AAAA\x1b\\")
	_, ok := t.gfx.images[10]
	testing.expect(tt, !ok)
	// An unterminated OSC stops growing at the cap and is not executed.
	big := strings.repeat("x", MAX_OSC + 1000, context.temp_allocator)
	feed(t, "\x1b]2;")
	feed(t, big)
	feed(t, "\x07")
	testing.expect(tt, len(t.strbuf) <= MAX_OSC)
	testing.expect(tt, t.title == "")
}

@(test)
test_security_urls :: proc(tt: ^testing.T) {
	testing.expect(tt, url_allowed("https://example.com"))
	testing.expect(tt, url_allowed("mailto:a@b.c"))
	testing.expect(tt, !url_allowed("javascript:alert(1)"))
	testing.expect(tt, !url_allowed("ssh://host"))
	when ODIN_OS != .Windows { 	// Windows: test_windows_paths
		testing.expect(tt, url_allowed("file:///tmp"))
		testing.expect(tt, !url_allowed("file:///usr/bin/sh")) // executable
	}
	testing.expect(tt, !url_allowed("file:///x/evil.desktop"))  // launcher
}

@(test)
test_palette_and_cmd_done :: proc(tt: ^testing.T) {
	q :: proc(s: string) -> []rune {return utf8.string_to_runes(s, context.temp_allocator)}
	split := Palette_Item{label = "右に分割", kind = .Action, action = .Split_Right}
	testing.expect(tt, palette_match(split, q("右分")))        // Japanese subsequence
	testing.expect(tt, palette_match(split, q("split")))      // English action name
	testing.expect(tt, !palette_match(split, q("theme")))
	testing.expect(tt, palette_match(Palette_Item{label = "テーマ: dracula", kind = .Theme}, q("drc")))
	// OSC 133 C/D produce a finished-command record with the exit status.
	t := mk(10, 2)
	defer {term_destroy(t); free(t)}
	feed(t, "\x1b]133;C\x07\x1b]133;D;3\x07")
	testing.expect(tt, t.cmd_done.pending)
	testing.expect_value(tt, t.cmd_done.status, 3)
	feed(t, "\x1b]133;D;0\x07") // D without C is ignored
	testing.expect_value(tt, t.cmd_done.status, 3)
}

@(test)
test_ime_enter_does_not_eat_commit :: proc(tt: ^testing.T) {
	// Enter never produces TEXT_INPUT, so handling it must not drop the IME commit that follows.
	e := sdl.KeyboardEvent{key = sdl.K_RETURN}
	e.timestamp = 1_000_000_000
	suppress_text_of(e, true)
	testing.expect_value(tt, app.suppress_until, u64(0))
	// A handled printable key (e.g. Ctrl+Shift+C) still drops its own text...
	c := sdl.KeyboardEvent{key = sdl.K_C}
	c.timestamp = 2_000_000_000
	suppress_text_of(c, true)
	testing.expect(tt, app.suppress_until > c.timestamp)
	// ...but only for that keypress: text arriving later is kept.
	testing.expect(tt, app.suppress_until < c.timestamp + 100_000_000)
	app.suppress_until = 0
}

@(test)
test_fish_integration_env :: proc(tt: ^testing.T) {
	integration_ready = true // no restore: tests run in parallel and a restore would race the other test using it
	_, env := integrate({"/usr/bin/fish"})
	found := false
	for e in env do if e[0] == "XDG_DATA_DIRS" && strings.contains(e[1], "/xdg:") do found = true
	testing.expect_value(tt, found, ODIN_OS != .Windows)
}

@(test)
test_reflow_keeps_image_anchor :: proc(tt: ^testing.T) {
	t := mk(10, 6)
	defer {term_destroy(t); free(t)}
	// A long wrapped line above the image: narrowing the window adds rows above it.
	feed(t, "abcdefghijklmnopqrs\r\n")
	px := [3]u8{1, 2, 3}
	e, _ := base64.encode(px[:], allocator = context.temp_allocator)
	feed(t, strings.concatenate({"\x1b_Ga=T,f=24,s=1,v=1,i=5,c=1,r=1,C=1;", e, "\x1b\\X"}, context.temp_allocator))
	// The image sits on the line that starts with "X".
	img_line :: proc(t: ^Term) -> string {
		for p in t.gfx.placements {
			l, ok := abs_line(t, p.abs_row)
			// A string pointing at a compound literal can't be returned (an error since Odin dev-2026-11): use a static byte.
			@(static) one: [1]u8
			if ok {
				one[0] = u8(l[0].ch)
				return string(one[:])
			}
		}
		return "?"
	}
	testing.expect_value(tt, img_line(t), "X")
	term_resize(t, 5, 6)
	testing.expect_value(tt, img_line(t), "X")
	term_resize(t, 20, 6)
	testing.expect_value(tt, img_line(t), "X")
}

@(test)
test_agent_detection :: proc(tt: ^testing.T) {
	testing.expect_value(tt, agent_name_of("claude"), "claude")
	testing.expect_value(tt, agent_name_of("FOO=1 npx @anthropic-ai/claude-code --resume"), "claude")
	testing.expect_value(tt, agent_name_of("/usr/local/bin/opencode run"), "opencode")
	testing.expect_value(tt, agent_name_of("git status"), "")
	testing.expect_value(tt, agent_name_of("vim claude.md"), "") // the agent name as an argument is not an agent
	testing.expect_value(tt, agent_name_of("cd ~/app && clear && claude --resume"), "claude")
	testing.expect_value(tt, agent_name_of("echo claude | tee x"), "")

	t := mk(40, 10)
	defer {term_destroy(t); free(t)}
	// shell integration: command start, title = command line
	feed(t, "\x1b]133;C\x07\x1b]2;claude\x07")
	testing.expect_value(tt, t.agent.name, "claude")
	testing.expect_value(tt, agent_state(t), Agent_State.Working) // output just arrived
	feed(t, "\x07") // bell: wants the user
	testing.expect_value(tt, agent_state(t), Agent_State.Blocked)
	t.agent.attention = false
	t.agent.last_output = {} // long quiet
	testing.expect_value(tt, agent_state(t), Agent_State.Idle)
	t.agent.last_output = {}
	feed(t, "Do you want to proceed? (y/n)")
	t.agent.last_output = {}
	testing.expect_value(tt, agent_state(t), Agent_State.Blocked) // question on screen
	feed(t, "\x1b]7700;working;refactoring\x07") // explicit report wins
	testing.expect_value(tt, agent_state(t), Agent_State.Working)
	testing.expect_value(tt, t.agent.detail, "refactoring")
	feed(t, "\x1b]133;D;0\x07")
	testing.expect_value(tt, agent_state(t), Agent_State.Done)
	feed(t, "\x1b]133;C\x07\x1b]2;ls\x07") // next command clears the finished agent
	testing.expect_value(tt, agent_state(t), Agent_State.None)
}

@(test)
test_pane_tree_tile_and_detach :: proc(tt: ^testing.T) {
	// 4 leaves tiled 2x2, then detach two: the remaining leaf nodes must stay the same pointers
	// (agents_tile detaches several leaves of one tree in a row) and the tree must stay consistent.
	terms: [4]^Term
	leaves: [4]^Node
	for i in 0 ..< 4 {
		terms[i] = mk(10, 3)
		leaves[i] = new(Node)
		leaves[i].term = terms[i]
	}
	defer for i in 0 ..< 4 {term_destroy(terms[i]); free(terms[i]); free(leaves[i])}
	rows := [2]^Node{build_chain(leaves[0:2], true), build_chain(leaves[2:4], true)}
	tab := Tab{}
	tab.root = build_chain(rows[:], false)
	tab.focus = leaves[1]
	count :: proc(n: ^Node) -> int {return 1 if n.term != nil else count(n.a) + count(n.b)}
	parents_ok :: proc(n: ^Node) -> bool {
		if n.term != nil do return true
		return n.a.parent == n && n.b.parent == n && parents_ok(n.a) && parents_ok(n.b)
	}
	testing.expect_value(tt, count(tab.root), 4)
	testing.expect(tt, detach_leaf(&tab, leaves[0]))
	testing.expect(tt, detach_leaf(&tab, leaves[1])) // its sibling was leaves[0]'s parent chain
	testing.expect_value(tt, count(tab.root), 2)
	testing.expect(tt, parents_ok(tab.root) && tab.root.parent == nil)
	testing.expect(tt, contains_leaf(tab.root, leaves[2]) && contains_leaf(tab.root, leaves[3]))
	testing.expect(tt, tab.focus == leaves[2] || tab.focus == leaves[3]) // focus left the detached pane
	testing.expect(tt, detach_leaf(&tab, leaves[2]))
	testing.expect(tt, tab.root == leaves[3])
	testing.expect(tt, !detach_leaf(&tab, leaves[3])) // the only pane
}

@(test)
test_rune_width_table :: proc(tt: ^testing.T) {
	for r in rune(0) ..< 0x10000 do if rune_width(r) != rune_width_slow(r) {
		testing.expectf(tt, false, "width of U+%04X: table %d, ranges %d", r, rune_width(r), rune_width_slow(r))
		return
	}
	// ambiguous-width = wide, in a table of its own: the other tests run at the same time.
	table: [0x10000 / 4]u8
	bmp_width_build(&table, true)
	for r in rune(0) ..< 0x10000 {
		w := int(table[r >> 2] >> (u32(r & 3) * 2) & 3)
		n := rune_width(r)
		if w != n && !(n == 1 && w == 2) {testing.expectf(tt, false, "U+%04X: %d and %d cells", r, n, w); return}
	}
	for r in "○※①→αж°×…" do testing.expectf(tt, rune_width_slow(r, true) == 2 && rune_width_slow(r) == 1, "%v is ambiguous", r)
	for r in "a─█\ue0b0\u00ad~❯" do testing.expectf(tt, rune_width_slow(r, true) == 1, "%v stays narrow", r)
	testing.expect(tt, rune_width_slow(0x0301, true) == 0 && rune_width_slow('日', true) == 2)
	for e, i in AMBIGUOUS do testing.expect(tt, e[0] <= e[1] && (i == 0 || AMBIGUOUS[i - 1][1] < e[0]))
}

@(test)
test_fast_paths_match_bytewise :: proc(tt: ^testing.T) {
	// The bulk ASCII / whole-sequence UTF-8 paths must give the same screen as feeding one byte at a time.
	long := "hello world, a long line that wraps around the edge\r\n日本語とASCIIが混在する行で全角が右端をまたぐ\r\n" +
		"\x1b[3;5HXYZ\x1b[1;1H漢字\x1b[1;2Habc\x1b[?7lno autowrap here, overflow overflow\x1b[?7h\r\n" +
		"é 👨‍👩‍👧 🇯🇵 \xff bad \xe3\x81 split\r\n\x1b[4h insert\x1b[4l \x1b(0lqk\x1b(B end" +
		// CJK runs: wrapping, overwriting wide halves, VS16 / ZWJ joins, Latin and Greek, invalid 3-byte forms
		"\r\n漢字漢字漢字漢字漢字漢字漢字漢字漢字\x1b[2;2Hかなカナ\x1b[2;1H\u00e9 \u03b1\u03b2\u03b3 \u2460\u2461 字\uFE0F \U0001F468\u200D字 ok" +
		"\x1b[3;16H漢字かな\x1b[1;1Hあ\x1b[1;1Hb\xe5\xad\x97\xed\xa0\x80\xe0\x80\x80 z"
	// Short cases each start on a fresh screen, so earlier output cannot move them onto a slow path.
	cases := [?]string {
		long,
		"x\U0001F468\u200D字 ok",                  // a CJK character joining a ZWJ cluster
		"漢字\x1b[1;2Hかな",                          // overwriting the tail of a wide character
		"ab漢字cd\x1b[1;3Hé",                        // narrow over the head of a wide character
		"0123456789012345漢",                         // wide character that does not fit: wraps
		"字\uFE0F字\u0301字 \u00e9\u0301 \U0001F1EF\U0001F1F5", // VS16, combining marks, flags
		// deferred blanking: scrolled-in lines and EL 2 at column 0 under a background color (BCE)
		"\x1b[44mone\ntwo\nthree\nfour\nfive\nsix\nseven\nab\x1b[0m\ncd\n漢字\nef",
		"a full line of text!!\r\x1b[2Kab\x1b[2;5H\x1b[2Kcd\x1b[3;1H\x1b[41m\x1b[2Kxy\x1b[0mz",
		"0123456789abcdefghij\n\x1b[2Kshort\x1b[3D!\n\x1b[2K\x1b[1mbold",
		"XXXXXXXXXXXXXXXXX\r\x1b[2Kabcdef\x1b[1G\x1b[2P", // delete chars on a pending row: stale cells must not slide in
		"YYYYYYYYYYYYYYYYY\r\x1b[2Kab\x1b[1G\x1b[@",       // insert chars: written cells must not be pushed past the edge
		"ZZZZZZZZZZZZZZZZZ\r\x1b[2K\x1b[31mab\x1b[0mcd\x1b#8",                // SGR keeps the row pending; DECALN fills it
		"WWWWWWWWWWWWWWWWW\r\x1b[2K\x1b[1mab\x1b[3G\x1b[1Pq\x1b[K",       // a pending row read by DCH, then EL
		"VVVVVVVVVVVVVVVVV\r\x1b[2Kabcdef\rXY\x1b[1mZ漢字かな\r\n\x1b[2K漢字かな\r日", // CR, then overwrite the start of a pending row
		"UUUUUUUUUUUUUUUUU\r\x1b[2K012345678901234漢x",                // a wide character fills the pending row to the edge, then wraps
		"TTTTTTTTTTTTTTTTT\r\x1b[2K\x1b[4C漢字\x1b[2G日",              // a gap before the text, then a write inside the gap
		"\x1b[38;2;1;2;3;48;5;200mA\x1b[mB\x1b[1;4;7m漢\x1b[0;;1mC\x1b[38:2::9:8:7mD\x1b[?1mE\x1b[>4;1mF", // SGR forms: inline fast path vs state machine
		"\x1b(0é lqk漢x\x1b(B 字a b\x1b[4h字cd\x1b[4l 漢a\x1b[2b",                               // ASCII inside a CJK run: DEC line drawing, insert mode
	}
	for s in cases {
		a, b := mk(17, 6), mk(17, 6)
		defer {term_destroy(a); free(a); term_destroy(b); free(b)}
		feed(a, s)
		for i in 0 ..< len(s) do term_feed(b, transmute([]u8)s[i:i + 1])
		testing.expect_value(tt, a.cx, b.cx)
		testing.expect_value(tt, a.cy, b.cy)
		for y in 0 ..< 6 {
			testing.expect_value(tt, line_text(a, y), line_text(b, y))
			for x in 0 ..< 17 do testing.expectf(tt, row(a, y)[x] == row(b, y)[x], "case %q: cell %d,%d", s, x, y)
		}
	}
}

@(test)
test_cell_packing :: proc(tt: ^testing.T) {
	c: Cell
	c.ch, c.wide, c.fg, c.bg = CLUSTER_BASE + 65535, 3, 0xffffff, DEF_BG
	set_link(&c, MAX_LINKS - 1)
	c.attr_bits = attr_mask({.Bold, .Strike})
	testing.expect_value(tt, c.ch, CLUSTER_BASE + 65535)
	testing.expect_value(tt, c.wide, 3)
	testing.expect_value(tt, c.fg, 0xffffff)
	testing.expect_value(tt, c.bg, DEF_BG)
	testing.expect_value(tt, cell_link(c), MAX_LINKS - 1)
	testing.expect(tt, attrs(c) == {.Bold, .Strike})
	// The tag bits tell default, palette and RGB apart (default colors also carry the PAL bit).
	testing.expect(tt, DEF_FG & DEF == DEF && DEF_BG & DEF == DEF)
	testing.expect(tt, (PAL | 255) & DEF == PAL && 0xffffff & PAL == 0)
	t := mk(10, 2)
	defer {term_destroy(t); free(t)}
	feed(t, "\x1b[1;3;9;38;5;200;48;2;1;2;3mA\x1b[22;23mB\x1b[0mC")
	a, b, cc := row(t, 0)[0], row(t, 0)[1], row(t, 0)[2]
	testing.expect(tt, attrs(a) == {.Bold, .Italic, .Strike})
	testing.expect_value(tt, a.fg, PAL | 200)
	testing.expect_value(tt, a.bg, 0x010203)
	testing.expect(tt, attrs(b) == {.Strike})
	testing.expect(tt, attrs(cc) == {} && cc.fg == DEF_FG && cc.bg == DEF_BG)
}

@(test)
test_unicode_placeholders :: proc(tt: ^testing.T) {
	t := mk(20, 6)
	defer {term_destroy(t); free(t)}
	px := [16]u8{255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 9, 9, 9, 255}
	b64, _ := base64.encode(px[:], allocator = context.temp_allocator)
	// what ratatui-image sends: transmit with a virtual placement, then placeholder cells
	feed(t, "\x1b[3;5H")
	feed(t, strings.concatenate({"\x1b_Gq=2,i=0x123456,a=T,U=1,f=32,t=d,s=2,v=2,m=0;", b64, "\x1b\\"}, context.temp_allocator))
	testing.expect_value(tt, len(t.gfx.placements), 0) // nothing drawn at the cursor
	testing.expect_value(tt, t.cx, 4) // and the cursor did not move
	img, ok := t.gfx.images[0x123456]
	testing.expect(tt, ok && img.virt)
	// row 1 with explicit row/col, then inherited cells; row 2 with only the row diacritic
	feed(t, "\x1b[38;2;18;52;86m\U0010EEEE\u0305\u0305\U0010EEEE\U0010EEEE\x1b[m")
	feed(t, "\x1b[4;5H\x1b[38;2;18;52;86m\U0010EEEE\u030D\U0010EEEE\x1b[m")
	line := row(t, 2)
	testing.expect_value(tt, line[4].wide, u8(0)) // one cell each
	prev: Placeholder
	want := [3][2]int{{0, 0}, {0, 1}, {0, 2}}
	for x in 4 ..< 7 {
		buf: [4]u8
		p := placeholder_decode(cell_text(t, line[x].ch, &buf), line[x].fg, prev)
		testing.expect(tt, p.ok)
		testing.expect_value(tt, p.img, u32(0x123456))
		testing.expect_value(tt, [2]int{p.row, p.col}, want[x - 4])
		prev = p
	}
	line = row(t, 3)
	prev = {}
	for x in 4 ..< 6 {
		buf: [4]u8
		p := placeholder_decode(cell_text(t, line[x].ch, &buf), line[x].fg, prev)
		testing.expect_value(tt, [2]int{p.row, p.col}, [2]int{1, x - 4})
		prev = p
	}
	// 256-color id and the third diacritic (most significant byte)
	p := placeholder_decode("\U0010EEEE\u0305\u0305\u030E", PAL | 7, {})
	testing.expect_value(tt, p.img, u32(2 << 24 | 7))
	testing.expect(tt, !placeholder_decode("x", PAL | 7, {}).ok)
	testing.expect(tt, !placeholder_decode("\U0010EEEE", DEF, {}).ok)
	// the image is kept under memory pressure and released by a=d
	feed(t, "\x1b_Ga=d,d=a\x1b\\")
	testing.expect(tt, !img.virt)
}

@(test)
test_placeholder_slice :: proc(tt: ^testing.T) {
	// 25x20 image, 10x20 cells, own size: cell (0,1) shows x 10..20, cell (0,2) only x 20..25
	dst, uv, ok := placeholder_slice(25, 20, 0, 0, 0, 1, 10, 20)
	testing.expect(tt, ok)
	testing.expect_value(tt, dst, [4]f32{0, 0, 10, 20})
	testing.expect_value(tt, uv, [4]f32{0.4, 0, 0.8, 1})
	dst, uv, ok = placeholder_slice(25, 20, 0, 0, 0, 2, 10, 20)
	testing.expect_value(tt, dst, [4]f32{0, 0, 5, 20})
	_, _, ok = placeholder_slice(25, 20, 0, 0, 0, 3, 10, 20)
	testing.expect(tt, !ok) // past the image
	// fit into 4x1 cells (40x20 box): scaled to 25x20, centered with 7.5 px on each side
	dst, uv, ok = placeholder_slice(25, 20, 4, 1, 0, 0, 10, 20)
	testing.expect_value(tt, dst, [4]f32{7.5, 0, 10, 20})
	testing.expect_value(tt, uv[0], 0)
}

@(test)
test_agent_kind :: proc(tt: ^testing.T) {
	k, i := agent_kind("claude")
	testing.expect_value(tt, k, Agent_Kind.Claude)
	k, i = agent_kind("agy")
	testing.expect_value(tt, k, Agent_Kind.Antigravity)
	k, i = agent_kind("aider")
	testing.expect_value(tt, k, Agent_Kind.Other)
	testing.expect_value(tt, i, 'A') // unknown agents show their initial
	k, i = agent_kind("")
	testing.expect_value(tt, k, Agent_Kind.Other)
}

@(test)
test_pending_blank_recycled_lines :: proc(tt: ^testing.T) {
	// Once scrollback is full, scrolling reuses the oldest line, which still holds wide characters.
	// A deferred blank must never let those stale cells show through (or be mistaken for wide halves).
	a, b := mk(12, 4), mk(12, 4)
	defer {term_destroy(a); free(a); term_destroy(b); free(b)}
	sb := strings.builder_make(context.temp_allocator)
	lines := [?]string {
		"漢字漢字漢字\n", "\x1b[42mxx\x1b[0m\n", "abc\n", // LF only: the next line starts mid-row
		"\r\n漢\x1b[31m字a\x1b[0mかな\r\n", "\x1b[44m\x1b[2K\x1b[0m 日本\r\n", "\x1b[5Ca漢\r\n", // CRLF, SGR between, gaps
		"0123456789漢字\r\n", // a wide character that wraps at the edge
	}
	for i in 0 ..< 10100 do strings.write_string(&sb, lines[i % len(lines)])
	strings.write_string(&sb, "\r\ntail") // LF alone keeps the column, so start the last line at column 0
	s := strings.to_string(sb)
	feed(a, s)
	for off := 0; off < len(s); off += 1 do term_feed(b, transmute([]u8)s[off:off + 1]) // one byte per call: no deferral survives a call
	ra, rb := screen(a), screen(b)
	testing.expect_value(tt, ra.count, rb.count)
	for i in 0 ..< ra.count {
		la, lb := ring_line(ra, i), ring_line(rb, i)
		for x in 0 ..< 12 do if la[x] != lb[x] {testing.expectf(tt, false, "line %d cell %d differs", i, x); return}
	}
	testing.expect_value(tt, line_text(a, 3), "tail")
	testing.expect_value(tt, a.pend, 0) // never left pending after term_feed
}

@(test)
test_spawn_detached_leaves_no_zombie :: proc(tt: ^testing.T) {
	when ODIN_OS == .Linux || ODIN_OS == .FreeBSD || ODIN_OS == .OpenBSD || ODIN_OS == .NetBSD || ODIN_OS == .Darwin {
		spawn_detached({"true"})
		// The middle child was reaped inside spawn_detached and the helper belongs to init: nothing left here.
		st: c.int
		testing.expect_value(tt, waitpid(-1, &st, 1 /* WNOHANG */), c.int(-1))
		testing.expect_value(tt, notify_markup_escape("<b>a & b</b>"), "&lt;b&gt;a &amp; b&lt;/b&gt;")
	}
}

@(test)
test_image_file_symlink_to_system_path :: proc(tt: ^testing.T) {
	when ODIN_OS == .Linux {
		// A symlink in /tmp passes the path rules as written; the resolved target must be refused.
		link := fmt.tprintf("/tmp/kuraokami-test-%d-link", os.get_pid())
		os.remove(link)
		testing.expect(tt, os.symlink("/proc/self/environ", link) == nil)
		defer os.remove(link)
		testing.expect_value(tt, kitty_file_allowed(link, false), "")
		_, e := read_image_file(link)
		testing.expect_value(tt, e, "EPERM:system path")
		// Not a regular file.
		_, e2 := read_image_file("/dev/shm")
		testing.expect(tt, e2 != "")
	}
}
