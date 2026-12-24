package kuraokami

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"
import "core:unicode/utf8"

// Records what a pane prints as an asciicast v2 file (asciinema play FILE). Keys are not recorded, so a
// password that is not echoed does not end up in it; everything that is shown does.

Recording :: struct {
	file:  ^os.File,
	path:  string,
	start: time.Tick,
	tail:  [4]u8, // a character cut in two by the end of a chunk
	ntail: int,
}

// JSON string body. Returns how many bytes at the end are the start of an unfinished character.
json_escaped :: proc(b: ^strings.Builder, data: []u8) -> (rest: int) {
	for i := 0; i < len(data); {
		c := data[i]
		switch {
		case c == '"' || c == '\\':
			strings.write_byte(b, '\\')
			strings.write_byte(b, c)
		case c < 0x20 || c == 0x7f:
			fmt.sbprintf(b, "\\u%04x", c)
		case c < 0x80:
			strings.write_byte(b, c)
		case:
			if !utf8.full_rune(data[i:]) do return len(data) - i
			r, n := utf8.decode_rune(data[i:])
			strings.write_rune(b, r)
			i += n
			continue
		}
		i += 1
	}
	return 0
}

record_event :: proc(r: ^Recording, kind: string, data: []u8) {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "[%.6f, \"%s\", \"", time.duration_seconds(time.tick_since(r.start)), kind)
	if kind == "o" {
		joined := make([]u8, r.ntail + len(data), context.temp_allocator)
		copy(joined, r.tail[:r.ntail])
		copy(joined[r.ntail:], data)
		r.ntail = json_escaped(&b, joined)
		copy(r.tail[:], joined[len(joined) - r.ntail:])
	} else do json_escaped(&b, data)
	strings.write_string(&b, "\"]\n")
	_, _ = os.write(r.file, b.buf[:])
}

// Caller holds t.mu.
record_stop :: proc(t: ^Term) {
	if t.rec == nil do return
	os.close(t.rec.file)
	delete(t.rec.path)
	free(t.rec)
	t.rec = nil
}

recordings_dir :: proc() -> string {
	when ODIN_OS == .Windows do return fmt.tprintf("%s/recordings", config_dir())
	else {
		if x := os.get_env("XDG_DATA_HOME", context.temp_allocator); x != "" do return fmt.tprintf("%s/kuraokami/recordings", x)
		return expand_home("~/.local/share/kuraokami/recordings")
	}
}

toggle_recording :: proc(t: ^Term) {
	sync.mutex_lock(&t.mu)
	defer sync.mutex_unlock(&t.mu)
	app.redraw = true
	if t.rec != nil {
		shown, home := t.rec.path, home_dir()
		if home != "" && strings.has_prefix(shown, home) do shown = fmt.tprintf("~%s", shown[len(home):])
		show_toast(fmt.tprintf("録画を保存しました: %s", shown))
		record_stop(t)
		return
	}
	dir := recordings_dir()
	_ = os.make_directory_all(dir)
	now := time.now()
	y, mo, d := time.date(now)
	h, mi, s := time.clock_from_time(now)
	path := fmt.tprintf("%s/%04d%02d%02d-%02d%02d%02d-%d.cast", dir, y, int(mo), d, h, mi, s, t.pane_id)
	f, err := os.open(path, {.Write, .Create, .Excl}, os.Permissions{.Read_User, .Write_User}) // only for the user
	if err != nil {show_toast(fmt.tprintf("録画を始められません: %s", path)); return}
	_, _ = os.write(f, transmute([]u8)fmt.tprintf("{{\"version\": 2, \"width\": %d, \"height\": %d, \"timestamp\": %d}}\n", t.cols, t.rows, time.time_to_unix(now)))
	t.rec = new(Recording)
	t.rec^ = {file = f, path = strings.clone(path), start = time.tick_now()}
	// Begin with what is on the screen (without colors).
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "\x1b[2J")
	for row in 0 ..< t.rows do fmt.sbprintf(&b, "\x1b[%d;1H%s", row + 1, row_string(t, screen_top_abs(t) + i64(row)))
	fmt.sbprintf(&b, "\x1b[%d;%dH", t.cy + 1, t.cx + 1)
	record_event(t.rec, "o", b.buf[:])
	show_toast("録画を始めました。もう一度選ぶと保存します")
}
