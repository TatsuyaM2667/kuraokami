# パフォーマンス

> [!LEARN]
> - kuraokami の実測値と、その測り方
> - 速さを決めている設計（スレッド、ロック、キャッシュ）
> - 自分の環境で計測・プロファイルする方法

## 実測値

Linux（AMD Ryzen 7 7735HS / Radeon 680M、Wayland）:

| 項目 | 結果 |
|---|---|
| 50 MB（40 万行、色・日本語混じり）の `cat` | **約 0.80 秒** |
| パーサー単体（16 MiB、120×40、`bench_parser`） | ASCII 約 315 MB/秒、全画面の書き換え 約 354 MB/秒、色付き日本語 約 110〜120 MB/秒 |
| アイドル時 CPU（点滅停止後） | **0 回の起床 / 5 秒** |
| メモリ（RSS） | 約 94 MB（大半は Mesa の GL ドライバと fontconfig のキャッシュ） |
| バイナリサイズ | 約 1.6 MB |

## 計測のしかた

```sh title="大量出力"
# 色付き・日本語混じりのテストデータを作る
for i in $(seq 400000); do printf '\e[3%dm%06d\e[0m 日本語の行 lorem ipsum dolor sit amet\n' $((i%8)) $i; done > /tmp/big.txt
time cat /tmp/big.txt
```

```sh title="アイドル時の起床回数（Linux）"
pid=$(pgrep -n kuraokami)
grep ctxt /proc/$pid/status; sleep 5; grep ctxt /proc/$pid/status
# voluntary_ctxt_switches の差が 5 秒間の起床回数
```

> [!PITFALL]
> `time cat` は「kuraokami が**読み終えた**」時間です。描画はリフレッシュレートで間引かれるので、表示が追いつくのはその直後です。ターミナル同士を比べるときは、同じウィンドウの大きさ・同じフォントで測ってください。

## 速さを決めている設計

### 読み取りと描画を分ける

```text
PTY ──read──▶ リーダースレッド ──feed──▶ Term（ロック）
                                           │ dirty + 起こす
UI スレッド ◀──────────────────────────────┘
  ロックして表示範囲だけをコピー → ロックを外す → シェーピング・描画
```

- PTY の読み取りは**ペインごとの専用スレッド**。描画中もシェルの出力は止まらない
- UI スレッドがロックを持つのは**画面のコピーの間だけ**（数十マイクロ秒）
- 起こす合図は `wake_pending` のアトミックなフラグで 1 回にまとめる。1 MB の出力で何千回も起こさない

### キャッシュ

| キャッシュ | 効果 |
|---|---|
| グリフアトラス | 一度ラスタライズした文字は GPU のテクスチャから再利用 |
| シェーピング結果 | 同じ文字列（プロンプト、よく出る単語）を再シェーピングしない |
| ASCII の高速パス | 英数字だけの語はシェーピング（kb_text_shape）そのものを省略 |

### 描かない

- 見えていないタブは出力を解析するだけで描かない
- 何も変わらなければ描かない（[GPU 描画と省電力](#/rendering)）
- 待っている間はタイマーもポーリングもしない（`SDL_WaitEventTimeout` で次に何かが起きる時刻まで眠る）

### パーサー単体のベンチマーク

ウィンドウも PTY も使わずに、16 MiB のデータをパーサに直接流して測ります（4 種類: ASCII、色付き日本語、全画面の書き換え、SGR 密集 + 同期出力）。

```sh
odin test src -define:BENCH=true -define:ODIN_TEST_NAMES=kuraokami.bench_parser \
  -define:ODIN_TEST_TRACK_MEMORY=false -o:speed -no-bounds-check \
  -extra-linker-flags:"-L$(pwd)/lib" -define:COMPRESS_OUTPUT_ALLOCATE_MAX=268435456
```

速くするための工夫:

- **ASCII の連続を SIMD で探す**: 16 バイトずつ「0x20〜0x7e 以外があるか」を 1 回の比較（`b - 0x20 >= 0x5f`）と `pmovmskb` 相当の `simd.extract_msbs` で調べ、連続部分を行にまとめて書き込む
- **UTF-8 を一度に復号**: 1 文字のバイトがすべて手元にあれば、状態機械を通さずに復号する
- **文字幅の表**: BMP（U+0000〜U+FFFF）は 1 文字 2 ビットの表（16 KiB）を起動時に作り、二分探索をやめた
- **リングバッファの添字に割り算を使わない**: `%` の代わりに比較と引き算
- **セルを 16 バイトから 12 バイトに**: 書き込むメモリの量を 25% 減らした（[VT パーサと画面モデル](#/vt-parser)）
- 1 バイトずつ流した結果と一致することをテスト（`test_fast_paths_match_bytewise`）で確かめている

## プロファイル

```sh title="perf（Linux）"
./build.sh debug
perf record -g ./kuraokami -e sh -c 'cat /tmp/big.txt'
perf report
```

よく出る場所は `term_feed`（パーサ）、`put_ascii` / `put_char`（セルへの書き込み）、`shape_run`（シェーピング）、`draw_tab`（頂点の生成）です。
