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
odin test src -extra-linker-flags:"-L$(pwd)/lib" -define:COMPRESS_OUTPUT_ALLOCATE_MAX=268435456
```

必要なのは Odin（dev-2026-08 以降）と、同梱の kb_text_shape をビルドするための C コンパイラ（Zig の `zig cc`、無ければ `cc`）だけです。**C++・Python・JVM は使いません**（プロジェクトの方針です）。

## ソースの地図

| ファイル | 中身 | 関連ページ |
|---|---|---|
| `src/main.odin` | イベントループ、タブ・分割、入力、選択、検索、アニメーション | [アーキテクチャ](#/architecture) |
| `src/term.odin` | VT パーサ、画面バッファ、リフロー、書記素 | [VT パーサ](#/vt-parser)、[リフロー](#/reflow) |
| `src/render.odin` | フォントアトラス、シェーピング、OpenGL 描画 | [GPU 描画](#/rendering)、[フォント](#/fonts) |
| `src/graphics.odin` | Kitty graphics、Sixel | [Kitty graphics と Sixel](#/graphics-protocol) |
| `src/keys.odin` | キーバインド、Kitty キーボードプロトコル | [キーボード・IME](#/input) |
| `src/agent.odin` | AI エージェントの検出、サイドバー、`ctl` | [AI エージェント](#/agents) |
| `src/config.odin` | 設定パーサ、テーマ | [設定リファレンス](#/config) |
| `src/width.odin` | 文字幅の表 | [Unicode と文字幅](#/unicode) |
| `src/platform_*.odin` | PTY、ソケット（OS ごと） | |
| `src/term_test.odin` | テスト | |

## 変更の作法

- **テストを書く**: パーサや画面の変更は、`term_test.odin` に「バイト列を流して、セルの中身を確かめる」テストを足す。GUI がなくても動く
- **ロックを短く**: `t.mu` を持ったまま重い処理（シェーピング、ファイル I/O）をしない
- **入力は信用しない**: エスケープシーケンスの引数・長さには上限を付ける（[セキュリティモデル](#/security)）
- **省電力**: 新しいアニメーションやタイマーは、動いていないときに起床しないこと
- **コメントは「なぜ」だけ**: 何をしているかはコードで分かるように書く
- Windows でも型チェックが通ること: `odin check src -target:windows_amd64`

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
