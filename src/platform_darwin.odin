package kuraokami

import "core:c/libc"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/darwin"
import "core:sys/posix"
import sdl "vendor:sdl3"

foreign import libsystem "system:System"

@(default_calling_convention = "c")
foreign libsystem {
	gethostuuid :: proc(id: ^[16]u8, timeout: ^posix.timespec) -> libc.int ---
}

// The hardware UUID, as IOPlatformUUID writes it.
darwin_uuid :: proc() -> string {
	u: [16]u8
	wait := posix.timespec{tv_sec = 1}
	if gethostuuid(&u, &wait) != 0 do return ""
	b := strings.builder_make(context.temp_allocator)
	for x, i in u {
		if i == 4 || i == 6 || i == 8 || i == 10 do strings.write_byte(&b, '-')
		fmt.sbprintf(&b, "%02X", x)
	}
	return strings.to_string(b)
}

darwin_cwd :: proc(pid: i32) -> string {
	info: darwin.proc_vnodepathinfo
	if darwin.proc_pidinfo(posix.pid_t(pid), .VNODEPATHINFO, 0, &info, size_of(info)) != size_of(info) do return ""
	return strings.clone(string(cstring(&info.pvi_cdir.vip_path[0])), context.temp_allocator)
}

// Programs started from the Dock or Finder get no locale, and a shell in the C locale cannot show Japanese.
darwin_locale :: proc() {
	for v in ([?]string{"LC_ALL", "LC_CTYPE", "LANG"}) do if os.get_env(v, context.temp_allocator) != "" do return
	lang := "en_US.UTF-8"
	n: libc.int
	if l := sdl.GetPreferredLocales(&n); l != nil {
		if n > 0 && l[0].language != nil && l[0].country != nil do lang = fmt.tprintf("%s_%s.UTF-8", l[0].language, l[0].country)
		sdl.free(l)
	}
	setenv("LANG", strings.clone_to_cstring(lang, context.temp_allocator), 1) // os.set_env crashes Odin's compiler for macOS (dev-2026-11)
}
