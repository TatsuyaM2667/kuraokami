#+build windows
package kuraokami

import "core:c"
import "core:os"
import "core:strings"

// Font lookup without fontconfig: names from the registry (the machine's fonts and this user's), and a
// fixed list of the fonts that come with Windows for characters the chosen font lacks.

@(private = "file")
Reg_Font :: struct {
	name, path: string, // "Consolas Bold", full path
}
@(private = "file")
reg_fonts: [dynamic]Reg_Font
@(private = "file")
reg_read: bool

@(private = "file")
fonts_dir :: proc() -> string {
	dir := os.get_env("WINDIR", context.temp_allocator)
	return strings.concatenate({dir if dir != "" else "C:\\Windows", "\\Fonts\\"}, context.temp_allocator)
}

// shortcut: read once, so a font installed later needs a restart.
@(private = "file")
read_registry :: proc() {
	if reg_read do return
	reg_read = true
	for root in ([?]win.HKEY{win.HKEY_LOCAL_MACHINE, win.HKEY_CURRENT_USER}) {
		key: win.HKEY
		if win.RegOpenKeyExW(root, wide(`SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts`), 0, win.KEY_READ, &key) != 0 do continue
		defer win.RegCloseKey(key)
		for i in u32(0) ..< 10000 {
			name: [512]u16
			data: [1024]u16
			nlen, dlen, kind: win.DWORD = len(name), size_of(data) - 2, 0
			err := win.RegEnumValueW(key, i, cast(win.LPWSTR)&name[0], &nlen, nil, &kind, cast(^win.BYTE)&data[0], &dlen)
			if err == 259 /* ERROR_NO_MORE_ITEMS */ do break
			if err != 0 || kind != win.REG_SZ do continue
			names, _ := win.wstring_to_utf8(cstring16(&name[0]), -1, context.temp_allocator)
			file, _ := win.wstring_to_utf8(cstring16(&data[0]), -1, context.temp_allocator)
			if j := strings.index(names, " ("); j > 0 do names = names[:j] // "(TrueType)"
			path := strings.clone(file) if strings.contains_rune(file, ':') else strings.concatenate({fonts_dir(), file})
			for n in strings.split(names, " & ", context.temp_allocator) do append(&reg_fonts, Reg_Font{strings.clone(n), path})
		}
	}
}

// File of a family in a style. The registry has no family field: "Fira Code Light" is one name.
@(private = "file")
family_file :: proc(family: string, bold, italic: bool) -> string {
	read_registry()
	STYLES := [4]string{"", " Bold", " Italic", " Bold Italic"}
	style := STYLES[int(bold) + 2 * int(italic)]
	for f in reg_fonts {
		if len(f.name) < len(family) || !strings.equal_fold(f.name[:len(family)], family) do continue
		rest := f.name[len(family):]
		if strings.equal_fold(rest, style) || (style == "" && strings.equal_fold(rest, " Regular")) do return f.path
	}
	if bold || italic do return family_file(family, false, false)
	// Variable fonts and families without a Regular are listed as "Cascadia Mono SemiLight".
	next: for f in reg_fonts {
		if len(f.name) <= len(family) || !strings.equal_fold(f.name[:len(family)], family) do continue
		for w in strings.fields(strings.to_lower(f.name[len(family):], context.temp_allocator), context.temp_allocator) {
			switch w {
			case "variable", "medium", "light", "semilight", "book", "text", "retina":
			case: continue next // "Consolas Foo" is another family
			}
		}
		return f.path
	}
	return ""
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
	put :: proc(s: string, out: [^]u8, outlen: c.int) -> c.int {
		if len(s) >= int(outlen) do return 0
		copy(out[:outlen], s)
		out[len(s)] = 0
		return 1
	}
	covers :: proc(path: string, cp: u32) -> bool {
		f: ^FT_FaceRec
		if FT_New_Face(ft_lib, strings.clone_to_cstring(path, context.temp_allocator), 0, &f) != 0 do return false
		defer FT_Done_Face(f)
		return FT_Get_Char_Index(f, c.ulong(cp)) != 0
	}
	fam := string(family)
	dir := fonts_dir()
	if cp == 0 {
		if p := family_file(fam, bold != 0, italic != 0); p != "" && os.exists(p) do return put(p, out, outlen)
		if strict do return 0
		MONO := [?]string{"Consolas", "Cascadia Mono", "Courier New", "Lucida Console"}
		SANS := [?]string{"Segoe UI", "Yu Gothic UI", "Tahoma", "Arial"}
		for f in (MONO if mono else SANS) {
			if p := family_file(f, bold != 0, italic != 0); p != "" && os.exists(p) do return put(p, out, outlen)
		}
		FILES := [4]string{"consola.ttf", "consolab.ttf", "consolai.ttf", "consolaz.ttf"}
		p := strings.concatenate({dir, FILES[int(bold != 0) + 2 * int(italic != 0)]}, context.temp_allocator)
		return put(p, out, outlen) if os.exists(p) else 0
	}
	if p := family_file(fam, bold != 0, italic != 0); p != "" && covers(p, cp) do return put(p, out, outlen)
	FALLBACK := [?]string {
		"seguiemj.ttf",
		"YuGothM.ttc",
		"msgothic.ttc",
		"malgun.ttf",
		"msyh.ttc",
		"seguisym.ttf",
		"segoeui.ttf",
		"LeelawUI.ttf",
		"Nirmala.ttc",
		"Nirmala.ttf",
	}
	for name, i in FALLBACK {
		if fam == "emoji" && i > 0 do return 0
		p := strings.concatenate({dir, name}, context.temp_allocator)
		if os.exists(p) && covers(p, cp) do return put(p, out, outlen)
	}
	// Icons of prompts and TUIs: any installed Nerd Font.
	read_registry()
	for f in reg_fonts do if strings.contains(f.name, "Nerd Font") || strings.contains(f.name, " NF") {
		if covers(f.path, cp) do return put(f.path, out, outlen)
	}
	return 0
}
