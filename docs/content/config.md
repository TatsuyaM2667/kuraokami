# 設定リファレンス

> [!LEARN]
> - 設定ファイルの文法の正確な定義
> - すべての設定項目（既定値・取り得る値・範囲・反映のタイミング）

## 文法

```ini title="~/.config/kuraokami/config"
# コメント（行頭の # から行末まで）
key = value
key=value            # 前後の空白は無視される
palette = 1=#ff0000  # 値に = を含んでもよい（最初の = でキーと値を分ける）
keybind = ctrl+shift+t=new_tab   # 同じキーを何度も書けるものもある
```

- 1 行に 1 項目。空行は無視
- **後に書いたものが勝ち**（`theme` の後に色を書けば、テーマの色を上書き）
- 真偽値: `true` `yes` `on` `1` が真、それ以外はすべて偽
- 色: `#rrggbb`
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
| `theme` | — | 組み込み: `kuraokami` `tokyonight` `catppuccin-mocha` `dracula` `gruvbox-dark` `nord` `solarized-dark`。または `~/.config/kuraokami/themes/<名前>` |
| `foreground` | `#cdd6f4` | 文字色 |
| `background` | `#060913` | 背景色 |
| `cursor-color` | `#cdd6f4` | カーソル |
| `selection-background` | `#89b4fa` | 選択範囲の背景 |
| `selection-foreground` | `#060913` | 選択範囲の文字。テーマが指定しなければ文字色のまま |
| `palette` | Catppuccin 系 | `N=#rrggbb`（N は 0〜15）。複数行で書く |
| `background-opacity` | `0.7` | 背景の不透明度。0〜1 |
| `background-opacity-cells` | `true` | 色付きのセル背景も透かす |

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
| `renderer` | `auto` | `auto`（OpenGL 3.3、失敗したら ES 3.0）/ `gles`（最初から ES 3.0）。**再起動が必要** |

## アニメーション

| キー | 既定値 | 説明 |
|---|---|---|
| `animation` | `true` | すべてのアニメーションの総スイッチ |
| `cursor-trail` | `true` | カーソルの移動アニメーションと残像 |
| `smooth-scroll` | `true` | なめらかスクロール |
| `visual-bell` | `true` | ベルで画面を光らせる |
| `custom-shader` | — | `builtin:crt` / `builtin:aurora` / `builtin:cursor-glow` / GLSL ファイルのパス |
| `custom-shader-animation` | `true` | シェーダーの `iTime` を進め、フォーカス中は毎フレーム描く |

## シェルと起動

| キー | 既定値 | 説明 |
|---|---|---|
| `command`（別名 `shell`） | — | 起動するシェル。空白で引数を区切る。未指定なら `$SHELL`（`/bin/sh` なら zsh を優先） |
| `working-directory` | `home` | 最初のタブの場所: `home` / `inherit`（kuraokami を起動した場所）/ パス。`--working-directory` が優先 |
| `shell-integration` | `true` | シェル統合を注入（OSC 7 / 133） |
| `shell-preset` | `true` | zsh / bash の便利設定一式 |
| `startup-fetch` | `true` | 最初のタブで fastfetch を表示 |
| `fetch-command` | `fastfetch` | 表示に使うコマンド（引数も可） |
| `fetch-logo` | — | [fastfetch とロゴ](#/fastfetch) 参照 |
| `fetch-logo-size` | `30x14` | 画像ロゴの大きさ（セル）。幅 4〜200、高さ 2〜100 |
| `fetch-logo-animate-seconds` | `30` | 動くロゴの再生秒数。`0` で無限 |
| `restore-session` | `false` | 終了時のタブ・分割・ディレクトリを次回復元 |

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

## キーバインド

| キー | 説明 |
|---|---|
| `keybind = <トリガー>=<アクション>` | キーを割り当てる。同じトリガーの既存の割り当ては置き換え |
| `keybind = <トリガー>=unbind` | 既定の割り当てを外す（キーはプログラムにそのまま届く） |
| `keybind = clear` | **すべての**既定の割り当てを消す |

トリガーの書式とアクションの一覧は [キーバインドとアクション](#/keybindings) にあります。

## 反映のタイミング

ほぼすべての項目は**保存した瞬間**に反映されます。例外:

| 項目 | 反映 |
|---|---|
| `renderer` | 再起動後 |
| `window-columns`、`window-rows` | 次回起動時 |
| `command`、`shell-integration`、`shell-preset` | 次に開いたタブから |
| `startup-fetch`、`fetch-*` | 次回起動時 |
| `scrollback-limit` | 次に開いたタブから |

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
