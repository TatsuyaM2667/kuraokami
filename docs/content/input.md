# キーボード・IME

> [!LEARN]
> - キーを押してからバイト列が PTY に届くまでの全経路
> - 「キーイベント」と「文字入力イベント」が別々に届く問題と、その解決
> - レガシーの xterm 方式と Kitty キーボードプロトコルのエンコード
> - 日本語 IME（変換中の文字列・確定・候補窓の位置）の扱い

## 2 種類のイベント

SDL（そして OS）は、キーを押すと**2 つのイベント**を別々に届けます。

| イベント | 中身 | 例: `Shift+1` を押した |
|---|---|---|
| `KEY_DOWN` | どのキーか（キーコード）と修飾キー | キー `1`、修飾 `Shift` |
| `TEXT_INPUT` | そのキーで**入力された文字**（配列・IME を反映） | `"!"` |

ターミナルにとって必要なのは、多くの場合 `TEXT_INPUT` の文字です（配列や IME の処理は OS に任せられる）。しかし `Ctrl+C` や矢印キーのように**文字にならないキー**は `KEY_DOWN` から作るしかありません。

問題は、`Ctrl+Shift+C`（コピー）のように kuraokami が使ったキーでも、OS が `TEXT_INPUT` を送ってくることがある点です。そのままだと、コピーと同時に `C` がシェルに入力されてしまいます。

### 文字入力の抑制

```odin title="src/main.odin"
suppress_text_of :: proc(e: sdl.KeyboardEvent, on: bool) {
	makes_text := e.key >= 32 && e.key < 0x40000000 && e.key != 127
	app.suppress_until = e.timestamp + 50_000_000 if on && makes_text else 0
}

on_text :: proc(text: string, ts: u64) {
	if app.suppress_until != 0 && ts <= app.suppress_until {app.suppress_until = 0; return}
	...
```

キーイベントを処理し終えたら（アクションを実行した、バイト列を送った）、**そのキーが文字を生むキーのときだけ**「50 ms 以内に届く文字入力を 1 回だけ捨てる」と予約します。

> [!DEEPDIVE] 以前のバグ: 「次の文字入力を捨てる」フラグ
> 最初の実装は単純な真偽値でした。「Enter を処理したら、次の `TEXT_INPUT` を捨てる」。ところが Enter は文字を生まないので、**次に来るのは無関係な文字**——たとえば IME で確定した日本語——で、それが捨てられていました。「日本語を確定すると消える」というバグです。
>
> 修正では、(1) 文字を生まないキー（Enter、矢印、F キーなど）では予約しない、(2) 予約に**時刻の期限**を付け、期限を過ぎた予約は無効にしました。キーイベントと文字イベントは同じ時刻（タイムスタンプ）付近に届くので、50 ms あれば十分で、それより後の入力を誤って捨てることはありません。

## キーからバイト列へ

キーが押されると、次の順に調べます。

```text
1. IME で変換中？               → 何もしない（キーは IME のもの）
2. 検索バー・パレットが開いている？ → そちらで処理
3. キーバインドに一致？          → アクションを実行
4. Kitty キーボードプロトコル有効？ → CSI … u 形式で送る
5. 特殊キー（矢印・F キーなど）？  → xterm 形式で送る
6. Ctrl + 文字？                 → 制御文字（Ctrl+A = 0x01 …）
7. それ以外                      → TEXT_INPUT を待って、その文字を送る
```

### レガシー（xterm）方式

| キー | バイト列 | 備考 |
|---|---|---|
| `↑` `↓` `→` `←` | `ESC [ A` 〜 `D` | DECCKM 有効時は `ESC O A` 〜 |
| `Home` / `End` | `ESC [ H` / `ESC [ F` | |
| `Insert` `Delete` `PageUp` `PageDown` | `ESC [ 2 ~` `3 ~` `5 ~` `6 ~` | |
| `F1`〜`F4` | `ESC O P` 〜 `S` | |
| `F5`〜`F12` | `ESC [ 15 ~` `17 ~` … `24 ~` | 番号は飛び飛び（VT220 の歴史的事情） |
| 修飾キー付き | `ESC [ 1 ; m A`、`ESC [ 3 ; m ~` | m = 1 + Shift(1) + Alt(2) + Ctrl(4) |
| `Enter` / `Alt+Enter` | `CR` / `ESC CR` | |
| `Backspace` / `Ctrl+Backspace` | `DEL`（0x7f）/ `BS`（0x08） | zsh プリセットは `^H` を単語削除に割り当て |
| `Shift+Tab` | `ESC [ Z` | |
| `Alt+文字` | `ESC` + 文字 | meta を ESC 前置で表す |
| `Ctrl+A`〜`Z` | 0x01〜0x1a | `Ctrl+[` = ESC、`Ctrl+Space` = NUL など |

この方式には根本的な限界があります。`Tab` と `Ctrl+I` はどちらも 0x09、`Enter` と `Ctrl+M` はどちらも 0x0d、`Esc` は `Alt+…` の始まりと区別できません。`Ctrl+Shift+A` と `Ctrl+A` も同じです。

### Kitty キーボードプロトコル

アプリが `CSI > flags u` を送ると、kuraokami はキーを曖昧さのない形式で送るようになります。

```text
CSI  キーコード ; 修飾 [: イベント] [; 文字]  u
例:  Ctrl+I        → ESC [ 105 ; 5 u        （Tab は 0x09 のまま）
     Ctrl+Shift+A  → ESC [ 97 ; 6 u
     Esc           → ESC [ 27 u
     キーを離した   → ESC [ 97 ; 1 : 3 u     （flags に 2 があるとき）
```

| flags | 意味 |
|---|---|
| 1 | 曖昧なキーを区別する（Ctrl+文字、Esc など） |
| 2 | 押し続け（2）・離した（3）も報告 |
| 8 | すべてのキーをエスケープコードで送る（文字キーも） |
| 16 | 入力された文字も一緒に送る |

フラグはスタックに積めます（`CSI > flags u` で push、`CSI < n u` で pop）。代替画面と通常画面は別々のスタックを持つので、vim が設定したフラグが、vim を終了した後のシェルに残りません。

> [!PITFALL]
> `Shift+1` は `!` を入力したいだけなので、flags 1 のときは**普通の文字として**送らなければなりません。以前の実装では修飾キーの判定に誤りがあり、Shift だけでも `CSI 49;2u` が送られて、Kitty プロトコルを使うアプリ（Claude Code など）で記号が打てませんでした。今は「Shift だけ」の文字キーはテキストのまま送ります（テスト `test_kitty_keyboard`）。

## IME（日本語入力）

IME で変換している間、kuraokami は SDL から `TEXT_EDITING`（変換中の文字列 = **preedit**）を受け取り、カーソル位置に下線付きで表示します（見た目は `preedit-foreground`、`preedit-background`、`preedit-underline` で変えられます）。確定すると `TEXT_INPUT` で確定した文字列が届き、それを PTY に送ります。

| 問題 | 対策 |
|---|---|
| 変換中に Enter を押すと、確定と同時に改行まで送られる | preedit が空でない間は**キーイベントを無視**（キーは IME のもの） |
| 一部の IME は確定の**直後に** Enter のキーイベントを届ける | 変換が終わってから 80 ms 以内の Enter は捨てる |
| フォーカスを失うと「変換終了」が届かず、preedit が残り続ける | フォーカスを失ったら preedit を消す |
| 候補ウィンドウが画面の端に出る | カーソルのセルの位置を `SDL_SetTextInputArea` で IME に伝える（カーソル移動・レイアウト変更のたび） |

kuraokami は `SDL_HINT_IME_IMPLEMENTED_UI = composition` を設定し、「変換中の文字列は自分で描く、候補の一覧は IME に任せる」と SDL に伝えています。こうすると、fcitx5 や IBus の候補ウィンドウが、ターミナルのカーソルのすぐ下に出ます。

### プログラムから IME を切る

vim のノーマルモードのように、キーを文字ではなく命令として使うプログラムでは、日本語入力がオンのままだとキーが IME に取られます。プログラムは `CSI ? 737769 l` で、自分のペインだけ IME を切れます。`CSI ? 737769 h` で戻ります。

```vim title="Neovim の例（init.vim）"
autocmd ModeChanged *:[nvV\x16]* call chansend(v:stderr, "\x1b[?737769l")
autocmd ModeChanged *:[iRct]*    call chansend(v:stderr, "\x1b[?737769h")
```

- 効くのは、そのペインにフォーカスがある間だけです。検索やコマンドパレットの入力欄では、いつも IME を使えます
- プログラムが戻し忘れても、次のプロンプトが出たときに戻ります（シェル統合が必要）

> [!NOTE]
> Wayland では `text-input-v3`、X11 では XIM か IBus / fcitx の D-Bus 経由で IME とやり取りします。どちらも SDL3 が処理しています。fcitx5 なら `XMODIFIERS=@im=fcitx` などの環境変数が通常どおり必要です。

## マウス

アプリがマウスの報告を有効にしている（`CSI ? 1000 h` など）と、クリックやホイールは**アプリに送られ**ます。`Shift` を押しながらだと、kuraokami 自身の選択になります。

```text
SGR 形式（1006）:  ESC [ < ボタン ; 列 ; 行 M   （押した）
                  ESC [ < ボタン ; 列 ; 行 m   （離した）
ボタン = 0 左 / 1 中 / 2 右 / 64 ホイール上 / 65 下、+4 Shift、+8 Alt、+16 Ctrl、+32 移動中
```

アプリが SGR 形式を有効にしていなければ、古い X10 形式（`ESC [ M` + 3 バイト。値に 32 を足した 1 バイトで座標を表す）で送ります。X10 形式は 1 バイトで表せる 222 列 / 行までしか報告できないので、それより先のクリックは送りません。大きな画面では SGR 形式を使うアプリ（今のほとんど）が必要です。

## 詳解: エンコードの形式的な性質

### エンコードは関数で、レガシー方式は単射でない

キー入力を、キー k・修飾の集合 M・イベントの種類 e（押す・押し続け・離す）の組とみなします。エンコードは、組をバイト列に写す関数 enc(k, M, e) です。アプリが受け取ったバイト列から元のキーを復元できるためには、enc が**単射**（異なる入力が異なる出力になる）でなければなりません。

レガシー方式は単射ではありません。衝突の例です。

| 出力 | 元になりうる入力 |
|---|---|
| `0x09` | `Tab`、`Ctrl+I` |
| `0x0D` | `Enter`、`Ctrl+M` |
| `0x1B` | `Esc`、`Ctrl+[`、`Alt+…` の前置き |
| `0x08` | `Ctrl+Backspace`、`Ctrl+H` |
| `0x01` | `Ctrl+A`、`Ctrl+Shift+A` |
| `0x00` | `Ctrl+Space`、`Ctrl+@`、`Ctrl+2` |
| （出力なし） | 修飾キー単独、キーを離したこと |

`Esc` の衝突は、時間で区別するしかありません。vim の `ttimeoutlen` や tmux の `escape-time` は、「ESC の後、この時間内に次のバイトが来たら Alt の組み合わせとみなす」という推測です。Kitty プロトコルの flags 1 は、`Esc` を `CSI 27 u` として送ることでこの推測を不要にします。

### 修飾の符号化

xterm 方式でも Kitty 方式でも、修飾は「1 + ビットの和」で表します。

```text
m = 1 + Shift·1 + Alt·2 + Ctrl·4 + Super·8     （Kitty 方式では Super も含む）
```

1 を足すのは、引数 0 が「省略」と同じ意味になる ECMA-48 の慣習と区別するためです（m = 1 は修飾なし）。

### kuraokami の Kitty プロトコルの対応範囲

| flags | 意味 | 対応 |
|---|---|---|
| 1 | 曖昧なキーの区別 | ○ |
| 2 | 押し続け・離したことの報告 | ○（文字キーは flags 8 のときだけ） |
| 4 | 別の配列でのキー（shifted key、base layout key）の報告 | **未対応** |
| 8 | すべてのキーをエスケープコードで | ○ |
| 16 | 入力された文字の同送 | ○（flags 8 と併用したときだけ） |

flags 1 だけのときの規則（`kitty_encode`）は次のとおりです。

1. 修飾なし、または Shift だけの文字キーは、**文字のまま**送る（エスケープしない）
2. 修飾なしの `Enter`、`Tab`、`Backspace` は、レガシーのバイトのまま送る
3. それ以外（Ctrl・Alt・Super 付きの文字、機能キー）は `CSI コード ; m u` で送る

規則 1 と 2 があるのは、flags 1 を有効にしても、普通の文字入力の見た目を変えないためです。アプリが受け取るバイト列は、曖昧さのあるキーの組み合わせのときだけ変わります。

### 抑制の時間窓の根拠

| 窓 | 長さ | 根拠 |
|---|---|---|
| キーの後の文字入力を捨てる | 50 ms | SDL のキーイベントと文字イベントは同じ OS のイベントから作られ、タイムスタンプの差は通常 1 ms 未満。人がキーを連打する間隔（速い人で 1 打あたり 50〜100 ms）より短い |
| IME 確定後の Enter を捨てる | 80 ms | IME によっては、確定の文字列と、確定に使った Enter のキーイベントが別々に、数十 ms ずれて届く |

どちらも「短すぎれば誤入力が残り、長すぎれば正しい入力を捨てる」という調整です。時間窓に頼らずに済むのが理想ですが、SDL と IME の組み合わせによって届く順番が違うため、今は時間窓で吸収しています。

## 貼り付けの安全性

貼り付け（`paste`）は、クリップボードという**信頼できない入力**をシェルに渡す操作です。kuraokami は 3 つの段階で守ります。

| 段階 | 処理 | 防ぐもの |
|---|---|---|
| 1. 確認 | 括弧付き貼り付けが無効で、改行を含むときは、5 秒以内にもう一度貼り付けるまで送らない（`paste-protection`） | Web ページからコピーした「見えない改行」によるコマンドの即時実行 |
| 2. 消毒 | タブと改行以外の C0 制御文字と DEL を**削除** | `ESC [201~` を埋め込んで括弧を早く閉じる攻撃、`^C` や `^Z` の注入 |
| 3. 正規化 | `CRLF` と `LF` を `CR` に | Enter キーと同じ意味にそろえる |

段階 2 が要るのは、括弧付き貼り付け（`ESC [200~` … `ESC [201~`）だけでは安全にならないからです。貼り付ける文字列の中に `ESC [201~` が入っていると、シェルはそこで貼り付けが終わったと解釈し、その後ろをキー入力として実行します。ESC（0x1B）を削れば、この終わりの印は作れません。

## フォーカスの報告

アプリが `CSI ? 1004 h` を送ると、ウィンドウやペインのフォーカスが変わったときに `CSI I`（得た）と `CSI O`（失った）を送ります。vim の `FocusGained` や、tmux の `focus-events` がこれを使います。

## 参考文献

- [Kitty keyboard protocol](https://sw.kovidgoyal.net/kitty/keyboard-protocol/)
- [XTerm Control Sequences](https://invisible-island.net/xterm/ctlseqs/ctlseqs.html) — PC-Style Function Keys、Mouse Tracking、Bracketed Paste Mode
- [SDL3 Wiki: Text input and IME](https://wiki.libsdl.org/SDL3/SDL_StartTextInput)
- Wayland. [text-input-unstable-v3](https://wayland.app/protocols/text-input-unstable-v3)
