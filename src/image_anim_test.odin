package kuraokami

import "core:encoding/base64"
import "core:fmt"
import "core:math/rand"
import "core:strings"
import "core:testing"

// Feeds one graphics command and returns the reply.
@(private = "file")
gfx :: proc(t: ^Term, ctrl: string, px: []u8 = nil) -> string {
	clear(&t.reply)
	e, _ := base64.encode(px, allocator = context.temp_allocator)
	feed(t, fmt.tprintf("\x1b_G%s;%s\x1b\\", ctrl, e))
	return strings.clone(string(t.reply[:]), context.temp_allocator)
}

@(private = "file")
RED, GREEN, BLUE :: [4]u8{255, 0, 0, 255}, [4]u8{0, 255, 0, 255}, [4]u8{0, 0, 255, 255}

@(private = "file")
pixel :: proc(img: ^Image, frame, i: int) -> (p: [4]u8) {
	copy(p[:], img.frames[frame].pixels[i * 4:])
	return
}

@(test)
test_kitty_animation :: proc(tt: ^testing.T) {
	t := mk(20, 6)
	defer {term_destroy(t); free(t)}
	red, green, blue := RED, GREEN, BLUE
	reds := [2][4]u8{RED, RED}
	bytes :: proc(p: ^[2][4]u8) -> []u8 {return (cast([^]u8)p)[:8]}
	testing.expect_value(tt, gfx(t, "a=T,i=7,f=32,s=2,v=1", bytes(&reds)), "\x1b_Gi=7;OK\x1b\\")
	// frame 2: green on the left of a copy of frame 1; frame 3: blue on the right of a background color
	testing.expect_value(tt, gfx(t, "a=f,i=7,f=32,s=1,v=1,c=1,z=70", green[:]), "\x1b_Gi=7;OK\x1b\\")
	testing.expect_value(tt, gfx(t, "a=f,i=7,f=32,s=1,v=1,x=1,Y=4278190335", blue[:]), "\x1b_Gi=7;OK\x1b\\")
	img := t.gfx.images[7]
	testing.expect_value(tt, len(img.frames), 3)
	testing.expect(tt, pixel(img, 1, 0) == GREEN && pixel(img, 1, 1) == RED && pixel(img, 2, 0) == RED && pixel(img, 2, 1) == BLUE)
	testing.expect(tt, img.frames[1].gap == 70 && img.frames[2].gap == DEFAULT_GAP && img.frames[0].gap == 0)
	testing.expect(tt, !anim_runs(img)) // nothing moves before the program says so

	testing.expect_value(tt, gfx(t, "a=a,i=7,s=3,v=2"), "")
	testing.expect(tt, anim_runs(img) && anim_step(img) && img.cur == 1 && anim_step(img) && img.cur == 2)
	testing.expect(tt, !anim_step(img) && !anim_runs(img)) // v=2 plays it once
	gfx(t, "a=a,i=7,s=1")
	gfx(t, "a=a,i=7,r=1,z=30,s=3,v=1,c=3") // the first frame now has a gap; forever
	testing.expect(tt, img.cur == 2 && anim_step(img) && img.cur == 0 && anim_step(img) && img.cur == 1)
	gfx(t, "a=a,i=7,s=2,c=3")
	testing.expect(tt, !anim_step(img) && img.cur == 2) // loading: waits for more frames
	version := img.version
	gfx(t, "a=f,i=7,r=3,f=32,s=1,v=1,X=1,z=-1", green[:]) // edit the frame on screen
	testing.expect(tt, pixel(img, 2, 0) == GREEN && img.version == version + 1 && img.frames[2].gap == 0)
	half := [4]u8{255, 0, 0, 128}
	gfx(t, "a=f,i=7,r=2,f=32,s=1,v=1", half[:]) // half red over green
	p := pixel(img, 1, 0)
	testing.expect(tt, p[0] == 128 && p[1] == 127 && p[3] == 255, fmt.tprint(p))

	testing.expect_value(tt, gfx(t, "a=c,i=7,r=3,c=1,w=1,h=1,X=1,x=0"), "\x1b_Gi=7;OK\x1b\\")
	testing.expect(tt, pixel(img, 0, 0) == BLUE)
	for bad in ([?][2]string{{"a=c,i=7,r=3,c=9", "ENOENT"}, {"a=c,i=7,r=3,c=1,w=2,h=1,X=1", "EINVAL"}, {"a=c,i=7,r=1,c=1", "EINVAL"}, {"a=a,i=7,c=4", "ENOENT"}, {"a=a,i=8,s=3", "ENOENT"}, {"a=f,i=7,c=9,f=32,s=1,v=1", "ENOENT"}, {"a=f,i=7,f=32,s=3,v=1", "EINVAL"}}) {
		data: [16]u8
		r := gfx(t, bad[0], data[:])
		testing.expect(tt, strings.contains(r, bad[1]), bad[0])
	}
	gfx(t, "a=d,d=f,i=7,r=1")
	testing.expect(tt, len(img.frames) == 2 && img.cur == 1 && raw_data(img.pixels) == raw_data(img.frames[1].pixels))
	gfx(t, "a=d,d=f,i=7")
	gfx(t, "a=d,d=F,i=7") // the last frame takes the image with it
	testing.expect(tt, len(t.gfx.images) == 0 && len(t.gfx.placements) == 0 && t.gfx.bytes == 0)

	// By number: we choose the id and tell it. Ids use all 32 bits.
	testing.expect(tt, strings.contains(gfx(t, "a=t,I=5,f=32,s=1,v=1", red[:]), ",I=5;OK"))
	testing.expect(tt, strings.contains(gfx(t, "a=p,I=5,p=3"), ",I=5,p=3;OK"))
	testing.expect_value(tt, gfx(t, "a=t,i=4294967295,f=32,s=1,v=1", red[:]), "\x1b_Gi=4294967295;OK\x1b\\")
}

@(test)
test_kitty_relative :: proc(tt: ^testing.T) {
	t := mk(20, 8)
	defer {term_destroy(t); free(t)}
	red := RED
	g := &t.gfx
	for i in 1 ..= 3 do gfx(t, fmt.tprintf("a=t,i=%d,f=32,s=1,v=1", i), red[:])
	feed(t, "\x1b[3;5H")
	gfx(t, "a=p,i=1,p=1,c=2,r=1,C=1")
	where_is :: proc(t: ^Term, img: u32) -> [2]int {
		for p in t.gfx.placements do if p.img == img {
			row, col, _, ok := place_resolve(&t.gfx, place_index(&t.gfx), p)
			return {int(row - screen_top_abs(t)), col} if ok else {-99, -99}
		}
		return {-100, -100}
	}
	testing.expect_value(tt, gfx(t, "a=p,i=2,p=1,P=1,Q=1,H=2,V=-1"), "\x1b_Gi=2,p=1;OK\x1b\\")
	testing.expect_value(tt, gfx(t, "a=p,i=3,P=2,Q=1,H=1"), "\x1b_Gi=3;OK\x1b\\")
	testing.expect(tt, t.cx == 4 && t.cy == 2) // the cursor stays
	testing.expect_value(tt, where_is(t, 2), [2]int{1, 6})
	testing.expect_value(tt, where_is(t, 3), [2]int{1, 7})
	feed(t, "\x1b[2;7r\x1b[S") // the parent scrolls up one row in a region: all follow
	testing.expect_value(tt, where_is(t, 3), [2]int{0, 7})
	feed(t, "\x1b[r\x1b[5;1H")
	gfx(t, "a=p,i=1,p=1,C=1") // the parent is put elsewhere
	testing.expect_value(tt, where_is(t, 3), [2]int{3, 3})

	for bad in ([?][2]string{{"a=p,i=1,p=1,P=3", "ECYCLE"}, {"a=p,i=2,p=1,P=2,Q=1", "ECYCLE"}, {"a=p,i=3,p=9,P=1,Q=7", "ENOPARENT"}, {"a=p,i=3,P=9", "ENOPARENT"}, {"a=p,i=3,U=1,P=1", "EINVAL"}}) {
		testing.expect(tt, strings.contains(gfx(t, bad[0]), bad[1]), bad[0])
	}
	for n in 10 ..= 40 { 	// a chain: 8 or more must work, without end must not
		r := gfx(t, fmt.tprintf("a=p,i=1,p=%d,P=1,Q=%d", n, n - 1 if n > 10 else 1))
		if n < 18 do testing.expect(tt, strings.has_suffix(r, ";OK\x1b\\"), r)
		if n == 40 do testing.expect(tt, strings.contains(r, "ETOODEEP") || strings.contains(r, "ENOPARENT"), r)
	}
	gfx(t, "a=d,d=i,i=1,p=1") // the parent goes: all go, and the images shown nowhere else
	testing.expect(tt, len(g.placements) == 0 && 2 not_in g.images && 3 not_in g.images)

	gfx(t, "a=t,i=4,f=32,s=1,v=1", red[:])
	testing.expect(tt, strings.contains(gfx(t, "a=p,i=4,p=1,P=4"), "ENOPARENT")) // the parent is not shown at all
	gfx(t, "a=p,i=4,p=1,C=1")
	gfx(t, "a=p,i=4,p=2,C=1")
	gfx(t, "a=d,d=I,i=4,p=1")
	testing.expect(tt, len(g.placements) == 1 && 4 in g.images) // the other placement keeps the image
	gfx(t, "a=d,d=i,i=4")
	gfx(t, "a=t,i=5,f=32,s=1,v=1", red[:])
	gfx(t, "a=p,i=4,U=1,c=2,r=1") // from placeholder cells: the place is known only when drawing
	gfx(t, "a=p,i=5,P=4,H=1")
	_, col, virt, ok := place_resolve(g, place_index(g), g.placements[0])
	testing.expect(tt, ok && virt == 4 && col == 1)
}

@(test)
test_kitty_feature_query :: proc(tt: ^testing.T) {
	t := mk(20, 6)
	defer {term_destroy(t); free(t)}
	testing.expect_value(tt, gfx(t, "a=q,i=31,e=T,U=1,C=1"), "\x1b_Gi=31,e=T,U=1,C=1;OK\x1b\\")
	testing.expect_value(tt, gfx(t, "a=q,i=31,e=f,r=1,X=1"), "\x1b_Gi=31,e=f,r=1,X=1;OK\x1b\\")
	testing.expect_value(tt, gfx(t, "a=q,i=31,e=T,f=8,t=evil,z=0,c=1x"), "\x1b_Gi=31,e=T;OK\x1b\\")
	testing.expect_value(tt, gfx(t, "a=q,i=31,e=r"), "\x1b_Gi=31;OK\x1b\\") // not supported: no e
}

@(test)
test_xtgettcap :: proc(tt: ^testing.T) {
	t := mk(20, 6)
	defer {term_destroy(t); free(t)}
	ask :: proc(t: ^Term, s: string) -> string {
		clear(&t.reply)
		feed(t, fmt.tprintf("\x1bP+q%s\x1b\\", s))
		return string(t.reply[:])
	}
	testing.expect_value(tt, ask(t, "544e"), "\x1bP1+r544e=787465726d2d323536636f6c6f72\x1b\\") // TN
	testing.expect_value(tt, ask(t, "5463;436f"), "\x1bP1+r5463\x1b\\\x1bP1+r436f=323536\x1b\\") // Tc, Co
	testing.expect_value(tt, ask(t, "7a7a"), "\x1bP0+r7a7a\x1b\\")
	testing.expect_value(tt, ask(t, "rm -rf"), "\x1bP0+r\x1b\\") // never typed back
	testing.expect(tt, strings.count(ask(t, strings.repeat("5463;", 500, context.temp_allocator)), "\x1bP") <= MAX_TERMCAPS)
}

@(test)
test_pane_moves :: proc(tt: ^testing.T) {
	leaves: [3]^Node
	for &l in leaves {l = new(Node); l.term = mk(10, 3)}
	defer for l in leaves {term_destroy(l.term); free(l.term); free(l)}
	parents_ok :: proc(n: ^Node) -> bool {return n.term != nil || (n.a.parent == n && n.b.parent == n && parents_ok(n.a) && parents_ok(n.b))}
	order :: proc(n: ^Node) -> [3]^Node {
		out := make([dynamic]^Node, context.temp_allocator)
		collect_leaves(n, &out)
		r: [3]^Node
		copy(r[:], out[:])
		return r
	}
	tab := Tab{}
	tab.root = build_chain(leaves[:], true) // a | (b | c)
	tab.focus = leaves[0]
	swap_leaves(leaves[0], leaves[2])
	testing.expect(tt, order(tab.root) == {leaves[2], leaves[1], leaves[0]} && parents_ok(tab.root))
	swap_leaves(leaves[1], leaves[0]) // siblings
	testing.expect(tt, order(tab.root) == {leaves[2], leaves[0], leaves[1]} && parents_ok(tab.root))
	testing.expect(tt, detach_leaf(&tab, leaves[0]) && detach_leaf(&tab, leaves[1]) && tab.root == leaves[2])
	leaves[2].rect = {0, 0, 100, 300}
	join_leaf(&tab, leaves[0]) // a tall pane is cut into two above each other
	testing.expect(tt, !tab.root.vertical && tab.focus == leaves[0] && tab.root.parent == nil)
	leaves[0].rect = {0, 0, 300, 100}
	join_leaf(&tab, leaves[1])
	testing.expect(tt, order(tab.root) == {leaves[2], leaves[0], leaves[1]} && parents_ok(tab.root) && leaves[1].parent.vertical)
	testing.expect(tt, detach_leaf(&tab, leaves[1]) && detach_leaf(&tab, leaves[0]))
}

@(test)
test_scrollback_save :: proc(tt: ^testing.T) {
	a, b := mk(12, 4), mk(30, 4)
	defer {term_destroy(a); free(a); term_destroy(b); free(b)}
	feed(a, "\x1b[1;38;5;2mgreen\x1b[m plain\r\n\x1b[48;2;1;2;3m漢字\x1b[m e\u0301\r\nthis line is longer than twelve columns\r\none\r\ntwo\r\nlast")
	out := strings.builder_make(context.temp_allocator)
	scroll_write(&out, a)
	line := strings.to_string(out)
	testing.expect(tt, strings.has_prefix(line, "scroll ") && strings.count(line, "\n") == 1)
	scroll_feed(b, strings.trim_space(line[7:]))
	text := strings.builder_make(context.temp_allocator)
	for i in 0 ..< b.primary.count {
		for c in ring_line(&b.primary, i) {
			buf: [4]u8
			if c.wide < 2 do strings.write_string(&text, cell_text(b, c.ch, &buf))
		}
		strings.write_byte(&text, '|' if !ring_ln(&b.primary, i).wrapped else '~')
	}
	s, _ := strings.replace_all(strings.to_string(text), " ", "", context.temp_allocator)
	testing.expect(tt, strings.has_prefix(s, "greenplain|漢字e\u0301|thislineislongerthantwelv~ecolumns|one|two|last|──ここまで前回の表示──|"), s)
	first := ring_line(&b.primary, 0)
	testing.expect(tt, first[0].fg == PAL | 2 && .Bold in attrs(first[0]) && first[6] == mk_cell('p', DEF_FG, DEF_BG))
	testing.expect(tt, ring_line(&b.primary, 1)[2].bg == 0x010203)

	session := fmt.tprintf("kuraokami-session 1\nfont 12\nactive 0\ntab 0\nleaf /home/u\n%s", line)
	testing.expect(tt, !session_trivial(session))
	testing.expect_value(tt, scroll_strip(session), "kuraokami-session 1\nfont 12\nactive 0\ntab 0\nleaf /home/u\n")
}

// Random commands on small images: no crash, the memory count is right, no placement without its parent.
@(test)
test_fuzz_animation :: proc(tt: ^testing.T) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	data, _ := base64.encode(make([]u8, 200, context.temp_allocator))
	defer delete(data)
	for _ in 0 ..< max(FUZZ_CASES / 10, 60) {
		t := mk(20, 6)
		for _ in 0 ..< 40 {
			strings.builder_reset(&b)
			fmt.sbprintf(&b, "\x1b_Ga=%s,i=%d", fuzz_pick({"T", "t", "p", "p", "f", "f", "a", "c", "d", "q"}), rand.int_max(4))
			for key in ([?]string{"s", "v", "c", "r", "x", "y", "w", "h", "X", "Y", "H", "V", "P", "Q", "p", "z", "C", "U", "I"}) do if rand.int_max(3) == 0 {
				fmt.sbprintf(&b, ",%s=%d", key, rand.int_max(6) - 1 if rand.int_max(12) > 0 else (1 << 40) * (rand.int_max(3) - 1))
			}
			if rand.int_max(3) == 0 do fmt.sbprintf(&b, ",d=%s", fuzz_pick({"a", "i", "I", "c", "f", "F", "n", "N", "A"}))
			fmt.sbprintf(&b, ";%s\x1b\\", data)
			if rand.int_max(4) == 0 do strings.write_string(&b, fuzz_pick({"\x1b[S", "\x1b[2J", "\r\n\n\n\n\n\n\n", "\x1b[3;1H", "\x1b[?1049h", "\x1b[?1049l", "\x1bc"}))
			feed(t, strings.to_string(b))
			_ = images_on_screen(t)
			total := 0
			for _, img in t.gfx.images {
				if anim_runs(img) do anim_step(img)
				for f in img.frames do total += len(f.pixels)
				if len(img.frames) == 0 do total += len(img.pixels)
				testing.expect(tt, len(img.pixels) == img.w * img.h * 4)
			}
			testing.expect_value(tt, t.gfx.bytes, total)
			idx := place_index(&t.gfx)
			for p in t.gfx.placements {
				_, _, _, ok := place_resolve(&t.gfx, idx, p)
				testing.expect(tt, ok || p.parent == 0, strings.to_string(b))
			}
			clear(&t.reply)
		}
		term_destroy(t)
		free(t)
		free_all(context.temp_allocator)
	}
}
