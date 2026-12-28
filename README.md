<div align="center">

<img src="assets/kuraokami.svg" width="96" alt="kuraokami icon">

# kuraokami

**軽く、速く、電池にやさしく、アニメーションの美しい GPU ターミナル**

Odin 製 ・ SDL3 + OpenGL 3.3 + FreeType ・ 何もしていないときは CPU 0%

*A tiny, fast, power-friendly, animation-focused GPU terminal emulator written in Odin.*

**[ドキュメント](https://kuraokami.pages.dev/)** ・ [クイックスタート](https://kuraokami.pages.dev/#/quickstart) ・ [設定リファレンス](https://kuraokami.pages.dev/#/config) ・ [開発ブログ](https://kuraokami.pages.dev/#/blog)

</div>

![screenshot](assets/screenshot.png)

<sub>テーマ `catppuccin-mocha` とシェーダー `builtin:aurora`。合字（`->` `!=` `<=`）、ZWJ の絵文字、国旗、日本語、折り返しの表示例。</sub>

## 特徴

| | |
|---|---|
| **速い** | 50 MB のテキストを約 0.80 秒で表示。パーサ単体で 1 秒あたり 270〜430 MB |
| **軽い** | 約 3 MB の単一バイナリ。依存は SDL3・FreeType・fontconfig・libc だけ。GC もランタイムもない |
| **省電力** | タイマーもポーリングもなし。何も起きていなければ完全に眠る。アニメーションは動いている間だけ描く |
| **アニメーション** | カーソルのスライドと残像、フェードする点滅、スムーススクロール、Ghostty 互換のカスタムシェーダー |
| **日本語** | IME のインライン変換、全角の幅、フォントの自動フォールバック、カラー絵文字、書記素クラスタ（mode 2027 にも対応）、変換中の文字の色と下線の設定 |
| **すき間のない枠** | 罫線・ブロック・点字は自前で描画。フォントに関係なく、TUI の枠や半ブロックの絵がぴったりつながる |
| **画像と動画** | Kitty graphics protocol（アニメーション、`mpv --vo=kitty` で動画再生、ドット絵をぼかさない拡大）と Sixel |
| **ドラッグ＆ドロップ** | 対応するプログラムは、落としたファイルを直接受け取り、中のファイルを外のアプリへ出せる（SSH 越しでも。外へ出すのは Wayland だけ） |
| **AI エージェント** | Claude Code や Codex などを自動で見つけ、作業中・入力待ち・完了をサイドバーとタブに表示。モデルやトークンは右パネルに |
| **すぐ快適** | zsh / bash / fish のシェル統合、入力候補、ハイライト、git 対応のプロンプトを内蔵。設定なしで使える |

## インストール

### ソースから（Linux / BSD）

[Odin](https://odin-lang.org/)（dev-2026-11 以降）と、SDL3・freetype2・fontconfig が必要です。

```sh
git clone https://github.com/TatsuyaM2667/kuraokami.git
cd kuraokami
./build.sh        # ビルド
./install.sh      # ~/.local にバイナリ、ランチャー、アイコンを入れる
kuraokami
```

`PREFIX=/usr/local ./install.sh` でインストール先を変えられます。消すときは `./uninstall.sh` です。

### Arch Linux（AUR）

```sh
yay -S kuraokami-git
```

### Windows

Odin と Zig があれば、Visual Studio なしで作れます（Git Bash で。Linux や macOS からも作れます）。

```sh
./build-windows.sh   # build/kuraokami-windows-x64/ の kuraokami.exe を開く
```

### macOS

```sh
brew install odin sdl3 freetype zig
./build.sh && ./install.sh   # ~/Applications/kuraokami.app
```

どの OS のビルドにも、その OS で使うものだけを入れています。FreeBSD などの手順、OS ごとの違い、ビルドの中身は [インストール](https://kuraokami.pages.dev/#/install) にあります。

> **注意:** 実機で確かめているのは Linux（Wayland / X11）だけです。FreeBSD はエミュレーター、Windows は Wine の上で動かしました。macOS はコンパイルとリンクまでで、まだ動かしていません。

## 使い方

起動すると、最初のタブで fastfetch を表示してからシェルが始まります。よく使うキーは次のとおりです。

| キー | 動作 |
|---|---|
| `Ctrl+Shift+C` / `Ctrl+Shift+V` | コピー / 貼り付け |
| `Ctrl+Shift+T` / `Ctrl+Shift+W` | 新しいタブ / 閉じる |
| `Ctrl+Shift+Y` | 閉じたタブを元に戻す（なければ前回のウィンドウを復元） |
| `Ctrl+Shift+E` / `Ctrl+Shift+O` | 右に分割 / 下に分割 |
| `Ctrl+Alt+矢印` | ペインを移動 |
| `Ctrl+Shift+F` | スクロールバックを検索 |
| `Ctrl+Shift+Space` / `Ctrl+Shift+L` | 画面のリンク・ファイル名・ハッシュを文字キーでコピー / 開く |
| `Ctrl+Shift+X` | コピーモード（vi 風のキーで選択） |
| `Ctrl+Shift+S` / `Ctrl+Shift+H` | コマンドの出力をまるごと選択 / 折りたたむ |
| `Ctrl+Shift+I` | タブの上に浮かぶペインを開く / 隠す |
| `Ctrl+Shift+P` | コマンドパレット（すべての操作を名前で探せる） |
| `Ctrl+Shift+G` | AI エージェントのサイドバーと右パネル |
| `Ctrl+Shift+J` | 全タブのエージェントを 1 つのタブに並べる |
| `Ctrl+Shift+N` | 入力待ちのエージェントや未読の通知へ |
| `Ctrl+=` / `Ctrl+-` / `Ctrl+0` | 文字の拡大 / 縮小 / 元に戻す |
| `Ctrl+Shift+,` | 設定ファイルを開く |

全キーと変え方は [キーバインド](https://kuraokami.pages.dev/#/keybindings) を見てください。

## 設定

設定ファイルは `~/.config/kuraokami/config` です。`Ctrl+Shift+,` で開くと、なければ例の入ったファイルが作られます。保存した瞬間に反映されます。

```ini
theme = tokyonight
font-family = JetBrainsMono Nerd Font Mono
font-size = 12
background-opacity = 0.7
custom-shader = builtin:aurora
keybind = ctrl+shift+d=split_right
```

組み込みのテーマは `kuraokami`（既定）、`tokyonight`、`catppuccin-mocha`、`dracula`、`gruvbox-dark`、`nord`、`solarized-dark`、`catppuccin-latte`、`solarized-light` です。`theme = light:catppuccin-latte,dark:tokyonight` と書くと、OS の明暗に合わせて切り替わります。

全項目は [設定リファレンス](https://kuraokami.pages.dev/#/config) にあります。

## AI コーディングエージェント

Claude Code、opencode、Codex、Gemini CLI、aider などを**いつも通り起動するだけ**で、kuraokami が状態を追います。状態の表示に、エージェント側の設定はいりません。

| 状態 | 意味 |
|---|---|
| 作業中 | 出力が続いている |
| 入力待ち | あなたの返事を待っている（ベル、通知、画面の `(y/n)` など） |
| 待機中 | 応答を終えて、次の指示を待っている |
| 完了 | エージェントが終了した |

### 右パネル

フォーカス中のペインで Claude Code、Codex、Gemini CLI、opencode、Antigravity（`agy`）のどれかが動いている間は、ウィンドウの右にパネルが出ます。

![Codex を動かしているときの右パネル。モデル、Effort、タスク、プランの使用量、トークン、コンテキストが並ぶ](assets/agent-panel.png)

<sub>Codex の例。会話と使用量は見本のデータ。</sub>

| ページ | できること |
|---|---|
| 概要 | モデルと Effort の切り替え、トークンとコンテキストの使用量、プランの使用率、タスク、編集したファイルの確認 |
| コマンド | よく使うスラッシュコマンドをクリックで入力欄に入れる |
| 履歴 | そのフォルダの過去のセッションを開き直す |

作業中は、パネルの上（エージェントの名前とページの切り替えの間）で粒子の 3D の脳が回り、ニューロンの回路を信号が走ります。色はモデルの提供元（Anthropic、OpenAI、Google など）で変わります。`agent-brain = ascii` にすると文字で描き、`off` で消えます。

出る項目はエージェントによって違います（たとえば Gemini CLI には Effort とプランの使用率がありません）。値は、各エージェントが手元に書いている記録から読みます。

次の値だけは、1 回の登録が必要です。

```sh
kuraokami claude-status --install   # Claude Code のプランの使用率
kuraokami agy-status --install      # Antigravity のトークンとプランの使用率
```

Codex、opencode、Antigravity の一部の表示には `libsqlite3` を使います。パネルがいらなければ、設定に `agent-panel = false` と書いてください。エージェントごとの違いは [右パネルの説明](https://kuraokami.pages.dev/#/agents) にあります。

### 通知とスクリプトからの操作

見ていないタブのエージェントが入力待ちになると、デスクトップに通知します。`kuraokami ctl` を使えば、スクリプトや別のエージェントから、ペインの一覧・画面の読み取り・入力の送信・待ち合わせができます。

```sh
kuraokami ctl run --down make test       # 下のペインで実行し、出力と終了コードを受け取る
id=$(kuraokami ctl new-tab claude)       # 新しいタブでエージェントを起動
kuraokami ctl submit $id "テストを直して"  # 指示を送る
kuraokami ctl wait $id idle 900          # 応答が終わるまで待つ
```

詳しくは [AI エージェント](https://kuraokami.pages.dev/#/agents) を見てください。

## もっと知る

| やりたいこと | ページ |
|---|---|
| シェルのプロンプト、入力候補、略語、`j` | [シェル統合とプリセット](https://kuraokami.pages.dev/#/shell) |
| 色、透明度、テーマを作る | [見た目のカスタマイズ](https://kuraokami.pages.dev/#/customize) |
| カスタムシェーダーを書く | [アニメーションとシェーダー](https://kuraokami.pages.dev/#/animation) |
| fastfetch のロゴを画像や動画にする | [fastfetch とロゴ](https://kuraokami.pages.dev/#/fastfetch) |
| ターミナルで画像や動画を表示する | [画像と動画](https://kuraokami.pages.dev/#/images) |
| Zed などのエディタで使う（`--shell`） | [エディタ連携](https://kuraokami.pages.dev/#/editors) |
| クイックターミナル（`--quick`）などのコマンド | [コマンドライン](https://kuraokami.pages.dev/#/cli) |
| タブグループ、複数ペインへの同時入力、正規表現のトリガー、録画 | [日常の操作](https://kuraokami.pages.dev/#/everyday) |
| SSH 先でもシェル統合を使う（`kuraokami ssh`） | [コマンドライン](https://kuraokami.pages.dev/#/cli) |
| うまく動かないとき | [トラブルシューティング](https://kuraokami.pages.dev/#/troubleshooting) |
| なぜ速いのか、どう作られているか | [速さの理論と実装](https://kuraokami.pages.dev/#/internals)、[全体アーキテクチャ](https://kuraokami.pages.dev/#/architecture) |
| 信頼できない出力への対策 | [セキュリティモデル](https://kuraokami.pages.dev/#/security) |

## パフォーマンス

Linux（Ryzen 7 7735HS / Radeon 680M、Wayland）での実測です。

| 項目 | 結果 |
|---|---|
| 50 MB（40 万行、色と日本語を含む）の `cat` | 約 0.80 秒 |
| パーサ単体（16 MiB、120×40） | ASCII 270〜340 MB/s、全画面の書き直し 約 430 MB/s、色付きの日本語 約 240 MB/s |
| 何もしていないときの CPU | 5 秒間で 0 tick |
| メモリ | 約 94 MB（ほとんどは GL ドライバと fontconfig のキャッシュ） |

測り方と内訳は [パフォーマンス](https://kuraokami.pages.dev/#/performance) にあります。

## 開発

```sh
./build.sh debug                                   # デバッグビルド
odin test src -extra-linker-flags:"-L$(pwd)/lib" -define:ODIN_TEST_THREADS=1   # テスト
```

ソースの構成、テストと計測の方法は [ビルドとコードの歩き方](https://kuraokami.pages.dev/#/contributing) にあります。

[![Architecture diagram of tatsuyam2667/kuraokami](https://gitdiagram.com/tatsuyam2667/kuraokami/diagram.png)](https://gitdiagram.com/tatsuyam2667/kuraokami?utm_source=readme&utm_medium=picture)

<sub>[GitDiagram](https://gitdiagram.com/) が自動で作った構成図。</sub>

## 既知の制限

- macOS と Windows は実機で確かめていません。
- 端末の中から外のアプリへのドラッグは、Wayland だけです。SSH 先のファイルは、SDL で作られたアプリには落とせません。
- 背景のぼかし（`background-blur`）は、Wayland のコンポジタが対応している場合だけ働きます。
- `keep-running` でウィンドウを閉じても動かし続けられますが、ログアウトとクラッシュでは終わります。
- 英字だけの語はシェーピングを省くので、`www` のような英字だけの合字は出ません。
- 起動時の fastfetch は Windows 版にはありません。

## ライセンス

[GPL-3.0-or-later](LICENSE) です。同梱の `third_party/kbts`（kb_text_shape: zlib、Odin バインディング: BSD-3）は元のライセンスに従います。

`assets/logos` の AI エージェントのロゴは、それを表すためにだけ使っています。GPL の対象ではなく、各社の商標です（Claude: Anthropic、Codex: OpenAI、Gemini / Antigravity: Google、opencode: opencode）。kuraokami は各社と提携していません。画像は [lobe-icons](https://github.com/lobehub/lobe-icons)（MIT）と [opencode](https://github.com/sst/opencode)（MIT）の SVG から作りました。

使っているライブラリ: [SDL3](https://libsdl.org/)（zlib）、[FreeType](https://freetype.org/)（FTL / GPLv2）、[fontconfig](https://www.freedesktop.org/wiki/Software/fontconfig/)（MIT 系、Linux / BSD だけ）、[kb_text_shape](https://github.com/JimmyLefevre/kb)（zlib）、[Odin の標準ライブラリ](https://odin-lang.org/)（zlib）。

組み込みのテーマは [Tokyo Night](https://github.com/folke/tokyonight.nvim)、[Catppuccin](https://github.com/catppuccin/catppuccin)、[Dracula](https://draculatheme.com/)、[Gruvbox](https://github.com/morhetz/gruvbox)、[Nord](https://www.nordtheme.com/)、[Solarized](https://ethanschoonover.com/solarized/) の配色に基づいています。
