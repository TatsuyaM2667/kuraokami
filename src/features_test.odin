package kuraokami

import "core:encoding/base64"
import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"

SOME_DIR :: "C:/tmp" when ODIN_OS == .Windows else "/tmp"

test_tmp :: proc() -> string {
	when ODIN_OS != .Windows do return "/tmp"
	else {
		p, _ := strings.replace_all(os.get_env("TEMP", context.temp_allocator), "\\", "/", context.temp_allocator)
		return p
	}
}

@(test)
test_underline_styles :: proc(tt: ^testing.T) {
	t := mk(20, 3)
	defer {term_destroy(t); free(t)}
	link :: proc(t: ^Term, x: int) -> Link {return t.links[cell_link(row(t, 0)[x])]}
	feed(t, "\x1b[4mA\x1b[4:3m\x1b[58:2::255:0:0mB\x1b[59mC\x1b[24mD\x1b[4:3mE\x1b[0mF\x1b[21mG\x1b[0;4;58;5;9mH")
	testing.expect_value(tt, cell_link(row(t, 0)[0]), 0) // a plain underline needs no entry
	testing.expect_value(tt, link(t, 1), Link{"", 0xff0000, .Curly})
	testing.expect_value(tt, link(t, 2), Link{"", DEF_FG, .Curly})
	testing.expect_value(tt, cell_link(row(t, 0)[3]), 0)
	testing.expect_value(tt, link(t, 4), Link{"", DEF_FG, .Curly})
	testing.expect_value(tt, cell_link(row(t, 0)[5]), 0)
	testing.expect_value(tt, link(t, 6), Link{"", DEF_FG, .Double})
	testing.expect_value(tt, link(t, 7), Link{"", PAL | 9, .Single})
	// together with an OSC 8 link, and the link outlives the underline
	feed(t, "\r\x1b[0m\x1b]8;;https://x.y\x07a\x1b[4:4mb\x1b[24mc\x1b]8;;\x07d")
	testing.expect_value(tt, link(t, 0), Link{"https://x.y", DEF_FG, .None})
	testing.expect_value(tt, link(t, 1), Link{"https://x.y", DEF_FG, .Dotted})
	testing.expect_value(tt, link(t, 2), Link{"https://x.y", DEF_FG, .None})
	testing.expect_value(tt, cell_link(row(t, 0)[3]), 0)
	// a rainbow of colors may not use up the ids links need
	for i in 0 ..< 20000 do feed(t, fmt.tprintf("\x1b[4;58;2;%d;%d;1mx", i / 256, i % 256))
	feed(t, "\x1b[0m\r\x1b]8;;https://later\x07L")
	testing.expect_value(tt, t.links[cell_link(row(t, t.cy)[0])].uri, "https://later")
}

@(test)
test_progress_is_no_notification :: proc(tt: ^testing.T) {
	t := mk(20, 3)
	defer {term_destroy(t); free(t)}
	feed(t, "\x1b]133;A\x07\x1b]133;C\x07\x1b]2;claude\x07")
	testing.expect_value(tt, t.agent.name, "claude")
	feed(t, "\x1b]9;4;1;50\x07")
	testing.expect_value(tt, t.progress, Progress{.Normal, 50})
	testing.expect_value(tt, len(t.notify), 0)
	testing.expect_value(tt, t.agent.attention, false)
	feed(t, "\x1b]9;4;3\x07")
	testing.expect_value(tt, t.progress.state, Progress_State.Busy)
	feed(t, "\x1b]9;4;2;250\x07")
	testing.expect_value(tt, t.progress, Progress{.Error, 100})
	feed(t, "\x1b]9;4;0;\x07")
	testing.expect_value(tt, t.progress, Progress{})
	feed(t, "\x1b]9;4;1;20\x07\x1b]133;D;0\x07\x1b]133;A\x07") // a crashed build leaves no bar
	testing.expect_value(tt, t.progress, Progress{})
	feed(t, "\x1b]9;9;" + SOME_DIR + "\x07")
	testing.expect_value(tt, t.cwd, SOME_DIR)
	feed(t, "\x1b]9;build done\x07\x1b]9;3 files changed\x07")
	testing.expect_value(tt, len(t.notify), 2)
}

@(test)
test_marks_and_output :: proc(tt: ^testing.T) {
	t := mk(20, 6)
	defer {term_destroy(t); free(t)}
	feed(t, "\x1b]133;A\x07$ make\r\n\x1b]133;C\x07\x1b]2;make\x07one\r\ntwo\r\n\x1b]133;D;2\x07\x1b]133;A\x07$ true\r\n\x1b]133;C\x07\x1b]133;D;0\x07\x1b]133;A\x07$ ")
	testing.expect_value(tt, len(t.marks), 3)
	m, a, b, ok := output_before(t, max(i64))
	testing.expect(tt, ok) // `true` printed nothing: the newest output is that of make
	testing.expect_value(tt, m.cmd, "make")
	testing.expect_value(tt, m.status, 2)
	testing.expect_value(tt, lines_text(t, Selection{active = true, a = {a, 0}, b = {b, 19}}), "one\ntwo")
	term_resize(t, 3, 6) // "$ make" wraps: the marks follow their lines
	_, a, b, ok = output_before(t, max(i64))
	testing.expect(tt, ok)
	testing.expect_value(tt, lines_text(t, Selection{active = true, a = {a, 0}, b = {b, 2}}), "one\ntwo")
	feed(t, "\x1b[H\x1b[J\x1b]133;A\x07$ ") // clear: marks of erased lines go
	testing.expect_value(tt, last_mark(t).prompt, t.total_pushed)
	for i in 1 ..< len(t.marks) do testing.expect(tt, t.marks[i - 1].prompt < t.marks[i].prompt)
	// a rectangle
	feed(t, "\r\nabcdef"[:5])
	sel := Selection{active = true, a = {t.total_pushed, 1}, b = {t.total_pushed + 1, 0}, block = true}
	testing.expect(tt, in_selection(&sel, t.total_pushed, 0) && !in_selection(&sel, t.total_pushed, 2))
}

@(test)
test_hints :: proc(tt: ^testing.T) {
	dir := fmt.tprintf("%s/kuraokami-hints-%d", test_tmp(), os.get_pid())
	_ = os.make_directory_all(fmt.tprintf("%s/src", dir))
	defer os.remove_all(dir)
	_ = os.write_entire_file(fmt.tprintf("%s/src/main.odin", dir), "x")
	_ = os.write_entire_file(fmt.tprintf("%s/Makefile", dir), "x")
	main_file := fmt.tprintf("%s/src/main.odin", dir)
	t := mk(200, 3)
	defer {term_destroy(t); free(t)}
	check :: proc(tt: ^testing.T, t: ^Term, dir, line: string, want: ..Hint, loc := #caller_location) {
		feed(t, "\x1b[H\x1b[2J")
		feed(t, line)
		s, _ := scan_line(t, t.total_pushed)
		got := make([dynamic]Hint, context.temp_allocator)
		scan_hints(s, {dir}, &got)
		if !testing.expect_value(tt, len(got), len(want), loc) {fmt.println(line, got); return}
		for w, i in want {
			g := got[i]
			testing.expect_value(tt, g.kind, w.kind, loc)
			testing.expect_value(tt, g.text, w.text, loc)
			testing.expect_value(tt, g.file, w.file, loc)
			testing.expect_value(tt, [2]int{g.line, g.col}, [2]int{w.line, w.col}, loc)
		}
	}
	P :: Hint_Kind.Path
	check(tt, t, dir, "error at src/main.odin:120:7: bad", Hint{kind = P, text = "src/main.odin:120:7", file = main_file, line = 120, col = 7})
	check(tt, t, dir, "src/main.odin(12:5) Error", Hint{kind = P, text = "src/main.odin(12:5)", file = main_file, line = 12, col = 5})
	check(tt, t, dir, "+++ b/src/main.odin", Hint{kind = P, text = "b/src/main.odin", file = main_file})
	check(tt, t, dir, `  File "src/main.odin", line 33, in f`, Hint{kind = P, text = "src/main.odin", file = main_file, line = 33})
	check(tt, t, dir, "これはsrc/main.odin:3を直した", Hint{kind = P, text = "src/main.odin:3", file = main_file, line = 3})
	check(tt, t, dir, "see (src/main.odin). --out=src/main.odin", Hint{kind = P, text = "src/main.odin", file = main_file}, Hint{kind = P, text = "src/main.odin", file = main_file})
	check(tt, t, dir, "gone.c:9: x", Hint{kind = P, text = "gone.c:9", line = 9}) // not here: can be copied
	check(tt, t, dir, "and/or 2026/12/23 12:34:56 1.2.3 e.g. nofile word")
	check(tt, t, dir, "Makefile", Hint{kind = P, text = "Makefile", file = fmt.tprintf("%s/Makefile", dir)})
	check(tt, t, dir, "(https://en.wikipedia.org/wiki/A_(b)), [http://x.y/z].", Hint{kind = .Url, text = "https://en.wikipedia.org/wiki/A_(b)"}, Hint{kind = .Url, text = "http://x.y/z"})
	check(tt, t, dir, "\x1b]8;;https://t.co/1\x07click here\x1b]8;;\x07", Hint{kind = .Url, text = "https://t.co/1"})
	check(tt, t, dir, "5791a45 AUR deadbee facade 1234567 v1-2-gabc1234", Hint{kind = .Hash, text = "5791a45"}, Hint{kind = .Hash, text = "abc1234"})
	check(tt, t, dir, "192.168.0.1:80 256.1.1.1 fe80::1", Hint{kind = .Ip, text = "192.168.0.1:80"}, Hint{kind = .Ip, text = "fe80::1"})
	check(tt, t, dir, "550e8400-e29b-41d4-a716-446655440000", Hint{kind = .Uuid, text = "550e8400-e29b-41d4-a716-446655440000"})
	// A link that wraps is one link.
	n := mk(10, 6)
	defer {term_destroy(n); free(n)}
	feed(n, "https://example.org/abc")
	s, next := scan_line(n, 0)
	got := make([dynamic]Hint, context.temp_allocator)
	scan_hints(s, nil, &got)
	testing.expect_value(tt, next, 3)
	testing.expect_value(tt, len(got), 1)
	if len(got) == 1 do testing.expect_value(tt, got[0].b, [2]i64{2, 2})
	// Labels: one letter up to 26 different texts, the same text shares one, nearest to the prompt first.
	list := [?]Hint{{text = "a"}, {text = "b"}, {text = "a"}}
	hint_labels(list[:])
	testing.expect_value(tt, list[0].label, "a")
	testing.expect_value(tt, list[1].label, "s")
	testing.expect_value(tt, list[2].label, "a")
	for h in list do delete(h.label)
}

@(test)
test_editor_argv :: proc(tt: ^testing.T) {
	run :: proc(spec: string, line, col: int) -> string {
		a, gui := editor_argv(spec, "/a b.c", line, col)
		return fmt.tprintf("%s%s", strings.join(a, "|", context.temp_allocator), " gui" if gui else "")
	}
	testing.expect_value(tt, run("nvim", 12, 5), "nvim|+12|/a b.c")
	testing.expect_value(tt, run("vi", 0, 0), "vi|/a b.c")
	testing.expect_value(tt, run("/usr/bin/zed --wait", 12, 5), "/usr/bin/zed|--wait|/a b.c:12:5 gui")
	testing.expect_value(tt, run("code", 12, 0), "code|-g|/a b.c:12 gui")
	testing.expect_value(tt, run("my-ed --at {line} {file}", 12, 5), "my-ed|--at|12|/a b.c") // the file stays one argument
}

@(test)
test_scrollback_pack :: proc(tt: ^testing.T) {
	a, b := mk(40, 5), mk(40, 5)
	defer {term_destroy(a); free(a); term_destroy(b); free(b)}
	pieces := [?]string{"plain text", "漢字かな", "\x1b[31mred\x1b[0m", "\x1b[1;4:3;48;2;1;2;3mfancy\x1b[0m", "\r\n", "\r\n", "👨‍👩‍👧", "\x1b[44m\x1b[K\x1b[0m", "\t", "é", "\x1b]8;;http://a\x07l\x1b]8;;\x07"}
	sb := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< 20000 do strings.write_string(&sb, pieces[rand.int_max(len(pieces))])
	feed(a, strings.to_string(sb))
	feed(b, strings.to_string(sb))
	for term_pack(a, 700) {}
	packed, bytes := 0, 0
	for l in a.primary.buf do if l.pack != nil {packed += 1; bytes += len(l.pack)}
	testing.expect_value(tt, packed, a.primary.count - a.rows - PACK_KEEP)
	testing.expect(tt, bytes * 4 < packed * 40 * size_of(Cell))
	for i in 0 ..< a.primary.count {
		la, lb := ring_line(&a.primary, i), ring_line(&b.primary, i)
		if len(la) != len(lb) {testing.expect(tt, false); return}
		for x in 0 ..< len(la) do if la[x] != lb[x] {testing.expectf(tt, false, "line %d cell %d differs", i, x); return}
	}
	testing.expect(tt, a.primary.repack) // read again: the next quiet moment packs them again
	for term_pack(a, 1 << 20) {}
	// packed lines are recycled, reflowed and dropped like any other
	for _ in 0 ..< 12000 do feed(a, "new line\r\n")
	for _ in 0 ..< 12000 do feed(b, "new line\r\n")
	for term_pack(a, 1 << 20) {}
	term_resize(a, 23, 7)
	term_resize(b, 23, 7)
	testing.expect_value(tt, a.primary.count, b.primary.count)
	testing.expect_value(tt, line_text(a, 3), "new line")
	feed(a, "\x1b[3J")
	testing.expect_value(tt, a.primary.count, a.rows)
	for _ in 0 ..< 700 do feed(a, "after clear\r\n")
	testing.expect_value(tt, line_text(a, 0), "after clear")
}

@(test)
test_word_move_and_theme_pair :: proc(tt: ^testing.T) {
	t := mk(20, 3)
	defer {term_destroy(t); free(t)}
	feed(t, "foo bar-baz\r\n  qux")
	at := [2]i64{0, 0}
	for want in ([?][2]i64{{0, 4}, {0, 7}, {0, 8}, {1, 2}}) {
		at = word_move(t, at, 1)
		testing.expect_value(tt, at, want)
	}
	testing.expect_value(tt, word_move(t, at, -1), [2]i64{0, 8})
	testing.expect_value(tt, word_move(t, {0, 0}, 1, true), [2]i64{0, 2})
	l, d, ok := theme_pair("dark: nord , light:catppuccin-latte")
	testing.expect(tt, ok && l == "catppuccin-latte" && d == "nord")
	_, _, ok = theme_pair("nord")
	testing.expect(tt, !ok)
	feed(t, "\x1b[?996n\x1b[?2031h\x1b[?2031$p")
	testing.expect_value(tt, string(t.reply[:]), "\x1b[?997;1n\x1b[?2031;1$y")
	at4, uv := background_rects(200, 100, 100, 100, .Cover)
	testing.expect_value(tt, at4, [4]f32{0, 0, 200, 100})
	testing.expect_value(tt, uv, [4]f32{0, 0.25, 1, 0.75})
	at4, _ = background_rects(200, 100, 100, 100, .Contain)
	testing.expect_value(tt, at4, [4]f32{50, 0, 150, 100})
}

@(test)
test_git_branch :: proc(tt: ^testing.T) {
	dir := fmt.tprintf("/tmp/kuraokami-branch-%d", os.get_pid())
	defer os.remove_all(dir)
	_ = os.make_directory_all(fmt.tprintf("%s/r/.git/worktrees/w", dir))
	_ = os.make_directory_all(fmt.tprintf("%s/r/sub", dir))
	_ = os.make_directory_all(fmt.tprintf("%s/w", dir))
	_ = os.write_entire_file(fmt.tprintf("%s/r/.git/HEAD", dir), "ref: refs/heads/feature/x\n")
	_ = os.write_entire_file(fmt.tprintf("%s/r/.git/worktrees/w/HEAD", dir), "0123456789abcdef\n")
	_ = os.write_entire_file(fmt.tprintf("%s/w/.git", dir), "gitdir: ../r/.git/worktrees/w\n")
	testing.expect_value(tt, git_branch(fmt.tprintf("%s/r/sub", dir)), "feature/x")
	testing.expect_value(tt, git_branch(fmt.tprintf("%s/w", dir)), "0123456")
	testing.expect_value(tt, git_branch(dir), "")
	p: [6]u16
	for v in ([?]u16{8080, 3000, 8080, 5173}) do ports_add(&p, v)
	testing.expect_value(tt, ports_label(p), ":3000 :5173 :8080")
}

@(private = "file")
answer :: proc(t: ^Term, s: string) -> string {
	clear(&t.reply)
	feed(t, s)
	return string(t.reply[:])
}

@(test)
test_extra_cursors :: proc(tt: ^testing.T) {
	t := mk(10, 5)
	defer {term_destroy(t); free(t)}
	at :: proc(t: ^Term, x, y: int) -> u8 {return t.cursors[cursor_key(x - 1, y - 1)]}
	testing.expect_value(tt, answer(t, "\x1b[> q"), "\x1b[>1;2;3;29;30;40;100;101 q")
	testing.expect_value(tt, answer(t, "\x1b[>q")[:4], "\x1bP>|") // the version query is something else
	feed(t, "\x1b[2;3H\x1b[>29;2:4:5 q\x1b[>1;0 q\x1b[>2;4:4:8:5:12;2:1:1:9 q")
	testing.expect_value(tt, at(t, 5, 4), 29)
	testing.expect_value(tt, at(t, 3, 2), 1)
	testing.expect_value(tt, at(t, 1, 1), 2) // the odd coordinate is ignored
	testing.expect_value(tt, len(t.cursors), 3 + 6) // the rectangle is cut at the edge
	feed(t, "\x1b[>0;2:4:5 q")
	testing.expect_value(tt, at(t, 5, 4), 0)
	feed(t, "\x1b[>0;4 q\x1b[>3;2:2:2 q")
	testing.expect_value(tt, answer(t, "\x1b[>100 q"), "\x1b[>100;3:2:2:2 q")
	testing.expect_value(tt, answer(t, "\x1b[>40;2:255:0:1 q\x1b[>30;5:7 q\x1b[>101 q"), "\x1b[>101;30:5:7;40:2:255:0:1 q")
	feed(t, "\x1b[2J")
	testing.expect_value(tt, answer(t, "\x1b[>100 q"), "\x1b[>100 q")
	// More coordinates than the parser keeps parameters for, and a flood that must end quickly.
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "\x1b[>1")
	for y in 1 ..= 5 do for x in 1 ..= 10 do fmt.sbprintf(&b, ";2:%d:%d", y, x)
	strings.write_string(&b, " q")
	feed(t, strings.to_string(b))
	testing.expect_value(tt, len(t.cursors), 50)
	feed(t, "\x1b[?1049h")
	testing.expect_value(tt, len(t.cursors), 0)
}

@(test)
test_visibility_mode :: proc(tt: ^testing.T) {
	t := mk(10, 5)
	defer {term_destroy(t); free(t)}
	testing.expect_value(tt, answer(t, "\x1b[?2033$p\x1b[?998n"), "\x1b[?2033;2$y\x1b[?999;1n")
	testing.expect_value(tt, answer(t, "\x1b[?2033h\x1b[?2033$p"), "\x1b[?999;1n\x1b[?2033;1$y")
	t.unseen = true
	testing.expect_value(tt, answer(t, "\x1b[?2033h"), "\x1b[?999;2n")
}

@(test)
test_contexts :: proc(tt: ^testing.T) {
	t := mk(10, 5)
	defer {term_destroy(t); free(t)}
	name :: proc(t: ^Term) -> string {
		if len(t.contexts) == 0 do return ""
		return strings.clone(place_text(&t.contexts[len(t.contexts) - 1].place), context.temp_allocator)
	}
	feed(t, "\x1b]3008;start=a1;type=remote;targetuser=me;targethost=srv\\x3b1;pid=3\x1b\\")
	testing.expect_value(tt, name(t), "srv;1")
	feed(t, "\x1b]3008;container=box;start=no\x1b\\\x1b]3008;start=b2;container=box;type=container\x1b\\\x1b]3008;start=c3;type=elevate\x1b\\")
	testing.expect_value(tt, len(t.contexts), 3)
	testing.expect_value(tt, t.contexts[2].place.kind, Place_Kind.Root)
	feed(t, "\x1b]3008;end=b2;exit=success\x1b\\") // ends what ran inside it too
	testing.expect_value(tt, name(t), "srv;1")
	for i in 0 ..< 100 do feed(t, fmt.tprintf("\x1b]3008;start=x%d;type=shell\x1b\\", i))
	testing.expect_value(tt, len(t.contexts), MAX_CONTEXTS)
	feed(t, "\x1b]3008;end=a1\x1b\\\x1b]133;A\x07\x1b]133;C\x07\x1b]2;ssh -p 22 me@example.org\x07")
	testing.expect_value(tt, name(t), "example.org")

	Case :: struct {cmd: string, kind: Place_Kind, name: string}
	for c in ([?]Case {
		{"ssh host", .Remote, "host"},
		{"ssh -i ~/.ssh/k -p2222 -vA u@h.example ls -l", .Remote, "h.example"},
		{"LANG=C ssh -- h", .Remote, "h"},
		{"ssh", .Here, ""},
		{"ssh-keygen -t ed25519", .Here, ""},
		{"sudo -i", .Root, "root"},
		{"doas -s", .Root, "root"},
		{"sudo -u postgres -s", .User, "postgres"},
		{"sudo su -", .Root, "root"},
		{"sudo apk add x", .Here, ""},
		{"su - bob", .User, "bob"},
		{"docker exec -it -u root web sh", .Container, "web"},
		{"podman run --rm -it alpine", .Container, "alpine"},
		{"docker ps", .Here, ""},
		{"distrobox enter dev", .Container, "dev"},
		{"echo ssh host", .Here, ""},
	}) {
		p := command_place(c.cmd)
		testing.expectf(tt, p.kind == c.kind && place_text(&p) == c.name, "%s: %v %s", c.cmd, p.kind, place_text(&p))
	}
}

@(test)
test_clipboard_protocol :: proc(tt: ^testing.T) {
	t := mk(10, 5)
	defer {term_destroy(t); free(t)}
	old := cfg.clipboard_write
	cfg.clipboard_write = true
	defer cfg.clipboard_write = old
	b64 :: proc(s: string) -> string {e, _ := base64.encode(transmute([]u8)s, allocator = context.temp_allocator); return e}
	png, txt := b64("image/png"), b64("text/plain")
	testing.expect_value(tt, answer(t, "\x1b[?5522$p\x1b[?5522h\x1b[?5522$p"), "\x1b[?5522;2$y\x1b[?5522;1$y")
	// Chunks that are no multiple of four on their own; a type change closes the one before; aliases.
	data := b64("hello, world")
	feed(t, fmt.tprintf("\x1b]5522;type=write:id=a!b\x1b\\\x1b]5522;type=wdata:mime=%s;%s\x1b\\\x1b]5522;type=wdata:mime=%s;%s\x1b\\", txt, data[:5], txt, data[5:]))
	feed(t, fmt.tprintf("\x1b]5522;type=wdata:mime=%s;%s\x1b\\\x1b]5522;type=walias:mime=%s;%s\x1b\\\x1b]5522;type=wdata\x1b\\", png, b64("PNG"), txt, b64("text/x-a TEXT")))
	testing.expect_value(tt, len(t.reply), len(string(t.reply[:])))
	if !testing.expect_value(tt, len(t.clip_reqs), 1) do return
	w := t.clip_reqs[0].write
	testing.expect_value(tt, w.id, "ab")
	testing.expect_value(tt, len(w.items), 2)
	testing.expect_value(tt, string(w.items[0].data), "hello, world")
	testing.expect_value(tt, string(w.items[1].data), "PNG")
	t.clip_reqs[0].write = nil
	o := offer_make(w)
	testing.expect_value(tt, len(o.items), 2 + 2 + 3) // text/x-a and TEXT, then the text names that are still missing
	size: uint
	p := offer_data(o, "UTF8_STRING", &size)
	testing.expect_value(tt, string(([^]u8)(p)[:size]), "hello, world")
	offer_free(o)
	// Bad data aborts the write, and the rest of it is ignored.
	testing.expect_value(tt, answer(t, fmt.tprintf("\x1b]5522;type=write\x1b\\\x1b]5522;type=wdata:mime=%s;a b=\x1b\\\x1b]5522;type=wdata\x1b\\", txt)), "\x1b]5522;type=write:status=EINVAL\x1b\\")
	testing.expect_value(tt, len(t.clip_reqs), 1)
	cfg.clipboard_write = false
	testing.expect_value(tt, answer(t, "\x1b]5522;type=write:id=7\x1b\\"), "\x1b]5522;type=write:status=EPERM:id=7\x1b\\")
	// Contents only with the password of a paste, and only once.
	ev := paste_event(t, "image/png text/plain", false)
	testing.expect(tt, strings.contains(ev, fmt.tprintf("mime=Lg==:pw=%s;%s\x1b\\", b64(t.paste_pw), b64("image/png text/plain"))))
	pw := strings.clone(t.paste_pw, context.temp_allocator)
	testing.expect_value(tt, clip_read(t, {mimes = "image/x-none", pw = "guess", id = "q"}), "\x1b]5522;type=read:status=EPERM:id=q\x1b\\")
	testing.expect_value(tt, clip_read(t, {mimes = "image/x-none"}), "\x1b]5522;type=read:status=EPERM\x1b\\")
	b := strings.builder_make(context.temp_allocator)
	clip_packets(&b, "image/png", make([]u8, 5000, context.temp_allocator))
	testing.expect_value(tt, strings.count(strings.to_string(b), "status=DATA"), 2)
	feed(t, fmt.tprintf("\x1b]5522;type=read:pw=%s:name=%s;%s\x1b\\", b64(pw), b64("Paste event"), png))
	testing.expect_value(tt, t.clip_reqs[1].pw, pw)
	testing.expect_value(tt, t.clip_reqs[1].mimes, "image/png")
}

@(test)
test_kitty_notifications :: proc(tt: ^testing.T) {
	t := mk(10, 5)
	defer {term_destroy(t); free(t)}
	feed(t, "\x1b]99;;Hello world\x1b\\")
	testing.expect_value(tt, len(t.notes), 1)
	testing.expect_value(tt, string(t.notes[0].title[:]), "Hello world")
	testing.expect(tt, t.notes[0].focus && !t.notes[0].report)
	feed(t, "\x1b]99;i=1:d=0:a=report,-focus:u=2:w=500;Build \x1b\\\x1b]99;i=2;other\x1b\\\x1b]99;i=1:d=0;done\x1b\\")
	feed(t, "\x1b]99;i=1:d=0:p=buttons;Yes\u2028No\x1b\\\x1b]99;i=1:p=body:e=1:c=1;")
	body, _ := base64.encode(transmute([]u8)string("3回 エラー"), allocator = context.temp_allocator)
	feed(t, fmt.tprintf("%s\x1b\\", body))
	if !testing.expect_value(tt, len(t.notes), 3) do return
	n := t.notes[2]
	testing.expect_value(tt, string(n.title[:]), "Build done")
	testing.expect_value(tt, string(n.buttons[:]), "Yes\u2028No")
	testing.expect_value(tt, string(n.body[:]), "3回 エラー")
	testing.expect(tt, n.report && !n.focus && n.close_event && n.urgency == 2 && n.expire == 500)
	testing.expect_value(tt, answer(t, "\x1b]99;i=q:p=?;\x1b\\")[:13], "\x1b]99;i=q:p=?;")
	feed(t, "\x1b]99;i=1:p=close;\x1b\\\x1b]99;p=close;\x1b\\\x1b]99;i=9:p=icon;xx\x1b\\")
	testing.expect_value(tt, len(t.notes), 4)
	testing.expect_value(tt, t.notes[3].command, 'c')
}

@(test)
test_cell_slabs :: proc(tt: ^testing.T) {
	// Sizes no terminal of the other tests uses: they run at the same time.
	size := (SLOT_HEAD + 1237 * size_of(Cell) + 15) &~ 15
	all := make([][]Cell, 500, context.temp_allocator)
	for &c, i in all {
		c = cells_alloc(1237)
		for &x in c do x = mk_cell(rune('a' + i % 26), u32(i), DEF_BG)
	}
	for c, i in all do testing.expect(tt, c[0].fg == u32(i) && c[1236].fg == u32(i)) // no overlap
	for i := 0; i < 500; i += 2 do cells_free(all[i])
	for i := 0; i < 500; i += 2 do all[i] = cells_alloc(1237)
	for c, i in all do if i % 2 == 1 do testing.expect(tt, c[0].fg == u32(i))
	#reverse for c in all do cells_free(c)
	sync.mutex_lock(&slabs_mu)
	testing.expect(tt, slabs[size] == nil) // every block went back
	sync.mutex_unlock(&slabs_mu)
	big := cells_alloc(50000)
	big[49999] = BLANK
	cells_free(big)
}

// Called by test_keybinds: tests run side by side and both change cfg.
triggers_checks :: proc(tt: ^testing.T) {
	defer triggers_clear()
	testing.expect(tt, trigger_add("(?i)error|失敗 => highlight:#ff0000"))
	testing.expect(tt, trigger_add("deploy .*done => notify"))
	testing.expect(tt, trigger_add("a=>b => notify:arrow"))
	testing.expect(tt, !trigger_add("([ => notify"))
	testing.expect(tt, !trigger_add("x => explode"))
	testing.expect(tt, !trigger_add("no action"))
	testing.expect_value(tt, len(cfg.triggers), 3)
	a, b, ok := trigger_match(cfg.triggers[0].re, "日本 ERROR x", 0)
	testing.expect(tt, ok && a == 7 && b == 12)

	t := mk(40, 5)
	defer {term_destroy(t); free(t)}
	feed(t, "ビルド失敗: Error\r\n")
	s := snap_take(t, {})
	tint := trigger_tint(&s, s.lines[0])
	testing.expect(tt, tint != nil && tint[5] == NO_COLOR && tint[6] == 0xff0000 && tint[8] == 0xff0000 && tint[10] == NO_COLOR && tint[12] == 0xff0000)
	testing.expect(tt, trigger_tint(&s, s.lines[1]) == nil)

	triggers_check(t, false) // starts here: nothing older counts
	feed(t, "deploy web done\r\nplain\r\ndeploy half do")
	triggers_check(t, false)
	testing.expect_value(tt, len(t.notify), 1)
	testing.expect_value(tt, t.notify[0], "kuraokami;deploy web done")
	feed(t, "ne\r\n\x1b[2A\r\ndeploy half done\r\n") // finished, then drawn again
	triggers_check(t, false)
	testing.expect_value(tt, len(t.notify), 2)
	feed(t, "a=>b\r\n")
	triggers_check(t, true) // on screen and focused: no notification
	testing.expect_value(tt, len(t.notify), 2)
}

@(test)
test_recording_json :: proc(tt: ^testing.T) {
	path := fmt.tprintf("%s/ko-rec-%d.cast", os.get_env("TMPDIR", context.temp_allocator) if os.get_env("TMPDIR", context.temp_allocator) != "" else "/tmp", os.get_pid())
	f, err := os.open(path, {.Write, .Create, .Trunc})
	testing.expect(tt, err == nil)
	defer os.remove(path)
	r := Recording{file = f}
	record_event(&r, "o", transmute([]u8)string("a\"\\\x1b[1m\r\n\xe6\x97"))
	record_event(&r, "o", transmute([]u8)string("\xa5\xff!"))
	record_event(&r, "r", transmute([]u8)string("80x24"))
	os.close(f)
	data, _ := os.read_entire_file_from_path(path, context.temp_allocator)
	lines := strings.split_lines(string(data), context.temp_allocator)
	testing.expect(tt, strings.has_suffix(lines[0], `, "o", "a\"\\\u001b[1m\u000d\u000a"]`))
	testing.expect(tt, strings.has_suffix(lines[1], ", \"o\", \"日\uFFFD!\"]"))
	testing.expect(tt, strings.has_suffix(lines[2], `, "r", "80x24"]`))
}

@(test)
test_ssh_args :: proc(tt: ^testing.T) {
	a := ssh_args({"-p", "22", "me@host"})
	testing.expect(tt, len(a) == 6 && a[1] == "-t" && a[4] == "me@host" && strings.has_prefix(a[5], "exec sh -c 'k="))
	testing.expect(tt, len(a[5]) < 100_000 && strings.count(a[5], "'") == 2 && !strings.contains_any(a[5], "!\n"))
	for plain in ([?][]string{{"host", "ls"}, {"-N", "host"}, {"-vN", "-L", "1:a:2", "host"}, {"-V"}, {"-O", "check", "host"}}) do testing.expect_value(tt, len(ssh_args(plain)), len(plain) + 1)
	testing.expect_value(tt, len(ssh_args({"-lNils", "host"})), 5) // a user name, not -N
	testing.expect_value(tt, command_place("kuraokami ssh -p 22 me@web").kind, command_place("ssh web").kind)

	t := mk(20, 3)
	defer {term_destroy(t); free(t)}
	feed(t, "\x1b]7;file://localhost" + ("/" when ODIN_OS == .Windows else "") + SOME_DIR + "\x07\x1b]7;file://far.example/there\x07")
	testing.expect_value(tt, t.cwd, SOME_DIR)
}

@(test)
test_size_reports :: proc(tt: ^testing.T) {
	t := mk(20, 5)
	defer {term_destroy(t); free(t)}
	t.cell_w, t.cell_h = 10, 20
	feed(t, "\x1b[?2048$p\x1b[?2048h\x1b[?2048$p")
	testing.expect_value(tt, string(t.reply[:]), "\x1b[?2048;2$y\x1b[48;5;20;100;200t\x1b[?2048;1$y")
	testing.expect(tt, t.size_told == size_now(t))
	term_resize(t, 30, 6)
	testing.expect(tt, t.size_told != size_now(t))
	testing.expect_value(tt, size_report(t), "\x1b[48;6;30;120;300t")
	t.cell_h = 25 // only the font changed
	testing.expect(tt, t.size_told != size_now(t))
	feed(t, "\x1b]133;A\x07") // the program is gone
	testing.expect(tt, !t.size_notify)
}

@(test)
test_pointer_shapes :: proc(tt: ^testing.T) {
	t := mk(20, 5)
	defer {term_destroy(t); free(t)}
	shape :: proc(t: ^Term) -> string {s := pointer_shape(t); return POINTERS[s - 1].name if s != 0 else ""}
	feed(t, "\x1b]22;hand2\x07")
	testing.expect_value(tt, shape(t), "pointer")
	feed(t, "\x1b]22;no-such\x07")
	testing.expect_value(tt, shape(t), "pointer")
	feed(t, "\x1b]22;>wait,bogus\x07")
	testing.expect_value(tt, shape(t), "")
	feed(t, "\x1b]22;<\x07")
	testing.expect_value(tt, shape(t), "wait")
	feed(t, "\x1b[?1049h") // the alternate screen has its own
	testing.expect_value(tt, shape(t), "")
	feed(t, "\x1b[?1049l\x1b]22;?__current__,pointer,bogus,__default__\x07")
	testing.expect_value(tt, string(t.reply[:]), "\x1b]22;wait,1,0,text\x1b\\")
	for _ in 0 ..< 40 do feed(t, "\x1b]22;>cell,move\x07") // the oldest fall out
	testing.expect_value(tt, t.pointer_depth[0], POINTER_STACK)
	for _ in 0 ..< 40 do feed(t, "\x1b]22;<\x07")
	testing.expect_value(tt, shape(t), "")
	feed(t, "\x1b]22;text\x07\x1bc")
	testing.expect_value(tt, shape(t), "")
}

@(test)
test_container_entry :: proc(tt: ^testing.T) {
	for c in ([?][2]string {
		{"docker exec -it web bash", "docker exec -it web bash"},
		{"docker exec -it -u root web python app.py", "docker exec -it -u root web sh"},
		{"podman exec -ti -w /srv db /bin/zsh -l", "podman exec -it db /bin/zsh"},
		{"podman run --rm -it --name box alpine", "podman exec -it box sh"},
		{"docker run -it --name=a.b alpine ash", "docker exec -it a.b sh"},
		{"distrobox enter dev", "distrobox enter dev"},
		{"distrobox enter -n dev -- htop", "distrobox enter dev"},
		{"toolbox enter", "toolbox enter"},
		{"kubectl exec -it -n prod -c app pod-1 -- bash", "kubectl exec -it -n prod -c app pod-1 -- bash"},
		{"kubectl exec -it pod-1 -c app -- bash", ""},
		// no name to go to, or another daemon or cluster
		{"docker run -it alpine", ""},
		{"docker --host tcp://evil exec -it web sh", ""},
		{"kubectl exec --context other pod -- sh", ""},
		{"docker exec -d web sleep 9", ""},
		{"docker ps", ""},
		// what a program in the pane could make up
		{"docker exec -it $(id) sh", ""},
		{"docker exec -it web;id sh", ""},
		{"docker exec -it -u `id` web sh", ""},
		{"docker exec -it web /tmp/$x/bash", "docker exec -it web sh"},
		{"/tmp/docker exec -it web sh", ""},
		{"distrobox enter --additional-flags x", ""},
	}) {
		testing.expect_value(tt, container_entry(c[0]), c[1])
	}
}

@(test)
test_config_edit :: proc(tt: ^testing.T) {
	src := "# font-size = 9\nfont-size = 10\nforeground = #ffffff\nfont-size = 12 # big\nkeybind = ctrl+a=copy\nkeybind = ctrl+shift+d=split_right\n"
	v, ok := config_value(src, "font-size")
	testing.expect(tt, ok && v == "12")
	_, ok = config_value(src, "theme")
	testing.expect(tt, !ok)
	// only the line that counts changes, and it keeps its comment
	s := config_set(src, "font-size", "14")
	testing.expect_value(tt, s, "# font-size = 9\nfont-size = 10\nforeground = #ffffff\nfont-size = 14 # big\nkeybind = ctrl+a=copy\nkeybind = ctrl+shift+d=split_right\n")
	s = config_set(src, "font-size", "")
	testing.expect_value(tt, s, "# font-size = 9\nforeground = #ffffff\nkeybind = ctrl+a=copy\nkeybind = ctrl+shift+d=split_right\n")
	testing.expect_value(tt, config_set("a = b\n\n\n", "tab-bar", "auto"), "a = b\ntab-bar = auto\n")
	testing.expect_value(tt, config_set("", "tab-bar", "auto"), "tab-bar = auto\n")
	// a theme below the colors would undo them
	testing.expect(tt, strings.has_prefix(config_set(src, "theme", "nord"), "# font-size = 9\ntheme = nord\nfont-size = 10\n"))
	testing.expect_value(tt, config_set("shell = zsh\n", "command", "fish"), "command = fish\n")

	_, d, _, _ := bind_parse("ctrl+shift+d=x")
	testing.expect_value(tt, chord_spec(d), "ctrl+shift+d")
	s = config_bind("keybind = Shift+Ctrl+D = copy\nx = 1\n", {}, d, "split_down")
	testing.expect_value(tt, s, "x = 1\nkeybind = ctrl+shift+d=split_down\n")
	testing.expect_value(tt, config_bind(s, {}, d, ""), "x = 1\n")
	// every key survives being written and read again
	for spec in DEFAULT_BINDS {
		p, c, act, pok := bind_parse(spec)
		_, c2, act2, ok2 := bind_parse(fmt.tprintf("%s=%s", chord_spec(c), act))
		testing.expect(tt, pok && ok2 && p == {} && c == c2 && act == act2 && default_bind(p, c), spec)
	}
}

@(test)
test_settings_table :: proc(tt: ^testing.T) {
	src := #load("config.odin", string)
	for s in SETTINGS {
		testing.expect(tt, strings.contains(src, fmt.tprintf("\"%s\"", s.key)), s.key)
		testing.expect(tt, s.choices == "" || s.def == "" || strings.contains(fmt.tprintf("|%s|", s.choices), fmt.tprintf("|%s|", s.def)), s.key)
	}
	// and the other way round
	rest := src[strings.index(src, "config_apply_text :: proc"):]
	rest = rest[:strings.index(rest, "config_load :: proc")]
	for line in strings.split_lines_iterator(&rest) {
		if !strings.has_prefix(line, "\t\tcase \"") do continue
		key := line[len("\t\tcase \""):]
		key = key[:strings.index_byte(key, '"')]
		when ODIN_OS != .Linux do if key == "background-blur" do continue // read over: another system's
		when ODIN_OS == .Windows do if key == "startup-fetch" do continue
		if key == "palette" || key == "keybind" || key == "trigger" do continue
		found := false
		for s in SETTINGS do if s.key == key do found = true
		testing.expect(tt, found, key)
	}
}

@(test)
test_dock_cut :: proc(tt: ^testing.T) {
	area := Rect{10, 20, 1000, 500}
	for p in ([?]string{"bottom", "top", "left", "right"}) {
		a, b := dock_cut(area, p, 0.3)
		if p == "left" || p == "right" {
			testing.expect(tt, a.w + b.w + 2 == area.w && a.h == area.h && b.h == area.h && b.w == 299, p)
			testing.expect(tt, min(a.x, b.x) == area.x && max(a.x + a.w, b.x + b.w) == area.x + area.w, p)
		} else {
			testing.expect(tt, a.h + b.h + 2 == area.h && a.w == area.w && b.w == area.w && b.h == 149, p)
			testing.expect(tt, min(a.y, b.y) == area.y && max(a.y + a.h, b.y + b.h) == area.y + area.h, p)
		}
	}
}
