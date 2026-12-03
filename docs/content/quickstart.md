# クイックスタート

> [!LEARN]
> - 最初の 5 分で覚えておくと便利な操作
> - 設定ファイルの場所と、最初に変えると良い設定
> - 困ったときにどこを見ればいいか

## 起動する

ランチャーから **kuraokami** を起動するか、ほかのターミナルから `kuraokami` と実行します。

起動すると、最初のタブで **fastfetch**（システム情報の表示）が動き、続いて kuraokami の **zsh プリセット** のプロンプトが出ます。

```text
╭─ user@host in ~   main ●
╰─❯                                              12:34:56
```

- 1 行目: ユーザー名@ホスト名、今いるディレクトリ、git のブランチと変更の有無（`●`）
- 2 行目: 入力欄。`❯` は直前のコマンドが失敗すると赤くなる
- 右側: 時間のかかったコマンドの所要時間、失敗したときの終了コード（`✘ 1`）、時刻

> [!NOTE]
> zsh が入っていない場合は、ログインシェル（`$SHELL`）が起動します。プリセットの機能は zsh で一番充実していて、bash と fish にも一部が入っています。

## 最初に覚える 10 個の操作

| 操作 | キー |
|---|---|
| コピー / 貼り付け | `Ctrl+Shift+C` / `Ctrl+Shift+V` |
| 新しいタブ | `Ctrl+Shift+T`（またはタブバーの `+`） |
| タブを閉じる | `Ctrl+Shift+W`（またはタブの `×`） |
| タブの切り替え | `Ctrl+Tab`、`Alt+1`〜`9`、`Ctrl+PageUp/PageDown` |
| 右に分割 / 下に分割 | `Ctrl+Shift+E` / `Ctrl+Shift+O` |
| 分割の間を移動 | `Ctrl+Alt+矢印` |
| スクロールバックを検索 | `Ctrl+Shift+F` |
| コマンドパレット | `Ctrl+Shift+P` |
| 文字の大きさ | `Ctrl+=` / `Ctrl+-` / `Ctrl+0` |
| 設定ファイルを開く | `Ctrl+Shift+,` |

すべてのキーは [キーバインドとアクション](#/keybindings) にあります。

## シェルで便利なこと

```sh
gs              # スペースを押すと git status に展開される（略語）
j kura          # よく行くディレクトリのうち "kura" を含む場所へ移動
gti status      # 打ち間違えると「もしかして: git」と教えてくれる
```

入力中に薄い文字で続きが出たら、それは**履歴からの予測**です。`→` で全部、`Ctrl+→` で 1 単語ずつ確定できます。詳しくは [シェル統合とプリセット](#/shell)。

## 設定ファイル

設定は `~/.config/kuraokami/config` に書きます（`Ctrl+Shift+,` で開くと、ファイルが無ければサンプル付きで作られます）。書式は `キー = 値` で、`#` 以降はコメントです。

```ini title="~/.config/kuraokami/config"
theme = tokyonight
font-size = 13
background-opacity = 0.8
custom-shader = builtin:aurora
fetch-logo = kuraokami
```

保存した瞬間に反映されます（**ホットリロード**）。書き間違いがあると、画面の下にエラーが一瞬表示されます。

> [!TIP]
> どんな設定があるかは [設定リファレンス](#/config) にすべて載っています。まずは `theme`、`font-family`、`background-opacity` の 3 つを触ってみるのがおすすめです。

## 次に読むもの

- ターミナルやシェルの仕組みから知りたい → [ターミナルの基礎知識](#/terminal-basics)
- 操作をひととおり覚えたい → [日常の操作](#/everyday)
- 見た目を変えたい → [見た目のカスタマイズ](#/customize)
