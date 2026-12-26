# キーバインドとアクション

> [!LEARN]
> - 既定のキー割り当て一覧
> - キーを割り当て直す書式（トリガー・アクション・引数）
> - kuraokami が受け取るキーと、プログラムに届くキーの境界

## 既定の割り当て

### コピー・貼り付け・選択

| キー | アクション | 動作 |
|---|---|---|
| `Ctrl+Shift+C` | `copy` | 選択範囲をコピー |
| `Ctrl+Shift+V` | `paste` | 貼り付け |
| `Shift+Insert` | `paste_selection` | PRIMARY 選択（マウスで選んだもの）を貼り付け |
| `Ctrl+Shift+A` | `select_all` | スクロールバックを含めてすべて選択 |
| `Ctrl+Shift+Space` | `hints` | 画面のリンク・ファイル・ハッシュに文字を振り、押したものをコピー |
| `Ctrl+Shift+L` | `hints_open` | 同じく、押したものを開く（ファイルはエディタで、その行を開く） |
| `Ctrl+Shift+X` | `copy_mode` | キーボードだけで移動・選択・コピー |
| `Ctrl+Shift+S` | `select_output` | 見えているコマンドの出力を選択。もう一度押すと 1 つ前 |
| `Ctrl+Shift+Alt+C` | `copy_output` | 直前のコマンドの出力をコピー |
| `Ctrl+Shift+H` | `fold_output` | 見えているコマンドの出力を折りたたむ / 開く |
| `Ctrl+Shift+Alt+H` | `fold_all` | 終わったコマンドの出力をすべて折りたたむ / 開く |

### タブとペイン

| キー | アクション | 動作 |
|---|---|---|
| `Ctrl+Shift+T` | `new_tab` | 新しいタブ（今のディレクトリで） |
| `Ctrl+Shift+W` | `close_pane` | ペインを閉じる（最後のペインならタブを閉じる） |
| `Ctrl+Shift+Y` | `reopen_tab` | 閉じたタブを元に戻す（なければ前回のウィンドウを復元） |
| `Ctrl+Shift+E` | `split_right` | 右に分割 |
| `Ctrl+Shift+O` | `split_down` | 下に分割 |
| `Ctrl+Alt+←/→/↑/↓` | `focus_left` など | 隣のペインへ |
| `Ctrl+Shift+Alt+←/→/↑/↓` | `resize_left` など | 分割の境界を動かす |
| `Ctrl+Shift+Alt+=` | `equalize_splits` | 分割を均等に |
| `Ctrl+Tab` / `Ctrl+PageDown` / `Ctrl+Shift+→` | `next_tab` | 次のタブ |
| `Ctrl+Shift+Tab` / `Ctrl+PageUp` / `Ctrl+Shift+←` | `prev_tab` | 前のタブ |
| `Alt+1`〜`9` / `Ctrl+Shift+1`〜`9` | `goto_tab:N` | N 番目のタブ |
| `Ctrl+Shift+I` | `toggle_float` | 浮かぶペインを開く / 隠す |
| — | `group_tab` | 今のタブをグループに入れる |

### スクロールと検索

| キー | アクション | 動作 |
|---|---|---|
| `Shift+PageUp` / `Ctrl+Shift+PageUp` | `scroll_page_up` | 1 ページ上へ |
| `Shift+PageDown` / `Ctrl+Shift+PageDown` | `scroll_page_down` | 1 ページ下へ |
| `Ctrl+Shift+Home` | `scroll_top` | いちばん上へ |
| `Ctrl+Shift+End` | `scroll_bottom` | いちばん下へ |
| `Ctrl+Shift+↑` | `prompt_prev` | 前のプロンプトへ（シェル統合が必要） |
| `Ctrl+Shift+↓` | `prompt_next` | 次のプロンプトへ |
| `Ctrl+Shift+F` | `search` | スクロールバックを検索 |
| `Ctrl+Shift+K` | `clear_scrollback` | スクロールバックを消去 |

### 表示とその他

| キー | アクション | 動作 |
|---|---|---|
| `Ctrl+=` / `Ctrl+Shift+=` | `font_inc` | 文字を大きく |
| `Ctrl+-` / `Ctrl+Shift+-` | `font_dec` | 文字を小さく |
| `Ctrl+0` | `font_reset` | 元の大きさ |
| `Ctrl+Shift+P` | `command_palette` | コマンドパレット |
| `Ctrl+Shift+G` | `toggle_agents` | AI エージェントのサイドバー |
| `Ctrl+Shift+J` | `agents_tile` | 全タブの AI エージェントを 1 つのタブに並べる |
| `Ctrl+Shift+Z` | `toggle_zoom` | フォーカス中のペインを最大化 / 戻す（tmux の zoom） |
| — | `collapse_agents` | サイドバーをアイコンだけに折りたたむ / 広げる |
| `Ctrl+Shift+N` | `next_unread` | 入力待ちのエージェント、次に未読の通知があるペインへ |
| — | `notifications` | 通知の一覧（パレットに出る） |
| — | `agent_worktree` | 新しい git worktree で AI エージェントを始める |
| — | `detach_window` | ウィンドウを閉じて、中のプログラムは動かし続ける |
| — | `broadcast_input` | 今のタブで見えている全ペインに同時に入力する / やめる |
| — | `toggle_recording` | ペインの録画を始める / 保存する |
| — | `toggle_dock` | ドック（どのタブでも見えるペイン）を出す / 隠す |
| — | `settings` | 設定を検索して変える |
| — | `edit_keys` | キー割り当てを画面で変える |
| `Ctrl+Shift+,` | `open_config` | 設定ファイルを開く |
| `Ctrl+Shift+R` | `reload_config` | 設定を読み直す |
| `F11` | `toggle_fullscreen` | フルスクリーン |

macOS では、これに加えて `Cmd+C` `Cmd+V` `Cmd+T` `Cmd+W` `Cmd+D`（右に分割）`Cmd+Shift+D`（下に分割）`Cmd+F` `Cmd+=` `Cmd+-` `Cmd+0` `Cmd+,` `Cmd+K` が使えます。

### マウス

| 操作 | 動作 |
|---|---|
| ドラッグ | 選択（`copy-on-select` なら PRIMARY にもコピー） |
| `Alt` + ドラッグ | 四角い範囲を選択 |
| ダブルクリック / トリプルクリック | 単語 / 行を選択 |
| 中クリック | PRIMARY 選択を貼り付け |
| `Ctrl` + クリック | リンク（OSC 8・URL）を開く。`src/main.odin:12:5` のようなファイル名はエディタで開く。リンクは`http(s)` `mailto` `file` など安全なスキームだけ |
| `Ctrl` + ホバー | リンクの**本当の行き先**を画面下に表示（OSC 8 は見た目の文字と行き先を別にできるため） |
| ホイール | スクロール（全画面アプリでは矢印キーとして送る） |
| `Shift` + ドラッグ | マウスを使うアプリ（vim など）の中でも選択する |
| 右端のスクロールバー | クリック・ドラッグで移動 |
| 余白の印（コマンドの成否） | クリックでそのコマンドの出力を選択。`Ctrl` + クリックで折りたたむ / 開く |
| プロンプト上をクリック | カーソルをそこへ移動（`cursor-click-to-move`） |

## 割り当てを変える

いちばん簡単なのは、コマンドパレット（`Ctrl+Shift+P`）の「キー割り当てを変える」です。

1. アクションの名前で検索し、Enter を押す（クリックでも可）
2. 使いたいキーを押す。ほかで使われているキーは知らせるので、置き換えてよければもう一度押す
3. 割り当てを外すときは、キーの代わりに Backspace を押す

結果は設定ファイルの `keybind` の行になります。2 キーの割り当て（`ctrl+a>c`）は、下の書式で直接書いてください。

```ini title="~/.config/kuraokami/config"
# 追加・上書き
keybind = ctrl+t=new_tab
keybind = alt+enter=toggle_fullscreen
# 既定を外す（Ctrl+Shift+E がアプリに届く）
keybind = ctrl+shift+e=unbind
# 引数付き
keybind = ctrl+1=goto_tab:1
```

### トリガーの書式

`修飾キー+修飾キー+キー`。大文字小文字は区別しません。

| 修飾キー | 別名 |
|---|---|
| `ctrl` | `control` |
| `shift` | — |
| `alt` | `opt` `option` |
| `super` | `cmd` `win` `logo` |

キーの名前は SDL のキー名（`a` `F5` `Return` `Escape` `Tab` `Space` `Left` `PageUp` `Home` `Delete` …）に加えて、次の別名が使えます。

| 別名 | キー | 別名 | キー |
|---|---|---|---|
| `enter` | Return | `esc` | Escape |
| `equal` / `plus` | `=` | `minus` | `-` |
| `comma` | `,` | `period` | `.` |
| `slash` | `/` | `backslash` | `\` |
| `semicolon` | `;` | `apostrophe` | `'` |
| `grave` | `` ` `` | `pgup` / `pgdn` | PageUp / PageDown |

> [!NOTE]
> キーは**キーの位置ではなく、今のキーボード配列でそのキーが Shift なしで出す文字**で判定します（SDL の `unmodified` キーコード）。たとえば `ctrl+shift+equal` は「`=` を Shift なしで出すキー」と `Ctrl`・`Shift` の組み合わせです。US 配列では `=` キーですが、JIS 配列では `=` は `Shift+-` で出す文字なので、このトリガーには一致するキーがありません。JIS 配列で文字の拡大を `Ctrl+;`（`+` の刻印のキー）にしたいなら `keybind = ctrl+semicolon=font_inc` を足してください。トリガーには **Shift を押したときの文字（`+` `!` など）ではなく、押さないときの文字**を書いてください。ロシア語などラテン文字以外の配列では、文字キーは US 配列の位置のラテン文字として扱われます（`latin_letters`）。

### 2 段階のキー（tmux 風）

`>` でつなぐと、続けて押す 2 つのキーになります。

```ini title="~/.config/kuraokami/config"
keybind = ctrl+a>c=new_tab
keybind = ctrl+a>v=split_right
# tmux の %
keybind = ctrl+a>shift+5=split_right
keybind = ctrl+a>b=broadcast_input
```

- 1 つ目を押すと、次に押せるキーの一覧が下に出ます。`Esc` でやめます
- 1 つ目を**続けて 2 回**押すと、そのキーがアプリに届きます（`Ctrl+A` `Ctrl+A` で行頭へ、など）
- 1 つ目にしたキーは、単独の割り当てがあってもそちらは働きません
- 待っている間は IME が止まるので、日本語入力がオンでも効きます

### アクション一覧

| アクション | 説明 |
|---|---|
| `copy` `paste` `paste_selection` `select_all` | クリップボード |
| `hints` `hints_open` `copy_mode` `select_output` `copy_output` | キーボードで選ぶ・コピーする |
| `new_tab` `close_pane` `split_right` `split_down` | タブ・ペイン |
| `focus_left` `focus_right` `focus_up` `focus_down` | ペインの移動 |
| `swap_left` `swap_right` `swap_up` `swap_down` | 隣のペインと場所を入れ替える（既定のキーはない） |
| `pane_to_tab` `pane_to_tab:N` | ペインを新しいタブへ / N 番目のタブへ移す（既定のキーはない） |
| `resize_left` `resize_right` `resize_up` `resize_down` `equalize_splits` | 分割の大きさ |
| `next_tab` `prev_tab` `goto_tab:N` | タブの移動 |
| `reopen_tab` `rename_tab` `move_tab_left` `move_tab_right` `sort_tabs` `close_other_tabs` `close_tabs_right` | タブの整理 |
| `scroll_page_up` `scroll_page_down` `scroll_top` `scroll_bottom` | スクロール |
| `prompt_prev` `prompt_next` | プロンプトへジャンプ |
| `font_inc` `font_dec` `font_reset` | 文字の大きさ |
| `open_config` `reload_config` | 設定 |
| `search` `clear_scrollback` | スクロールバック |
| `toggle_fullscreen` `command_palette` `toggle_agents` `collapse_agents` | 表示 |
| `agents_tile` `toggle_zoom` `next_unread` `notifications` `agent_worktree` | エージェントを並べる・最大化・通知・worktree |
| `detach_window` | ウィンドウを閉じて動かし続ける |
| `broadcast_input` `toggle_recording` | 同時入力・録画 |
| `group_tab` `rename_group` `group_color` `fold_group` `ungroup` `move_group_left` `move_group_right` | タブグループ（既定のキーはない） |
| `fold_output` `fold_all` | コマンドの出力の折りたたみ |
| `toggle_float` | 浮かぶペイン |
| `toggle_dock` | ドック |
| `settings` `edit_keys` | 設定とキー割り当ての画面 |
| `unbind` | 既定の割り当てを外す |

コマンドパレット（`Ctrl+Shift+P`）では、英語のアクション名でも検索できます（`split` で分割系が出る）。

## 詳解: 割り当ての照合の仕組み

### 照合は「キーコード」と「修飾の集合」の完全一致

キーを押すと、`find_bind` は割り当ての一覧を先頭から順に調べ、次の 2 つが**両方とも完全に一致**するものを探します。

| 比べるもの | 内容 |
|---|---|
| キーコード | SDL のキーコード（配列に依存する「そのキーの記号」）。Shift を押していても、文字キーは小文字のコードになる |
| 修飾の集合 | Ctrl、Shift、Alt、Super の 4 ビット。**集合として等しい**ときだけ一致 |

- `ctrl+shift+t` の割り当ては、`Ctrl+T` にも `Ctrl+Alt+Shift+T` にも一致しません（部分集合では一致しない）
- Caps Lock と Num Lock は修飾に数えません。Caps Lock を入れていても割り当ては同じように効きます
- 左右の修飾キー（左 Ctrl と右 Ctrl）は区別しません

一覧の長さを n とすると、照合は O(n) です。既定の割り当ては約 60 個で、キーを押すたびに 1 回調べるだけなので、表（ハッシュ）にする必要はありません。

### キーコードと配列

キーコードは**配列に依存**します。たとえば AZERTY 配列では、QWERTY の `Q` の位置にあるキーのキーコードは `a` です。そのため `ctrl+shift+a` の割り当ては、**キーに `A` と書いてあるキー**で動きます（物理的な位置ではない）。

kuraokami は SDL に `SDL_HINT_KEYCODE_OPTIONS = "unmodified,latin_letters"` を指定しています。`unmodified` は「Shift などの修飾でキーコードを変えない」、`latin_letters` は「ロシア語やギリシャ語のようなラテン文字以外の配列でも、文字キーはラテン文字のキーコードにする」という意味です。そのため、ロシア語配列のままでも `ctrl+shift+c` でコピーできます。

記号のキーは配列の差が大きいので注意が必要です。JIS 配列で `=` のような「Shift を押して出す記号」をトリガーにすると、一致するキーがありません。具体的な対処は、上の「トリガーの書式」の注記を参照してください。

### 書き込みの規則

`keybind = トリガー=アクション` は、**最後の `=`** でトリガーとアクションを分けます。そのため、`=` キーを含むトリガーも書けます。

```ini
keybind = ctrl+==font_inc     # トリガー "ctrl+="、アクション "font_inc"
```

同じトリガー（同じキーコードと修飾の集合）の割り当てがすでにあれば、それを**消してから**追加します。`unbind` は「消すだけで追加しない」操作です。したがって、設定ファイルの中で同じトリガーを何度書いても、最後の 1 つだけが残ります。

### 照合の順序の中での位置

キーが押されてからの処理の順序（[キーボード・IME](#/input) の「キーからバイト列へ」）の中で、割り当ての照合は 3 番目です。

1. IME で変換中なら、照合しない（変換中の `Ctrl+Shift+…` は IME のもの）
2. 検索バーやパレットが開いていれば、そちらの操作が優先
3. **割り当てに一致すれば、アクションを実行してアプリには送らない**
4. 一致しなければ、Kitty プロトコル → xterm 方式の順でバイト列にする

3 が 4 より前にあるため、Kitty キーボードプロトコルを使うアプリ（すべてのキーを受け取りたいアプリ）でも、kuraokami の割り当ては**常に優先**されます。アプリに届けたいキーは `unbind` で外す必要があります。

## kuraokami が受け取るキー、アプリに届くキー

キーを押すと、kuraokami はまず割り当てを調べ、**一致すればアクションを実行して、アプリには送りません**。一致しなければ、キーをバイト列に変換して PTY に書き込みます。

既定の割り当ては、なるべく**アプリと衝突しない**組み合わせ（`Ctrl+Shift+…`、`Ctrl+Alt+…`）を選んでいます。ターミナルの世界では `Ctrl+C`（中断）や `Ctrl+W`（単語削除）がアプリにとって重要なので、それらは奪いません。

> [!PITFALL]
> `Alt+1`〜`9` はタブ移動に使われるので、`Alt+数字` を使うアプリ（irssi、weechat など）では届きません。必要なら外してください。
>
> ```ini
> keybind = alt+1=unbind
> ```

キーがどんなバイト列になるか（レガシーの xterm 方式と Kitty キーボードプロトコル）は、[キーボード・IME](#/input) で詳しく解説します。
