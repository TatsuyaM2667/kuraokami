# 全体アーキテクチャ

> [!LEARN]
> - ターミナルエミュレータを構成する部品（PTY・パーサ・画面モデル・描画・入力）
> - kuraokami のスレッド構成と、データがどう流れるか
> - ロックの規則と、メモリの持ち主（所有権）の考え方
> - ソースファイルの地図

[![Architecture diagram of tatsuyam2667/kuraokami](https://gitdiagram.com/tatsuyam2667/kuraokami/diagram.png)](https://gitdiagram.com/tatsuyam2667/kuraokami?utm_source=readme&utm_medium=picture)

> [!NOTE]
> 上の図は [GitDiagram](https://gitdiagram.com/) がリポジトリから自動生成した構成図です。クリックすると拡大でき、各部品から該当するソースへ移動できます。以下では、この図の部品を 1 つずつ説明します。

## ターミナルエミュレータとは何をするプログラムか

ターミナルエミュレータは、つまるところ**2 本のパイプの間に立つ翻訳者**です。

```text
            キー入力 → バイト列                    バイト列 → 画面
  あなた ─────────────────────▶  PTY  ─────────▶ シェル / プログラム
         ◀─────────────────────       ◀─────────
            画面 ← バイト列の解析                   出力
```

1. **PTY（疑似端末）**: OS が用意する「端末のふりをする」デバイスの組。片側（マスター）をターミナルが、もう片側（スレーブ）をシェルが持つ。詳しくは [ターミナルの基礎知識](#/terminal-basics)
2. **パーサ**: シェルから来るバイト列を、文字と制御シーケンスに分ける
3. **画面モデル**: 文字のマス目（セル）の 2 次元配列と、スクロールバック、カーソル、属性
4. **描画**: 画面モデルを GPU で絵にする
5. **入力**: キー・マウス・IME を、プログラムが期待するバイト列に変換して PTY に書く

kuraokami はこれらをすべて Odin で書いており、外部ライブラリは **SDL3**（ウィンドウ・入力・IME）、**FreeType**（文字の形）、**fontconfig**（フォント探し）、**kb_text_shape**（合字・複雑な文字の配置）だけです。

## スレッド構成

```text
                    ┌───────────────────────────────────────────────┐
                    │ UI スレッド（main）                           │
   SDL イベント ───▶│  入力 → アクション or PTY への書き込み要求     │
   (キー・IME・     │  アニメーション・描画（OpenGL）               │
    マウス・起床)   │  タブ・ペインの木構造（UI スレッドだけが触る） │
                    └──────▲───────────────┬────────────────────────┘
                 push_wake │               │ pty_write（キューに積むだけ）
                           │               ▼
   ペインごと  ┌───────────┴───────┐  ┌───────────────────┐
              │ reader スレッド    │  │ writer スレッド    │
              │ read(pty) 64 KiB   │  │ キューを取り出して │
              │ → term_feed (mu)   │  │ write(pty)         │
              └─────────▲─────────┘  └─────────┬─────────┘
                        │      PTY マスター     │
                        └────────── fd ─────────┘

  ほか: 制御ソケット（ctl）・クイックターミナル・設定監視（inotify）・ロゴ動画のデコード
```

| スレッド | 仕事 | 眠っている場所 |
|---|---|---|
| UI | 入力処理、描画、タブ管理 | `SDL_WaitEvent` |
| reader（ペインごと） | PTY から読み、パーサに流す | `read()` |
| writer（ペインごと） | 書き込みキューを PTY に流す | 条件変数 |
| ctl | `kuraokami ctl` の接続を受け付けて UI に渡す | `accept()` |
| 設定監視 | 設定ファイルの変更を UI に知らせる | `read(inotify)` |
| ドラッグ＆ドロップ（その間だけ） | 落とされたファイルを読んでプログラムに渡す / 外へのドラッグの相手とやり取りする | セマフォ / `poll()` |

すべてのスレッドが**ブロッキング呼び出しで眠る**ので、何も起きていなければ CPU 使用率は 0 です。

### なぜ writer スレッドが別にあるのか

PTY への書き込みは**ブロックし得ます**。プログラムが入力を読まない（たとえば大量の貼り付けを受け取ったプログラムが処理中で止まっている）と、カーネルのバッファ（数 KB）が埋まり、`write()` が戻ってこなくなります。UI スレッドで書いていたら、ウィンドウごと固まります。

kuraokami では UI スレッドは**キューに積むだけ**で、実際の `write()` は writer スレッドが行います。キューは最大 64 MiB で、超えた分は捨てます。

```odin title="src/pty_queue.odin"
writer_proc :: proc(t: ^Term) {
	buf: [dynamic]u8
	for {
		sync.mutex_lock(&t.wmu)
		for len(t.wq) == 0 && !sync.atomic_load(&t.closing) do sync.cond_wait(&t.wcond, &t.wmu)
		if sync.atomic_load(&t.closing) {sync.mutex_unlock(&t.wmu); break}
		buf, t.wq = t.wq, buf // 入れ替え: UI は空になったほうに積み続けられる
		clear(&t.wq)
		sync.mutex_unlock(&t.wmu)
		if !pty_write_raw(t, buf[:]) do break
		clear(&buf)
	}
	term_release(t)
}
```

**2 つのバッファを入れ替える**ので、書き込み中（ロックを外している間）も UI は止まらずにキューへ追加できます。

## ロックの規則

| データ | 守るロック | 誰が触るか |
|---|---|---|
| `Term` の画面・カーソル・属性など | `t.mu` | reader（書く）、UI（読む・スクロールなど） |
| 書き込みキュー `t.wq` | `t.wmu` | UI（積む）、writer（取り出す） |
| タブ・ペインの木、`app` 全体 | なし（UI スレッド専有） | UI だけ |
| ctl の要求キュー | `ctl_mu` | ctl スレッド（積む）、UI（取り出す） |

**`t.mu` を持つ時間を最短にする**のが性能の鍵です。描画は、ロックを取って画面の必要な部分を**スナップショットとしてコピー**し、すぐ外してから GPU への命令を組み立てます。

```odin title="src/render.odin"
draw_term :: proc(t: ^Term, r: Rect, o: Draw_Opts) {
	sync.mutex_lock(&t.mu)
	s := snap_take(t, o)   // 見えている行・色・カーソルなどをコピー
	t.dirty = false
	sync.mutex_unlock(&t.mu)
	// ここから先はロックなしで描く（reader は並行して次のデータを解析できる）
	...
```

`cat` で大量に出力している最中でも、reader は描画に待たされず、描画は reader に待たされません。

## 寿命: 参照カウント

ペインを閉じたとき、`Term` を**誰が解放するか**は難しい問題です。reader スレッドは `read()` の途中かもしれないし、writer スレッドはキューを書き出している途中かもしれません。

kuraokami は `Term` に**参照カウント**（`refs = 3`: UI・reader・writer）を持たせ、それぞれが用済みになったら 1 減らし、**最後の 1 人が解放**します。

```odin title="src/main.odin"
term_release :: proc(t: ^Term) {
	if sync.atomic_sub(&t.refs, 1) == 1 {   // 減らす前が 1 = 自分が最後
		pty_free(t)       // PTY の fd を閉じるのはここだけ
		term_destroy(t)
		free(t)
	}
}
```

> [!DEEPDIVE] fd を閉じる場所を 1 か所にする理由
> 「ペインを閉じたら fd を閉じる」と素直に書くと、reader スレッドがまだ `read(fd)` している最中に fd 番号が閉じられます。その直後に別のペインが開いて**同じ fd 番号が再利用される**と、古い reader が新しいペインのデータを読んでしまいます（fd 番号の再利用バグ）。
>
> kuraokami はペインを閉じるとき、子プロセスに SIGHUP を送って `read()` を EOF で終わらせ、**fd は最後の参照が消えたときにだけ閉じます**。全員がいなくなるまで fd 番号は予約されたままなので、取り違えが起きません。

## 起床の仕組み

reader が画面を更新したら、UI に描き直してもらう必要があります。

```odin title="src/main.odin"
push_wake :: proc() {
	if sync.atomic_exchange(&wake_pending, true) do return  // すでに通知済み
	ev: sdl.Event
	ev.type = sdl.EventType(app.wake_type)
	_ = sdl.PushEvent(&ev)
}
```

`atomic_exchange` で「未処理の起床通知があるか」を確かめ、あれば何もしません。毎秒何万回 `read()` しても、SDL のイベントキューに積まれる起床は**UI が処理する回数まで**に圧縮されます。UI は起きたら `wake_pending` を `false` に戻します。

## 詳解: 並行性の正しさ

ここでは、上の設計が「デッドロックしない」「起床を取りこぼさない」「解放後の使用が起きない」ことを、コードに基づいて論証します。

### ロックの順序とデッドロックの不在

各スレッドが取りうるロックの組み合わせは次のとおりです。

| スレッド | 取るロック | 入れ子 |
|---|---|---|
| reader | `t.mu` → 外す → `t.wmu`（応答の書き込み） | なし（`t.mu` を外してから `pty_write`） |
| writer | `t.wmu` だけ | なし |
| UI | `t.mu`、`t.wmu`、`ctl_mu` | `t.mu` を持ったまま `pty_write`（`t.wmu`）を呼んでもよい（下の議論で、その場合も安全であることを示す） |
| ctl | `ctl_mu` だけ | なし |

ロックの「持ったまま取る」関係を有向グラフにすると、辺は `t.mu → t.wmu` だけです。`t.wmu` を持ったまま他のロックを取る場所はありません（`pty_write` と `writer_proc` は `t.wmu` の中で何も呼ばない）。グラフに閉路がないので、デッドロックは起きません［Coffman et al. 1971 の循環待ちの条件］。

さらに、`t.wmu` を持つ時間は「キューに追加する」か「2 つのバッファを入れ替える」だけです。どちらもシステムコールを含みません。ブロックしうる `write()` は、ロックを外してから呼びます。

### 起床を取りこぼさないこと

起床の通知は、次の 2 つの手順でできています。

```text
reader:  lock(mu); feed; dirty = true; unlock(mu);  if !exchange(pending, true) { PushEvent }
UI:      イベントを受ける → store(pending, false) → … → lock(mu); dirty を見てスナップショット; dirty = false; unlock(mu)
```

**主張**: reader が書き込んだ内容は、必ずいずれかのフレームで描かれる。

**論証**: reader の書き込み W について、UI の `store(pending, false)`（以下 R）との前後で場合を分けます。

1. **W の `exchange` が R より後**: `exchange` は false を読むので、新しいイベントを積む。UI はそのイベントで再び起き、W を含むスナップショットを取る
2. **W の `exchange` が R より前**: R の後に、UI はロックを取ってスナップショットを取る。W は `unlock(mu)` の前に `dirty = true` を書いており、UI の `lock(mu)` は R の後なので、UI は W の内容と `dirty = true` を必ず見る

どちらの場合も W は描かれます。この論証が成り立つのは、**R をスナップショットより前に行う**順序になっているからです（`process_wake` の最初の行）。逆に、スナップショットの後に R を行うと、「スナップショットと R の間に来た W」の `exchange` が true を読んでイベントを積まず、その後の R で通知が消えて、W が次の出力まで描かれなくなります。

### 解放後の使用が起きないこと

`Term` を触るスレッドは UI、reader、writer の 3 つで、それぞれが参照を 1 つずつ持ちます（`refs = 3`）。

- 各スレッドは、自分の参照を `term_release` で手放した後は `Term` に触らない（reader と writer は、手放すことがスレッド関数の最後の処理）
- `atomic_sub` は手放す前の値を返すので、値 1 を見たスレッドはちょうど 1 つだけ。そのスレッドだけが解放する
- fd を閉じるのも解放と同じ場所なので、まだ `read(fd)` しているスレッドがある間に fd 番号が再利用されることはない

### 書き込みキューのあふれ

`pty_write` は、キューの合計が 64 MiB（`MAX_WRITE_QUEUE`）を超える追加を**丸ごと捨てます**（途中まで入れることはしない）。途中まで入れると、エスケープシーケンスや UTF-8 の途中で切れたバイト列がアプリに届き、入力が壊れるからです。捨てるのは、アプリが 64 MiB 分も入力を読まずに止まっている異常な場合だけです。

## 参考文献

- Coffman, E. G., Elphick, M., & Shoshani, A. (1971). System Deadlocks. *ACM Computing Surveys*, 3(2), 67–78.
- Herlihy, M., & Shavit, N. (2012). *The Art of Multiprocessor Programming* (rev. ed.). Morgan Kaufmann. — 線形化可能性、ロックの設計
- Kerrisk, M. (2010). *The Linux Programming Interface*. No Starch Press. — PTY、`close` と fd の再利用、シグナル

## ソースファイルの地図

| ファイル | 内容 |
|---|---|
| `main.odin` | 起動、メインループ、イベント処理、タブ・ペイン、入力、選択、検索 |
| `term.odin` | パーサ、画面モデル、スクロール、リフロー、OSC |
| `render.odin` | OpenGL 描画、グリフアトラス、シェーダー |
| `font_backend.odin` | FreeType・fontconfig・kb_text_shape のバインディング |
| `font_find_windows.odin` / `font_find_darwin.odin` | フォント探し（レジストリ / CoreText。fontconfig の代わり） |
| `keys.odin` | キーバインド、キーのエンコード（xterm・Kitty） |
| `graphics.odin` | Kitty graphics、Sixel |
| `image_anim.odin` | Kitty graphics のアニメーション、相対配置、機能の問い合わせ |
| `width.odin` | 文字幅の表 |
| `agent.odin` | AI エージェントの検出・サイドバー・`ctl` |
| `tabbar.odin` / `palette.odin` | タブバー / コマンドパレット |
| `config.odin` | 設定の読み込み、テーマ |
| `shell_integration.odin` | シェル統合スクリプトの展開と注入 |
| `fetch_logo.odin` | fastfetch のロゴ（Windows 以外） |
| `session.odin` | セッションの保存・復元 |
| `scrollback_save.odin` | 画面の内容の保存と復元（`save-scrollback`） |
| `pane_move.odin` | ペインの入れ替えと、タブへの移動 |
| `dock.odin` / `float.odin` | ドック / 浮かぶペイン |
| `tab_group.odin` | タブグループと、タブバーの割り付け |
| `fold.odin` | コマンドの出力の折りたたみ（画面の行と記録の行の対応） |
| `scroll_region.odin` | 画面の一部のなめらかスクロール（OSC 2254） |
| `brain.odin` | 作業中に右パネルで回る脳（形の計算、信号、投影と描画） |
| `box_glyph.odin` | 罫線・ブロック・点字の描画 |
| `size_label.odin` | 大きさを変えている間の桁数と行数の表示 |
| `activation.odin` / `activation_linux.odin` | フォーカスの受け渡し（OSC 5524）の判定 / Wayland との通信 |
| `wayland_linux.odin` / `blur_linux.odin` | SDL にない Wayland の機能を呼ぶ共通部分 / 背景のぼかし |
| `xtgettcap.odin` | 端末の機能の問い合わせ（XTGETTCAP）への応答 |
| `dnd.odin` | ドラッグ＆ドロップ（OSC 72）: 落とされたものを渡す、外へ出すものを受け取る、別のマシンのファイルの転送 |
| `drag_linux.odin` / `drag_other.odin` | 外へのドラッグを Wayland に出す / ほかの OS（なし） |
| `background.odin` | 背景画像 |
| `season.odin` | 季節の ASCII アニメーション |
| `agent_icon.odin` | エージェントのロゴ |
| `pane_info.odin` / `ports_linux.odin` | サイドバーに出すブランチと未読の通知 / 待ち受けているポート |
| `container.odin` | コンテナの中のペインから開いたペインを、同じコンテナに入れる |
| `events.odin` | フォルダが変わったときなどに、決めたプログラムを動かす（`event-command`） |
| `settings.odin` | 設定とキー割り当ての編集画面。設定ファイルの安全な書き換え |
| `touch.odin` | タッチ画面 |
| `platform_unix.odin` / `platform_windows.odin` | PTY（forkpty / ConPTY）、ソケットと名前付きパイプ、通知 |
| `platform_darwin.odin` | macOS だけの処理（作業フォルダ、言語） |
| `cli.odin` | `kuraokami ctl` と `agent-state` の、シェル側の処理 |
| `pty_queue.odin` | 書き込みキューと writer スレッド |
| `watch_linux.odin` / `watch_other.odin` | 設定ファイルの監視 |
| `png_write.odin` | PNG の書き出し（ロゴのキャッシュ用） |
| `image_compat.odin` | 画像ライブラリの差を吸収する小さな関数 |
| `placeholder.odin` | Kitty の Unicode プレースホルダ（`U+10EEEE` のセル）の解読と、セルに描く画像の範囲の計算 |
| `cell_store.odin` | 行を空白で埋めるループ（AVX2 版と標準版を起動時に選ぶ） |
| `*_test.odin` | テスト |
| `bench_test.odin` | パーサのベンチマーク（`-define:BENCH=true` のときだけ動く） |

全体で約 23,800 行（うちテストが約 2,900 行）です。
