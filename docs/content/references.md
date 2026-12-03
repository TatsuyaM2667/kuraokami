# 参考文献

> [!LEARN]
> - ターミナルを深く学ぶための一次資料
> - kuraokami の実装で参照した仕様・論文・実装

## 規格と仕様

| 資料 | 内容 |
|---|---|
| [ECMA-48](https://ecma-international.org/publications-and-standards/standards/ecma-48/) | 制御機能の規格（CSI、SGR などの元） |
| [XTerm Control Sequences](https://invisible-island.net/xterm/ctlseqs/ctlseqs.html) | 事実上の標準。xterm の全シーケンス |
| [VT100.net](https://vt100.net/) | DEC の端末のマニュアル（VT100〜VT520） |
| [A parser for DEC's ANSI-compatible video terminals](https://vt100.net/emu/dec_ansi_parser) | Paul Williams による状態機械。kuraokami のパーサの土台 |
| [Kitty graphics protocol](https://sw.kovidgoyal.net/kitty/graphics-protocol/) | 画像の送信と配置 |
| [Kitty keyboard protocol](https://sw.kovidgoyal.net/kitty/keyboard-protocol/) | 曖昧さのないキー入力 |
| [Synchronized output](https://gist.github.com/christianparpart/d8a62cc1ab659194337d73e399004036) | mode 2026 |
| [OSC 8 hyperlinks](https://gist.github.com/egmontkob/eb114294efbcd5adb1944c9f3cb5feda) | ターミナルのリンク |
| [Semantic prompts (OSC 133)](https://gitlab.freedesktop.org/Per_Bothner/specifications/blob/master/proposals/semantic-prompts.md) | シェル統合の印 |

## Unicode

| 資料 | 内容 |
|---|---|
| [UAX #11 East Asian Width](https://www.unicode.org/reports/tr11/) | 全角・半角・曖昧幅 |
| [UAX #29 Text Segmentation](https://www.unicode.org/reports/tr29/) | 書記素クラスタ |
| [UTS #51 Unicode Emoji](https://www.unicode.org/reports/tr51/) | 絵文字の表示と ZWJ 列 |
| [Unicode in terminals（Mode 2027）](https://github.com/contour-terminal/terminal-unicode-core) | 書記素単位の幅計算の提案 |

## 実装

| 実装 | 学べること |
|---|---|
| [xterm](https://invisible-island.net/xterm/) | すべての基準 |
| [kitty](https://github.com/kovidgoyal/kitty) | GPU 描画、独自プロトコル |
| [Alacritty](https://github.com/alacritty/alacritty) / [vte (Rust)](https://github.com/alacritty/vte) | 小さく速いパーサ |
| [WezTerm](https://github.com/wezterm/wezterm) | 多機能、多重化 |
| [Ghostty](https://github.com/ghostty-org/ghostty) | 現代的な設計、Zig |
| [foot](https://codeberg.org/dnkl/foot) | Wayland ネイティブ、省電力 |
| [st](https://st.suckless.org/) | 最小の実装。全体を 1 日で読める |

## ライブラリ

| ライブラリ | 用途 |
|---|---|
| [Odin](https://odin-lang.org/docs/) | 実装言語 |
| [SDL3](https://wiki.libsdl.org/SDL3/) | ウィンドウ、入力、IME |
| [FreeType](https://freetype.org/freetype2/docs/) | グリフのラスタライズ |
| [fontconfig](https://www.freedesktop.org/wiki/Software/fontconfig/) | フォントの検索と代替 |
| [kb_text_shape](https://github.com/JimmyLefevre/kb) | テキストシェーピング |

## 読み物

- [The TTY demystified](https://www.linusakesson.net/programming/tty/) — TTY・PTY・セッション・シグナルの全体像
- [Anatomy of a Terminal Emulator](https://poor.dev/blog/terminal-anatomy/) — ターミナルの構成要素
- [Text Rendering Hates You](https://faultlore.com/blah/text-hates-you/) — 文字描画の難しさ
