package kuraokami

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

@(test)
test_session_history :: proc(t: ^testing.T) {
	two := "kuraokami-session 1\nfont 12\nactive 0\ntab 0\nleaf /home/u/a\nname 仕事\ntab 1\nsplit v 0.5\nleaf /home/u/b\nleaf /home/u/c"
	testing.expect(t, !session_trivial(two))
	testing.expect(t, session_trivial("kuraokami-session 1\nfont 12\nactive 0\ntab 0\nleaf /home/u"))
	testing.expect(t, !session_trivial("kuraokami-session 1\nname x\ntab 0\nleaf /home/u"))
	label := session_label(two, "たった今")
	defer delete(label)
	testing.expect_value(t, label, "前回のセッションを復元（たった今）: 2 タブ a, 仕事, c")

	dir, _ := os.temp_directory(context.temp_allocator)
	path := fmt.tprintf("%s/kuraokami-test-%d", dir, os.get_pid())
	defer for i in 0 ..= SESSION_KEEP do _ = os.remove(session_file(path, i))
	for i in 0 ..< SESSION_KEEP + 2 {
		session_rotate(path)
		_ = os.write_entire_file(path, transmute([]u8)fmt.tprintf("%s%d", two, i))
	}
	for i in 0 ..< SESSION_KEEP { 	// newest first, and no more than SESSION_KEEP
		data, err := os.read_entire_file_from_path(session_file(path, i), context.temp_allocator)
		testing.expect(t, err == nil && strings.has_suffix(string(data), fmt.tprint(SESSION_KEEP + 1 - i)))
	}
	testing.expect(t, !os.exists(session_file(path, SESSION_KEEP)))
}
