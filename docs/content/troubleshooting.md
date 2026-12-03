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
| 罫線や Powerline 記号がずれる・欠ける | Nerd Font が入っていない。`JetBrainsMono Nerd Font` などを入れる |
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

## 報告するとき

[GitHub の Issue](https://github.com/TatsuyaM2667/kuraokami/issues) に、次を添えてください。

- `kuraokami --version`、OS とディストリ、Wayland / X11、GPU
- 再現手順（できれば `printf` で再現できる最小のバイト列）
- 設定ファイルの関係する部分

> [!TIP]
> 表示の不具合は、`script -q -c '問題のコマンド' out.log` で出力を記録して添付すると、開発者の手元で同じバイト列を再生できます。
