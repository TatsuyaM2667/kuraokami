# コマンドライン

> [!LEARN]
> - `kuraokami` の起動オプションとサブコマンドの完全な一覧
> - 終了コード、ファイルの置き場所

## 書式

```text
kuraokami [--working-directory DIR] [--quick] [--new-window] [--shell] [-e コマンド 引数...]
kuraokami ctl <コマンド> [引数...]
kuraokami ssh [ssh のオプション] [ユーザー@]ホスト
kuraokami agent-state <状態> [詳細]
kuraokami claude-status [--install]
kuraokami agy-status [--install]
kuraokami --version | --help
```

## オプション

| オプション | 説明 |
|---|---|
| `-d DIR` / `--working-directory DIR` | 最初のタブを DIR で開く。設定の `working-directory` より優先。DIR が無ければ無視 |
| `-e コマンド 引数...` | シェルの代わりにコマンドを実行する。**以降の引数はすべてコマンドに渡る**ので、最後に書く。fastfetch は表示されない |
| `--quick` | クイックターミナル（ドロップダウン式）。すでに動いていれば、それを表示 / 非表示にして終了 |
| `--new-window` | 裏で動いている kuraokami（[`keep-running`](#/everyday)）があっても、それを戻さずに新しいウィンドウを開く |
| `--shell` | ウィンドウを開かず、kuraokami のシェル統合付きでシェルを起動（他のターミナルの中で使う。[エディタ連携](#/editors)） |
| `-v` / `--version` | バージョンを表示 |
| `-h` / `--help` | 使い方と設定ファイルの場所を表示 |

```sh title="例"
kuraokami -d ~/src/project
kuraokami -e htop
kuraokami -e nvim ~/notes.md
kuraokami -d ~/src/api -e claude
```

## クイックターミナル

```sh
kuraokami --quick
```

このコマンドを WM のキー（例: `Super+\``）に割り当てると、押すたびに画面上部からターミナルが現れ / 隠れます。

```sh title="river の例"
riverctl map normal Super grave spawn 'kuraokami --quick'
```

```ini title="sway / i3 の例"
bindsym $mod+grave exec kuraokami --quick
```

- 2 回目以降の `kuraokami --quick` は、Unix ソケット経由で**動いている方に合図を送るだけ**で、すぐ終了します。2 つ目のウィンドウは開きません
- フォーカスを失うと自動で隠れます（`quick-terminal-autohide = false` で無効）
- 隠れている間も、中のシェルやプログラムは動き続けます

## サブコマンド

### `kuraokami ctl`

kuraokami のペインの中から、タブやペイン、AI エージェントを操作します。環境変数 `KURAOKAMI_SOCKET` が必要です（kuraokami のペインの中なら自動で設定されています）。

| コマンド | 出力 |
|---|---|
| `list` | `id タブ 状態 エージェント cwd タイトル`（タブ区切り、1 行目は見出し） |
| `state <id>` | `none` / `working` / `blocked` / `idle` / `done` |
| `read <id> [行数]` | 画面の文字（既定 40 行、最大 10000 行） |
| `send <id> <文字列...>` | `ok` |
| `submit <id> <文字列...>` | `ok`（貼り付け + Enter） |
| `new-tab [コマンド...]` | 新しいペインの id |
| `dock [コマンド...]` | ドックのペインの id（なければ開き、隠れていれば出す） |
| `float [コマンド...]` | 今のタブの浮かぶペインの id（なければ開き、隠れていれば出す） |
| `focus <id>` | `ok` |
| `split <id> right\|down [コマンド...]` | 新しいペインの id |
| `tile` | `ok`（全エージェントを 1 つのタブに並べる） |
| `zoom <id>` | `ok`（最大化 / 戻す） |
| `output <id>` | 直前のコマンドの出力だけ（シェル統合が必要） |
| `worktree <ブランチ> [エージェント]` | 新しいペインの id。git worktree を作り、その中でエージェントを始める |
| `wait <id> <状態> [秒]` | 状態名（既定 600 秒、最大 86400 秒） |
| `run [--right\|--down\|--tab] [--timeout=秒] <コマンド...>` | 新しいペインでコマンドを実行し、終わるまで待つ。出力はコマンドの出力、終了コードはコマンドの終了コード |
| `help` | 使い方 |

#### `ctl run`

```sh
kuraokami ctl run --down make test        # 下のペインで実行。終わるとペインは閉じる
kuraokami ctl run --timeout=60 -- ./x.sh  # 60 秒待っても終わらなければ、待つのをやめる
```

- 既定では、呼んだペインの右に開きます。キー入力の行き先は、元のペインのままです
- コマンドは、呼んだ側のディレクトリと `PATH` で動きます。シェルの書き方（`|` や `&&`）を使うときは `sh -c '...'` と書きます
- 返る出力は、**ペインに残った文字**です。標準出力と標準エラーは混ざり、色は付きません。スクロールバックの上限を超えて流れた行は入りません
- 終了コードは、時間切れが 124、`ctl run` 自身の失敗（ペインを閉じた、接続できないなど）が 125、それ以外はコマンドのものです。時間切れのとき、コマンドはそのペインで動き続けます

詳しくは [AI エージェント](#/agents)。

### `kuraokami ssh`

```sh
kuraokami ssh me@server
```

`ssh` でログインし、相手のシェルでもシェル統合を使えるようにします。コマンドの成否の印、出力の選択、プロンプトへのジャンプが、接続先でも働きます。オプションは `ssh` にそのまま渡します。

- 統合用のスクリプトを、接続先の `~/.cache/kuraokami/shell` に置きます。相手の `.zshrc` や `.bashrc` は変更しません
- zsh、bash、fish に対応します。それ以外のシェルでは、普通にログインするだけです
- 渡すのは目印だけで、入力候補などのプリセットは持ち込みません
- `kuraokami ssh host コマンド` や `-N` のように、ログインしない使い方では、普通の `ssh` と同じです
- ログイン時のお知らせ（motd）は出ません

いつも使うなら、シェルの設定に `alias ssh='kuraokami ssh'` と書いてください。

### `kuraokami agent-state`

```sh
kuraokami agent-state working "詳細"
```

制御端末（`/dev/tty`）に `OSC 7700` を書き込み、このペインで動いているエージェントの状態を kuraokami に伝えます。状態は `working` `blocked` `idle` `done` `clear`。

### `kuraokami claude-status`

Claude Code のステータスライン用のコマンドです。標準入力で受け取った JSON を `~/.cache/kuraokami/claude-status/<セッション ID>.json` に保存し、モデル・Effort・コンテキスト・プランの使用率を 1 行で出力します。`--install` を付けると `~/.claude/settings.json` に登録します（すでに `statusLine` があれば変更しません）。詳しくは [AI エージェント](#/agents)。

### `kuraokami agy-status`

Antigravity CLI（`agy`）用の同じコマンドです。`--install` で `~/.gemini/antigravity-cli/settings.json` に登録します。

## 詳解: 起動の内訳

### 起動の各段階

Linux（river、Wayland、Ryzen 7 7735HS）で 1 回ずつ計測した内訳です。

| 段階 | 時間 | 内容 |
|---|---|---|
| 動的リンク | 数 ms | `ld.so` が共有ライブラリ（SDL3 経由で約 37 個）を読み込み、シンボルを解決する |
| fontconfig の初期化（`kf_init`） | 約 13 ms | フォントの一覧のキャッシュを読む。**下の 3 段階と並行**して別スレッドで行う |
| SDL の初期化 | 約 7 ms | ビデオと入力のサブシステム |
| ウィンドウの作成 | 約 62 ms | river では libdecor（ウィンドウの枠の描画）の初期化が大半。コンポジタによって大きく違う |
| OpenGL コンテキスト | 約 7.5 ms | ドライバ（Mesa）の初期化 |
| 描画の準備 | 約 9.5 ms | シェーダーのコンパイル、バッファ、アトラス |
| フォントの読み込み | 約 6 ms | fontconfig の結果を待ってから、FreeType でフォントを開く |
| シェルの起動 | — | `forkpty` + `execvp`。シェルの設定ファイルの読み込みはシェル側の時間 |

ウィンドウは**隠した状態で作り**、フォントを読み込んで大きさ（`window-columns` / `window-rows`）を決めてから表示します。最初のフレームから正しい大きさと文字で表示するためです。

### `--version` が遅い理由

`kuraokami --version` は約 6.5 ms かかります（参考: foot は約 4.6 ms）。処理そのものは文字列を 1 行出すだけで、時間のほとんどは `main` に入る前の**動的リンク**です。SDL3 が多くのライブラリ（Wayland、X11、音声、入力デバイスなど）に依存しているので、使わない機能のライブラリも起動時にすべて読み込まれます。

改善の方法としては、SDL3 を静的リンクする、必要なサブシステムだけを含めてビルドする、などがあります（未実施）。

### 引数の解釈の規則

- 引数は左から順に解釈する
- `-e` を見つけたら、**それ以降のすべての引数**をコマンドとその引数として扱い、解釈をやめる（`kuraokami -e ls -d /` の `-d` は `ls` に渡る）
- `-d` の後に引数がなければ、その指定は無視する。ディレクトリが存在しない場合も、シェルの起動時に無視される
- 知らない引数は、エラーにせず無視する
- `ctl` と `agent-state` は、最初の引数のときだけサブコマンドとして扱う。ウィンドウを開かず、ソケットで通信して終了する
- `--quick` は、すでに動いているクイックターミナルがあれば、Unix ソケットで合図を送るだけで終了する。なければ、自分がクイックターミナルになる

## 終了コード

| コード | 意味 |
|---|---|
| 0 | 正常 |
| 1 | 起動に失敗（フォント・SDL・ウィンドウの初期化）/ `ctl` がエラーを返した / `agent-state` が端末を開けない |
| 2 | `ctl` の使い方の誤り・ソケットに接続できない |

## ファイルの置き場所

| 用途 | Linux / BSD / macOS |
|---|---|
| 設定 | `$XDG_CONFIG_HOME/kuraokami/config`（既定 `~/.config/kuraokami/config`） |
| 自作テーマ | `~/.config/kuraokami/themes/<名前>` |
| セッション（`restore-session`、`save-scrollback`） | `$XDG_STATE_HOME/kuraokami/session`（既定 `~/.local/state/…`） |
| ロゴ画像のキャッシュ | `$XDG_CACHE_HOME/kuraokami/`（既定 `~/.cache/kuraokami/`） |
| zsh の補完キャッシュ | `~/.cache/kuraokami/zcompdump`、`zcompcache` |
| `j` の訪問記録 | `$XDG_DATA_HOME/kuraokami/dirs`（既定 `~/.local/share/kuraokami/dirs`） |
| シェル統合スクリプト | 起動時に `~/.local/share/kuraokami/shell/` などへ展開 |
| 制御ソケット | `$XDG_RUNTIME_DIR/kuraokami-<pid>.sock` |
| クイックターミナルのソケット | `$XDG_RUNTIME_DIR/kuraokami-quick.sock` |

Windows では、設定・テーマ・セッション・キャッシュ・シェル統合・録画のすべてを `%APPDATA%\kuraokami\` の下に置きます。ソケットの代わりに名前付きパイプ（`\\.\pipe\kuraokami-…`）を使います。
