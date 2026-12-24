# インストール

> [!LEARN]
> - OS ごとのインストール方法
> - ソースからビルドする手順と、各ツールの役割
> - インストール後に作られるファイルの場所

## 必要なもの

| 種類 | 必要なもの | 何に使うか |
|---|---|---|
| ビルド | [Odin](https://odin-lang.org/)（dev-2026-11 以降） | kuraokami 本体のコンパイラ |
| ビルド | [Zig](https://ziglang.org/)（無いとき、または失敗したときは `cc`） | 同梱のテキストシェーパー kb_text_shape（C）をビルドするための C コンパイラ |
| ビルド | `clang` | Odin がリンクに使う（Windows 版は Zig がリンクする） |
| 実行 | SDL3 | ウィンドウ、キーボード、IME、クリップボード |
| 実行 | FreeType | フォントの文字を画像に変換（ラスタライズ） |
| 実行 | fontconfig | フォントを名前から探す（Linux / BSD だけ） |
| 実行 | OpenGL 3.3 または OpenGL ES 3.0 | GPU 描画 |
| 任意 | zsh | 同梱のシェル統合とプリセット（強く推奨） |
| 任意 | fastfetch | 起動時のシステム情報表示 |
| 任意 | ffmpeg | fastfetch のロゴに GIF・動画を使う場合 |
| 任意 | libnotify (`notify-send`) | デスクトップ通知（Linux / BSD） |
| 任意 | xdg-utils | リンクを開く（Linux / BSD） |

## Arch Linux（AUR）

```sh
yay -S kuraokami-git      # または paru -S kuraokami-git
```

PKGBUILD はリポジトリの `packaging/aur/kuraokami-git/` にあります。自分でビルドする場合は次のとおりです。

```sh
git clone https://github.com/TatsuyaM2667/kuraokami.git
cd kuraokami/packaging/aur/kuraokami-git
makepkg -si
```

> [!NOTE]
> PKGBUILD は Arch のリポジトリにある `odin` パッケージを使わず、kuraokami の開発に使っている Odin の公式リリース（dev-2026-11）をダウンロードして使います。Odin は標準ライブラリの API がまだ変わることがあるため、バージョンを固定してビルドの再現性を保つためです。

> [!TIP]
> `makepkg` が作るパッケージの版（`r115.d540276` など）は、AUR のページの表示より新しいことがあります。ビルドのときに、最新のコミットから付け直すためです。

## ソースからビルド（Linux / BSD / macOS）

```sh
git clone https://github.com/TatsuyaM2667/kuraokami.git
cd kuraokami
./build.sh          # リリースビルド（-o:speed）
./install.sh        # ~/.local にインストール
```

`./install.sh` は次のものを置きます。

| ファイル | 場所 |
|---|---|
| 実行ファイル | `~/.local/bin/kuraokami` |
| ランチャー用 | `~/.local/share/applications/kuraokami.desktop` |
| クイックターミナル用 | `~/.local/share/applications/kuraokami-quick.desktop` |
| アイコン | `~/.local/share/icons/hicolor/scalable/apps/kuraokami.svg` |

macOS では、代わりにアプリを作ります。

| ファイル | 場所 |
|---|---|
| アプリ（Dock や Spotlight から開ける） | `~/Applications/kuraokami.app` |
| ターミナルから使うためのリンク | `~/.local/bin/kuraokami` |

インストール先は `PREFIX`（macOS のアプリは `APPDIR`）で変えられます。パッケージを作るときは `DESTDIR` も使えます。

```sh
PREFIX=/usr/local sudo ./install.sh            # システム全体に
DESTDIR="$pkgdir" PREFIX=/usr ./install.sh     # パッケージ作成用
./uninstall.sh                                 # 削除
```

> [!TIP]
> `install.sh` は実行ファイルを「コピーしてから名前を変える」方式で置き換えます。そのため、kuraokami を使っている最中でも上書きインストールできます（`Text file busy` になりません）。

### OS ごとの依存パッケージ

```sh title="Arch Linux"
sudo pacman -S sdl3 freetype2 fontconfig zig clang
```

```sh title="FreeBSD"
pkg install odin zig sdl3 freetype2 fontconfig pkgconf
./build.sh && PREFIX=/usr/local ./install.sh
```

```sh title="macOS (Homebrew)"
brew install odin sdl3 freetype zig
```

macOS のフォントは OS 標準の CoreText で探すので、fontconfig は要りません。

```sh title="Chimera Linux"
apk add sdl3 freetype fontconfig clang
```

> [!PITFALL]
> FreeBSD など OS のパッケージに入っている Odin が古い場合、ビルドに失敗することがあります。そのときは [Odin の公式リリース](https://github.com/odin-lang/Odin/releases) か、ソースからビルドした Odin を使ってください。

## Windows

Windows 10 1809 以降（64 ビット）で動きます。必要なのは Odin と Zig と、`curl`・`tar`・`unzip` だけです。Visual Studio や vcpkg は要りません。Git Bash で次のように作ります。Linux や macOS からも同じ手順で作れます。

```sh
./build-windows.sh          # build/kuraokami-windows-x64/ ができる
```

できたフォルダを好きな場所に置き、`kuraokami.exe` を開いてください。インストーラーはなく、レジストリにも書き込みません。

| ファイル | 中身 | 大きさ |
|---|---|---|
| `kuraokami.exe` | 本体。FreeType を中に含む | 約 3.0 MB |
| `SDL3.dll` | SDL の公式配布物。実行に要る唯一の外部ライブラリ | 約 2.9 MB |
| `kuraokami.com` | シェルから `kuraokami ctl` などを使うための小さな入口 | 約 13 KB |

- シェルは PowerShell 7（`pwsh`）、無ければ Windows PowerShell を使います。cmd.exe や Git Bash を使うときは `command = cmd.exe` のように設定します。プロンプトの印と作業フォルダの追跡は PowerShell・cmd・bash で働きます（コマンドの成否は PowerShell と bash だけ）。
- フォントは Windows に入っているもの（Consolas、BIZ UD ゴシックなど）を探します。fontconfig は要りません。
- 設定ファイルは `%APPDATA%\kuraokami\config` です。
- 起動時の fastfetch と、背景のぼかし（`background-blur`）はありません。その設定が書いてあっても読み飛ばすので、Linux と同じ設定ファイルを使えます。
- 通知はクリックしても元のペインに移りません。

> [!PITFALL]
> 確かめたのは [Wine](https://www.winehq.org/) の上までです（テスト、文字入力、分割、`ctl`、通知）。本物の Windows ではまだ動かしていません。Wine の PowerShell は空の置き物なので、PowerShell 用のスクリプトは Linux 版の PowerShell 7 で確かめました。

## OS ごとに中身を分ける

kuraokami は、どの OS のビルドにも**その OS で使うものだけ**を入れています。実行時に OS を調べて切り替えるのではなく、コンパイルのときに他の OS の部分を外します。

| | Linux | FreeBSD など | macOS | Windows |
|---|---|---|---|---|
| フォントを探す | fontconfig | fontconfig | CoreText | レジストリ |
| 端末 | forkpty | forkpty | forkpty | ConPTY |
| `ctl` の通信 | UNIX ソケット | UNIX ソケット | UNIX ソケット | 名前付きパイプ |
| 通知 | `notify-send` | `notify-send` | `osascript` | タスクバーの通知 |
| 含むシェル統合 | zsh / bash / fish | zsh / bash / fish | zsh / bash / fish | PowerShell / cmd / bash |
| 設定の変更に気づく方法 | inotify | フォーカス時 | フォーカス時 | フォーカス時 |
| 背景のぼかし | あり（Wayland） | なし | なし | なし |
| 外部ライブラリ | SDL3、FreeType、fontconfig | SDL3、FreeType、fontconfig | SDL3、FreeType | SDL3 |

設定の一覧（`Ctrl+Shift+P` →「設定」）と、最初に作られる設定ファイルの雛形にも、その OS で働く項目だけが出ます。

### どこまで確かめたか

| OS | 確かめたこと |
|---|---|
| Linux | 実機で毎日使用。テストすべて |
| FreeBSD 15.1 | エミュレーター上でテストすべてと、画面の表示・分割・`ctl`。描画はソフトウェアで、ウィンドウは出していない |
| Windows | Wine 上でテストすべてと、画面・文字入力・分割・`ctl`・通知。実機は未確認 |
| macOS | arm64 用のコンパイルと、Homebrew の SDL3・FreeType とのリンクまで。**まだ一度も動かしていない** |
| OpenBSD / NetBSD | 未確認 |

> [!NOTE]
> FreeBSD と macOS の実行ファイルは、Linux 上でクロスコンパイルして確かめました。それぞれの OS の上で `build.sh` を動かした確認はまだです。

## ビルドで何が起きているか

`build.sh` が行っていることは 3 つだけです。

1. **kb_text_shape のビルド**: `third_party/kbts/src/kb_text_shape.c` を `zig cc`（無ければ `cc`）で `lib/kb_text_shape.a` にコンパイルする。Odin のインストール先には一切書き込まない。
2. **ライブラリの場所を探す**: `pkg-config` と、BSD や Homebrew でよく使われる `/usr/local/lib` などを調べる。`libSDL3.so` の開発用シンボリックリンクが無い環境では `lib/` に作る。
3. **Odin でビルド**: `odin build src -o:speed -define:COMPRESS_OUTPUT_ALLOCATE_MAX=268435456`

最後の `-define` は、圧縮画像を展開するときの上限を 256 MB にしています。悪意のある「解凍爆弾」で メモリを使い果たさないための安全装置です（[セキュリティモデル](#/security) 参照）。

### コンパイルの詳細

| 段階 | 入力 | 出力 | 設定 |
|---|---|---|---|
| C ライブラリ | `kb_text_shape.c`（単一ファイル） | `lib/kb_text_shape.a`（静的ライブラリ） | `-O2 -g0 -fPIC`。`-g0` は、zig cc が既定でデバッグ情報を付け、最終的なバイナリが約 600 KB 増えるのを防ぐため |
| Odin | `src/*.odin`（1 パッケージ） | `kuraokami` | 1 つの翻訳単位として LLVM に渡す。パッケージ全体を見て最適化（関数のインライン化など）できる。リリースでは `-source-code-locations:filename` で、エラー表示用のソースの場所をファイル名だけにし、ビルドしたフォルダのパスを残さない |
| リンク | 上の 2 つ + SDL3、FreeType、fontconfig、libc | 実行ファイル（約 2.6 MB） | SDL3 などは動的リンク |

C ライブラリは、`kb_text_shape.h` が `.a` より新しいときだけ作り直します（`-nt`）。

### ビルドの種類による違い

| | `./build.sh`（release） | `./build.sh debug` |
|---|---|---|
| 最適化 | `-o:speed` | `-o:none` |
| 境界チェック | あり（確かめた一部のループだけ外す。[メモリ安全性](#/security)） | あり（範囲外アクセスで止まる） |
| デバッグ情報 | なし | あり（gdb、perf で関数名と行番号が出る） |
| 用途 | 普段使い | バグ調査、プロファイル |

テスト（`odin test src`）は、境界チェックとメモリの追跡が有効な状態で実行されます。

### 対象の CPU

リリースビルドは x86-64 の基本命令セット（SSE2 まで）を対象にしています。AVX2 のような新しい命令は、**起動時に CPU を調べて**使う部分だけで使います（[速さの理論と実装](#/internals) の 5 章）。そのため、同じバイナリが古い CPU でも新しい CPU でも動きます。`-microarch:native` を付けると手元の CPU に最適化されますが、測った範囲では差はありませんでした（ツールチェーンが新しい CPU の機能名を知らずに失敗することもあります）。

## 動作確認

```sh
kuraokami --version
kuraokami
```

ランチャーから「kuraokami」を検索して起動することもできます。
