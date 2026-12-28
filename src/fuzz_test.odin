package kuraokami

// Structure-aware fuzzing of the parser, headless. Every byte the terminal shows can come from an
// attacker (cat of a file, ssh, a build log), so the parser must never index out of bounds, never
// crash and never break the screen invariants, whatever it is fed.
//
// A short run (FUZZ_CASES cases) is part of the normal test suite. Long runs:
//   odin test src -define:FUZZ_CASES=200000 -define:ODIN_TEST_NAMES=kuraokami.test_fuzz_parser \
//     -define:ODIN_TEST_RANDOM_SEED=<n> -extra-linker-flags:"-L$(pwd)/lib" -define:COMPRESS_OUTPUT_ALLOCATE_MAX=268435456
// Tests are built with bounds checks on, so an out-of-range index stops the run at the faulting line.
// A failing case is printed as a quoted string that can be pasted into a regression test.

import "core:encoding/base64"
import "core:fmt"
import "core:math/rand"
import "core:strings"
import "core:testing"

FUZZ_CASES :: #config(FUZZ_CASES, 300)

fuzz_pick :: proc(xs: []string) -> string {return xs[rand.int_max(len(xs))]}

@(private = "file")
fuzz_num :: proc(b: ^strings.Builder) {
	switch rand.int_max(6) {
	case 0: // nothing: default parameter
	case 1: fmt.sbprint(b, rand.int_max(3))
	case 2: fmt.sbprint(b, rand.int_max(300))
	case 3: fmt.sbprint(b, 65535 + rand.int_max(3))
	case 4: strings.write_string(b, "99999999999999999999")
	case 5: fmt.sbprint(b, rand.int_max(2) == 0 ? 1 << 31 : 4294967296)
	}
}

// One element of terminal output: printable text, control bytes, or an escape sequence.
@(private = "file")
fuzz_token :: proc(b: ^strings.Builder) {
	switch rand.int_max(19) {
	case 0, 1:
		strings.write_string(b, fuzz_pick({"a", "hello world", " ", "~", "0123456789abcdefghij"}))
	case 2:
		strings.write_string(b, fuzz_pick({"漢", "字かな", "é", "\u0301", "\u200D", "\uFE0F", "❤", "\uFE0E", "ﾞ", "क", "्", "ि", "👨‍👩‍👧", "🇯🇵", "\U0001F600", "①", "ｱ", "\U0010EEEE\u0305"}))
	case 3: // broken and odd UTF-8
		strings.write_string(b, fuzz_pick({"\xff", "\xc3", "\xe3\x81", "\xf0\x9f\x98", "\xed\xa0\x80", "\xc0\x80", "\xf4\x90\x80\x80", "\x80\x80"}))
	case 4: // C0 and C1
		bt := [?]u8{0x00, 0x07, 0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f, 0x18, 0x1a, 0x7f, 0x84, 0x9b, 0x9d}
		strings.write_byte(b, bt[rand.int_max(len(bt))])
	case 5, 6, 7: // CSI with random parameters
		strings.write_string(b, "\x1b[")
		strings.write_string(b, fuzz_pick({"", "", "", "?", ">", "<", "=", " "}))
		for k in 0 ..< rand.int_max(5) {
			if k > 0 do strings.write_byte(b, rand.int_max(6) == 0 ? ':' : ';')
			fuzz_num(b)
		}
		if rand.int_max(8) == 0 do strings.write_string(b, fuzz_pick({"$", "\"", " ", "!", "'"}))
		finals := "@ABCDEFGHIJKLMPSTXZ`abcdefghlmnpqrstuxz{|}~"
		strings.write_byte(b, finals[rand.int_max(len(finals))])
	case 8: // SGR, including extended colors
		strings.write_string(b, fuzz_pick({"\x1b[38;5;", "\x1b[48;2;", "\x1b[58:2::", "\x1b[38;2;", "\x1b["}))
		for k in 0 ..< rand.int_max(6) {
			if k > 0 do strings.write_byte(b, ';')
			fuzz_num(b)
		}
		strings.write_byte(b, 'm')
	case 9: // ESC sequences
		strings.write_string(b, fuzz_pick({"\x1b7", "\x1b8", "\x1bD", "\x1bE", "\x1bM", "\x1bc", "\x1b#8", "\x1b(0", "\x1b(B", "\x1bH", "\x1b=", "\x1b>", "\x1b", "\x1b\\"}))
	case 10: // modes that change how text is stored
		strings.write_string(b, fuzz_pick({"\x1b[?1049h", "\x1b[?1049l", "\x1b[?47h", "\x1b[?1047l", "\x1b[4h", "\x1b[4l", "\x1b[?7l", "\x1b[?7h", "\x1b[?6h", "\x1b[?6l", "\x1b[?69h", "\x1b[?2026h", "\x1b[?2026l", "\x1b[?2027h", "\x1b[?2027l", "\x1b[?737769l", "\x1b[?7;25;737769s", "\x1b[?7;25;737769r", "\x1b[?1h", "\x1b[?25l"}))
	case 11: // scroll regions and margins
		fmt.sbprintf(b, "\x1b[%d;%dr", rand.int_max(50) - 5, rand.int_max(50) - 5)
		if rand.int_max(2) == 0 do fmt.sbprintf(b, "\x1b[%d;%ds", rand.int_max(150), rand.int_max(150))
	case 12: // OSC
		strings.write_string(b, fuzz_pick({"\x1b]0;", "\x1b]2;", "\x1b]8;;", "\x1b]8;id=x;", "\x1b]4;", "\x1b]10;", "\x1b]11;?", "\x1b]52;c;", "\x1b]7;file://", "\x1b]133;", "\x1b]7700;", "\x1b]1337;", "\x1b]9;", "\x1b]9;4;", "\x1b]777;notify;", "\x1b]99;", "\x1b]99;i=1:d=0:p=buttons;", "\x1b]3008;start=", "\x1b]3008;end=", "\x1b]5522;type=write", "\x1b]5522;type=wdata:mime=QQ==;", "\x1b]5522;type=walias:mime=QQ==;", "\x1b]5522;type=read;", "\x1b]22;>wait,", "\x1b]22;<", "\x1b]22;?__current__,", "\x1b]22;=", "\x1b]2254;a=r;", "\x1b]5524;i=a", "\x1b]5524;i=a:p=", "\x1b]5524;", "\x1b]72;t=a:i=1;", "\x1b]72;t=o:x=1;", "\x1b]72;t=o:o=3;", "\x1b]72;t=p:x=0:m=1;", "\x1b]72;t=p:x=-1:y=32:X=1:Y=1;", "\x1b]72;t=k:x=1:X=2;", "\x1b]72;t=P:x=-1;", "\x1b]72;t=r:x=1:y=1;", "\x1b]72;t=E:y=9;", "\x1b]72;m=0;"}))
		strings.write_string(b, fuzz_pick({"", "title", "http://x/", "A;", "B", "D;1", "1;rgb:ff/00/00", "?", "aGVsbG8=", "working", "\x07", "x\x1b"}))
		strings.write_string(b, fuzz_pick({"\x07", "\x1b\\", "", "\x9c"}))
	case 13: // kitty graphics, inline (no files: t=d only)
		fmt.sbprintf(b, "\x1b_Ga=%c,f=%s,s=%d,v=%d,i=%d,c=%d,r=%d,U=%d,m=%d,q=2;", rune(fuzz_pick({"t", "T", "p", "d", "q"})[0]), fuzz_pick({"24", "32", "100"}), rand.int_max(5), rand.int_max(5), rand.int_max(4), rand.int_max(4), rand.int_max(4), rand.int_max(2), rand.int_max(2))
		strings.write_string(b, fuzz_pick({"", "AAAA", "/////w==", "AAAAAAAAAAAAAAAAAAAAAAAA", "!!", "eJzLSM3JyQcABiwCFQ=="}))
		strings.write_string(b, "\x1b\\")
	case 14: // sixel
		strings.write_string(b, fuzz_pick({"\x1bPq", "\x1bP0;1;0q", "\x1bP;;q"}))
		strings.write_string(b, fuzz_pick({"#0;2;100;0;0#0~~@@", "\"1;1;4;4#1!10~-~", "!99999~", "#999;2;1;1;1", "$-$-", "\"0;0;0;0"}))
		strings.write_string(b, fuzz_pick({"\x1b\\", "", "\x9c"}))
	case 16: // smooth scroll regions
		fmt.sbprintf(b, "\x1b]2254;a=d:i=%d:x=%d:y=%d:w=%d:h=%d:k=%d:p=%d\x07", rand.int_max(6), rand.int_max(90), rand.int_max(30), rand.int_max(130), rand.int_max(45), rand.int_max(9), rand.int_max(2))
	case 17:
		fmt.sbprintf(b, "\x1b]2254;a=s:i=%d:%s=%d\x1b\\", rand.int_max(6), fuzz_pick({"d", "P"}), rand.int_max(900) - 400)
	case 18:
		strings.write_string(b, fuzz_pick({"\x1b]2254;a=q\x07", "\x1b]2254;a=r\x07", "\x1b]2254;a=r:i=1\x07", "\x1b]2254;a=d:i=1:x=1:y=1:w=20:h=5\x07", "\x1b]2254;a=s:i=1:d=2147483647\x07"}))
	case 15: // DCS queries and REP
		strings.write_string(b, fuzz_pick({"\x1bP$qm\x1b\\", "\x1bP$qr\x1b\\", "\x1bP+q544e\x1b\\", "x\x1b[99999b", "\x1b[0b", "\x1b[?u", "\x1b[>1u", "\x1b[=1;1u", "\x1b[<u", "\x1b[>1;4;2:3:3 q", "\x1b[>0;4:0:0:9:99999 q", "\x1b[>29;:;0;2:: q", "\x1b[>40;2:1 q", "\x1b[4:3;58:5:1mu"}))
	}
}

// Everything the renderer, search and resize rely on after term_feed returns.
fuzz_check :: proc(tt: ^testing.T, t: ^Term, input: string) -> bool {
	ok := true
	fail :: proc(tt: ^testing.T, input: string, msg: string, args: ..any) {
		testing.expectf(tt, false, "%s\n  input: %q", fmt.tprintf(msg, ..args), input)
	}
	if t.cx < 0 || t.cx >= t.cols || t.cy < 0 || t.cy >= t.rows {fail(tt, input, "cursor %d,%d outside %dx%d", t.cx, t.cy, t.cols, t.rows); ok = false}
	if t.top < 0 || t.top > t.bot || t.bot >= t.rows {fail(tt, input, "scroll region %d..%d with %d rows", t.top, t.bot, t.rows); ok = false}
	if t.pend != 0 {fail(tt, input, "row left pending"); ok = false}
	for r in ([2]^Ring{&t.primary, &t.alt}) {
		if r.count < 0 || r.count > len(r.buf) || r.head < 0 || (len(r.buf) > 0 && r.head >= len(r.buf)) {fail(tt, input, "ring count %d head %d len %d", r.count, r.head, len(r.buf)); ok = false}
	}
	if !ok do return false
	for y in 0 ..< t.rows {
		l := row(t, y)
		if len(l) != t.cols {fail(tt, input, "row %d has %d cells, want %d", y, len(l), t.cols); return false}
		for x in 0 ..< len(l) {
			c := l[x]
			if c.wide == 1 && (x + 1 >= len(l) || l[x + 1].wide != 2) {fail(tt, input, "row %d col %d: wide head without its tail", y, x); return false}
			if c.wide == 2 && (x == 0 || l[x - 1].wide != 1) {fail(tt, input, "row %d col %d: wide tail without its head", y, x); return false}
		}
	}
	return true
}

@(test)
test_fuzz_parser :: proc(tt: ^testing.T) {
	sizes := [?][2]int{{80, 24}, {1, 1}, {2, 3}, {7, 2}, {120, 40}, {3, 50}}
	b := strings.builder_make(context.temp_allocator)
	for n in 0 ..< FUZZ_CASES {
		sz := sizes[n % len(sizes)]
		t := mk(sz[0], sz[1])
		strings.builder_reset(&b)
		for _ in 0 ..< 1 + rand.int_max(40) do fuzz_token(&b)
		s := strings.to_string(b)
		// Feed in random chunks: sequences split across reads take the byte-by-byte paths. The steps are
		// logged so a failure can be replayed exactly.
		steps := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&steps, "mk(%d, %d)", sz[0], sz[1])
		for off := 0; off < len(s); {
			k := min(len(s) - off, 1 + rand.int_max(64))
			term_feed(t, transmute([]u8)s[off:off + k])
			fmt.sbprintf(&steps, "; feed %q", s[off:off + k])
			off += k
			if rand.int_max(8) == 0 { 	// the scrollback is packed whenever the pane is quiet
				t.pack_pos = 0
				for term_pack(t, 1000) {}
				fmt.sbprint(&steps, "; pack")
			}
			if rand.int_max(16) == 0 {
				c, r := 1 + rand.int_max(130), 1 + rand.int_max(45)
				term_resize(t, c, r)
				fmt.sbprintf(&steps, "; resize(%d, %d)", c, r)
				clear(&t.reply)
			}
		}
		good := fuzz_check(tt, t, strings.to_string(steps))
		term_destroy(t)
		free(t)
		free_all(context.temp_allocator)
		b = strings.builder_make(context.temp_allocator)
		if !good do return
	}
}

// Image payloads from the PTY go through the PNG decoder and the zlib inflater: corrupt them at random.
@(test)
test_fuzz_images :: proc(tt: ^testing.T) {
	px: [6 * 5 * 3]u8
	for &p, i in px do p = u8(i * 37)
	png_ok := png_encode_rgb(px[:], 6, 5, context.allocator)
	defer delete(png_ok)
	// zlib streams of raw RGB, from Python's zlib at level 9: 6x5 with fixed Huffman codes, 16x16 with dynamic ones.
	z_fixed, _ := base64.decode("eNrjOiHHhYEYcID/DYzEIwAhbB0R")
	z_dyn, _ := base64.decode("eNpl0aEOhTAQRFF8fX19fX09Ho/H4/F4PB6Px+PxeL7gTdLXmw2snJ6Q3aFp/uOc896HEFJKbdv2fT+O47Is+75f16VX5QrBxccY8dM0FX/ft/VgfVw+5yw/DIP8uq7HccjrVV6hq2N913VfrxwP1kfw8zxv23ae5/M8eF8Hz7HW61W5QrBdnnKK1434UOe1DOWoTHm9KlcIZhl7LOVbD2aZcizllPLlFcY61pdjX145HqyPfMspP6v4VAfPsd/yFYLt8pRD+fhc57UM5djyFYJZxh5L+fgfzc8Xyg==")
	defer {delete(z_fixed); delete(z_dyn)}
	Src :: struct {data: []u8, head: string}
	srcs := [?]Src{{png_ok, "f=100"}, {z_fixed, "f=24,s=6,v=5,o=z"}, {z_dyn, "f=24,s=16,v=16,o=z"}}
	b := strings.builder_make(context.temp_allocator)
	for n in 0 ..< max(FUZZ_CASES / 3, 50) {
		src := srcs[n % len(srcs)]
		data := make([]u8, len(src.data))
		defer delete(data)
		copy(data, src.data)
		if n >= len(srcs) do for _ in 0 ..< 1 + rand.int_max(8) { // the first round is unmodified: the inputs must decode
			i := rand.int_max(len(data))
			switch rand.int_max(3) {
			case 0: data[i] ~= u8(1 << uint(rand.int_max(8)))
			case 1: data[i] = u8(rand.int_max(256))
			case 2: data[i] = 0xff
			}
		}
		cut := data[:len(data) - rand.int_max(len(data) / 2)] if n >= len(srcs) && rand.int_max(4) == 0 else data
		t := mk(20, 6)
		strings.builder_reset(&b)
		fmt.sbprintf(&b, "\x1b_Ga=T,%s,i=%d,q=1;%s\x1b\\", src.head, 1 + n % 3, base64_encode_tmp(cut))
		term_feed(t, transmute([]u8)strings.to_string(b))
		if n < len(srcs) do testing.expectf(tt, len(t.reply) == 0, "unmodified %s did not load: %s", src.head, string(t.reply[:]))
		term_destroy(t)
		free(t)
		free_all(context.temp_allocator)
		b = strings.builder_make(context.temp_allocator)
	}
}

@(private = "file")
base64_encode_tmp :: proc(data: []u8) -> string {
	s, _ := base64.encode(data, allocator = context.temp_allocator)
	return s
}

// Inputs the fuzzer found, kept as regression tests (each broke the screen or indexed out of bounds).
@(test)
test_fuzz_regressions :: proc(tt: ^testing.T) {
	Case :: struct {cols, rows: int, input: string}
	cases := [?]Case {
		{1, 1, "漢字"},                                // wide character on a one-column screen: wrote past the row
		{1, 3, "\x1b[4h漢"},                          // the same in insert mode
		{2, 3, "😀\x1b[@"},                           // ICH pushed the tail off the edge, the head stayed
		{120, 40, "👨\u200d👩\u200d👧\x1b[4h\x1b[G~"},   // insert mode: the shifted head was erased as an overwritten half
		{2, 3, "😀\x1b[J"},                           // ED 0 from the tail left the head alone
		{3, 5, " 漢\x1b[3G😀"},                        // the wrap spacer landed on a tail
		{4, 2, "ab漢\x1b[3G\x1b[1P\x1b[1X\x1b[1K"}, // DCH, ECH, EL 1 starting on a tail
		{10, 2, "漢\x1b[2G\x1b[4hx"},                   // insert mode on a tail: the head was left without it
		{3, 2, "a漢\x1b[1G\x1b[4hx"},                   // insert mode pushing a wide character against the right edge
	}
	for c in cases {
		t := mk(c.cols, c.rows)
		term_feed(t, transmute([]u8)c.input)
		fuzz_check(tt, t, c.input)
		term_destroy(t)
		free(t)
	}
}
