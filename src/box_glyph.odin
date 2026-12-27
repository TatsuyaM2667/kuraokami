package kuraokami

import "core:math"

// Box drawing, block elements and braille are drawn here instead of coming from the font. They fill the cell to
// its edges, so frames and half-block pictures join without gaps whatever the font and its line height are.

BOX_FACE :: 1 << 24 // stands for an index into fonts.faces; its glyph index is the character itself

is_box :: #force_inline proc(r: rune) -> bool {
	return (r >= 0x2500 && r < 0x25A0) || (r >= 0x2800 && r < 0x2900)
}

glyph_index :: #force_inline proc(face: int, cp: u32) -> u32 {
	return cp if face == BOX_FACE else kf_glyph_index(fonts.faces[face], cp)
}

// The lines from the middle of the cell to its left, right, upper and lower edge, two bits each from the lowest:
// 0 none, 1 light, 2 heavy, 3 double. 0 for dashes, arcs and diagonals. Made from the names of the characters.
@(rodata)
BOX_ARMS := [128]u8 {
	0x05, 0x0a, 0x50, 0xa0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x44, 0x48, 0x84, 0x88, // U+2500
	0x41, 0x42, 0x81, 0x82, 0x14, 0x18, 0x24, 0x28, 0x11, 0x12, 0x21, 0x22, 0x54, 0x58, 0x64, 0x94, // U+2510
	0xa4, 0x68, 0x98, 0xa8, 0x51, 0x52, 0x61, 0x91, 0xa1, 0x62, 0x92, 0xa2, 0x45, 0x46, 0x49, 0x4a, // U+2520
	0x85, 0x86, 0x89, 0x8a, 0x15, 0x16, 0x19, 0x1a, 0x25, 0x26, 0x29, 0x2a, 0x55, 0x56, 0x59, 0x5a, // U+2530
	0x65, 0x95, 0xa5, 0x66, 0x69, 0x96, 0x99, 0x6a, 0x9a, 0xa6, 0xa9, 0xaa, 0x00, 0x00, 0x00, 0x00, // U+2540
	0x0f, 0xf0, 0x4c, 0xc4, 0xcc, 0x43, 0xc1, 0xc3, 0x1c, 0x34, 0x3c, 0x13, 0x31, 0x33, 0x5c, 0xf4, // U+2550
	0xfc, 0x53, 0xf1, 0xf3, 0x4f, 0xc5, 0xcf, 0x1f, 0x35, 0x3f, 0x5f, 0xf5, 0xff, 0x00, 0x00, 0x00, // U+2560
	0x00, 0x00, 0x00, 0x00, 0x01, 0x10, 0x04, 0x40, 0x02, 0x20, 0x08, 0x80, 0x09, 0x90, 0x06, 0x60, // U+2570
}

@(rodata, private = "file")
QUADRANTS := [10]u8{4, 8, 1, 13, 9, 7, 11, 2, 6, 14} // U+2596..: 1 upper left, 2 upper right, 4 lower left, 8 lower right

// Rasterizes the character into the atlas. Its border pixels are repeated outside of the glyph: drawn between two
// pixels while scrolling, the edges blend with themselves and not with the empty atlas around them.
box_glyph :: proc(r: rune) -> (g: Glyph) {
	w, h := fonts.cell_w, fonts.cell_h
	cover := box_render(r, w, h)
	px := make([]u8, (w + 2) * (h + 2) * 4, context.temp_allocator)
	for y in 0 ..< h + 2 do for x in 0 ..< w + 2 {
		o := (y * (w + 2) + x) * 4
		px[o], px[o + 1], px[o + 2] = 255, 255, 255
		px[o + 3] = cover[clamp(y - 1, 0, h - 1) * w + clamp(x - 1, 0, w - 1)]
	}
	uv, fits := atlas_put(px, w + 2, h + 2)
	if !fits do return
	e := 1 / f32(fonts.atlas_size)
	return {u0 = uv[0] + e, v0 = uv[1] + e, u1 = uv[2] - e, v1 = uv[3] - e, w = f32(w), h = f32(h), top = f32(fonts.ascent), ok = true}
}

// Coverage of each pixel of a w x h cell, in the temp allocator.
box_render :: proc(r: rune, w, h: int) -> []u8 {
	px := make([]u8, w * h, context.temp_allocator)
	fill :: proc(px: []u8, w, x0, y0, x1, y1: int, v: u8 = 255) {
		for y in max(y0, 0) ..< min(y1, len(px) / w) do for x in max(x0, 0) ..< min(x1, w) do px[y * w + x] = v
	}
	eighths :: proc(n, size: int) -> int {return max(1, (size * n + 4) / 8)}
	// Pixels of a line of the given thickness, across a cell of the given size.
	span :: proc(size, thick: int) -> (int, int) {
		a := max(size - thick, 0) / 2
		return a, a + thick
	}
	light := max(1, int(math.round(f32(h) / 18)))

	switch r {
	case 0x2504 ..= 0x250B, 0x254C ..= 0x254F: // dashes
		n := 2 if r >= 0x254C else 3 if r < 0x2508 else 4
		thick := light * (2 if r & 1 != 0 else 1)
		vertical := r & 2 != 0
		a, b := span(w if vertical else h, thick)
		long := h if vertical else w
		for i in 0 ..< n {
			from, to := i * long / n, (i + 1) * long / n
			if gap := (to - from + 1) / 3; gap > 0 {from += gap / 2; to -= gap - gap / 2}
			if vertical do fill(px, w, a, from, b, to)
			else do fill(px, w, from, a, to, b)
		}
	case 0x256D ..= 0x2573: // arcs and diagonals, antialiased
		t := f32(light)
		x0, _ := span(w, light)
		y0, _ := span(h, light)
		cx, cy := f32(x0) + t / 2, f32(y0) + t / 2
		fw, fh := f32(w), f32(h)
		radius := min(cx, fw - cx, cy, fh - cy) - 0.5 // the last pixel is on the straight part, like its neighbor
		sx := f32(1 if r == 0x256D || r == 0x2570 else -1) // the way the arms go
		sy := f32(1 if r <= 0x256E else -1)
		for y in 0 ..< h do for x in 0 ..< w {
			fx, fy := f32(x) + 0.5, f32(y) + 0.5
			d := max(f32) // from the middle of the line
			if r >= 0x2571 {
				if r != 0x2572 do d = abs(fh * fx + fw * fy - fw * fh)
				if r != 0x2571 do d = min(d, abs(fh * fx - fw * fy))
				d /= math.hypot(fw, fh)
			} else {
				u, v := (fx - cx) * sx - radius, (fy - cy) * sy - radius // from the center of the arc
				if u < 0 && v < 0 do d = abs(math.hypot(u, v) - radius)
				if u >= 0 do d = abs(v + radius)
				if v >= 0 do d = min(d, abs(u + radius))
			}
			px[y * w + x] = u8(255 * clamp(t / 2 + 0.5 - d, 0, 1))
		}
	case 0x2500 ..< 0x2580:
		arms := BOX_ARMS[r - 0x2500]
		left, right, up, down := arms & 3, arms >> 2 & 3, arms >> 4 & 3, arms >> 6
		thick := [4]int{0, light, 2 * light, 3 * light} // double: two light lines and the gap between them
		tv, th := max(thick[up], thick[down]), max(thick[left], thick[right])
		x0, x1 := span(w, tv if tv > 0 else th) // where the arms meet
		y0, y1 := span(h, th if th > 0 else tv)
		// An arm covers the whole crossing, but only touches the near side of a line that passes by.
		through_v, through_h := up != 0 && down != 0, left != 0 && right != 0
		if left != 0 {a, b := span(h, thick[left]); fill(px, w, 0, a, x0 + light if through_v && right == 0 else x1, b)}
		if right != 0 {a, b := span(h, thick[right]); fill(px, w, x1 - light if through_v && left == 0 else x0, a, w, b)}
		if up != 0 {a, b := span(w, thick[up]); fill(px, w, a, 0, b, y0 + light if through_h && down == 0 else y1)}
		if down != 0 {a, b := span(w, thick[down]); fill(px, w, a, y1 - light if through_h && up == 0 else y0, b, h)}
		// Double lines are solid so far: cut out the gap, except where a single line crosses it.
		if left == 3 do fill(px, w, 0, y0 + light, w if right == 3 && !through_v else x1 - light, y1 - light, 0)
		if right == 3 do fill(px, w, x0 + light, y0 + light, w, y1 - light, 0)
		if up == 3 do fill(px, w, x0 + light, 0, x1 - light, h if down == 3 && !through_h else y1 - light, 0)
		if down == 3 do fill(px, w, x0 + light, y0 + light, x1 - light, h, 0)
	case 0x2580: fill(px, w, 0, 0, w, h - eighths(4, h))
	case 0x2581 ..= 0x2588: fill(px, w, 0, h - eighths(int(r - 0x2580), h), w, h)
	case 0x2589 ..= 0x258F: fill(px, w, 0, 0, eighths(int(0x2590 - r), w), h)
	case 0x2590: fill(px, w, eighths(4, w), 0, w, h)
	case 0x2591 ..= 0x2593: fill(px, w, 0, 0, w, h, u8(64 * (r - 0x2590) - 1))
	case 0x2594: fill(px, w, 0, 0, w, eighths(1, h))
	case 0x2595: fill(px, w, w - eighths(1, w), 0, w, h)
	case 0x2596 ..= 0x259F:
		q := QUADRANTS[r - 0x2596]
		x, y := eighths(4, w), h - eighths(4, h)
		if q & 1 != 0 do fill(px, w, 0, 0, x, y)
		if q & 2 != 0 do fill(px, w, x, 0, w, y)
		if q & 4 != 0 do fill(px, w, 0, y, x, h)
		if q & 8 != 0 do fill(px, w, x, y, w, h)
	case 0x2800 ..= 0x28FF: // dots at the same distance from each other inside a cell and across cells
		size := max(1, int(math.round(min(f32(w) / 2, f32(h) / 4) * 0.6)))
		BITS := [4][2]u8{{0x01, 0x08}, {0x02, 0x10}, {0x04, 0x20}, {0x40, 0x80}}
		for bits, row in BITS do for bit, col in bits do if u8(r - 0x2800) & bit != 0 {
			x, y := (w * (2 * col + 1) / 2 - size) / 2, (h * (2 * row + 1) / 4 - size) / 2
			fill(px, w, x, y, x + size, y + size)
		}
	}
	return px
}
