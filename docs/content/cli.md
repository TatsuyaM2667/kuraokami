# コマンドライン

> [!LEARN]
> - `kuraokami` の起動オプションとサブコマンドの完全な一覧
> - 終了コード、ファイルの置き場所

## 書式

```text
kuraokami [--working-directory DIR] [--quick] [--shell] [-e コマンド 引数...]
kuraokami ctl <コマンド> [引数...]
kuraokami agent-state <状態> [詳細]
kuraokami --version | --help
```

## オプション

| オプション | 説明 |
|---|---|
| `-d DIR` / `--working-directory DIR` | 最初のタブを DIR で開く。設定の `working-directory` より優先。DIR が無ければ無視 |
| `-e コマンド 引数...` | シェルの代わりにコマンドを実行する。**以降の引数はすべてコマンドに渡る**ので、最後に書く。fastfetch は表示されない |
| `--quick` | クイックターミナル（ドロップダウン式）。すでに動いていれば、それを表示 / 非表示にして終了 |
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
| `focus <id>` | `ok` |
| `split <id> right\|down [コマンド...]` | 新しいペインの id |
| `tile` | `ok`（全エージェントを 1 つのタブに並べる） |
| `zoom <id>` | `ok`（最大化 / 戻す） |
| `wait <id> <状態> [秒]` | 状態名（既定 600 秒、最大 86400 秒） |
| `help` | 使い方 |

詳しくは [AI エージェント](#/agents)。

### `kuraokami agent-state`

```sh
kuraokami agent-state working "詳細"
```

制御端末（`/dev/tty`）に `OSC 7700` を書き込み、このペインで動いているエージェントの状態を kuraokami に伝えます。状態は `working` `blocked` `idle` `done` `clear`。

## 終了コード

| コード | 意味 |
|---|---|
| 0 | 正常 |
| 1 | 起動に失敗（フォント・SDL・ウィンドウの初期化）/ `ctl` がエラーを返した / `agent-state` が端末を開けない |
| 2 | `ctl` の使い方の誤り・ソケットに接続できない |

## ファイルの置き場所

| 用途 | Linux / BSD |
|---|---|
| 設定 | `$XDG_CONFIG_HOME/kuraokami/config`（既定 `~/.config/kuraokami/config`） |
| 自作テーマ | `~/.config/kuraokami/themes/<名前>` |
| セッション（`restore-session`） | `$XDG_STATE_HOME/kuraokami/session`（既定 `~/.local/state/…`） |
| ロゴ画像のキャッシュ | `$XDG_CACHE_HOME/kuraokami/`（既定 `~/.cache/kuraokami/`） |
| zsh の補完キャッシュ | `~/.cache/kuraokami/zcompdump`、`zcompcache` |
| `j` の訪問記録 | `$XDG_DATA_HOME/kuraokami/dirs`（既定 `~/.local/share/kuraokami/dirs`） |
| シェル統合スクリプト | 起動時に `~/.local/share/kuraokami/shell/` などへ展開 |
| 制御ソケット | `$XDG_RUNTIME_DIR/kuraokami-<pid>.sock` |
| クイックターミナルのソケット | `$XDG_RUNTIME_DIR/kuraokami-quick.sock` |
