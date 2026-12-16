package kuraokami

// Parser throughput, headless (no window, no PTY). Off by default:
//   odin test src -define:BENCH=true -test-name:bench_parser -o:speed -no-bounds-check ...
// The four payloads mirror the terminal comparison (16 MiB each, 120x40, 10000 lines of scrollback).

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"

BENCH :: #config(BENCH, false)

bench_payload :: proc(kind: int) -> []u8 {
	b := strings.builder_make()
	i := 0
	for strings.builder_len(b) < 16 << 20 {
		switch kind {
		case 0: // plain ASCII lines
			fmt.sbprintf(&b, "%08d The quick brown fox jumps over the lazy dog 0123456789 abcdefghijklmnopqrstuvwxyz\n", i)
		case 1: // SGR + Japanese
			fmt.sbprintf(&b, "\x1b[3%dm%08d\x1b[0m 日本語のテキストと English が混ざった行です。\x1b[1m太字\x1b[22m と記号 ①②③\n", i % 8, i)
		case 2: // full-screen redraw (cursor home, 40 rows) = what scrolling TUIs do
			if i % 40 == 0 do strings.write_string(&b, "\x1b[H")
			fmt.sbprintf(&b, "\x1b[2K%08d scrolling screen line with some text to fill the row of the terminal\r\n", i)
		case 3: // dense SGR inside synchronized updates
			if i % 40 == 0 do strings.write_string(&b, "\x1b[?2026h")
			for k in 0 ..< 12 do fmt.sbprintf(&b, "\x1b[38;2;%d;%d;%dm#%d", (i * 7 + k) & 255, (k * 31) & 255, (i + k * 13) & 255, k)
			strings.write_string(&b, "\x1b[0m\n")
			if i % 40 == 39 do strings.write_string(&b, "\x1b[?2026l")
		}
		i += 1
	}
	return b.buf[:]
}

@(test)
bench_parser :: proc(tt: ^testing.T) {
	when !BENCH do return
	names := [4]string{"01 plain ASCII", "02 SGR + 日本語", "03 full-screen redraw", "04 SGR dense + 2026"}
	for kind in 0 ..< 4 {
		data := bench_payload(kind)
		defer delete(data)
		best := max(f64)
		for _ in 0 ..< 15 {
			t := mk(120, 40)
			start := time.tick_now()
			for off := 0; off < len(data); off += 1 << 16 do term_feed(t, data[off:min(off + 1 << 16, len(data))])
			best = min(best, time.duration_seconds(time.tick_since(start)))
			term_destroy(t)
			free(t)
		}
		fmt.printfln("%-24s %7.1f ms  %7.1f MB/s", names[kind], best * 1000, f64(len(data)) / best / 1e6)
	}
}
