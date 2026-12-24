package kuraokami

import "core:c"
import "core:fmt"
import "core:strconv"
import "core:strings"
import CF "core:sys/darwin/CoreFoundation"
import CT "core:sys/darwin/CoreText"

// Font lookup with macOS's own CoreText. The answer is a file for FreeType; a .ttc holds several faces
// (Menlo: regular, bold, italic, bold italic), so its number is put behind the name: "/x/Menlo.ttc#1".

split_face :: proc(path: cstring) -> (cstring, int) {
	s := string(path)
	i := strings.last_index_byte(s, '#')
	if i < 0 do return path, 0
	n, ok := strconv.parse_int(s[i + 1:], 10)
	if !ok do return path, 0
	return strings.clone_to_cstring(s[:i], context.temp_allocator), n
}

@(private = "file")
cf_string :: proc(s: string) -> CF.StringRef {
	return CF.StringCreateWithCString(nil, strings.clone_to_cstring(s, context.temp_allocator), CF.StringEncoding(CF.StringBuiltInEncodings.UTF8))
}

@(private = "file")
font_file :: proc(font: CT.FontRef) -> string {
	url := CT.FontCopyAttribute(font, CT.kFontURLAttribute)
	if url == nil do return ""
	defer CF.Release(url)
	buf: [1024]u8
	if !CF.URLGetFileSystemRepresentation(CF.URLRef(url), true, &buf[0], len(buf)) do return ""
	path := string(cstring(&buf[0]))
	lower := strings.to_lower(path, context.temp_allocator)
	if !strings.has_suffix(lower, ".ttc") && !strings.has_suffix(lower, ".otc") do return fmt.tprintf("%s", path)
	name := CT.FontCopyPostScriptName(font)
	defer CF.Release(CF.TypeRef(name))
	want, _ := CF.StringCopyToOdinString(name, context.temp_allocator)
	for i := 0;; i += 1 {
		f: ^FT_FaceRec
		if FT_New_Face(ft_lib, cstring(&buf[0]), c.long(i), &f) != 0 do return fmt.tprintf("%s", path)
		same := string(FT_Get_Postscript_Name(f)) == want
		FT_Done_Face(f)
		if same do return fmt.tprintf("%s#%d", path, i)
	}
}

// Resolve family+style to a font file. If cp>0, the font must cover cp.
// strict: only accept a font whose family really is `family`.
kf_find :: proc(
	family: cstring,
	bold, italic: c.int,
	cp: u32,
	out: [^]u8,
	outlen: c.int,
	strict := false,
	mono := true,
) -> c.int {
	want := string(family)
	name := want
	switch want { 	// the names fontconfig knows
	case "", "monospace": name = "Menlo" if mono else "Helvetica Neue"
	case "sans-serif": name = "Helvetica Neue"
	case "serif": name = "Times New Roman"
	case "emoji": name = "Apple Color Emoji"
	}
	ns := cf_string(name)
	if ns == nil do return 0
	defer CF.Release(CF.TypeRef(ns))
	font := CT.FontCreateWithName(ns, 12, nil) // another font when there is none of that name
	if font == nil do return 0
	defer CF.Release(CF.TypeRef(font))
	if cp == 0 {
		fs := CT.FontCopyFamilyName(font)
		got, _ := CF.StringCopyToOdinString(fs, context.temp_allocator)
		CF.Release(CF.TypeRef(fs))
		if !strings.equal_fold(got, name) {
			if strict do return 0
			menlo := cf_string("Menlo" if mono else "Helvetica Neue")
			defer CF.Release(CF.TypeRef(menlo))
			CF.Release(CF.TypeRef(font))
			font = CT.FontCreateWithName(menlo, 12, nil)
		}
	} else {
		text := cf_string(fmt.tprintf("%c", rune(cp)))
		if text == nil do return 0
		defer CF.Release(CF.TypeRef(text))
		covering := CT.FontCreateForString(font, text, {0, CF.StringGetLength(text)})
		if covering == nil do return 0
		CF.Release(CF.TypeRef(font))
		font = covering
	}
	if bold != 0 || italic != 0 {
		style: CT.FontSymbolicTraits
		if bold != 0 do style += {.Bold}
		if italic != 0 do style += {.Italic}
		if styled := CT.FontCreateCopyWithSymbolicTraits(font, 12, nil, style, {.Bold, .Italic}); styled != nil {
			CF.Release(CF.TypeRef(font))
			font = styled
		}
	}
	path := font_file(font)
	if path == "" || len(path) >= int(outlen) do return 0
	if cp != 0 { 	// CoreText answers with its LastResort font (boxes) when nothing covers the character
		p, i := split_face(strings.clone_to_cstring(path, context.temp_allocator))
		f: ^FT_FaceRec
		if FT_New_Face(ft_lib, p, c.long(i), &f) != 0 do return 0
		defer FT_Done_Face(f)
		if strings.contains(path, "LastResort") || FT_Get_Char_Index(f, c.ulong(cp)) == 0 do return 0
	}
	copy(out[:outlen], path)
	out[len(path)] = 0
	return 1
}
