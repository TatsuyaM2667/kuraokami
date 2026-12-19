package kuraokami

// Parser throughput, headless (no window, no PTY). Off by default:
//   odin test src -define:BENCH=true -test-name:bench_parser -o:speed -no-bounds-check ...
// The four payloads mirror the terminal comparison (16 MiB each, 120x40, 10000 lines of scrollback).

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"

BENCH :: #config(BENCH, false)

bench_payload :: proc(kind: int) -> []u8 {
	b := strings.builder_make()
	i := 0
	for strings.builder_len(b) < 16 << 20 {
		switch kind {
		case 4: // the same lines as a program's output reaches the terminal (the tty's ONLCR turns \n into \r\n)
			fmt.sbprintf(&b, "%08d The quick brown fox jumps over the lazy dog 0123456789 abcdefghijklmnopqrstuvwxyz\r\n", i)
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
	names := [5]string{"01 plain ASCII", "02 SGR + 日本語", "03 full-screen redraw", "04 SGR dense + 2026", "05 plain ASCII, CRLF"}
	for kind in 0 ..< 5 {
		data := bench_payload(kind)
		defer delete(data)
		best := max(f64)
		prof_start()
		for _ in 0 ..< 15 {
			t := mk(120, 40)
			start := time.tick_now()
			for off := 0; off < len(data); off += 1 << 16 do term_feed(t, data[off:min(off + 1 << 16, len(data))])
			best = min(best, time.duration_seconds(time.tick_since(start)))
			term_destroy(t)
			free(t)
		}
		prof_stop(fmt.tprintf("%d", kind))
		fmt.printfln("%-24s %7.1f ms  %7.1f MB/s", names[kind], best * 1000, f64(len(data)) / best / 1e6)
	}
}

// A sampling profiler for the benchmark (no perf on every system): SIGPROF every 100 us of CPU time
// records the interrupted instruction pointer. Run with -define:PROFILE=true -keep-executable, then map
// the printed addresses to functions with nm (the output says how).
//   odin test src -define:BENCH=true -define:PROFILE=true -keep-executable -out:bench.bin ...
PROFILE :: #config(PROFILE, false)

when PROFILE {
	prof_pc: [1 << 22]uintptr
	prof_n: int

	prof_handler :: proc "c" (sig: posix.Signal, info: ^posix.siginfo_t, uctx: rawptr) {
		// x86-64 Linux ucontext_t: uc_flags, uc_link, uc_stack (24 bytes), then gregs[]; RIP is gregs[16].
		rip := (^uintptr)(uintptr(uctx) + 40 + 16 * 8)^
		i := intrinsics.atomic_add(&prof_n, 1)
		if i < len(prof_pc) do prof_pc[i] = rip
	}

	prof_start :: proc() {
		sa: posix.sigaction_t
		sa.sa_sigaction = prof_handler
		sa.sa_flags = {.SIGINFO, .RESTART}
		posix.sigaction(.SIGPROF, &sa, nil)
		tv := posix.itimerval{{0, 100}, {0, 100}}
		posix.setitimer(.PROF, &tv, nil)
	}

	prof_stop :: proc(name: string) {
		tv: posix.itimerval
		posix.setitimer(.PROF, &tv, nil)
		n := min(prof_n, len(prof_pc))
		// Addresses are relative to term_feed, so nm's address of term_feed + offset gives the symbol.
		base := uintptr(rawptr(term_feed))
		fmt.printfln("PROFILE %s samples=%d term_feed=%x", name, n, base)
		f, _ := os.open(fmt.tprintf("prof-%s.txt", name), {.Write, .Create, .Trunc})
		defer os.close(f)
		for i in 0 ..< n do fmt.fprintln(f, i64(prof_pc[i]) - i64(base))
		prof_n = 0
	}
} else {
	prof_start :: proc() {}
	prof_stop :: proc(name: string) {}
}
