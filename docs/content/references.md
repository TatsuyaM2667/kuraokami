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
| [Mouse pointer shapes](https://sw.kovidgoyal.net/kitty/pointer-shapes/) | マウスポインタの形（OSC 22） |
| [Drag and drop protocol](https://sw.kovidgoyal.net/kitty/dnd-protocol/) | プログラムとのドラッグ＆ドロップ（OSC 72） |
| [foot](https://codeberg.org/dnkl/foot) | IME を切り替えるモード（737769）の出どころ |
| [kitty: docks](https://sw.kovidgoyal.net/kitty/layouts/#docks)、[launch wrapper / watchers](https://sw.kovidgoyal.net/kitty/launch/) | ドック、コンテナの引き継ぎ、イベントの参考 |
| [Smooth scrolling](https://github.com/kovidgoyal/kitty/blob/master/docs/smooth-scrolling-protocol.rst)、[Requesting XDG activation tokens](https://github.com/kovidgoyal/kitty/blob/master/docs/misc-protocol.rst) | 画面の一部のなめらかスクロール（OSC 2254）、フォーカスの受け渡し（OSC 5524） |
| [XDG activation](https://wayland.app/protocols/xdg-activation-v1) | Wayland のフォーカスの受け渡し |
| [In-band window resize](https://gist.github.com/rockorager/e695fb2924d36b2bcf1fff4a3704bd83) | 大きさの通知（mode 2048） |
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

## 性能・メモリ管理（論文）

詳しい使いどころは [速さの理論と実装（詳解）](#/internals) を参照してください。

| 資料 | 内容 |
|---|---|
| Tofte & Talpin (1997) *Region-Based Memory Management* | アリーナによる一括解放（フレームごとの `free_all`）の理論 |
| Hertz & Berger (2005) *Quantifying the Performance of Garbage Collection vs. Explicit Memory Management* | GC が明示的な管理と同じ速さを出すのに要るヒープの大きさ |
| Jones, Hosking & Moss (2023) *The Garbage Collection Handbook* | GC の停止・ライトバリア・空間コスト |
| [Drepper (2007) What Every Programmer Should Know About Memory](https://people.freebsd.org/~lstewart/articles/cpumemory.pdf) | キャッシュとメモリ帯域 |
| Lemire & Keiser (2021) *Validating UTF-8 In Less Than One Instruction Per Byte* | SIMD による UTF-8 検証 |
| Warren (2012) *Hacker's Delight* | 1 回の比較で範囲を判定する技法 |
| DeMillo, Lipton & Sayward (1978) *Hints on Test Data Selection* | 変異テスト |
| Mytkowicz et al. (2009) *Producing Wrong Data Without Doing Anything Obviously Wrong!* | 計測の偏り |
| Kalibera & Jones (2013) *Rigorous Benchmarking in Reasonable Time* | 繰り返し計測の設計 |

## 各ページの「詳解」で参照している資料

| 資料 | 使っているページ |
|---|---|
| Coffman, Elphick & Shoshani (1971) *System Deadlocks* | [全体アーキテクチャ](#/architecture)（デッドロックの不在） |
| Herlihy & Shavit (2012) *The Art of Multiprocessor Programming* | [全体アーキテクチャ](#/architecture) |
| Kerrisk (2010) *The Linux Programming Interface* | [ターミナルの基礎知識](#/terminal-basics)、[全体アーキテクチャ](#/architecture) |
| [termios(3)](https://man7.org/linux/man-pages/man3/termios.3.html)、[pty(7)](https://man7.org/linux/man-pages/man7/pty.7.html) | [ターミナルの基礎知識](#/terminal-basics) |
| ITU-T T.416 (1993) | [VT パーサと画面モデル](#/vt-parser)（SGR のコロン形式） |
| The Unicode Standard, Chapter 3.9 | [VT パーサと画面モデル](#/vt-parser)（U+FFFD の置換） |
| [Kuhn (2007) wcwidth()](https://www.cl.cam.ac.uk/~mgk25/ucs/wcwidth.c) | [Unicode と文字幅](#/unicode) |
| Porter & Duff (1984) *Compositing Digital Images*、Blinn (1994) *Compositing, Part 1* | [フォントとシェーピング](#/fonts) |
| [Jylänki (2010) A Thousand Ways to Pack the Bin](https://github.com/juj/RectangleBinPack/blob/master/RectangleBinPack.pdf) | [フォントとシェーピング](#/fonts)（アトラスの詰め方） |
| [Luu (2017) Terminal latency](https://danluu.com/term-latency/)、[Fatin (2015) Typing with pleasure](https://pavelfatin.com/typing-with-pleasure/) | [GPU 描画と省電力](#/rendering) |
| DEC *VT330/VT340 Programmer Reference Manual* | [Kitty graphics と Sixel](#/graphics-protocol) |
| [Fifield (2019) A better zip bomb](https://www.bamsoftware.com/hacks/zipbomb/) | [Kitty graphics と Sixel](#/graphics-protocol) |
| Moore (2003) *Terminal Emulator Security Issues*、CVE-2003-0063 / 2008-2383 / 2022-45063 | [セキュリティモデル](#/security) |
| [WCAG 2.x コントラスト比](https://www.w3.org/TR/WCAG21/#contrast-minimum) | [見た目のカスタマイズ](#/customize) |
| [vttest](https://invisible-island.net/vttest/)、[esctest](https://github.com/ThomasDickey/esctest2) | [制御シーケンス](#/sequences) |
