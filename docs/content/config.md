# 設定リファレンス

> [!LEARN]
> - 設定ファイルの文法の正確な定義
> - すべての設定項目（既定値・取り得る値・範囲・反映のタイミング）

## 文法

```ini title="~/.config/kuraokami/config"
# コメント（行頭の # から行末まで）
font-size = 14  # 値の後ろにも書ける
key = value
# 前後の空白は無視される
key=value
# 値に = を含んでもよい（最初の = でキーと値を分ける）
palette = 1=#ff0000
# 同じキーを何度も書けるものもある
keybind = ctrl+shift+t=new_tab
```

> [!NOTE]
> 値の後ろのコメントは、`#` の**両側に空白**が必要です。`background = #ff0000` のような色と区別するためです。正規表現を書く `trigger` の行だけは、値の後ろにコメントを書けません。

- 1 行に 1 項目。空行は無視
- **後に書いたものが勝ち**（`theme` の後に色を書けば、テーマの色を上書き）
- 真偽値: `true` `yes` `on` `1` が真、それ以外はすべて偽
- 色: `#rrggbb`、`rrggbb`（# なし）、`rgb:r/g/b`（各 1〜4 桁の 16 進数）
- 不正な値の行は無視され、トーストで知らされる。**他の行は適用される**
- パスの先頭の `~` はホームディレクトリに展開される

## フォント

| キー | 既定値 | 説明 |
|---|---|---|
| `font-family` | `JetBrains Mono, JetBrainsMono Nerd Font Mono, JetBrainsMono Nerd Font, monospace` | カンマ区切り。インストールされている最初のもの |
| `font-size` | `12` | ポイント。4〜200 |
| `font-ligatures` | `true` | 合字（`->` `!=` など） |
| `ui-font` | `Noto Sans CJK JP, Noto Sans, Inter, Cantarell, DejaVu Sans, sans-serif` | タブバーなど UI 用のプロポーショナルフォント |
| `ui-font-scale` | `0.9` | UI フォントの大きさ（端末フォント比）。0.5〜2 |

## 色とテーマ

| キー | 既定値 | 説明 |
|---|---|---|
| `theme` | — | 組み込み: `kuraokami` `tokyonight` `catppuccin-mocha` `dracula` `gruvbox-dark` `nord` `solarized-dark` `catppuccin-latte` `solarized-light`。`light:名前,dark:名前` で、OS の明暗に合わせて自動で切り替え。または `~/.config/kuraokami/themes/<名前>` |
| `foreground` | `#cdd6f4` | 文字色 |
| `background` | `#060913` | 背景色 |
| `cursor-color` | `#cdd6f4` | カーソル |
| `selection-background` | `#89b4fa` | 選択範囲の背景 |
| `selection-foreground` | `#060913` | 選択範囲の文字。テーマが指定しなければ文字色のまま |
| `palette` | Catppuccin 系 | `N=#rrggbb`（N は 0〜15）。複数行で書く |
| `background-opacity` | `0.7` | 背景の不透明度。0〜1 |
| `background-opacity-cells` | `true` | 色付きのセル背景も透かす |
| `background-image` | — | 背景に敷く画像のパス（PNG、JPEG など） |
| `background-image-opacity` | `0.35` | 背景画像の濃さ。0〜1 |
| `background-image-fit` | `cover` | `cover`（全体を覆う）/ `contain`（全体を収める）/ `stretch`（引き伸ばす） |
| `background-blur` | `false` | 透けている背景をぼかす。Linux だけの項目で、Wayland のコンポジタが対応している場合だけ働く（下の注記） |

> [!NOTE]
> ぼかしはコンポジタの仕事です。`ext-background-effect-v1` か KWin の `org_kde_kwin_blur` に対応したコンポジタで働き、対応していなければ何も起きません。対応は `wayland-info | grep -i -e background_effect -e kwin_blur` で確かめられます。

## ウィンドウとカーソル

| キー | 既定値 | 説明 |
|---|---|---|
| `window-padding` | `24` | 余白（ピクセル）。0〜200 |
| `window-columns` | — | 起動時のウィンドウの幅（文字数）。1〜1000。未指定なら 960×600 ポイント |
| `window-rows` | — | 起動時のウィンドウの高さ（行数）。1〜500。タブバーと余白の分は自動で足される。**起動時のみ**（タイル型 WM では WM の配置が優先） |
| `tab-bar` | `always` | `always` / `auto`（2 枚以上で表示）/ `never` |
| `cursor-style` | `bar` | `block` / `underline` / `bar` |
| `cursor-blink` | `true` | 点滅（30 秒操作がなければ止まる） |
| `cursor-click-to-move` | `true` | プロンプト上をクリックでカーソル移動 |
| `scrollbar` | `true` | 動かしている間だけ出るスクロールバー |
| `command-marks` | `true` | 左の余白に、コマンドの成功・失敗の印を出す |
| `sticky-command` | `true` | 遡っている間、見えている出力のコマンドを上に固定 |
| `keep-running` | `false` | ウィンドウを閉じたとき: `false`（終わる）/ `busy`（何か実行中なら裏で続ける）/ `true`（常に続ける） |
| `editor` | — | ファイル名を開くエディタ。`{file}` `{line}` `{col}` が使える。未指定なら `$VISUAL`、`$EDITOR`、見つかったものの順 |
| `renderer` | `auto` | `auto`（OpenGL 3.3、失敗したら ES 3.0）/ `gles`（最初から ES 3.0）。**再起動が必要** |

## アニメーション

| キー | 既定値 | 説明 |
|---|---|---|
| `animation` | `true` | すべてのアニメーションの総スイッチ |
| `cursor-trail` | `true` | カーソルの移動アニメーションと残像 |
| `smooth-scroll` | `true` | なめらかスクロール |
| `visual-bell` | `true` | ベルで画面を光らせる |
| `custom-shader` | — | `builtin:crt` / `builtin:aurora` / `builtin:cursor-glow` / `builtin:signals` / GLSL ファイルのパス |
| `custom-shader-animation` | `true` | シェーダーの `iTime` を進め、フォーカス中は毎フレーム描く |
| `inactive-pane-dim` | `0` | フォーカスのないペインを背景色に近づけて暗くする。`0`（しない）〜 `0.9`。同時入力の間は暗くしない |
| `ambiguous-width` | `narrow` | `○` `※` `→` などの曖昧幅の文字を、1 マス（`narrow`）で表示するか 2 マス（`wide`）で表示するか。すでに画面にある文字の幅は変わらない（[Unicode と文字幅](#/unicode)） |
| `preedit-foreground` | `none` | IME で変換中の文字の色。`none` なら文字色のまま |
| `preedit-background` | `none` | IME で変換中の文字の背景。`none` なら背景色を少し文字色に寄せた色 |
| `preedit-underline` | `single` | IME で変換中の文字の下線: `none` / `single` / `double` / `curly` / `dotted` / `dashed` |
| `dock-position` | `bottom` | [ドック](#/everyday)を出す場所: `bottom` / `top` / `left` / `right` |
| `dock-size` | `0.3` | ドックの大きさ。ウィンドウに対する割合で 0.1〜0.8 |
| `dock-command` | — | ドックで動かすコマンド。未指定ならシェル |
| `season-effect` | `auto` | 季節の ASCII アニメーション。`off` / `auto` / `snow` / `christmas` / `sakura` / `fireflies` / `momiji` |
| `season-effect-seconds` | `30` | 季節のアニメーションの長さ（秒）。`0` で止めない |

## シェルと起動

| キー | 既定値 | 説明 |
|---|---|---|
| `command`（別名 `shell`） | — | 起動するシェル。空白で引数を区切る。未指定なら `$SHELL`（`/bin/sh` なら zsh を優先） |
| `working-directory` | `home` | 最初のタブの場所: `home` / `inherit`（kuraokami を起動した場所）/ パス。`--working-directory` が優先 |
| `shell-integration` | `true` | シェル統合を注入（OSC 7 / 133） |
| `shell-preset` | `true` | zsh / bash の便利設定一式 |
| `startup-fetch` | `true` | 最初のタブで fastfetch を表示。`startup-fetch` と `fetch-*` は Windows 版にはない |
| `fetch-command` | `fastfetch` | 表示に使うコマンド（引数も可） |
| `fetch-logo` | — | [fastfetch とロゴ](#/fastfetch) 参照 |
| `fetch-logo-size` | `30x14` | 画像ロゴの大きさ（セル）。幅 4〜200、高さ 2〜100 |
| `fetch-logo-animate-seconds` | `30` | 動くロゴの再生秒数。`0` で無限 |
| `restore-session` | `false` | 前回のタブ・分割・ディレクトリを起動時に自動で復元（`false` でも保存はされ、`Ctrl+Shift+Y` で戻せる） |
| `save-scrollback` | `false` | セッションに画面の内容（各ペインの新しい方から 1 万行）も保存し、復元したペインに表示する。**表示されたパスワードやキーもファイルに残る**（[閉じたタブとセッションの復元](#/everyday)） |
| `follow-container` | `false` | コンテナの中のペインから分割やタブを開くと、同じコンテナに入る（[シェル統合](#/shell)が必要） |
| `event-command` | — | フォルダの移動とペインの終了のたびに動かすコマンド（[日常の使い方](#/everyday)） |

## スクロールとクリップボード

| キー | 既定値 | 説明 |
|---|---|---|
| `scrollback-limit` | `10000` | スクロールバックの行数。0〜1000000 |
| `copy-on-select` | `true` | 選択したら PRIMARY 選択（中クリック貼り付け）にコピー |
| `clipboard-write` | `allow` | プログラムからの OSC 52 によるクリップボード書き込みを許す。読み取り（`OSC 52 ; ?`）は常に拒否 |
| `clipboard-paste-protection` | `true` | 改行を含む貼り付けを、アプリが括弧付き貼り付け（mode 2004）を有効にしていないときに確認する。制御文字は常に取り除く |

## 通知とクイックターミナル

| キー | 既定値 | 説明 |
|---|---|---|
| `notify-on-command-finish-after` | `10` | この秒数以上かかったコマンドの終了を通知（ウィンドウを見ていないとき）。`0` で無効 |
| `quick-terminal-autohide` | `true` | クイックターミナルがフォーカスを失ったら隠す |

## AI エージェント

| キー | 既定値 | 説明 |
|---|---|---|
| `agent-commands` | `claude, opencode, agy, antigravity, codex, gemini, aider, cursor-agent, goose, amp, crush, qwen, kimi` | エージェントとみなすコマンド名 |
| `agent-sidebar` | `auto` | `auto`（エージェントがいるときだけ）/ `always` / `collapsed`（アイコンだけに折りたたんだ状態で始める）/ `never` |
| `agent-notify` | `true` | 見ていないエージェントが入力待ち・応答完了になったら通知 |
| `agent-worktree-command` | — | worktree で始めるエージェントのコマンド。未指定なら `agent-commands` のうち最初に見つかったもの |
| `agent-splash` | `true` | Claude Code・Codex・opencode・Antigravity 起動時のアニメーション |
| `agent-splash-name` | （空 = `$USER`） | 起動アニメーションのあいさつに出す名前 |
| `agent-splash-font` | `Noto Serif, DejaVu Serif, serif` | 起動アニメーションの大きな文字のフォント |
| `agent-panel` | `true` | フォーカス中の Claude Code・Codex・Gemini CLI・opencode・Antigravity の情報を右に出すパネル |
| `agent-brain` | `particles` | エージェントの作業中に、右パネルで回る 3D の脳。`particles`（粒子）/ `ascii`（文字）/ `off`。色はモデルの提供元で変わる（[AI エージェント](#/agents)） |

## キーバインド

| キー | 説明 |
|---|---|
| `keybind = <トリガー>=<アクション>` | キーを割り当てる。同じトリガーの既存の割り当ては置き換え |
| `keybind = <トリガー>=unbind` | 既定の割り当てを外す（キーはプログラムにそのまま届く） |
| `keybind = clear` | **すべての**既定の割り当てを消す |

トリガーの書式とアクションの一覧は [キーバインドとアクション](#/keybindings) にあります。

2 つのキーを続けて押す割り当ては `keybind = ctrl+a>c=new_tab` のように書きます。

## トリガー

| キー | 説明 |
|---|---|
| `trigger = <正規表現> => highlight[:#rrggbb]` | 合った部分に色を付ける |
| `trigger = <正規表現> => notify[:文]` | 合った行が出たら通知する |

何行でも書けます。使い方は [日常の操作](#/everyday) にあります。

## 反映のタイミング

ほぼすべての項目は**保存した瞬間**に反映されます。例外:

| 項目 | 反映 |
|---|---|
| `renderer` | 再起動後 |
| `window-columns`、`window-rows` | 次回起動時 |
| `command`、`shell-integration`、`shell-preset` | 次に開いたタブから |
| `startup-fetch`、`fetch-*` | 次回起動時 |
| `scrollback-limit` | 次に開いたタブから |

## 詳解: 文法の形式的な定義と評価の意味論

### 文法（EBNF）

```text
file     = { line , newline } ;
line     = blank | comment | entry ;
blank    = { space } ;
comment  = { space } , "#" , { any } ;              (* 行頭の #。値の後ろでは " # " 以降 *)
entry    = { space } , key , { space } , "=" , value ;
key      = { any - "=" } ;                          (* 前後の空白を除く *)
value    = { any } ;                                (* 前後の空白を除く。= を含んでよい *)
```

キーと値は**最初の `=`** で分けます。値の中の `=`（`palette = 1=#ff0000`、`keybind = ctrl+t=new_tab`）はそのまま値に入ります。

### 値の型

| 型 | 受け付ける形 | 例 |
|---|---|---|
| 真偽値 | `true` `yes` `on` `1` が真。**それ以外はすべて偽**（エラーにならない） | `animation = off` は偽 |
| 整数 | 10 進数。範囲外は**丸める**（エラーにならない）。数値として読めない値は、多くの項目で**黙って無視**される（既定値のまま。エラー表示もない） | `scrollback-limit = 5000000` → 1,000,000 |
| 実数 | 10 進数。範囲を外れたら丸める。例外として `font-size` は 4〜200 の外ならエラー | `background-opacity = 1.5` → 1 |
| 色 | `#rrggbb`、`rrggbb`、`rgb:r/g/b`（各成分 1〜4 桁の 16 進数を 8 ビットに正規化） | `rgb:ffff/8000/0` |
| 列挙 | 決まった語のどれか。それ以外はエラー | `tab-bar = auto` |
| 文字列 | そのまま | `font-family = Fira Code, monospace` |

`rgb:` の成分は、桁数 n に対して `v × 255 / (16ⁿ − 1)` で 8 ビットに直します（X11 の `XParseColor` と同じ規則）。`rgb:f/8/0` と `rgb:ffff/8888/0000` は同じ色になります。

### 評価の意味論

1. **既定値**から始める（`config_defaults`）
2. ファイルの各行を**上から順に**適用する。同じキーは後の行が勝つ
3. `theme = 名前` の行は、その場でテーマファイルの中身を適用する。テーマファイルの中の `theme` は無視する（テーマの入れ子による無限再帰を防ぐ）
4. 不正な行はエラーの一覧に加えて飛ばす。**他の行の適用は続ける**（1 行の誤りで全体が既定値に戻らない）
5. エラーがあれば、まとめてトーストで表示する

この意味論から、たとえば次のことが言えます。

- `theme` を先に書いて、その後に色を書けば、テーマの一部だけを上書きできる
- 色を先に書いて、その後に `theme` を書くと、テーマが色を上書きする
- `keybind` は追加型で、行ごとに 1 つのキーを足す（または `=unbind` で外す）

### 自動で読み直す仕組み

| OS | 方法 | 遅れ |
|---|---|---|
| Linux | 設定**ディレクトリ**を inotify で監視（`CLOSE_WRITE`、`MOVED_TO`、`CREATE`） | ほぼ即時 |
| その他 | ウィンドウにフォーカスが戻ったときに、ファイルの更新時刻を比べる | 次にウィンドウを触ったとき |

ファイルではなくディレクトリを監視しているのは、多くのエディタが「一時ファイルに書いてから名前を変える」（アトミックな保存）方法で保存するからです。この方法ではファイルの inode が入れ替わるため、ファイル自体を監視していると、最初の保存の後に監視が外れます。

監視スレッドは `read()` で眠り、変化があれば原子変数（`config_dirty`）を立てて UI スレッドを起こすだけです。UI スレッドは**更新時刻が前回と違うときだけ**読み直します。同じディレクトリのテーマファイルを保存しただけでは、設定は読み直されません。

## 環境変数

kuraokami が子プロセスに設定する環境変数:

| 変数 | 値 |
|---|---|
| `TERM` | `xterm-256color` |
| `COLORTERM` | `truecolor` |
| `TERM_PROGRAM` | `kuraokami` |
| `TERM_PROGRAM_VERSION` | バージョン |
| `KURAOKAMI_SOCKET` | 制御ソケットのパス（[AI エージェント](#/agents)） |
| `KURAOKAMI_PANE_ID` | このペインの id |

kuraokami が読む環境変数:

| 変数 | 用途 |
|---|---|
| `XDG_CONFIG_HOME` | 設定の場所 |
| `XDG_STATE_HOME` | セッション復元の保存先 |
| `XDG_CACHE_HOME` | ロゴ画像などのキャッシュ |
| `XDG_RUNTIME_DIR` | 制御ソケットの場所 |
| `SHELL` | 既定のシェル |
