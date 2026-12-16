# fastfetch とロゴ

> [!LEARN]
> - 起動時に fastfetch が表示される仕組み（シェルの前に一度だけ実行）
> - ロゴを ASCII アート・画像・GIF・動画に変える方法
> - 動くロゴを kuraokami 自身が再生する仕組みと、電池への配慮

## 起動時の表示

kuraokami は、**最初のタブを開いたときに一度だけ** `fastfetch` を実行し、そのあと普段のシェルに切り替えます。

```ini
startup-fetch = true             # 既定
fetch-command = fastfetch        # 引数も書ける: fastfetch -c ~/my.jsonc
```

- `fastfetch` が見つからなければ何もしません（エラーにはなりません）
- 2 枚目以降のタブや分割では表示されません
- `kuraokami -e コマンド` でコマンドを指定したときも表示されません

> [!DEEPDIVE] シェルの「前」に実行する方法
> kuraokami は、最初のタブで次のようなコマンドを起動します。
>
> ```sh
> /bin/sh -c '(サイズが落ち着くのを待つ); fastfetch --logo ...; exec "$0" "$@"' /usr/bin/zsh
> ```
>
> - `exec "$0" "$@"` は、`sh` 自身を本来のシェル（`$0` = zsh）に**置き換え**ます。プロセスが増えず、fastfetch には `$0` を通して「本当のシェルは zsh」と伝わります
> - **サイズ待ち**: タイル型ウィンドウマネージャ（River、sway、i3 など）では、ウィンドウが開いた直後に一度サイズが変わります。小さいサイズで描いた fastfetch がすぐに折り返されると崩れるので、`stty size` が 2 回続けて同じ値になるまで（最大約 0.6 秒）待っています

## ロゴを変える

```ini
fetch-logo = kuraokami
```

| 値 | 表示されるもの |
|---|---|
| （空）/ `default` | fastfetch の標準ロゴ（OS のロゴ） |
| `none` | ロゴなし |
| `kuraokami` / `crystal` | kuraokami 内蔵の ASCII アート |
| `arch` / `freebsd` / `debian` など | fastfetch 内蔵のロゴ（`fastfetch --list-logos` で一覧） |
| `~/art.txt`（`.txt` `.ascii` `.ans`） | 自作の ASCII アート |
| `~/pic.png`（`.jpg` `.bmp` `.tga` `.qoi`） | **画像** |
| `~/anim.gif`（`.webp` `.apng` `.mp4` `.webm` `.mkv` `.mov` `.avi` `.m4v`） | **動くロゴ**（ffmpeg が必要） |

### 自作の ASCII アート

fastfetch の書式で、`$1`〜`$9` で色を切り替えられます。

```text title="~/art.txt"
$1   /\_/\
$2  ( o.o )
$1   > ^ <
```

### 画像と大きさ

```ini
fetch-logo = ~/Pictures/icon.png
fetch-logo-size = 30x14       # 幅 x 高さ（文字のマス数）
```

画像は [Kitty graphics プロトコル](#/graphics-protocol) で表示されます。縦横比を保ったまま `fetch-logo-size` の枠に収まります。

PNG 以外の静止画（JPEG など）は、kuraokami が Odin の標準ライブラリで読み込み、PNG に変換してキャッシュ（`~/.cache/kuraokami/`）してから fastfetch に渡します。fastfetch が PNG しか直接扱えない環境でも表示できるようにするためです。

### 動くロゴ（GIF・動画）

```ini
fetch-logo = ~/Videos/dragon.mp4
fetch-logo-animate-seconds = 30   # 再生する秒数。0 で無限
```

`ffmpeg` が必要です。fastfetch 自身は動画を扱えないので、**kuraokami が再生**しています。

1. まず ffmpeg で**最初の 1 コマだけ**取り出して PNG にし、fastfetch に渡す（起動を待たせない）
2. 裏のスレッドで、残りのコマ（最大 12 秒分、毎秒 15 コマ）を ffmpeg で一気に取り出す
3. 取り出し終わったら、画面に出ている最初のコマの画像を**差し替え続ける**

```text
ffmpeg -i dragon.mp4 -vf "fps=15,scale=W:H:force_original_aspect_ratio=decrease,format=rgba,pad=..." -f rawvideo -pix_fmt rgba -
```

> [!NOTE]
> 省電力のため、動くロゴは次のときに止まります（最後のコマは残ります）。
> - `fetch-logo-animate-seconds` 秒たったとき
> - ロゴがスクロールして画面の外に出たとき（戻ると再開）
> - 別のタブを見ているとき
>
> 画像は最大 360×360 ピクセルに縮小されます。コマは無圧縮の RGBA で持つので、最悪で 360 × 360 × 4 バイト × 180 コマ ≈ 93 MB です。既定の `30x14` なら通常は 50〜60 MB 程度です。メモリを節約したいときは `fetch-logo-size` を小さくしてください。

> [!PITFALL]
> 動くロゴは**起動から一定時間のアニメーション**です。「ずっと動く壁紙」のような使い方を想定していないので、長い動画を指定しても先頭 12 秒だけが繰り返されます。

## 詳解: ロゴの処理の流れ

### 静止画

```text
画像ファイル ─▶ Odin の core:image で復号 ─▶ 640 px 以内に縮小（ボックスフィルタ）
           ─▶ PNG に書き出して ~/.cache/kuraokami/logo-<FNV-1a(パス)>.png に保存
           ─▶ fastfetch に「この PNG を Kitty 方式で表示」と指示
```

- **キャッシュの名前**は、元のパスの FNV-1a 64 ビットハッシュです。同じ画像なら 2 回目以降は変換しません（元の画像を差し替えても名前が同じなら作り直さないので、差し替えたときはキャッシュを消してください）
- **ボックスフィルタ**は、縮小後の 1 画素に対応する元の画素の平均をとる、最も単純な縮小方法です。拡大はしません。ロゴのような小さな表示では、より高度なフィルタ（Lanczos など）との差はほとんど見えません
- PNG にするのは、fastfetch が Kitty 方式で確実に扱える形式だからです

### 動くロゴ

| 段階 | 処理 |
|---|---|
| 1. 最初のコマ | ffmpeg で 1 コマ目を PNG にして、fastfetch で配置する（ここまでは静止画と同じ） |
| 2. 全コマの復号 | **別スレッド**で ffmpeg を起動し、15 fps、表示の大きさ（セル数 × セルの画素数。1 辺 360 px まで）の RGBA の生データとして、最初の 12 秒分のコマを読む |
| 3. 差し替え | 画面に見えている配置の画像の画素を、時刻に応じたコマで上書きする。GPU のテクスチャは、画像の `version` が変わったときだけ転送し直す |
| 4. 停止 | `fetch-logo-animate-seconds`（既定 30 秒）を過ぎたら、今のコマのまま止める |

**メモリ**は、1 コマ = 幅 × 高さ × 4 バイトで、全コマを持ちます。ffmpeg に `-t 12` を渡して読む長さを 12 秒に限っているので、最大でも 360 × 360 × 4 B × 15 fps × 12 秒 ≈ 93 MB です。12 秒より長い動画は、最初の 12 秒を繰り返します。

**起床**は、ロゴが画面に見えているときだけです。スクロールして見えなくなると、`logo_anim_tick` は「何もしない」（起床なし）を返します。見えている間も、次のコマの時刻（1/15 秒ごと）にだけ起きます。

**時刻の計算**は、開始時刻からの経過時間 × fps でコマ番号を決めます（`total % コマ数`）。フレームが遅れても、遅れた分のコマを飛ばして実時間に追いつくので、再生速度がずれません。

## fastfetch 自体の設定

表示する項目（CPU、メモリ、色ブロックなど）は fastfetch の設定で変えます。kuraokami の設定ではありません。

```sh
fastfetch --gen-config                # ~/.config/fastfetch/config.jsonc を作る
fastfetch --print-structure           # 使える項目の一覧
```

```jsonc title="~/.config/fastfetch/config.jsonc（例）"
{
  "modules": ["title", "separator", "os", "kernel", "shell", "terminal", "cpu", "memory", "colors"]
}
```

`fetch-logo` を設定すると、fastfetch の設定にあるロゴ指定より**優先**されます（kuraokami がコマンドラインで `--logo` を渡すため）。
