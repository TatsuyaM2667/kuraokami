# 見た目のカスタマイズ

> [!LEARN]
> - 設定ファイルの場所と書き方、保存するだけで反映される仕組み
> - フォント（複数指定・合字・UI フォント）、色（テーマ・パレット・選択色）
> - 透明度の 2 つの段階と、そのしくみ（アルファ合成）
> - カーソル、余白、タブバー

## 設定ファイル

| OS | 場所 |
|---|---|
| Linux / BSD | `$XDG_CONFIG_HOME/kuraokami/config`（未設定なら `~/.config/kuraokami/config`） |
| Windows | `%APPDATA%\kuraokami\config` |

`Ctrl+Shift+,` で開けます（`open_config`）。ファイルがなければ、全項目をコメントで説明した雛形が作られます。

```ini title="~/.config/kuraokami/config"
# 「キー = 値」を 1 行に 1 つ。# から行末まではコメント
font-family = JetBrains Mono, Noto Sans Mono CJK JP
font-size = 13
theme = tokyonight
background-opacity = 0.85
```

### 保存するだけで反映される

kuraokami は設定ファイルを**監視**しています。Linux では `inotify` でカーネルから変更通知を受け、他の OS では**ウィンドウにフォーカスが戻ったとき**に更新時刻を確かめます（どちらも定期的なポーリングはしません）。保存した瞬間に読み直され、ほぼすべての項目がその場で反映されます（`Ctrl+Shift+R` で手動の読み直しもできます）。

書き間違いがあると、画面下に**トーストで知らせ**、その行だけを無視して残りを適用します。

```text
config: unknown key "font-szie"
```

問題がなければ `config reloaded` と表示されます。

> [!DEEPDIVE] なぜ監視にポーリングを使わないのか
> 「1 秒ごとにファイルの時刻を見る」方式は簡単ですが、**何もしていないときも CPU を起こし続け**ます。ノート PC ではこの「小さな定期起床」の積み重ねが電池を食います。
>
> Linux の `inotify` は、カーネルが変更を検知したときだけ通知を届けます。kuraokami はファイルそのものではなく**ディレクトリ**を監視します。エディタの多くは「一時ファイルに書いてから名前を変える」方式（アトミックな保存）を使うため、ファイル自体を監視していると、保存のたびに監視対象が消えてしまうからです。

## フォント

```ini
font-family = JetBrains Mono, JetBrainsMono Nerd Font Mono, monospace   # 既定
font-size = 12
font-ligatures = true
```

- **カンマ区切りで複数指定**でき、**実際にインストールされている最初のもの**が使われます。最後の項目（または `monospace`）だけは「fontconfig が代わりに選んだもの」も受け入れます
- 指定したフォントに無い文字（日本語、絵文字、記号）は、fontconfig に「この文字を持つフォント」を問い合わせて**自動で補います**。日本語フォントを明示する必要は基本的にありません
- 太字・斜体は、同じファミリの Bold / Italic 書体を探して使います
- `font-ligatures = true` で `->` `!=` `===` などの合字が効きます（フォントが対応している場合）
- 実行中は `Ctrl+=` / `Ctrl+-` / `Ctrl+0` で拡大・縮小・リセット

> [!PITFALL]
> 等幅でないフォント（プロポーショナルフォント）を指定すると、文字の並びがずれます。ターミナルは「すべての文字が同じ幅のマス目に入る」ことを前提にしているからです。kuraokami は等幅フォントを優先して探しますが、指定されたものが等幅でなくても使ってしまいます。

### UI フォント（タブバー）

タブバーなどの UI には、読みやすい**プロポーショナルフォント**を使います。

```ini
ui-font = Noto Sans CJK JP, Noto Sans, Inter, Cantarell, DejaVu Sans, sans-serif   # 既定
ui-font-scale = 0.9     # 端末フォントに対する大きさ
```

## 色

### テーマ

```ini
theme = tokyonight
```

組み込みテーマ:

| 名前 | 雰囲気 |
|---|---|
| `kuraokami` | 既定。深い紺の背景に、Catppuccin 系の柔らかい文字色 |
| `tokyonight` | 夜の東京。青紫 |
| `catppuccin-mocha` | 淡いパステル |
| `dracula` | 紫とピンク |
| `gruvbox-dark` | 暖かい茶色とオレンジ |
| `nord` | 北欧の青灰色 |
| `solarized-dark` | 定番の低コントラスト |

`Ctrl+Shift+P`（コマンドパレット）で「テーマ」と打つと、**その場で切り替えて試せます**（設定に `theme = …` と書くまでは保存されません）。

**自作テーマ**は `~/.config/kuraokami/themes/<名前>` に、設定ファイルと同じ書式で置きます。同名なら組み込みより優先されます。

```ini title="~/.config/kuraokami/themes/mytheme"
background = #101418
foreground = #e6e1cf
cursor-color = #ffcc66
selection-background = #33415e
palette = 0=#1c1f24
palette = 1=#ff6c6b
# ... 0〜15
```

テーマの**後に**書いた色の設定は、テーマを上書きします（「テーマ + ちょっとだけ変更」ができます）。

### 個別の色

| キー | 意味 |
|---|---|
| `foreground` / `background` | 文字色・背景色（`#rrggbb`） |
| `cursor-color` | カーソル |
| `selection-background` / `selection-foreground` | 選択範囲。前景を省くと文字色はそのまま |
| `palette = N=#rrggbb` | ANSI 16 色（0〜15）。`ls` やプロンプトの色になる |

> [!DEEPDIVE] 16 色・256 色・トゥルーカラー
> プログラムが色を指定する方法は 3 段階あります。
>
> 1. **16 色**（`ESC[31m` など）: 「赤」とだけ指定し、実際の色はターミナルの `palette` が決める。テーマで見た目が変わるのはこれ
> 2. **256 色**（`ESC[38;5;Nm`）: 16〜231 は 6×6×6 の色立方体、232〜255 はグレーの階段。計算で決まるが、OSC 4 で上書きもできる
> 3. **トゥルーカラー**（`ESC[38;2;R;G;Bm`）: RGB を直接指定。テーマの影響を受けない
>
> kuraokami はどれにも対応し、`COLORTERM=truecolor` を設定してプログラムに知らせます。

## 透明度

kuraokami の背景はウィンドウの後ろ（壁紙や他のウィンドウ）を透かします。

```ini
background-opacity = 0.7          # 既定。0.0（透明）〜 1.0（不透明）
background-opacity-cells = true   # 色付きの背景を持つセルも透かす
```

| `background-opacity-cells` | 効果 |
|---|---|
| `true`（既定） | `vim` のステータス行やプロンプトの色付き背景も**同じだけ透ける**。全体がガラスのように見える |
| `false` | 既定の背景だけが透け、色付きの背景は**不透明**。文字の読みやすさ優先 |

> [!DEEPDIVE] 透明ウィンドウの描き方: 乗算済みアルファ
> ウィンドウを透かすには、OS の合成器（コンポジタ）に「このピクセルは 70% 不透明」と伝える必要があります。kuraokami は SDL に透明ウィンドウを要求し、OpenGL で描いた色とアルファをそのまま合成器へ渡します。背景は `glClearColor(r·a, g·a, b·a, a)` と**あらかじめアルファを掛けた色**で塗りつぶします。
>
> ここで重要なのが**乗算済みアルファ（premultiplied alpha）**です。色 `(r, g, b)` を不透明度 `a` で描くとき、合成器の多くは `(r·a, g·a, b·a, a)` という形を期待します。乗算していない値を渡すと、半透明の部分が**白っぽく光って**見えます。文字のふち（アンチエイリアスで半透明になっている部分）で特に目立ちます。
>
> 文字は不透明のまま背景だけ透かすため、背景と文字を別のパスで描き、背景だけにアルファを掛けています。

> [!NOTE]
> 透明度はウィンドウマネージャ（またはコンポジタ）が対応している場合だけ効きます。X11 で合成器（picom など）が動いていない場合や、一部の WM では不透明になります。

## カーソル

```ini
cursor-style = bar        # block | underline | bar（既定 bar）
cursor-blink = true       # 30 秒操作がないと点滅をやめる（省電力）
cursor-trail = true       # 移動時に残像が尾を引く
cursor-click-to-move = true   # プロンプト上をクリックしてカーソルを移動
```

プログラムが `DECSCUSR`（`ESC[N q`）でカーソル形状を変えると、そちらが優先されます（vim の挿入モードで縦棒になる、など）。

## 余白とタブバー

```ini
window-padding = 24     # 文字領域の周りの余白（ピクセル）
tab-bar = always        # always | auto（2 枚以上で表示）| never
```

余白は「文字のマス目に収まらない端数」も吸収します。ウィンドウの幅がセル幅の倍数でないとき、余りは右と下に回ります。

## すべての設定項目

ここに出てこなかった項目を含め、全項目は [設定リファレンス](#/config) にまとまっています。
