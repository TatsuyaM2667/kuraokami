package kuraokami

import "core:fmt"
import "core:strings"
import "core:text/regex"
import "core:unicode/utf8"

// trigger = REGEX => highlight[:#rrggbb] | notify[:message]
// The regex engine runs in linear time (no backtracking), so neither a pattern nor hostile output can hang it.

Trigger :: struct {
	re:     regex.Regular_Expression,
	notify: bool,
	color:  u32, // of a highlight; NO_COLOR = yellow of the palette
	text:   string, // of a notification; "" = the line itself
}

TRIGGER_LINES :: 500 // checked for notifications per wake; in a flood of output older ones are skipped

trigger_add :: proc(v: string) -> bool {
	i := strings.last_index(v, "=>")
	if i <= 0 do return false
	pattern, what := strings.trim_space(v[:i]), strings.trim_space(v[i + 2:])
	flags := regex.Flags{.Unicode}
	if strings.has_prefix(pattern, "(?i)") do pattern, flags = pattern[4:], {.Unicode, .Case_Insensitive}
	if pattern == "" do return false
	arg := ""
	if c := strings.index_byte(what, ':'); c >= 0 do what, arg = strings.trim_space(what[:c]), strings.trim_space(what[c + 1:])
	tr := Trigger{color = NO_COLOR}
	switch what {
	case "highlight":
		if arg != "" {
			ok: bool
			if tr.color, ok = col(arg); !ok do return false
		}
	case "notify":
		tr.notify, tr.text = true, strings.clone(arg)
	case:
		return false
	}
	re, err := regex.create(pattern, flags)
	if err != nil do return false
	tr.re = re
	append(&cfg.triggers, tr)
	return true
}

triggers_clear :: proc() {
	for tr in cfg.triggers {regex.destroy(tr.re); delete(tr.text)}
	clear(&cfg.triggers)
}

// Next non-empty match at or after byte `from`.
trigger_match :: proc(re: regex.Regular_Expression, s: string, from: int) -> (a, b: int, ok: bool) {
	groups: [10]string
	pos: [10][2]int
	c := regex.Capture{pos[:], groups[:]}
	at := from
	for at < len(s) {
		n := regex.match(re, s[at:], &c) or_break
		if n == 0 do break
		if pos[0][1] > pos[0][0] do return at + pos[0][0], at + pos[0][1], true
		_, w := utf8.decode_rune(s[at + pos[0][0]:]) // an empty match (x*): go on behind it
		at += pos[0][0] + max(w, 1)
	}
	return
}

// Colors of the highlighted cells of one screen row (NO_COLOR elsewhere), nil when there are none.
// shortcut: a match across a soft wrap is not found; joining rows needs them outside the snapshot too.
trigger_tint :: proc(s: ^Snap, line: []Cell) -> (tint: []u32) {
	b := strings.builder_make(context.temp_allocator)
	cell := make([dynamic]int, context.temp_allocator) // cell of every byte
	last := 0
	for c, x in line do if c.ch > ' ' do last = x + 1
	for c, x in line[:last] {
		if c.wide >= 2 do continue
		buf: [4]u8
		n := strings.write_string(&b, snap_text(s, c.ch, &buf) if c.ch != 0 else " ")
		for _ in 0 ..< n do append(&cell, x)
	}
	text := strings.to_string(b)
	for tr in cfg.triggers do if !tr.notify {
		at := 0
		for {
			from, to := trigger_match(tr.re, text, at) or_break
			if tint == nil {
				tint = make([]u32, len(line), context.temp_allocator)
				for &t in tint do t = NO_COLOR
			}
			for x in cell[from] ..= cell[to - 1] do tint[x] = tr.color if tr.color != NO_COLOR else s.palette[3]
			at = to
		}
	}
	return
}

// UI thread, on a wake: the lines finished since the last time. Caller holds t.mu.
// The message goes the way of OSC 9: rate limit, unread mark, notification list.
triggers_check :: proc(t: ^Term, watched: bool) {
	if t.use_alt do return
	cur := screen_top_abs(t) + i64(t.cy) // still being written
	if !t.trig_on || t.trig_at > cur {t.trig_on, t.trig_at = true, cur; return} // new, cleared or reflowed
	any := false
	for tr in cfg.triggers do any |= tr.notify
	if any do for abs := max(t.trig_at, cur - TRIGGER_LINES, first_abs(t)); abs < cur; abs += 1 {
		ln := abs_ln(t, abs)
		if ln == nil || (abs > first_abs(t) && abs_ln(t, abs - 1).wrapped) do continue
		row, _ := scan_line(t, abs)
		text := strings.trim_space(utf8.runes_to_string(row.rs[:], context.temp_allocator))
		if text == "" do continue
		for tr in cfg.triggers do if tr.notify {
			if _, _, ok := trigger_match(tr.re, text, 0); !ok do continue
			msg := clip_bytes(tr.text if tr.text != "" else text, 200)
			// A program that redraws its screen prints the same line again and again.
			if watched || (msg == t.trig_last && app.now - t.trig_time < 60) do continue
			delete(t.trig_last)
			t.trig_last, t.trig_time = strings.clone(msg), app.now
			if len(t.notify) < 4 do append(&t.notify, fmt.aprintf("kuraokami;%s", msg))
		}
	}
	t.trig_at = cur
}
