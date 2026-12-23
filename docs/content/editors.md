# エディタ連携 (Zed など)

> [!LEARN]
> - エディタ内蔵ターミナルと kuraokami の関係（描画は差し替えられない理由）
> - 2 つの使い方: kuraokami を**直接起動**する / 内蔵ターミナルに**シェル統合だけ**持ち込む
> - Zed（通常版・Flatpak 版）、VS Code、Neovim、JetBrains での設定例

## 2 つの選択肢

エディタの内蔵ターミナル（Zed のターミナルパネル、VS Code の統合ターミナルなど）は、**エディタ自身が文字を描画**しています。外部のターミナルアプリを「埋め込む」仕組みはないので、kuraokami の描画（透明度、アニメーション、画像、エージェントのサイドバー）をパネルの中に出すことはできません。

そこで、目的に応じて 2 通りの使い方があります。

| 方法 | 得られるもの | 向いている人 |
|---|---|---|
| **A. kuraokami を直接起動** | kuraokami のすべて。プロジェクトのフォルダで別ウィンドウとして開く | タイル型 WM を使っている、ターミナルを大きく使いたい |
| **B. `kuraokami --shell`** | プロンプト、予測入力、略語、`j`、fastfetch（文字のロゴのみ） | パネルの中で完結させたい |

## A. エディタから kuraokami を開く

```sh
kuraokami --working-directory /path/to/project    # 短縮形: -d
```

### 詳解: `--shell` の中で起きていること

`kuraokami --shell` は、次の順に処理して、最後に自分自身をシェルに置き換えます。

1. 設定を読む（`config_load`）
2. シェル統合のスクリプトを展開する（`install_shell_integration`。`~/.local/share/kuraokami` などに書き出す）
3. 画像・動画のロゴの指定を外す（文字のロゴは残す）
4. `-d` があればそのディレクトリに移る
5. 起動するシェルと環境変数（`ZDOTDIR`、`XDG_DATA_DIRS`、`TERM_PROGRAM` など）を、ウィンドウを開くときと**同じ関数**（`shell_argv`）で組み立てる
6. `execve` で、kuraokami のプロセスをシェルに置き換える

SDL、OpenGL、フォントは一切初期化しません。プロセスが置き換わるので、エディタから見ると「シェルを直接起動した」のと同じで、kuraokami のプロセスは残りません。統合の仕組みがウィンドウ版と同じ関数を通るので、プロンプトや予測入力の動きも同じになります。

### Zed

Zed の**タスク**として登録し、キーに割り当てます。

```jsonc title="~/.config/zed/tasks.json"
[
  {
    "label": "kuraokami",
    "command": "kuraokami",
    "args": ["--working-directory", "$ZED_WORKTREE_ROOT"],
    "allow_concurrent_runs": true,
    "reveal": "never",     // Zed のターミナルパネルを開かない
    "hide": "always"
  }
]
```

```jsonc title="~/.config/zed/keymap.json"
[
  {
    "context": "Workspace",
    "bindings": {
      "ctrl-`": ["task::Spawn", { "task_name": "kuraokami" }],
      "ctrl-alt-t": ["task::Spawn", { "task_name": "kuraokami" }]
    }
  }
]
```

`ctrl-`` ` は Zed 既定の「ターミナルパネルを開く」キーです。上書きすると、**いつものキーで kuraokami が開く**ようになります。コマンドパレットの `task: spawn` からも実行できます。

> [!PITFALL]
> **Flatpak 版の Zed** はサンドボックスの中で動いているので、ホストの `kuraokami` を直接起動できません。Flatpak 版に含まれる `host-spawn` を経由します。
>
> ```jsonc title="~/.var/app/dev.zed.Zed/config/zed/tasks.json"
> [
>   {
>     "label": "kuraokami",
>     "command": "/app/bin/host-spawn",
>     "args": ["sh", "-c", "exec \"$HOME/.local/bin/kuraokami\" --working-directory \"$1\"", "kuraokami", "$ZED_WORKTREE_ROOT"],
>     "allow_concurrent_runs": true,
>     "reveal": "never",
>     "hide": "always"
>   }
> ]
> ```
>
> `sh -c '... "$1"' kuraokami "$ZED_WORKTREE_ROOT"` という形にしているのは、パスに空白が含まれても安全に渡すためです（`$1` を引用符で囲んで展開する）。`kuraokami` という 2 つ目の引数は `$0`（スクリプト名）になるだけで、意味はありません。

### VS Code

```jsonc title="settings.json"
{
  "terminal.external.linuxExec": "kuraokami",
  "terminal.explorerKind": "external"
}
```

`Ctrl+Shift+C`（新しい外部ターミナルを開く）で、開いているフォルダを作業ディレクトリにして kuraokami が起動します。

### Neovim

```lua title="init.lua"
vim.keymap.set("n", "<leader>t", function()
  vim.fn.jobstart({ "kuraokami", "-d", vim.fn.getcwd() }, { detach = true })
end)
```

### JetBrains IDE

**Settings → Tools → External Tools** に追加します。Program は `kuraokami`、Arguments は `--working-directory $ProjectFileDir$` です。キーマップで好きなキーに割り当てられます。

## B. 内蔵ターミナルで kuraokami のシェルを使う

```sh
kuraokami --shell
```

`--shell` は**ウィンドウを開かず**、kuraokami のシェル統合とプリセットを付けてシェルを起動します（プロセスは `exec` でシェルに置き換わるので、余計なプロセスは残りません）。

- 設定ファイル（`shell-preset`、`fetch-command`、`fetch-logo` など）はそのまま使われます
- 画像や動画のロゴは、エディタのターミナルが表示できるとは限らないので**自動で外れ**ます（文字のロゴはそのまま）
- 目印（OSC 7 / 133）は出ますが、それを使うかどうかはエディタ次第です

### Zed

```jsonc title="~/.config/zed/settings.json"
{
  "terminal": {
    "shell": {
      "with_arguments": {
        "program": "kuraokami",
        "args": ["--shell"]
      }
    }
  }
}
```

Flatpak 版では `program` を `/app/bin/host-spawn`、`args` を `["sh", "-c", "exec \"$HOME/.local/bin/kuraokami\" --shell"]` にします。

### VS Code

```jsonc title="settings.json"
{
  "terminal.integrated.profiles.linux": {
    "kuraokami": { "path": "kuraokami", "args": ["--shell"] }
  },
  "terminal.integrated.defaultProfile.linux": "kuraokami"
}
```

> [!NOTE]
> VS Code は独自のシェル統合も注入します。両方の目印が出ても動作に問題はありません。

## エディタを kuraokami の中で使う

逆に、kuraokami の中でターミナル用エディタ（Neovim、Helix、micro など）を使う場合は、特別な設定はいりません。kuraokami は次の機能に対応しているので、エディタ側で有効にすると快適になります。

| 機能 | 効果 | エディタ側の設定例 |
|---|---|---|
| Kitty キーボードプロトコル | `Ctrl+I` と `Tab`、`Ctrl+Enter` などを区別できる | Neovim は自動。Helix は自動 |
| 同期出力（mode 2026） | 画面の書き換え途中が見えない（ちらつきなし） | Neovim 0.10+ は自動 |
| OSC 52 | SSH 越しでもヤンクがクリップボードに入る | Neovim: `vim.g.clipboard = "osc52"` |
| カーソル形状（DECSCUSR） | モードでカーソルの形が変わる | Neovim は既定で有効 |
| トゥルーカラー | テーマが正しい色で出る | Neovim: `set termguicolors` |
| 下線のスタイル | 波線・二重線・点線・破線と、下線だけの色（`CSI 4:3 m`、`CSI 58`） | — |
| 明暗の通知（mode 2031） | テーマを変えると、エディタの配色も変わる | 対応するエディタは自動 |

逆に、ターミナルに出たファイル名からエディタを開くこともできます。`src/main.odin:12:5` を `Ctrl` + クリックするか、`Ctrl+Shift+L` で選ぶと、その行が開きます。使うエディタは [`editor`](#/config) で決めます。
