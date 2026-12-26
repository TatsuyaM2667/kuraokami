package kuraokami

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:unicode"
import "core:unicode/utf8"
import sdl "vendor:sdl3"

// Command palette (Ctrl+Shift+P): fuzzy-search every action, tab, theme and shader.

Palette_Kind :: enum u8 {
	Action,
	Theme,
	Shader,
	Session,
	Notice,
	Setting,
	Key,
}

Palette_Item :: struct {
	label:  string,
	kind:   Palette_Kind,
	action: Action,
	arg:    int,
	name:   string,
	right:  string, // shown at the right edge
	help:   string,
}

ACTION_LABELS := [Action]string {
	.None              = "",
	.Copy              = "コピー",
	.Paste             = "貼り付け",
	.Paste_Selection   = "選択範囲(PRIMARY)を貼り付け",
	.Select_All        = "すべて選択",
	.New_Tab           = "新しいタブ",
	.Close_Pane        = "ペインを閉じる",
	.Split_Right       = "右に分割",
	.Split_Down        = "下に分割",
	.Focus_Left        = "左のペインへ",
	.Focus_Right       = "右のペインへ",
	.Focus_Up          = "上のペインへ",
	.Focus_Down        = "下のペインへ",
	.Next_Tab          = "次のタブ",
	.Prev_Tab          = "前のタブ",
	.Goto_Tab          = "",
	.Resize_Left       = "分割を左へ広げる",
	.Resize_Right      = "分割を右へ広げる",
	.Resize_Up         = "分割を上へ広げる",
	.Resize_Down       = "分割を下へ広げる",
	.Equalize_Splits   = "分割を均等にする",
	.Scroll_Page_Up    = "1 ページ上へスクロール",
	.Scroll_Page_Down  = "1 ページ下へスクロール",
	.Scroll_Top        = "いちばん上へスクロール",
	.Scroll_Bottom     = "いちばん下へスクロール",
	.Prompt_Prev       = "前のプロンプトへ",
	.Prompt_Next       = "次のプロンプトへ",
	.Font_Inc          = "文字を大きく",
	.Font_Dec          = "文字を小さく",
	.Font_Reset        = "文字の大きさを戻す",
	.Open_Config       = "設定ファイルを開く",
	.Reload_Config     = "設定を再読み込み",
	.Search            = "スクロールバックを検索",
	.Clear_Scrollback  = "スクロールバックを消去",
	.Toggle_Fullscreen = "フルスクリーン切り替え",
	.Command_Palette   = "",
	.Toggle_Agents     = "エージェント一覧の表示 / 非表示",
	.Collapse_Agents   = "エージェント一覧を折りたたむ / 広げる",
	.Agents_Tile       = "AI エージェントを 1 つのタブに並べる",
	.Toggle_Zoom       = "ペインを最大化 / 元に戻す",
	.Reopen_Tab        = "閉じたタブを元に戻す",
	.Rename_Tab        = "タブに名前を付ける",
	.Move_Tab_Left     = "タブを左へ移動",
	.Move_Tab_Right    = "タブを右へ移動",
	.Sort_Tabs         = "タブをフォルダごとに並べる",
	.Close_Other_Tabs  = "ほかのタブを閉じる（実行中は残す）",
	.Close_Tabs_Right  = "右側のタブを閉じる（実行中は残す）",
	.Hints             = "ヒント: 画面のリンク・ファイル・ハッシュを文字キーで選ぶ",
	.Hints_Open        = "ヒント: 選んで開く",
	.Copy_Mode         = "コピーモード（キーボードで選択）",
	.Select_Output     = "コマンドの出力を選択（もう一度で 1 つ前）",
	.Copy_Output       = "直前のコマンドの出力をコピー",
	.Fold_Output       = "コマンドの出力を折りたたむ / 広げる",
	.Fold_All          = "すべての出力を折りたたむ / 広げる",
	.Toggle_Float      = "浮かぶペインを開く / 隠す",
	.Group_Tab         = "このタブをグループに入れる（名前を付ける）",
	.Rename_Group      = "タブグループの名前を変える",
	.Group_Color       = "タブグループの色を変える",
	.Fold_Group        = "タブグループを折りたたむ / 広げる",
	.Ungroup           = "タブグループを解散する",
	.Move_Group_Left   = "タブグループを左へ移動",
	.Move_Group_Right  = "タブグループを右へ移動",
	.Next_Unread       = "未読の通知・入力待ちのペインへ",
	.Notifications     = "通知の一覧",
	.Agent_Worktree    = "新しい git worktree で AI エージェントを始める",
	.Detach_Window     = "ウィンドウを閉じて裏で動かし続ける",
	.Broadcast_Input   = "このタブの全ペインに同時に入力する / やめる",
	.Toggle_Recording  = "このペインの録画を始める / 保存する",
	.Toggle_Dock       = "ドック（どのタブでも見えるペイン）を出す / 隠す",
	.Settings          = "設定を検索して変える",
	.Edit_Keys         = "キー割り当てを変える",
	.Swap_Left         = "このペインを左のペインと入れ替える",
	.Swap_Right        = "このペインを右のペインと入れ替える",
	.Swap_Up           = "このペインを上のペインと入れ替える",
	.Swap_Down         = "このペインを下のペインと入れ替える",
	.Pane_To_Tab       = "このペインを新しいタブへ移す",
	.Unbind            = "",
}

palette_items :: proc() -> []Palette_Item {
	items := make([dynamic]Palette_Item, context.temp_allocator)
	#partial switch app.palette_mode {
	case .Settings: setting_items(&items); return items[:]
	case .Keys: key_items(&items); return items[:]
	}
	for a in Action {
		if ACTION_LABELS[a] == "" do continue
		append(&items, Palette_Item{label = ACTION_LABELS[a], kind = .Action, action = a, right = bind_label(a, 0)})
	}
	for tab, i in app.tabs {
		append(
			&items,
			Palette_Item {
				label = fmt.tprintf("タブ %d へ: %s", i + 1, tab_title(tab)),
				kind = .Action,
				action = .Goto_Tab,
				arg = i + 1,
				right = bind_label(.Goto_Tab, i + 1),
			},
		)
	}
	for tab, i in app.tabs do if i != app.cur && !app.dock_focus {
		append(&items, Palette_Item{label = fmt.tprintf("このペインをタブ %d へ移す: %s", i + 1, tab_title(tab)), kind = .Action, action = .Pane_To_Tab, arg = i + 1, right = bind_label(.Pane_To_Tab, i + 1)})
	}
	#reverse for n in app.notices do append(&items, Palette_Item{label = notice_label(n), kind = .Notice, arg = n.pane})
	for s, i in app.saved do append(&items, Palette_Item{label = s.label, kind = .Session, arg = i})
	for th in BUILTIN_THEMES do append(&items, Palette_Item{label = fmt.tprintf("テーマ: %s", th.name), kind = .Theme, name = th.name})
	for sh in BUILTIN_SHADERS do append(&items, Palette_Item{label = fmt.tprintf("シェーダー: %s", sh.name), kind = .Shader, name = fmt.tprintf("builtin:%s", sh.name)})
	append(&items, Palette_Item{label = "シェーダー: なし", kind = .Shader, name = ""})
	return items[:]
}

// Subsequence match, case-insensitive; also matches the English action name (e.g. "split").
palette_match :: proc(it: Palette_Item, q: []rune) -> bool {
	if len(q) == 0 do return true
	hay := it.label
	if it.kind == .Action || it.kind == .Key do hay = fmt.tprintf("%s %v", it.label, it.action)
	if it.kind == .Setting do hay = fmt.tprintf("%s %s", it.label, it.help)
	k := 0
	for r in hay {
		if k < len(q) && unicode.to_lower(r) == q[k] do k += 1
	}
	return k == len(q)
}

// It asks for a name, there is no list.
palette_asks :: proc() -> bool {return app.renaming != nil || app.naming_worktree || app.grouping != .None}

palette_filtered :: proc() -> []Palette_Item {
	if palette_asks() || app.palette_mode == .Value || app.palette_mode == .Record do return nil
	out := make([dynamic]Palette_Item, context.temp_allocator)
	for it in palette_items() do if palette_match(it, app.palette_text[:]) do append(&out, it)
	return out[:]
}

bind_label :: proc(a: Action, arg: int) -> string {
	for b in cfg.binds do if b.action == a && b.arg == arg {
		if b.prefix == {} do return chord_label(b.chord)
		return fmt.tprintf("%s %s", chord_label(b.prefix), chord_label(b.chord))
	}
	return ""
}

palette_open :: proc() {
	sessions_scan()
	app.renaming, app.naming_worktree, app.grouping, app.palette_mode = nil, false, .None, .Commands
	app.palette_on = true
	clear(&app.palette_text)
	app.palette_sel = 0
	app.palette_time = app.now
	app.redraw = true
}

refresh_term_colors :: proc() {
	for tab in all_tabs() do for_leaves(tab.root, proc(n: ^Node, _: rawptr) {
			t := n.term
			sync.mutex_lock(&t.mu)
			before := color_scheme_report(t)
			palette_reset(t)
			t.dirty = true
			report := color_scheme_report(t)
			tell := t.color_notify && report != before // mode 2031
			sync.mutex_unlock(&t.mu)
			if tell do pty_write(t, transmute([]u8)report)
		}, nil)
	app.redraw = true
}

palette_run :: proc(it: Palette_Item) {
	#partial switch it.kind { // these lists stay open
	case .Setting: setting_pick(it.arg); app.redraw = true; return
	case .Key: key_pick(it.action, it.arg); app.redraw = true; return
	}
	app.palette_on = false
	app.redraw = true
	#partial switch it.kind {
	case .Action:
		run_action(Keybind{action = it.action, arg = it.arg})
	case .Theme:
		// Applies until the config file is reloaded (write `theme = ...` there to keep it).
		errs := make([dynamic]string, context.temp_allocator)
		config_apply_text(fmt.tprintf("theme = %s", it.name), &errs)
		refresh_term_colors()
		show_toast(
			fmt.tprintf(
				"テーマ %s を適用しました(残すには設定に theme = %s)",
				it.name,
				it.name,
			),
		)
	case .Session:
		session_open(it.arg)
	case .Notice:
		if n, tab := find_pane(it.arg); n != nil do focus_pane(tab, n)
		else do show_toast("このペインはもう閉じています")
	case .Shader:
		cfg.custom_shader = strings.clone(it.name)
		if e := post_shader_load(cfg.custom_shader); e != "" do show_toast(e)
	}
}

palette_key :: proc(e: sdl.KeyboardEvent) {
	if app.palette_mode == .Record {record_key(e); app.redraw = true; return}
	if app.palette_mode == .Value && (e.key == sdl.K_RETURN || e.key == sdl.K_KP_ENTER) {setting_done(); app.redraw = true; return}
	if app.palette_mode == .Value && e.key == sdl.K_ESCAPE {palette_leave_mode(); return}
	items := palette_filtered()
	if app.renaming != nil && (e.key == sdl.K_RETURN || e.key == sdl.K_KP_ENTER) {rename_done(); app.redraw = true; return}
	if app.grouping != .None && (e.key == sdl.K_RETURN || e.key == sdl.K_KP_ENTER) {
		group_asked(utf8.runes_to_string(app.palette_text[:], context.temp_allocator))
		app.redraw = true
		return
	}
	if app.naming_worktree && (e.key == sdl.K_RETURN || e.key == sdl.K_KP_ENTER) {
		app.palette_on, app.naming_worktree = false, false
		if _, err := worktree_open(utf8.runes_to_string(app.palette_text[:], context.temp_allocator)); err != "" do show_toast(err)
		app.redraw = true
		return
	}
	switch e.key {
	case sdl.K_ESCAPE:
		app.palette_on = false
	case sdl.K_RETURN, sdl.K_KP_ENTER:
		if len(items) > 0 do palette_run(items[clamp(app.palette_sel, 0, len(items) - 1)])
	case sdl.K_UP:
		app.palette_sel = max(0, app.palette_sel - 1)
	case sdl.K_DOWN, sdl.K_TAB:
		app.palette_sel = min(max(0, len(items) - 1), app.palette_sel + 1)
	case sdl.K_BACKSPACE:
		if len(app.palette_text) > 0 do pop(&app.palette_text)
		app.palette_sel = 0
	case sdl.K_V:
		if e.mod & sdl.KMOD_CTRL == {} do break
		if p := sdl.GetClipboardText(); p != nil {
			palette_text_input(string(cstring(p)))
			sdl.free(p)
		}
	}
	app.redraw = true
}

palette_text_input :: proc(text: string) {
	if app.palette_mode == .Record do return
	as_typed := palette_asks() || app.palette_mode == .Value
	for r in text do if r >= ' ' do append(&app.palette_text, r if as_typed else unicode.to_lower(r))
	app.palette_sel = 0
	app.redraw = true
}

palette_draw :: proc(w, h: int) {
	items := palette_filtered()
	cw, ch := fonts.cell_w, fonts.cell_h
	cols := min(72, w / cw - 4)
	if cols < 10 do return
	bw := f32(cols * cw)
	x := (f32(w) - bw) / 2
	slide :=
		f32(0) if !cfg.animation else (1 - ease_out((app.now - app.palette_time) / 0.18)) * f32(ch)
	y := f32(h) * 0.14 - slide
	shown := min(len(items), 12)
	box_bg := mix(cfg.bg, cfg.fg, 0.08)
	footer := palette_footer(items)
	entry := app.palette_mode == .Value || app.palette_mode == .Record // one thing to enter, no list
	lines := 0 if entry else max(shown, 1)
	bottom := y + f32((lines + 1) * ch) + 16
	if footer[1] != "" do bottom += f32(3 * ch) + 8
	quad(&ren.ov, x - 8, y - 8, x + bw + 8, bottom, rgba(box_bg, 245))
	app.palette_box = {int(x) - 8, int(y) + ch + 8, int(bw) + 16, lines * ch}
	query := utf8.runes_to_string(app.palette_text[:], context.temp_allocator)
	draw_text(
		&ren.ov,
		x,
		y,
		truncate_cells(fmt.tprintf("%s %s%s▏", palette_prompt(), query, app.preedit), cols),
		cfg.fg,
		box_bg,
	)
	y += f32(ch) + 8
	// Keep the selection visible when it is beyond the first page.
	first := max(0, app.palette_sel - shown + 1)
	app.palette_first = first
	for i in first ..< min(len(items), first + shown) {
		it := items[i]
		sel := i == app.palette_sel
		bg := cfg.selection_bg if sel else box_bg
		fg := cfg.selection_fg if sel && cfg.selection_fg != NO_COLOR else cfg.fg
		keys := truncate_cells(it.right, cols / 2)
		label := truncate_cells(fmt.tprintf(" %s", it.label), cols - text_cells(keys) - 2)
		quad(&ren.ov, x, y, x + bw, y + f32(ch), rgba(bg))
		draw_text(&ren.ov, x, y, label, fg, bg)
		if keys != "" do draw_text(&ren.ov, x + bw - f32((text_cells(keys) + 1) * cw), y, keys, mix(fg, bg, 0.4), bg)
		y += f32(ch)
	}
	if len(items) == 0 && !entry {
		hint := " 該当なし"
		switch {
		case app.renaming != nil: hint = " Enter で決定（空なら自動の名前に戻る）"
		case app.naming_worktree: hint = " Enter で worktree とブランチを作り、エージェントを始める"
		case app.grouping == .Join: hint = " Enter で決定（同じ名前のグループがあればそこへ、空ならグループから出す）"
		case app.grouping == .Rename: hint = " Enter で決定"
		}
		draw_text(&ren.ov, x, y, truncate_cells(hint, cols), mix(cfg.fg, box_bg, 0.4), box_bg)
	}
	if footer[1] == "" do return
	y = f32(app.palette_box.y + app.palette_box.h + 8)
	quad(&ren.ov, x, y - 4, x + bw, y - 3, rgba(mix(cfg.fg, box_bg, 0.8)))
	// The help takes up to two lines, what the keys do is the third.
	rest := footer[0]
	for _ in 0 ..< 2 {
		n, w := 0, 0
		for r in rest {
			if w + rune_width(r) > cols - 2 do break
			w += rune_width(r)
			n += utf8.rune_size(r)
		}
		draw_text(&ren.ov, x + f32(cw), y, rest[:n], mix(cfg.fg, box_bg, 0.15), box_bg)
		rest = rest[n:]
		y += f32(ch)
	}
	draw_text(&ren.ov, x + f32(cw), y, truncate_cells(footer[1], cols - 2), mix(cfg.fg, box_bg, 0.45), box_bg)
}

palette_prompt :: proc() -> string {
	if app.renaming != nil do return "タブの名前:"
	if app.naming_worktree do return "新しいブランチの名前:"
	if app.grouping != .None do return "グループの名前:"
	switch app.palette_mode {
	case .Commands:
	case .Settings: return "設定:"
	case .Value: return fmt.tprintf("%s =", SETTINGS[app.setting].key)
	case .Keys: return "キー割り当て:"
	case .Record:
		label := ACTION_LABELS[app.key_action]
		return fmt.tprintf("「%s」のキー:", label if label != "" else action_name(app.key_action, app.key_arg))
	}
	return "❯"
}

// A press on a row of the list runs it. False: outside the list.
palette_click :: proc(px, py: int) -> bool {
	b := app.palette_box
	if px < b.x || px >= b.x + b.w || py < b.y || py >= b.y + b.h do return false
	items := palette_filtered()
	i := app.palette_first + (py - b.y) / fonts.cell_h
	if i < len(items) {
		app.palette_sel = i
		palette_run(items[i])
	}
	app.redraw = true
	return true
}
