# トラブルシューティング

> [!LEARN]
> - よくある症状と、その原因・直し方
> - 問題を切り分けるための手順と、報告に添える情報

## 切り分けの基本

```sh
kuraokami --version
# 設定を一時的に空にして起動（設定が原因かを確かめる）
XDG_CONFIG_HOME=$(mktemp -d) kuraokami
# シェルの設定が原因かを確かめる
kuraokami -e sh
```

設定を空にして直るなら設定、`-e sh` で直るならシェルの設定（`.zshrc` など）が原因です。

## 起動しない

| 症状 | 原因と対策 |
|---|---|
| `error while loading shared libraries: libSDL3.so.0` | SDL3 が入っていない。ディストリのパッケージ（`sdl3`、`libsdl3-0` など）を入れる |
| `kuraokami: no OpenGL 3.3 or OpenGL ES 3.0` で終了 | 古い GPU・仮想マシン・リモートデスクトップ。`renderer = gles` を試す。それも駄目なら `LIBGL_ALWAYS_SOFTWARE=1 kuraokami`（Mesa のソフトウェア描画） |
| 文字が豆腐（□）になる | 等幅フォントが見つからない。`fc-list :spacing=mono` で確認し、`font-family` に実在する名前を書く |
| 日本語だけ豆腐 | 日本語フォントがない。`noto-fonts-cjk` などを入れる（[フォント](#/fonts)） |

## 表示がおかしい

| 症状 | 原因と対策 |
|---|---|
| Powerline 記号やアイコンがずれる・欠ける | Nerd Font が入っていない。`JetBrainsMono Nerd Font` などを入れる（罫線・ブロック・点字は kuraokami が自分で描くので、フォントに関係しない） |
| ある記号の幅が 1 か 2 か食い違い、行が崩れる | アプリとターミナルで文字幅表の版が違う（[Unicode と文字幅](#/unicode)）。多くは曖昧幅の文字 |
| SSH 先で色が出ない・キーがおかしい | 先方に `xterm-256color` の terminfo はあるはず。`TERM` を確認する |
| 背景が透けすぎる | `background-opacity = 1` |
| 画面が更新されない | アプリが同期出力（mode 2026）を解除し忘れている可能性。kuraokami は 1 秒で再開する。それでも止まるならアプリを `Ctrl+C` |

## 入力がおかしい

| 症状 | 原因と対策 |
|---|---|
| 日本語が入力できない | IME の環境変数（`XMODIFIERS=@im=fcitx` など）。Wayland なら fcitx5 / IBus が text-input-v3 に対応しているか |
| 変換候補の窓が離れた場所に出る | コンポジターが text-input の位置を無視している。Wayland の一部の WM で起きる |
| あるキーがアプリに届かない | kuraokami のキーバインドが使っている。`keybind = ctrl+shift+x=unbind` で外す |
| `Ctrl+Backspace` で単語が消えない | zsh プリセットを使っていない。`bindkey '^H' backward-kill-word` を `.zshrc` に |
| 記号がアプリで打てない | Kitty キーボードプロトコルを使うアプリ。kuraokami を最新にする |

## シェル統合・エージェント

| 症状 | 原因と対策 |
|---|---|
| `Ctrl+Shift+↑` でプロンプトに飛べない | シェル統合が効いていない。zsh / bash / fish 以外のシェル、または `shell-integration = false` |
| 新しいタブが元のディレクトリで開かない | OSC 7 が届いていない（シェル統合）。SSH 先では先方にも統合が必要 |
| エージェントが検出されない | `ctl list` でエージェント欄を確認。コマンド名が違うなら `agent-commands` に追加 |
| 状態が「作業中」のまま | 出力が 1.5 秒以上止まれば戻る。止まらないアニメーションを出すツールは `kuraokami agent-state` で明示する |
| `kuraokami ctl` が `KURAOKAMI_SOCKET is not set` | kuraokami の外（他のターミナル、tmux の中など）で実行している |

## 詳解: 再現と診断の道具

### 表示の不具合を、ウィンドウなしで再現する

表示の不具合の多くは「あるバイト列を受け取った後の画面の状態」の問題です。ウィンドウを使わずに再現できます。

1. **バイト列を記録する**: `script -q -c '問題のコマンド' out.log`（`out.log` にターミナルへの出力がそのまま入る）
2. **最小にする**: `out.log` を半分ずつ削り、症状が残る最小の部分を探す（二分探索。1 MB のログでも 20 回ほどで数十バイトまで縮む）
3. **テストにする**: 最小のバイト列を `term_test.odin` の `feed(t, "...")` に入れ、期待する画面を `line_text` で確かめる。GUI なしで `odin test` だけで再現できる

### 描画の結果を画像で確かめる

```sh
SDL_VIDEODRIVER=offscreen KURAOKAMI_SHOT=/tmp/frame.png ./kuraokami -e sh -c 'printf "..."; sleep 1'
```

- `SDL_VIDEODRIVER=offscreen` は、画面に出さずに描く（ディスプレイのない環境や CI でも動く）
- `KURAOKAMI_SHOT` は、毎フレームを PNG に書く
- 描画の不具合（色、フォント、位置）を、目視ではなく画像の比較で確かめられる

### 原因の場所を絞る

| 疑い | 確かめ方 |
|---|---|
| 設定 | `XDG_CONFIG_HOME=$(mktemp -d) kuraokami`（空の設定で起動） |
| シェルの設定 | `kuraokami -e sh`（統合もプリセットもない素のシェル） |
| GPU ドライバ | `renderer = gles`、または `LIBGL_ALWAYS_SOFTWARE=1`（Mesa のソフトウェア描画）。これで直るならドライバの問題 |
| フォント | `font-family = monospace`、`fc-match monospace` で実際に選ばれるフォントを確認 |
| 入力 | `kuraokami -e cat -v`（押したキーがどんなバイト列になるかを表示） |
| PTY の読み書き | `strace -f -e trace=read,write -p <pid>`（Linux） |
| 性能 | `./build.sh debug` の後に `perf record -g` と `perf report`（[パフォーマンス](#/performance)） |
| どのコミットで壊れたか | `git bisect`。各段階で上の最小のテストを走らせれば、自動化できる（`git bisect run`） |

## 報告するとき

[GitHub の Issue](https://github.com/TatsuyaM2667/kuraokami/issues) に、次を添えてください。

- `kuraokami --version`、OS とディストリ、Wayland / X11、GPU
- 再現手順（できれば `printf` で再現できる最小のバイト列）
- 設定ファイルの関係する部分

> [!TIP]
> 表示の不具合は、`script -q -c '問題のコマンド' out.log` で出力を記録して添付すると、開発者の手元で同じバイト列を再生できます。
