# アニメーションとシェーダー

> [!LEARN]
> - kuraokami のアニメーション一覧と、それぞれの切り方
> - 「なめらかなのに電池を食わない」ための設計: 動いているときだけ描く
> - 指数平滑とイージングの数式
> - カスタムシェーダー（Ghostty / Shadertoy 互換）の書き方

## アニメーション一覧

| 動き | 時間 | 設定 |
|---|---|---|
| カーソルの移動（なめらかに滑る） | 時定数 25 ms | `cursor-trail` |
| カーソルの残像（尾を引く） | 時定数 60 ms | `cursor-trail` |
| なめらかスクロール | 時定数 45 ms | `smooth-scroll` |
| カーソルの点滅（フェードイン・アウト） | 周期 1 秒 | `cursor-blink` |
| タブ切り替えのスライド＋下線の移動 | 0.25 秒 | `animation` |
| コマンドパレットのスライドイン | 0.18 秒 | `animation` |
| トースト通知のスライド＋フェード | 0.2 秒で出て 4.5 秒で消える | `animation` |
| ベル（画面が一瞬光る） | 0.3 秒 | `visual-bell` |
| 起動時のフェードイン | 0.35 秒 | `animation` |
| fastfetch ロゴの GIF / 動画 | 既定 30 秒 | `fetch-logo-animate-seconds` |
| カスタムシェーダー | 常時（フォーカス中のみ） | `custom-shader-animation` |

```ini title="すべて止めたいとき"
animation = false
```

`animation = false` にすると、すべての動きが**即座に目標値へ飛ぶ**ようになります（`cursor-blink` は別の設定です）。

## 動いているときだけ描く

多くのゲームは毎秒 60 回、変化がなくても画面を描き直します。ターミナルでそれをやると、何もしていないのに CPU と GPU が働き続け、ノート PC の電池が目に見えて減ります。

kuraokami の描画ループは**イベント駆動**です。

```odin title="メインループの考え方（簡略化）"
for running {
    timeout := -1                      // -1 = 何か起きるまで無期限に眠る
    if anim_tick(dt) do timeout = 0    // アニメ中なら次のフレームへ
    if blink_ms >= 0 do timeout = min(timeout, blink_ms)  // 次の点滅の切り替わりまで
    if logo_ms  >= 0 do timeout = min(timeout, logo_ms)   // 次の GIF のコマ
    if agent_ms >= 0 do timeout = min(timeout, agent_ms)  // エージェント状態の再判定
    if timeout < 0 do sdl.WaitEvent(&e)          // ← ここで OS に CPU を返す
    else do sdl.WaitEventTimeout(&e, timeout)
    ...
}
```

- 何も動いていなければ `timeout = -1` で、**キー入力か PTY からの出力が来るまで一切起きません**。アイドル時の CPU 使用率は 0% です
- カーソルの点滅も「次に見た目が変わる時刻」まで眠ります。点滅中の「表示している 0.5 秒」の間は 1 度も起きません
- 30 秒間なにも操作しないと点滅をやめ、完全に眠ります
- フェードしている 0.1 秒の間だけ、毎フレーム描きます

> [!DEEPDIVE] PTY の出力はどうやってループを起こすのか
> PTY の読み取りは別スレッドで行っています（[全体アーキテクチャ](#/architecture)）。読み取りスレッドはデータを解析して画面を更新した後、SDL に**ユーザーイベントを 1 つ投げ**、眠っている `WaitEvent` を起こします。
>
> 大量の出力が来たときに毎回イベントを投げると、イベントキューがあふれます。そこで `wake_pending` という原子変数を使い、「まだ処理されていない起床通知があるなら投げない」ようにしています。何万回の読み取りがあっても、UI スレッドの起床は描画できる回数にまとまります。

## 数式: 指数平滑とイージング

### 指数平滑（カーソル・スクロール）

カーソルやスクロールは、目標が途中で変わっても自然に追いかける必要があります。そこで「残りの距離の一定割合ずつ近づく」**指数平滑**を使っています。

```odin title="src/main.odin"
approach :: proc(cur, target: f32, dt, tau: f64, snap: f32) -> f32 {
	if !cfg.animation || abs(target - cur) < snap do return target
	k := f32(1 - math.exp(-dt / tau))
	return cur + (target - cur) * k
}
```

`dt` は前のフレームからの経過時間、`tau`（τ）は時定数です。

- 1 フレームで近づく割合が `1 − e^(−dt/τ)` なので、**フレームレートに依存しません**。60 Hz でも 144 Hz でも、同じ時間で同じだけ動きます（「毎フレーム 20% 近づく」と書くと、高リフレッシュレートの画面で速くなってしまう）
- τ 秒後に残りの距離は `1/e ≈ 37%`、3τ 秒で 5% になります。カーソルの τ = 25 ms なら、およそ 75 ms で目標に着きます
- 残りが `snap`（0.5 ピクセル）未満になったら目標値にぴったり合わせます。これが無いと、永遠に「ほんの少しだけ動いている」状態が続き、ループが眠れなくなります

残像は、本体（`cur_vis`）を時定数 60 ms で追いかける**もう 1 つの点**です。本体より遅れて追従するので、その間を塗ると尾を引いたように見えます。

### イージング（タブ・パレット・トースト）

始まりと終わりが決まっている動きには、3 次の **ease-out** を使います。

```odin title="src/main.odin"
ease_out :: proc(p: f64) -> f32 {
	q := clamp(p, 0, 1)
	return f32(1 - (1 - q) * (1 - q) * (1 - q))
}
```

`p` は 0（開始）から 1（終了）までの進み具合です。`1 − (1 − p)³` は最初に速く動き、最後にゆっくり止まります。物が摩擦で止まるときの動きに近いので、UI では自然に見えます。

### 点滅

```text
時刻（周期 1 秒）  0.0 ─── 0.5 ── 0.6 ──────── 0.9 ── 1.0
不透明度             1   (表示)   ↘ 0  (非表示)   ↗ 1
```

カチカチと切り替わるのではなく、0.1 秒かけてフェードします。キーを打つと周期がリセットされ、打っている間はカーソルが常に見えます。

## カスタムシェーダー

画面全体に**後処理のエフェクト**をかけられます。

```ini
custom-shader = builtin:aurora     # 組み込み
custom-shader = ~/shaders/my.glsl  # 自作のファイル
custom-shader-animation = true     # iTime を進めて毎フレーム描く（フォーカス中のみ）
```

| 組み込み | 効果 |
|---|---|
| `builtin:crt` | ブラウン管風。画面のゆがみ、色収差、走査線、四隅を暗くする、かすかなちらつき |
| `builtin:aurora` | **背景の部分にだけ**オーロラが流れる。文字には重ならない |
| `builtin:cursor-glow` | カーソルの周りがほのかに光り、移動した瞬間にふわっと強くなる |

コマンドパレットで「シェーダー」と打つと、その場で切り替えて試せます。

### 書き方

kuraokami のシェーダーは **Shadertoy / Ghostty と同じ形式**です。`mainImage` 関数を 1 つ書きます。

```glsl title="~/shaders/invert-edges.glsl"
void mainImage(out vec4 fragColor, in vec2 fragCoord) {
    vec2 uv = fragCoord / iResolution.xy;
    vec4 term = texture(iChannel0, uv);          // ターミナルの描画結果
    float edge = smoothstep(0.4, 0.5, abs(uv.x - 0.5));
    fragColor = vec4(mix(term.rgb, 1.0 - term.rgb, edge), term.a);
}
```

使える変数（uniform）:

| 名前 | 型 | 内容 |
|---|---|---|
| `iResolution` | `vec3` | 画面の大きさ（ピクセル） |
| `iTime` / `iTimeDelta` | `float` | 起動からの秒数 / 前フレームからの秒数 |
| `iFrame` | `int` | フレーム番号 |
| `iMouse` | `vec4` | マウス位置 |
| `iChannel0` | `sampler2D` | **ターミナルの描画結果**（これを加工する） |
| `iCurrentCursor` / `iPreviousCursor` | `vec4` | カーソルの位置と大きさ `(x, y, 幅, 高さ)` |
| `iCurrentCursorColor` / `iPreviousCursorColor` | `vec4` | カーソルの色 |
| `iTimeCursorChange` | `float` | カーソルが最後に動いた時刻 |

> [!PITFALL]
> 出力のアルファ（`fragColor.a`）は `term.a` をそのまま返してください。ここを `1.0` にすると、ウィンドウの透明度が失われます。

> [!NOTE]
> Ghostty 用に書かれたシェーダーはそのまま動くことが多いです。読み込みに失敗すると、GLSL のコンパイルエラーがトーストに表示され、シェーダーなしで描画を続けます。OpenGL ES 3.0 で動いているとき（`renderer = gles`）は、kuraokami が自動で ES 用のヘッダーを付けます。

> [!DEEPDIVE] 後処理の流れ
> シェーダーが有効なとき、kuraokami は画面に直接描かず、まず**オフスクリーンのテクスチャ**（FBO）に描きます。次に、画面全体を覆う三角形を 1 枚だけ描き、そのテクスチャを `iChannel0` としてユーザーのシェーダーに渡します。
>
> 全画面を覆うのに四角形（三角形 2 枚）ではなく**大きな三角形 1 枚**を使うのは、頂点バッファが要らず（頂点番号 `gl_VertexID` から座標を計算できる）、対角線上のピクセルを 2 回処理する無駄もないためです。
>
> ```glsl
> vec2 p = vec2((gl_VertexID << 1) & 2, gl_VertexID & 2);   // (0,0) (2,0) (0,2)
> gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
> ```

`custom-shader-animation = true` のときは `iTime` が進み続けるので、**フォーカスがある間は毎フレーム描画**します。電池が気になる場合は `false` にすると、画面に変化があったときだけ描かれます。
