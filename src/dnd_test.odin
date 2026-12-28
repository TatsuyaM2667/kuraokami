package kuraokami

import "base:runtime"
import "core:encoding/base64"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import sdl "vendor:sdl3"

@(private = "file")
osc :: proc(t: ^Term, meta: string, payload := "") -> string {
	clear(&t.reply)
	feed(t, fmt.tprintf("\x1b]72;%s;%s\x1b\\", meta, payload))
	return strings.clone(string(t.reply[:]), context.temp_allocator)
}

@(private = "file")
b64 :: proc(s: string) -> string {return base64.encode(transmute([]u8)s, allocator = context.temp_allocator) or_else ""}

// Data as a program sends it: one chunk and the end.
@(private = "file")
data :: proc(t: ^Term, meta, s: string) -> string {
	a := osc(t, fmt.tprintf("%s:m=1", meta), b64(s))
	return fmt.tprintf("%s%s", a, osc(t, meta))
}

// Waits until the program has been sent something that ends in `end`.
@(private = "file")
sent :: proc(t: ^Term, end: string) -> string {
	for _ in 0 ..< 500 {
		sync.mutex_lock(&t.wmu)
		s := strings.clone(string(t.wq[:]), context.temp_allocator)
		if strings.has_suffix(s, end) {
			clear(&t.wq)
			sync.mutex_unlock(&t.wmu)
			return s
		}
		sync.mutex_unlock(&t.wmu)
		time.sleep(5 * time.Millisecond)
	}
	return "timeout"
}

@(private = "file")
done :: proc(t: ^Term) {
	sync.mutex_lock(&t.mu)
	dnd_reset(t)
	sync.mutex_unlock(&t.mu)
	for _ in 0 ..< 500 {
		if sync.atomic_load(&t.refs) == 1 do break
		time.sleep(5 * time.Millisecond)
	}
	term_destroy(t)
	free(t)
}

@(private = "file")
drop :: proc(t: ^Term, own: bool, files: ..string) {
	p := new(Drop)
	p.files, p.text, p.own = make([]string, len(files)), strings.clone("text"), own
	for f, i in files do p.files[i] = strings.clone(f)
	drop_end(t.dnd)
	t.dnd.drop = p
}

@(test)
test_dnd_protocol :: proc(tt: ^testing.T) {
	t := mk(20, 4)
	t.refs = 1
	defer done(t)
	testing.expect_value(tt, osc(t, "t=q:i=5"), "\x1b]72;t=q:i=5;T=1\x1b\\")
	testing.expect(tt, t.dnd == nil) // asking costs nothing
	osc(t, "t=r:x=1")
	testing.expect(tt, t.dnd == nil)
	osc(t, "t=a:i=5:zz=1:q", "text/plain")
	testing.expect(tt, t.dnd.accepts && t.dnd.id == 5 && !t.dnd.far_drop)
	osc(t, "t=a:x=1:i=5", dnd_machine_id())
	testing.expect(tt, !t.dnd.far_drop)
	osc(t, "t=a:x=1:i=5", "1:00")
	testing.expect(tt, t.dnd.far_drop && t.dnd.accepts)
	testing.expect_value(tt, osc(t, "t=r:x=1"), "\x1b]72;t=R:x=1:i=5;EPERM\x1b\\") // nothing was dropped
	osc(t, "t=m:o=1:m=1", "text/") // a question in the middle of the chunks
	testing.expect_value(tt, osc(t, "t=q"), "\x1b]72;t=q;T=1\x1b\\")
	osc(t, "m=0", "plain")
	testing.expect(tt, t.dnd.op == 1 && string(t.dnd.text[:]) == "text/plain")
	feed(t, "\x1bc")
	testing.expect(tt, !t.dnd.accepts)
	osc(t, "t=a", "x")
	osc(t, "t=A")
	testing.expect(tt, !t.dnd.accepts)
	osc(t, "t=a", "x")
	feed(t, "\x1b]133;A\x07") // the shell is back
	testing.expect(tt, !t.dnd.accepts)

	out: [dynamic]u8
	defer delete(out)
	b: B64_Stream
	for s in ([]string{"aG", "Vsb", "G8=", "IQ=", "="}) do b64_feed(&b, s, &out)
	testing.expect_value(tt, string(out[:]), "hello!")
	when ODIN_OS != .Windows do testing.expect_value(tt, file_uri("/a b/日%"), "file:///a%20b/%E6%97%A5%25")
	id := dnd_machine_id()
	testing.expect(tt, id == "" || (len(id) == 66 && strings.has_prefix(id, "1:")), id)
}

@(private = "file")
scratch :: proc(name: string) -> string {
	base, _ := os.temp_directory(context.temp_allocator)
	dir := fmt.tprintf("%s/kuraokami-test-%d-%s", base, os.get_pid(), name)
	_ = os.make_directory_all(dir)
	return dir
}

@(test)
test_dnd_drop :: proc(tt: ^testing.T) {
	context.allocator = runtime.default_allocator() // another thread frees some of it
	dir := scratch("drop")
	defer os.remove_all(dir)
	file, sub := fmt.tprintf("%s/a b", dir), fmt.tprintf("%s/sub", dir)
	_ = os.write_entire_file(file, "content")
	_ = os.make_directory(sub)
	_ = os.write_entire_file(fmt.tprintf("%s/one", sub), "1")
	t := mk(20, 4)
	t.refs = 1
	defer done(t)
	osc(t, "t=a:i=3", "text/uri-list")
	drop(t, false, file, sub)
	osc(t, "t=r:x=1:y=1") // files only after the list
	testing.expect_value(tt, sent(t, "\x1b\\"), "\x1b]72;t=R:x=1:y=1:i=3;EINVAL\x1b\\")
	for _ in 0 ..< 200 do if t.dnd.drop != nil do time.sleep(5 * time.Millisecond)
	testing.expect(tt, t.dnd.drop == nil) // an error ends it

	drop(t, false, file, sub)
	osc(t, "t=r:x=1")
	s := sent(t, "t=r:x=1:i=3\x1b\\")
	testing.expect_value(tt, s, fmt.tprintf("\x1b]72;t=r:x=1:i=3:m=1;%s\x1b\\\x1b]72;t=r:x=1:i=3\x1b\\", b64(fmt.tprintf("%s\r\n%s\r\n", file_uri(file), file_uri(sub)))))
	osc(t, "t=r:x=2")
	testing.expect(tt, strings.contains(sent(t, "t=r:x=2:i=3\x1b\\"), b64("text")))
	osc(t, "t=r:x=1:y=1")
	testing.expect(tt, strings.contains(sent(t, "t=r:x=1:y=1:i=3\x1b\\"), b64("content")))
	osc(t, "t=r:x=1:y=2")
	testing.expect(tt, strings.contains(sent(t, "t=r:x=1:y=2:X=2:i=3\x1b\\"), b64("one")))
	osc(t, "t=r:x=1:Y=2")
	testing.expect(tt, strings.contains(sent(t, "t=r:x=1:Y=2:i=3\x1b\\"), b64("1")))
	osc(t, "t=r:Y=2") // closed: its number is worth nothing now
	osc(t, "t=r:x=1:Y=2")
	testing.expect_value(tt, sent(t, "\x1b\\"), "\x1b]72;t=R:x=1:Y=2:i=3;EINVAL\x1b\\")

	osc(t, "t=a:x=1:i=3", "1:far")
	drop(t, true, file) // dragged out of this window: the program names the files, so it must not get them
	osc(t, "t=r:x=1")
	testing.expect(tt, strings.has_suffix(sent(t, "t=r:x=1:X=1:i=3\x1b\\"), "X=1:i=3\x1b\\"))
	osc(t, "t=r:x=1:y=1")
	testing.expect_value(tt, sent(t, "\x1b\\"), "\x1b]72;t=R:x=1:y=1:i=3;EPERM\x1b\\")
}

@(test)
test_dnd_drag :: proc(tt: ^testing.T) {
	t := mk(20, 4)
	t.refs = 1
	defer done(t)
	osc(t, "t=o:x=1:i=2")
	testing.expect(tt, t.dnd.offers && !t.dnd.far_offer)
	testing.expect_value(tt, osc(t, "t=o:o=1", "text/plain"), "\x1b]72;t=E:i=2;EPERM\x1b\\") // no button is down
	testing.expect_value(tt, osc(t, "t=P:x=-1"), "\x1b]72;t=E:i=2;EPERM\x1b\\")
	t.dnd.held = true
	testing.expect_value(tt, osc(t, "t=o:o=1", "text/plain text/html"), "")
	testing.expect_value(tt, data(t, "t=p:x=0", "abc"), "")
	testing.expect_value(tt, data(t, "t=p:x=-1:y=32:X=1:Y=1", "\x01\x02\x03\x04"), "")
	testing.expect_value(tt, osc(t, "t=P:x=-1"), "")
	g := t.dnd.drag
	testing.expect(tt, g.start && len(g.items) == 2 && g.items[0].have && !g.items[1].have && string(g.items[0].data[:]) == "abc")
	px, w, h := drag_picture(&g.images[0])
	testing.expect(tt, w == 1 && h == 1 && len(px) == 4 && px[3] == 4)
	delete(px)
	testing.expect_value(tt, data(t, "t=p:x=7", "abc"), "\x1b]72;t=E:i=2;EINVAL\x1b\\") // no such type; the rest is ignored
	testing.expect(tt, t.dnd.drag == nil)
	osc(t, "t=o:x=2")
	testing.expect(tt, !t.dnd.offers)
}

// Files of a drag that come from another machine. The names are theirs: none may lead out of the directory.
@(test)
test_dnd_fetch :: proc(tt: ^testing.T) {
	dir := scratch("fetch")
	defer os.remove_all(dir)
	start :: proc(t: ^Term, dir, list: string) {
		osc(t, "t=o:x=1", "1:far")
		t.dnd.held = true
		osc(t, "t=o:o=1", "text/uri-list")
		data(t, "t=p:x=0", list)
		g := t.dnd.drag
		f := new(Fetch)
		f.base = strings.clone(dir)
		uris := make([dynamic]string)
		rest := list
		for u in strings.split_lines_iterator(&rest) do append(&uris, strings.clone(u))
		f.uris, f.left, f.count = uris[:], len(uris), len(uris)
		g.fetch, g.started = f, true
	}
	t := mk(20, 4)
	t.refs = 1
	defer done(t)
	testing.expect(tt, true)
	start(t, dir, "file:///r/a%20b\r\nfile:///r/d\r\n")
	testing.expect(tt, t.dnd.far_offer)
	f := t.dnd.drag.fetch
	testing.expect_value(tt, data(t, "t=k:x=1", "one"), "")
	testing.expect_value(tt, data(t, "t=k:x=2:X=4", "in\x00ln"), "")
	testing.expect_value(tt, data(t, "t=k:x=2:Y=4:y=1", "two"), "")
	testing.expect_value(tt, f.left, 1)
	testing.expect_value(tt, data(t, "t=k:x=2:Y=4:y=2:X=1", "../../etc" when ODIN_OS != .Windows else "in"), "") // not made
	testing.expect_value(tt, f.left, 0)
	list := string(t.dnd.drag.items[0].data[:])
	testing.expect_value(tt, list, fmt.tprintf("%s\r\n%s\r\n", file_uri(fmt.tprintf("%s/1/a b", dir)), file_uri(fmt.tprintf("%s/2/d", dir))))
	one, _ := os.read_entire_file_from_path(fmt.tprintf("%s/1/a b", dir), context.temp_allocator)
	two, _ := os.read_entire_file_from_path(fmt.tprintf("%s/2/d/in", dir), context.temp_allocator)
	testing.expect(tt, string(one) == "one" && string(two) == "two")
	when ODIN_OS != .Windows {
		_, err := os.stat_do_not_follow_links(fmt.tprintf("%s/2/d/ln", dir), context.temp_allocator)
		testing.expect(tt, err != nil, "a link out of the directory was made")
	}
	for bad in ([]string{"..", "a/b", "."}) {
		drag_drop(t.dnd)
		start(t, fmt.tprintf("%s/%d", dir, len(bad)), "file:///r/d\r\n")
		_ = os.make_directory(t.dnd.drag.fetch.base)
		testing.expect_value(tt, data(t, "t=k:x=1:X=4", bad), "\x1b]72;t=E;EINVAL\x1b\\")
	}
	for bad in ([]string{"file:///", "file:///r/%2e%2e", "file:///r/..", "file://", "http://x/y"}) {
		drag_drop(t.dnd)
		start(t, dir, bad)
		testing.expect(tt, strings.has_prefix(data(t, "t=k:x=1", "x"), "\x1b]72;t=E;EINVAL"), bad)
	}
}

@(test)
test_ime_mode :: proc(tt: ^testing.T) {
	t := mk(20, 4)
	defer {term_destroy(t); free(t)}
	ask :: proc(t: ^Term) -> string {
		clear(&t.reply)
		feed(t, "\x1b[?737769$p")
		return strings.clone(string(t.reply[:]), context.temp_allocator)
	}
	ON, OFF :: "\x1b[?737769;1$y", "\x1b[?737769;2$y"
	testing.expect_value(tt, ask(t), ON)
	feed(t, "\x1b[?737769l")
	testing.expect(tt, t.ime_off)
	testing.expect_value(tt, ask(t), OFF)
	feed(t, "\x1b[?737769s\x1b[?737769h")
	testing.expect_value(tt, ask(t), ON)
	feed(t, "\x1b[?737769r")
	testing.expect_value(tt, ask(t), OFF)
	feed(t, "\x1bc")
	testing.expect_value(tt, ask(t), ON)
	feed(t, "\x1b[?737769l\x1b]133;A\x07")
	testing.expect_value(tt, ask(t), ON)
}

@(test)
test_keypad_keys :: proc(tt: ^testing.T) {
	testing.expect_value(tt, keypad_nav(sdl.K_KP_7, {}), sdl.K_HOME)
	testing.expect_value(tt, keypad_nav(sdl.K_KP_PERIOD, {}), sdl.K_DELETE)
	testing.expect_value(tt, keypad_nav(sdl.K_KP_7, sdl.KMOD_NUM), sdl.K_KP_7)
	testing.expect_value(tt, keypad_nav(sdl.K_A, {}), sdl.K_A)
	testing.expect_value(tt, keypad_rune(sdl.K_KP_7, sdl.KMOD_NUM), '7')
	testing.expect_value(tt, keypad_rune(sdl.K_KP_7, {}), rune(0))
	testing.expect_value(tt, keypad_rune(sdl.K_KP_PLUS, {}), '+')
}

@(test)
test_ctl_run_args :: proc(tt: ^testing.T) {
	r, ok := ctl_run_request({"--down", "--timeout=2.5", "--", "--x", "a b"})
	testing.expect(tt, ok && len(r) == 8 && r[0] == "run" && r[3] == "down" && r[4] == "2.5" && r[6] == "--x" && r[7] == "a b", fmt.tprint(r))
	for bad in ([][]string{{}, {"--"}, {"--nope", "ls"}, {"--timeout=x", "ls"}, {"--timeout=-1", "ls"}, {"--tab"}}) {
		_, good := ctl_run_request(bad)
		testing.expect(tt, !good, fmt.tprint(bad))
	}
}

@(test)
test_image_source :: proc(tt: ^testing.T) {
	r, ok := source_rect(10, 8, {2, 3, 4, 20})
	testing.expect(tt, ok && r == {2, 3, 4, 5})
	r, ok = source_rect(10, 8, {})
	testing.expect(tt, ok && r == {0, 0, 10, 8})
	_, ok = source_rect(10, 8, {10, 0, 5, 5})
	testing.expect(tt, !ok)
	t := mk(20, 6)
	defer {term_destroy(t); free(t)}
	feed(t, fmt.tprintf("\x1b_Ga=t,i=1,f=32,s=2,v=1,q=2;%s\x1b\\", b64("\x01\x02\x03\x04\x05\x06\x07\x08")))
	feed(t, "\x1b_Ga=p,i=1,p=1,k=2,x=1,w=1,c=2,r=1,X=3,Y=4,C=1,q=2\x1b\\")
	testing.expect(tt, len(t.gfx.placements) == 1)
	p := t.gfx.placements[0]
	testing.expect(tt, p.sample == .Nearest && p.src == {1, 0, 1, 0} && p.off == {0.3, 0.2}, fmt.tprint(p))
	clear(&t.reply)
	feed(t, "\x1b_Ga=p,i=1,p=2,x=5\x1b\\")
	testing.expect(tt, strings.contains(string(t.reply[:]), "EINVAL"))
}
