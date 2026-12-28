# 開発に参加する

> [!LEARN]
> - ソースからのビルド、テスト、デバッグ
> - ソースの地図と、変更するときの作法
> - 画面の自動確認（`KURAOKAMI_SHOT`）

## ビルドとテスト

```sh
git clone https://github.com/TatsuyaM2667/kuraokami
cd kuraokami
./build.sh            # release（-o:speed）
./build.sh debug      # デバッグビルド
odin test src -extra-linker-flags:"-L$(pwd)/lib" -define:COMPRESS_OUTPUT_ALLOCATE_MAX=268435456 -define:ODIN_TEST_THREADS=1
```

必要なのは Odin（dev-2026-11 以降）と、同梱の kb_text_shape をビルドするための C コンパイラ（Zig の `zig cc`。無いとき、または失敗したときは `cc`）だけです。**C++・Python・JVM は使いません**（プロジェクトの方針です）。

## ソースの地図

| ファイル | 中身 | 関連ページ |
|---|---|---|
| `src/main.odin` | イベントループ、タブ・分割、入力、選択、検索、アニメーション | [アーキテクチャ](#/architecture) |
| `src/term.odin` | VT パーサ、画面バッファ、リフロー、書記素 | [VT パーサ](#/vt-parser)、[リフロー](#/reflow) |
| `src/render.odin` | フォントアトラス、シェーピング、OpenGL 描画 | [GPU 描画](#/rendering)、[フォント](#/fonts) |
| `src/graphics.odin` | Kitty graphics、Sixel | [Kitty graphics と Sixel](#/graphics-protocol) |
| `src/keys.odin` | キーバインド、Kitty キーボードプロトコル | [キーボード・IME](#/input) |
| `src/dnd.odin` `drag_linux.odin` | ドラッグ＆ドロップ（OSC 72）、外へのドラッグ（Wayland） | [シーケンス](#/sequences) |
| `src/agent.odin` | AI エージェントの検出、サイドバー、`ctl` | [AI エージェント](#/agents) |
| `src/agent_data.odin` `claude_panel.odin` | 右パネルのデータと描画、起動アニメーション | [AI エージェント](#/agents) |
| `src/marks.odin` | コマンドの成否の印、スクロールバー、出力の選択 | [シェル統合](#/shell) |
| `src/hints.odin` `copy_mode.odin` | ヒント、コピーモード | [日常の操作](#/everyday) |
| `src/triggers.odin` `record.odin` | トリガー、録画 | [日常の操作](#/everyday) |
| `src/ssh.odin` | `kuraokami ssh` | [コマンドライン](#/cli) |
| `src/session.odin` `detach.odin` | タブの復元、ウィンドウを閉じても動かし続ける | [日常の操作](#/everyday) |
| `src/protocols.odin` `notes.odin` | 新しい端末プロトコル、通知（OSC 99） | [シーケンス](#/sequences) |
| `src/cell_alloc.odin` `scrollback_pack.odin` | 行のメモリ、スクロールバックの圧縮 | [性能](#/performance) |
| `src/config.odin` | 設定パーサ、テーマ | [設定リファレンス](#/config) |
| `src/width.odin` | 文字幅の表 | [Unicode と文字幅](#/unicode) |
| `src/platform_*.odin` `font_find_*.odin` | PTY、ソケット、フォント探し（OS ごと） | [インストール](#/install) |
| `src/*_test.odin` | テスト、ファジング（`fuzz_test.odin`） | |

## 変更の作法

- **テストを書く**: パーサや画面の変更は、`term_test.odin` に「バイト列を流して、セルの中身を確かめる」テストを足す。GUI がなくても動く
- **ロックを短く**: `t.mu` を持ったまま重い処理（シェーピング、ファイル I/O）をしない
- **入力は信用しない**: エスケープシーケンスの引数・長さには上限を付ける（[セキュリティモデル](#/security)）
- **省電力**: 新しいアニメーションやタイマーは、動いていないときに起床しないこと
- **コメントは「なぜ」だけ**: 何をしているかはコードで分かるように書く
- 他の OS でも型チェックが通ること: `odin check src -target:windows_amd64`（`darwin_arm64`、`freebsd_amd64` も）
- **その OS で使うものだけを入れる**: OS の違いは実行時の分岐ではなく `when ODIN_OS == …` かファイル名（`_windows.odin` など）で分け、他の OS のコード・文字列・設定項目を残さない
- Windows のテストは `./build-windows.sh test` で `build/windows/tests.exe` を作り、Windows か Wine で動かす

## 詳解: テストと計測の方法論

### テストの種類

| 種類 | 何を確かめるか | 例 |
|---|---|---|
| 状態のテスト | バイト列を流した後の画面・カーソル・応答 | `test_reflow`、`test_kitty_and_sixel` |
| 差分テスト | 2 つの実装（近道と一般経路）が同じ結果を出すか | `test_fast_paths_match_bytewise` |
| 全数テスト | 入力の全範囲で 2 つの計算が一致するか | `test_rune_width_table`（BMP の 65,536 文字すべて） |
| 配置のテスト | 外部の C 構造体の配置が正しいか | `test_freetype_layout`、`test_cell_packing` |

**差分テスト**は、速くするための近道を足すときに必ず書きます。近道は「一般経路と同じ意味を持つ」ことだけが正しさの基準なので、両方に同じ入力を与えて比べれば、仕様を書き下さなくても誤りが見つかります。入力は、境界（行末、全角の片割れ、分割された UTF-8、不正なバイト）を意識して選びます。ケースごとに新しい画面を使うと、前のケースの影響で、調べたい境界を通らなくなることを防げます。

### テストのテスト（変異テスト）

テストが通っても、そのテストが誤りを見つけられるとは限りません。新しい近道や安全確認を足したら、**その確認をわざと壊して**（条件を削る、`if false` にする）テストが失敗することを確かめます。失敗しなければ、テストの入力がその分岐を通っていないということなので、入力を足します。

### 性能を測るときの約束

1. **ヘッドレスで測る**: `-define:BENCH=true` の `bench_parser`。ウィンドウや PTY の時間を混ぜない
2. **リリースと同じ設定で**: `-o:speed`（リリースは境界検査あり。`-no-bounds-check` は付けない）
3. **交互に測る**: 変更前と変更後を交互に実行し、それぞれ 15 回の最小値で比べる。比べるのは MB/秒ではなく **1 バイトあたりのサイクル数**（Linux ではベンチマークが CPU のカウンタから出す）。ノート PC は熱や省電力設定で時間が 30% ぶれるが、サイクル数のぶれは 3% ほど
4. **10% 未満の差は、再現したときだけ信じる**
5. **採用しなかった案も記録する**: 「AVX2 版の ASCII の書き込みは遅かった」のような結果は、同じ試行を繰り返さないために価値がある（コメントやコミットメッセージに残す）

> [!PITFALL]
> 性能の確認のために、**実際のウィンドウを何度も起動しない**でください。短時間に GUI を何十回も開閉すると、コンポジタやセッションが不安定になることがあります。描画の確認は `SDL_VIDEODRIVER=offscreen` で 1 回ずつ行います。

詳しい理論と結果は [速さの理論と実装](#/internals) にあります。

## 画面の自動確認

```sh
KURAOKAMI_SHOT=/tmp/frame.png ./kuraokami -e sh -c 'printf "\e[31mred\e[0m\n"; sleep 1'
```

`KURAOKAMI_SHOT` を付けると、毎フレームを PNG に書き出します。CI や手元で「見た目が壊れていないか」を確かめるのに使います。`kuraokami ctl` と組み合わせると、分割やエージェントの操作も含めて、人の手を使わずに画面を再現できます。

> [!TIP]
> スクリーンショットをドキュメントに使うときは、ユーザー名やホスト名が写らないよう、`HOME` をデモ用のディレクトリにして最小のプロンプトで起動してください。

## ドキュメント

このサイトは `docs/` にあり、ビルド不要です（`docs/content/*.md` を `docs/assets/site.js` が読み込んで表示）。

```sh
cd docs && busybox httpd -f -p 8000   # 任意の静的サーバーで可
```

ページを足すときは `content/<名前>.md` を書き、`assets/site.js` の `NAV` に追加します。
