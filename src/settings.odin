package kuraokami

import "core:fmt"
import "core:os"
import "core:strings"
import "core:unicode/utf8"
import sdl "vendor:sdl3"

// The settings and key binding editors: two more lists of the palette. A change goes into the config file,
// one line at a time; everything else in the file stays as it was written.

Setting :: struct {
	key, def: string, // def as it would be written; "" = unset
	choices:  string, // the values there are, "" = free text
	help:     string,
}

// Every key that is one line of the config file (not palette, keybind, trigger) and does something on this
// system: the ones every system has, then its own.
SETTINGS: [len(COMMON_SETTINGS) + len(OWN_SETTINGS)]Setting

@(init, private = "file")
settings_init :: proc "contextless" () {
	copy(SETTINGS[:], COMMON_SETTINGS[:])
	copy(SETTINGS[len(COMMON_SETTINGS):], OWN_SETTINGS[:])
}

when ODIN_OS == .Windows {
	@(private = "file")
	OWN_SETTINGS := [0]Setting{}
} else when ODIN_OS == .Linux {
	@(private = "file")
	OWN_SETTINGS := [?]Setting {
		{"background-blur", "false", "true|false", "透けている背景をぼかす。Linux の Wayland で、コンポジタが対応している場合だけ"},
		{"startup-fetch", "true", "true|false", "最初のタブで fastfetch を表示"},
		{"fetch-command", "fastfetch", "", "表示に使うコマンド（引数も可）"},
		{"fetch-logo", "", "", "fastfetch のロゴ。画像のパスかロゴの名前"},
		{"fetch-logo-size", "30x14", "", "画像ロゴの大きさ（セル）。幅 4〜200、高さ 2〜100"},
		{"fetch-logo-animate-seconds", "30", "", "動くロゴの再生秒数。0 で無限"},
	}
} else {
	@(private = "file")
	OWN_SETTINGS := [?]Setting {
		{"startup-fetch", "true", "true|false", "最初のタブで fastfetch を表示"},
		{"fetch-command", "fastfetch", "", "表示に使うコマンド（引数も可）"},
		{"fetch-logo", "", "", "fastfetch のロゴ。画像のパスかロゴの名前"},
		{"fetch-logo-size", "30x14", "", "画像ロゴの大きさ（セル）。幅 4〜200、高さ 2〜100"},
		{"fetch-logo-animate-seconds", "30", "", "動くロゴの再生秒数。0 で無限"},
	}
}

@(private = "file")
COMMON_SETTINGS := [?]Setting {
	{"font-family", "JetBrains Mono, JetBrainsMono Nerd Font Mono, JetBrainsMono Nerd Font, monospace", "", "文字のフォント。カンマ区切りで、インストールされている最初のもの"},
	{"font-size", "12", "", "文字の大きさ（ポイント）。4〜200"},
	{"font-ligatures", "true", "true|false", "合字（-> != など）"},
	{"ui-font", "Noto Sans CJK JP, Noto Sans, Inter, Cantarell, DejaVu Sans, sans-serif", "", "タブバーなど UI 用のプロポーショナルフォント"},
	{"ui-font-scale", "0.9", "", "UI フォントの大きさ（端末フォント比）。0.5〜2"},
	{"theme", "", "", "組み込み: kuraokami tokyonight catppuccin-mocha dracula gruvbox-dark nord など。light:名前,dark:名前 で OS に合わせる"},
	{"foreground", "#cdd6f4", "", "文字色"},
	{"background", "#060913", "", "背景色"},
	{"cursor-color", "#cdd6f4", "", "カーソルの色"},
	{"selection-background", "#89b4fa", "", "選択範囲の背景"},
	{"selection-foreground", "#060913", "", "選択範囲の文字。テーマが指定しなければ文字色のまま"},
	{"preedit-foreground", "none", "", "IME で変換中の文字の色。none なら文字色のまま"},
	{"preedit-background", "none", "", "IME で変換中の文字の背景。none なら背景色を少し文字色に寄せた色"},
	{"preedit-underline", "single", "none|single|double|curly|dotted|dashed", "IME で変換中の文字の下線"},
	{"background-opacity", "0.7", "", "背景の不透明度。0〜1"},
	{"background-opacity-cells", "true", "true|false", "色付きのセル背景も透かす"},
	{"background-image", "", "", "背景に敷く画像のパス（PNG、JPEG など）"},
	{"background-image-opacity", "0.35", "", "背景画像の濃さ。0〜1"},
	{"background-image-fit", "cover", "cover|contain|stretch", "cover（全体を覆う）/ contain（全体を収める）/ stretch（引き伸ばす）"},
	{"window-padding", "24", "", "文字のまわりの余白（ピクセル）。0〜200"},
	{"window-columns", "", "", "起動時のウィンドウの幅（文字数）。1〜1000。未指定なら 960×600 ポイント"},
	{"window-rows", "", "", "起動時のウィンドウの高さ（行数）。1〜500。タブバーと余白の分は自動で足される。起動時のみ（タイル型 WM では WM の配置が優先）"},
	{"tab-bar", "always", "always|auto|never", "タブバーの表示。auto は 2 枚以上のとき"},
	{"cursor-style", "bar", "block|underline|bar", "カーソルの形"},
	{"cursor-blink", "true", "true|false", "カーソルの点滅（30 秒操作がなければ止まる）"},
	{"cursor-click-to-move", "true", "true|false", "プロンプト上をクリックでカーソル移動"},
	{"scrollbar", "true", "true|false", "動かしている間だけ出るスクロールバー"},
	{"command-marks", "true", "true|false", "左の余白に、コマンドの成功・失敗の印を出す"},
	{"sticky-command", "true", "true|false", "遡っている間、見えている出力のコマンドを上に固定"},
	{"keep-running", "false", "false|busy|true", "ウィンドウを閉じたとき: false（終わる）/ busy（何か実行中なら裏で続ける）/ true（常に続ける）"},
	{"editor", "", "", "ファイル名を開くエディタ。{file} {line} {col} が使える。未指定なら $VISUAL、$EDITOR、見つかったものの順"},
	{"renderer", "auto", "auto|gles", "auto（OpenGL 3.3、失敗したら ES 3.0）/ gles（最初から ES 3.0）。再起動が必要"},
	{"animation", "true", "true|false", "すべてのアニメーションの総スイッチ"},
	{"cursor-trail", "true", "true|false", "カーソルの移動アニメーションと残像"},
	{"smooth-scroll", "true", "true|false", "なめらかスクロール"},
	{"visual-bell", "true", "true|false", "ベルで画面を光らせる"},
	{"custom-shader", "", "", "builtin:crt / builtin:aurora / builtin:cursor-glow / builtin:signals か GLSL ファイルのパス"},
	{"custom-shader-animation", "true", "true|false", "シェーダーの iTime を進め、フォーカス中は毎フレーム描く"},
	{"inactive-pane-dim", "0", "", "フォーカスのないペインを背景色に近づけて暗くする。0（しない）〜 0.9。同時入力の間は暗くしない"},
	{"ambiguous-width", "narrow", "narrow|wide", "○ ※ → などの曖昧幅の文字を、1 マス（narrow）で表示するか 2 マス（wide）で表示するか"},
	{"season-effect", "auto", "off|auto|snow|christmas|sakura|fireflies|momiji", "季節の ASCII アニメーション"},
	{"season-effect-seconds", "30", "", "季節のアニメーションの長さ（秒）。0 で止めない"},
	{"command", "", "", "起動するシェル。空白で引数を区切る。未指定なら pwsh、なければ powershell" when ODIN_OS == .Windows else "起動するシェル。空白で引数を区切る。未指定なら $SHELL（/bin/sh なら zsh を優先）"},
	{"working-directory", "home", "", "最初のタブの場所: home / inherit（kuraokami を起動した場所）/ パス"},
	{"shell-integration", "true", "true|false", "シェル統合を注入（OSC 7 / 133）"},
	{"shell-preset", "true", "true|false", "bash の便利設定一式" when ODIN_OS == .Windows else "zsh / bash の便利設定一式"},
	{"restore-session", "false", "true|false", "前回のタブ・分割・ディレクトリを起動時に自動で復元（false でも保存はされ、Ctrl+Shift+Y で戻せる）"},
	{"save-scrollback", "false", "true|false", "セッションに画面の内容も保存し、復元したペインに表示する。表示されたパスワードやキーもファイルに残る"},
	{"scrollback-limit", "10000", "", "スクロールバックの行数。0〜1000000"},
	{"copy-on-select", "true", "true|false", "選択したら PRIMARY 選択（中クリック貼り付け）にコピー"},
	{"clipboard-write", "allow", "allow|deny", "プログラムからの OSC 52 によるクリップボード書き込みを許す。読み取り（OSC 52 ; ?）は常に拒否"},
	{"clipboard-paste-protection", "true", "true|false", "改行を含む貼り付けを、アプリが括弧付き貼り付け（mode 2004）を有効にしていないときに確認する。制御文字は常に取り除く"},
	{"notify-on-command-finish-after", "10", "", "この秒数以上かかったコマンドの終了を通知（ウィンドウを見ていないとき）。0 で無効"},
	{"quick-terminal-autohide", "true", "true|false", "クイックターミナルがフォーカスを失ったら隠す"},
	{"agent-commands", "claude, opencode, agy, antigravity, codex, gemini, aider, cursor-agent, goose, amp, crush, qwen, kimi", "", "エージェントとみなすコマンド名"},
	{"agent-sidebar", "auto", "auto|always|collapsed|never", "auto（エージェントがいるときだけ）/ always / collapsed（アイコンだけに折りたたんだ状態で始める）/ never"},
	{"agent-notify", "true", "true|false", "見ていないエージェントが入力待ち・応答完了になったら通知"},
	{"agent-worktree-command", "", "", "worktree で始めるエージェントのコマンド。未指定なら agent-commands のうち最初に見つかったもの"},
	{"agent-splash", "true", "true|false", "Claude Code・Codex・opencode・Antigravity 起動時のアニメーション"},
	{"agent-splash-name", "", "", "起動アニメーションのあいさつに出す名前"},
	{"agent-splash-font", "Noto Serif, DejaVu Serif, serif", "", "起動アニメーションの大きな文字のフォント"},
	{"agent-panel", "true", "true|false", "フォーカス中の Claude Code・Codex・Gemini CLI・opencode・Antigravity の情報を右に出すパネル"},
	{"agent-brain", "particles", "particles|ascii|off", "エージェントの作業中に、右パネルで回る脳のアニメーション（粒子か文字）"},
	{"dock-position", "bottom", "bottom|top|left|right", "ドックを出す場所"},
	{"dock-size", "0.3", "", "ドックの大きさ。ウィンドウに対する割合で 0.1〜0.8"},
	{"dock-command", "", "", "ドックで動かすコマンド。空ならシェル"},
	{"follow-container", "false", "true|false", "コンテナの中のペインから分割やタブを開くと、同じコンテナに入る"},
	{"event-command", "", "", "フォルダの移動とペインの終了のたびに動かすコマンド"},
}

Palette_Mode :: enum u8 {
	Commands,
	Settings, // list of settings
	Value, // typing the value of app.setting
	Keys, // list of actions
	Record, // the next key is bound to app.key_action
}

// ---------- the config file ----------

// The text to change: the file, or the commented sample if there is none yet.
config_text :: proc() -> (string, bool) {
	data, err := os.read_entire_file_from_path(config_path(), context.temp_allocator)
	if err == nil do return string(data), true
	return SAMPLE_CONFIG, !os.exists(config_path())
}

config_save :: proc(text: string) -> bool {
	_ = os.make_directory_all(config_dir())
	return file_replace(config_path(), text)
}

// Writes a settings file in one step: never half of it, and with the permissions it had.
file_replace :: proc(path, text: string) -> bool {
	path := path
	for _ in 0 ..< 8 { 	// a symlink into a dotfiles folder stays one
		to, err := os.read_link(path, context.temp_allocator)
		if err != nil do break
		path = to if strings.has_prefix(to, "/") else fmt.tprintf("%s/%s", path[:strings.last_index_byte(path, '/')], to)
	}
	mode := os.Permissions{.Read_User, .Write_User}
	if st, err := os.stat(path, context.temp_allocator); err == nil do mode = st.mode
	tmp := fmt.tprintf("%s.%d.tmp", path, os.get_pid())
	if os.write_entire_file(tmp, transmute([]u8)text, mode) == nil && os.rename(tmp, path) == nil do return true
	_ = os.remove(tmp)
	return false
}

// The key and value of a line that counts, as config_apply_text reads it.
@(private = "file")
line_setting :: proc(line: string) -> (key, value: string) {
	l := strings.trim_space(line)
	eq := strings.index_byte(l, '=')
	if eq < 0 || l[0] == '#' do return
	key, value = strings.trim_space(l[:eq]), strings.trim_space(l[eq + 1:])
	if i := strings.index(value, " # "); i >= 0 do value = strings.trim_space(value[:i])
	if key == "shell" do key = "command"
	return
}

config_value :: proc(text, key: string) -> (value: string, ok: bool) {
	rest := text
	for line in strings.split_lines_iterator(&rest) do if k, v := line_setting(line); k == key do value, ok = v, true
	return
}

@(private = "file")
join_lines :: proc(lines: []string) -> string {
	s := strings.trim_right(strings.join(lines, "\n", context.temp_allocator), "\n")
	return fmt.tprintf("%s\n", s) if s != "" else ""
}

// text with key set to value; "" removes the key, which means the default.
config_set :: proc(text, key, value: string) -> string {
	lines := make([dynamic]string, context.temp_allocator)
	at, first := -1, -1
	for line in strings.split(text, "\n", context.temp_allocator) {
		k, _ := line_setting(line)
		if k == key && value == "" do continue
		if k == key do at = len(lines)
		if k != "" && first < 0 do first = len(lines)
		append(&lines, line)
	}
	if value == "" do return join_lines(lines[:])
	new_line := fmt.tprintf("%s = %s", key, value)
	if at >= 0 { 	// the last one is the one that counts
		if i := strings.index(lines[at], " # "); i >= 0 do new_line = fmt.tprintf("%s%s", new_line, lines[at][i:])
		lines[at] = new_line
	} else if key == "theme" && first >= 0 do inject_at(&lines, first, new_line) // below the colors it would undo them
	else {
		for len(lines) > 0 && lines[len(lines) - 1] == "" do pop(&lines)
		append(&lines, new_line)
	}
	return join_lines(lines[:])
}

// text with the key b.prefix > b.chord bound to action (as written in the file); "" only takes out its line.
config_bind :: proc(text: string, prefix, chord: Chord, action: string) -> string {
	lines := make([dynamic]string, context.temp_allocator)
	for line in strings.split(text, "\n", context.temp_allocator) {
		if k, v := line_setting(line); k == "keybind" do if p, c, _, ok := bind_parse(v); ok && p == prefix && c == chord do continue
		append(&lines, line)
	}
	if action != "" {
		for len(lines) > 0 && lines[len(lines) - 1] == "" do pop(&lines)
		pre := fmt.tprintf("%s>", chord_spec(prefix)) if prefix != {} else ""
		append(&lines, fmt.tprintf("keybind = %s%s=%s", pre, chord_spec(chord), action))
	}
	return join_lines(lines[:])
}

// A chord as the config file writes it.
chord_spec :: proc(c: Chord) -> string {
	b := strings.builder_make(context.temp_allocator)
	if c.mods & MOD_CTRL != 0 do strings.write_string(&b, "ctrl+")
	if c.mods & MOD_SHIFT != 0 do strings.write_string(&b, "shift+")
	if c.mods & MOD_ALT != 0 do strings.write_string(&b, "alt+")
	if c.mods & MOD_SUPER != 0 do strings.write_string(&b, "super+")
	name := strings.to_lower(string(sdl.GetKeyName(c.key)), context.temp_allocator)
	for a in KEY_ALIASES do if a[1] == name {name = a[0]; break}
	strings.write_string(&b, name)
	return strings.to_string(b)
}

action_name :: proc(a: Action, arg: int) -> string {
	name := strings.to_lower(fmt.tprint(a), context.temp_allocator)
	return fmt.tprintf("%s:%d", name, arg) if arg != 0 else name
}

default_bind :: proc(prefix, chord: Chord) -> bool {
	for spec in DEFAULT_BINDS do if p, c, _, ok := bind_parse(spec); ok && p == prefix && c == chord do return true
	for spec in PLATFORM_BINDS do if p, c, _, ok := bind_parse(spec); ok && p == prefix && c == chord do return true
	return false
}

// Why a key cannot be bound here, or "".
chord_refusal :: proc(c: Chord) -> string {
	if c.mods & (MOD_CTRL | MOD_ALT | MOD_SUPER) == 0 && u32(c.key) < 0x40000000 do return "文字を打つキーです。Ctrl・Alt・Super のどれかと一緒に押してください"
	if is_prefix(c) do return "2 キーの割り当ての 1 つ目に使われています"
	if m, k, ok := parse_trigger(chord_spec(c)); !ok || m != c.mods || k != c.key do return "このキーは設定ファイルに書けません"
	return ""
}

// ---------- the lists ----------

settings_open :: proc(mode: Palette_Mode) {
	palette_open()
	app.palette_mode = mode
	config_reread()
}

@(private = "file")
config_reread :: proc() {
	text, _ := config_text()
	delete(app.config_text)
	app.config_text = strings.clone(text)
}

setting_items :: proc(items: ^[dynamic]Palette_Item) {
	for s, i in SETTINGS {
		v, set := config_value(app.config_text, s.key)
		if !set do v = s.def if s.def != "" else "（未設定）"
		append(items, Palette_Item{label = s.key, kind = .Setting, arg = i, right = v, help = s.help})
	}
}

key_items :: proc(items: ^[dynamic]Palette_Item) {
	add :: proc(items: ^[dynamic]Palette_Item, label: string, a: Action, arg: int) {
		keys := make([dynamic]string, context.temp_allocator)
		for b in cfg.binds do if b.action == a && b.arg == arg {
			append(&keys, chord_label(b.chord) if b.prefix == {} else fmt.tprintf("%s %s", chord_label(b.prefix), chord_label(b.chord)))
		}
		append(items, Palette_Item{label = label, kind = .Key, action = a, arg = arg, right = strings.join(keys[:], ", ", context.temp_allocator) if len(keys) > 0 else "—"})
	}
	for label, a in ACTION_LABELS do if label != "" do add(items, label, a, 0)
	add(items, "コマンドパレット", .Command_Palette, 0)
	for i in 1 ..= 9 do add(items, fmt.tprintf("%d 番目のタブへ", i), .Goto_Tab, i)
}

// From a list into the entry that was chosen, and back.
@(private = "file")
palette_enter_mode :: proc(mode: Palette_Mode) {
	delete(app.palette_back)
	app.palette_back = utf8.runes_to_string(app.palette_text[:])
	app.palette_back_sel = app.palette_sel
	clear(&app.palette_text)
	app.palette_mode = mode
}

palette_leave_mode :: proc() {
	if app.palette_mode == .Record do ime_pause(false)
	app.palette_mode = .Settings if app.palette_mode == .Value else .Keys
	clear(&app.palette_text)
	for r in app.palette_back do append(&app.palette_text, r)
	app.palette_sel = app.palette_back_sel
	app.redraw = true
}

setting_pick :: proc(i: int) {
	s := SETTINGS[i]
	v, set := config_value(app.config_text, s.key)
	if !set do v = s.def
	if s.choices == "" {
		app.setting = i
		palette_enter_mode(.Value)
		for r in v do append(&app.palette_text, r)
		return
	}
	choices := strings.split(s.choices, "|", context.temp_allocator)
	next := choices[0]
	for c, k in choices do if c == v do next = choices[(k + 1) % len(choices)]
	setting_store(s.key, next)
}

// The value typed in: checked by the parser that will read it, then written.
setting_done :: proc() {
	b := strings.builder_make(context.temp_allocator)
	for r in app.palette_text do if r >= ' ' && r != 0x7f do strings.write_rune(&b, r)
	if setting_store(SETTINGS[app.setting].key, strings.trim_space(strings.to_string(b))) do palette_leave_mode()
}

@(private = "file")
setting_store :: proc(key, value: string) -> bool {
	if value != "" {
		errs := make([dynamic]string, context.temp_allocator)
		config_apply_text(fmt.tprintf("%s = %s", key, value), &errs)
		if len(errs) > 0 {show_toast(fmt.tprintf("%s に「%s」は使えません", key, value)); return false}
	}
	text, ok := config_text() // as it is now: it may be open in an editor
	return config_store(config_set(text, key, value) if ok else "", ok, fmt.tprintf("%s = %s を保存しました", key, value) if value != "" else fmt.tprintf("%s を既定に戻しました", key))
}

@(private = "file")
config_store :: proc(text: string, readable: bool, done: string) -> bool {
	saved := readable && config_save(text)
	apply_config()
	config_reread()
	show_toast(done if saved else "設定ファイルに書き込めませんでした")
	return saved
}

key_pick :: proc(a: Action, arg: int) {
	palette_enter_mode(.Record)
	app.key_action, app.key_arg, app.key_again = a, arg, {}
	ime_pause(true)
}

record_key :: proc(e: sdl.KeyboardEvent) {
	if e.repeat || is_modifier_key(e.key) do return
	c := Chord{mods_of(e.mod), e.key}
	if c == {0, sdl.K_ESCAPE} {palette_leave_mode(); return}
	text, ok := config_text()
	if c == {0, sdl.K_BACKSPACE} {
		for b in cfg.binds do if b.action == app.key_action && b.arg == app.key_arg {
			text = config_bind(text, b.prefix, b.chord, "unbind" if default_bind(b.prefix, b.chord) else "")
		}
		config_store(text, ok, "割り当てを外しました")
		palette_leave_mode()
		return
	}
	if why := chord_refusal(c); why != "" {show_toast(why); return}
	if b, used := find_bind(c.key, e.mod); used && c != app.key_again && (b.action != app.key_action || b.arg != app.key_arg) {
		app.key_again = c
		label := ACTION_LABELS[b.action]
		show_toast(fmt.tprintf("%s は「%s」に使われています。もう一度押すと置き換えます", chord_label(c), label if label != "" else action_name(b.action, b.arg)))
		return
	}
	config_store(config_bind(text, {}, c, action_name(app.key_action, app.key_arg)), ok, fmt.tprintf("%s を割り当てました", chord_label(c)))
	palette_leave_mode()
}

// Below the list: what the selected entry is and what the keys do.
palette_footer :: proc(items: []Palette_Item) -> [2]string {
	it: Palette_Item
	if len(items) > 0 do it = items[clamp(app.palette_sel, 0, len(items) - 1)]
	switch app.palette_mode {
	case .Commands:
	case .Settings:
		if len(items) == 0 do return {}
		s := SETTINGS[it.arg]
		return {s.help, "Enter で次の候補に切り替えて保存" if s.choices != "" else "Enter で値を書き換える"}
	case .Value:
		s := SETTINGS[app.setting]
		return {s.help, fmt.tprintf("Enter で保存 · 空にすると既定（%s） · Esc で戻る", s.def if s.def != "" else "未設定")}
	case .Keys:
		return {action_name(it.action, it.arg) if len(items) > 0 else "", "Enter でキーを割り当てる・外す"}
	case .Record:
		return {"使うキーを押してください（今までの割り当ても残ります）", "Backspace: 割り当てを全部外す · Esc: 戻る"}
	}
	return {}
}
