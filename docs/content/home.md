# kuraokami

<div class="hero">
<img class="hero-logo" src="assets/logo.svg" alt="kuraokami のロゴ">
<div class="hero-title">kuraokami</div>
<div class="hero-sub">軽く、速く、静かで、美しい。<br>Odin で書かれた GPU ターミナルエミュレーター。</div>
<div class="hero-actions">
<a class="btn primary" href="#/quickstart">クイックスタート</a>
<a class="btn secondary" href="#/introduction">kuraokami とは</a>
<a class="btn secondary" href="#/architecture">内部構造を読む</a>
</div>
</div>

![kuraokami の画面。リガチャ、絵文字、日本語、シェーダー](assets/screenshot.png)

## このドキュメントの歩き方

このドキュメントは、**ターミナルを初めて触る人**が読み始めて、最後には**ターミナルエミュレーターを自分で書ける・研究できる**ところまで到達できるように構成しています。上から順に読めば、自然に難易度が上がっていきます。

<div class="cards">
<a class="card" href="#/terminal-basics"><div class="card-title">1. 基礎を知る</div><p>ターミナル・シェル・TTY・PTY の違いから。コマンドを打ったときに裏で何が起きているか。</p></a>
<a class="card" href="#/everyday"><div class="card-title">2. 毎日使う</div><p>タブ、分割、検索、コマンドパレット、IME。手に馴染ませるための操作集。</p></a>
<a class="card" href="#/config"><div class="card-title">3. 自分のものにする</div><p>全設定・全キーバインド・全制御シーケンスのリファレンス。</p></a>
<a class="card" href="#/architecture"><div class="card-title">4. 中身を理解する</div><p>VT パーサ、リフロー、Unicode、フォント、GPU 描画、IME、セキュリティを実装レベルで。</p></a>
<a class="card" href="#/internals"><div class="card-title">5. 研究する</div><p>GC なしで速い理由、データ配置、SIMD、並行性の論証、計測の方法論。各ページの「詳解」節と参考文献へ。</p></a>
</div>

## kuraokami の特徴

| | |
|---|---|
| **速い** | 50 MB のテキストを約 0.7〜0.8 秒で処理。描画は PTY の読み取りを止めない設計 |
| **軽い** | 単一バイナリ約 2.3 MB。直接依存は SDL3・FreeType・fontconfig・libc のみ |
| **静か（省電力）** | 何も起きていないときは完全に眠る。タイマーもポーリングもない |
| **美しい** | すりガラスの半透明、カーソルの残像、スムーススクロール、カスタムシェーダー |
| **日本語に強い** | IME のインライン変換、全角幅、書記素クラスタ、フォントの自動フォールバック |
| **画像・動画** | Kitty graphics protocol と Sixel。fastfetch のロゴに GIF や動画も |
| **シェルまで面倒を見る** | zsh / bash / fish の統合。履歴からの予測、略語、`j`、プロンプトまで同梱 |
| **どこでも動く** | Linux / FreeBSD / OpenBSD / NetBSD / macOS / Windows（ConPTY）、OpenGL 3.3 / ES 3.0 |

> [!NOTE]
> kuraokami はまだ若いプロジェクトです。実機で動作確認できているのは Linux（Wayland / X11）です。他の OS は型チェックとビルドの検証までを行っています。
