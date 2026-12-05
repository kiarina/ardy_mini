# ardy_mini（ARDY Mini の Dart ランタイム）を仕上げて pub.dev に出す

完了条件: ARDY Mini（英文から体の動きを作るモデル）を純粋な Dart で動かし、動きを VRM の骨へ写せるこのパッケージを、
元の TypeScript との照合をテストにして macOS・Windows で確かめ、`onnxruntime_ffi` の実装をつなぎ、オーナーの了承を得て pub.dev に出す。

## 背景

- labs `2026/12/05/ardy-mini-native-onnx`（2026-12-05）で、ARDY Mini の生成の流れ（MiniLM の分かち書き・乱数・DDIM の 10 段・窓の組み直し・量子化・続きの状態）を Dart に写し、
  元の TypeScript（intsuc/ardy-mini@5e9ce2da）と Mac でビット単位で一致させた。このリポジトリはそれをもとに作った（2026-12-05）
- 使い道: Spirits Garden の推論ノードで動きを作り、部屋の姿を動かす（製品の `tasks/canvas.md` の段 7）。flutter_vrm と組み合わせて、ほかの Flutter のアプリでも使える
- 前の lab `2026/11/26/ardy-vrm-agent` では WebView の WebGPU で動かした（2 秒分を M1 Max で 0.7〜1.3 秒、読み込み 53〜119 秒）

## 決まったこと（オーナー、2026-12-05）

- 自前のパッケージにする。リポジトリは `kiarina/ardy_mini`（公開）、名前は `ardy_mini`。説明に「非公式の Dart ランタイム」と書く
- `onnxruntime_ffi`（`kiarina/onnxruntime_ffi`）に依存し、既定の backend にする（2026-12-05 に実装。下の手順 8）
- pub.dev への公開はまだ了承されていない（`dart pub publish --dry-run` まで）

## やること

1. [x] リポジトリを作る（オーナーが作成済み）。英語の README、`AGENTS.md`、`tasks/` を置く（2026-12-05）
2. [x] lab の `engine.dart`・`windows.dart`・`random.dart`・`tokenizer.dart`・`manifest.dart` を移す。口は「モデルを読む（`ArdyRuntime.load`）→ 生成の流れ（`createSession(seed:)`）を作る →
   文と長さで続きを作る（`generate`、塊ごとに `onChunk`）→ 枝分かれ（`branch`）・続きの状態（`continuation` / `restore`、JSON にもできる）」。
   lab で省いていた初めの位置と向き（`initialTranslation` / `initialHeading`）・`reset`・`restore`・CFG と履歴の長さの検査も元の TypeScript から足した
3. [x] モデルを取る口（`ArdyModelStore`）: 固定した commit（`1c21362e`）から取り、コードに固定した `SHA256SUMS` の SHA-256 → `SHA256SUMS` → `model.json` の hash の順に確かめ、
   展開してキャッシュする。`.part` に書いて確かめてから名前を変える。中断したら Range で続きから取る。ロックのファイルで別のプロセスと重ならない。
   条件の文書（`MODEL_TERMS.md`・`NOTICE`・`LICENSES/`・`MODEL_PROVENANCE.json`）も一緒に取る。本物の Hugging Face から取れることを確かめた（約 720 MB、Mac Studio で 26〜36 秒）
4. [x] 元の TypeScript との照合をテストにした（`test/golden_test.dart`、`tool/reference/`）。正解の出力はリポジトリに入れず、`tool/reference/README.md` の手順でその場で作る。
   macOS arm64 ではビット一致を求め、通った（分かち書き 8 例・3 窓の 7 出力と hybrid トークン・乱数の状態・続きの状態の JSON 往復）
5. [x] VRM への写し（`vrm-retarget.ts`）を Dart に移した（`lib/src/vrm_retarget.dart`）。Flutter・flutter_vrm に依存しない。
   照合は、元の TypeScript を Node で動かした値（`tool/reference/src/retarget_expected.ts` → `test/fixtures/retarget_reference.json`）と比べる（下の「進捗」）。
   flutter_vrm の例（`example/flutter_vrm/`）は下の「進捗」
6. [x] 何体まで同時に作れるかを測る。Mac の CPU、Windows の DirectML と CPU で測った（下の「進捗」と README）。
   **ただし Windows の DirectML は GPU のメモリがほかのアプリで埋まった状態の数字**（12 GB 中 11.4 GB）。空いた状態で測り直すのは手順 11
7. [x] ライセンスと公開: 写したコードは Apache-2.0 のまま（済み。元の `LICENSE`・`NOTICE` は `third_party/ardy-mini/`、各ファイルの頭に SPDX と写した元・変えたこと）。
   README の冒頭に非公式・出どころ・「Built with Meta Llama 3」・NVIDIA の表示・`MODEL_TERMS.md` への入り口（済み）。
   0.1.0 を pub.dev に公開した（2026-12-05、オーナーの指示。タグ `v0.1.0`）
8. [x] `onnxruntime_ffi` の実装（`OnnxRuntimeBackend`、`lib/src/onnxruntime_backend.dart`）をつないで既定にした。`ArdyRuntime.load(dir)` で backend を省くとこれ。
   Windows で本体に `DmlExecutionProvider` があれば DirectML、それ以外は CPU。DirectML でセッションが作れなければ CPU に落とす（`fallbackToCpu`、`openedWith`）。
   fonnx の例は別の pubspec の `example/fonnx/` に移した（fonnx と onnxruntime_ffi は同じ名前の `libonnxruntime` を同梱し、1 つのアプリに両方は入らない）
9. [x] Windows で単体テストと golden（DirectML・CPU）を通し、同時の体数を測った（下の「進捗」）
10. [x] `onnxruntime_ffi` の依存を pub.dev の版（`^0.1.1`）へ替えた。CPU のスレッドの既定を `performanceCoreCount()`（P コアと E コアが混ざる CPU では P コアの数）にした。
   Core i9-12900K で 1 窓 0.94〜1.06 秒 → 0.41 秒になり、2 体でも止まらない（`benchmark/results/i9-12900k-pcores-*.json`。GPU のメモリが埋まっていると DirectML（0.49 秒）より CPU が速い）
11. [ ] Windows の GPU のメモリが空いた状態で DirectML の体数を測り直す（lab の 0.05 秒/窓なら 30 体ほどの見込み。未確認）。オーナーのアプリは閉じない。
   空いている時間に測るか、オーナーに頼む

## 進捗

### 2026-12-05

- 単体テスト（モデルなし）: 18 件すべて通る。golden を含めると 21 件（乱数・分かち書き・VRM への写し・モデルの取得をローカルの HTTP サーバーで）
- golden: このリポジトリの `tool/reference/` で正解を作り直し（lab の正解とバイト一致）、`ARDY_MODEL_DIR`・`ARDY_GOLDEN_DIR` を渡して Mac Studio M4 Max で 3 件すべて通る（ビット一致）
- VRM への写しの照合: 4 つの合成の動き（大域の行列・局所の四元数・局所の行列で隣が近いとき・位置だけ）、骨が欠けた VRM、VRM 0 と 1、
  端と小数のフレーム。Dart と TypeScript の差は `Math.hypot` の最後の桁（〜1e-16）だけで、許す差は 1e-12。
  元の TypeScript は大域の回転を `Float32Array` に書くので float32 に丸まる。Dart でも同じに丸めないと 1e-8 ほどずれる（写すときに踏みかけた）
- 何体まで（Mac Studio M4 Max、CPU、fonnx）: `benchmark/concurrency.dart`（前の lab の「同時に何体」と同じ測り方: 20 fps で再生、残り 30 フレームを切ったら 40 フレーム足す、
  動きを変えたら 1 秒先から作り直す。steady 20 秒、changes 40 秒で 1.2 秒おきに 1 体ずつ変える）。
  1 つのモデル（ワーカー 1 つ）で **steady は 16 体まで止まらない、changes は 12 体まで止まらない**（16 体で 1 体あたり平均 0.08 秒 / 40 秒止まった。20 体は steady でも 3.4 秒 / 20 秒）。
  1 窓は中央値 117 ms で体数によらない。ワーカー（モデル）を 2 つにしても増えない（1 窓が 2 倍の 192〜220 ms になる。ONNX Runtime がすでに全コアを使う）。
  指示 → 画面に出るまでは中央値 0.91〜0.97 秒（大半は 1 秒先から切り替える仕組み）。結果の JSON は `benchmark/results/`
- 例: `example/main.dart`（CLI。JSON を書く）は動いた。`example/flutter_vrm/`（Flutter の macOS アプリ。生成は別の isolate、flutter_vrm で Seed-san を動かす）を Mac で build して動かし、手を振る・跳ぶの動きが出るのを撮って確かめた（撮った画像は VRM の絵なのでリポジトリに入れない）。公開物には入れない（`.pubignore`）
- `dart pub publish --dry-run`: 0 warnings（117 KB。onnxruntime_ffi に依存する前）

### 2026-12-05（onnxruntime_ffi へ）

- macOS（M4 Max、CPU）: `onnxruntime_ffi` が同梱する ONNX Runtime 1.32.0 でも、正解（onnxruntime-node 1.31.1）と**ビット一致**した（3 窓の 7 出力と hybrid トークンすべて差 0）。
  正解を 1.32 で作り直す必要はなかった
- Windows（Core i9-12900K + RTX 3080 Ti、デスクトップのセッション、DirectML 版 1.24.4）: 単体テスト 18 件と golden 3 件が通る。
  正解との差の最大は DirectML 9.4e-5（hybrid 2.7e-5）、CPU 1.0e-4（hybrid 5.1e-6）。接地と分かち書きは一致（許す差 5e-4）
- 何体まで（`benchmark/concurrency.dart`、Mac と同じ測り方）:
  - Mac の CPU（onnxruntime_ffi）: 16 体は changes でも止まらない、20 体は止まる（1 窓 115〜116 ms）
  - Windows の DirectML: **4 体**（1 窓 0.37〜0.41 秒）。6 体で steady 3.1 秒 / 20 秒止まる。計測の前後とも `nvidia-smi` で GPU のメモリ 11.4 / 12 GB 使用
    （デスクトップのアプリが多数。WDDM なのでプロセスごとの量は出ない）。10 分おいた 2 回目も同じ状態・同じ速さだった
  - Windows の CPU: **1 体**（1 窓 0.70 秒。2 体にすると 1 窓が 1.0 秒に伸び、止まる）
- 結果の JSON と GPU のメモリの CSV は `benchmark/results/`
- `dart pub publish --dry-run`: git の依存（`onnxruntime_ffi`）があるため失敗する（想定どおり。手順 10）

## 未検証の懸念

- Windows・Linux・iOS・Android では動かしていない（lab では Windows x64 で同じ写しが動いた）
- fp16 版は試していない（`ArdyModelSource(variant: 'fp16')` で取れるはずだが未確認）
- ロックのファイルは別のプロセスどうしにしか効かない（macOS・Linux の fcntl のロックはプロセス単位）。同じプロセスの 2 つの isolate が同時に `ensure` すると重なりうる
- `example/fonnx/lib/fonnx_backend.dart` は fonnx の `src/`（公開の API でない）を使う。fonnx の版を上げると壊れうる

## 踏んだ落とし穴

- `vrm-retarget.ts` の `sampleGlobalJointRotations` は結果を `Float32Array` に書くので、大域の回転が float32 に丸まる（上の「進捗」）
- ダウンロードで `await for` で受けて `IOSink.add` すると、ディスクを待たずにメモリへ溜まる。`addStream` で書く
- Hugging Face の `resolve` は CDN へ 302 で飛ばす。Range を付け直すため、リダイレクトは自分でたどる

## 次の一手

1. **オーナーの作業: pub.dev の発行者を `kiarina.dev` へ移す**（今は個人のアカウントで出ている）
2. GPU が空いた状態で DirectML の体数を測り直す（手順 11。Spirits のアプリ 3 つを止めると GPU のメモリは 0.8 GB になり、1 窓 0.042〜0.050 秒だった。体数は未計測）
3. Windows の CPU（8 スレッド）で 3 体以上を測る
4. Spirits Garden への組み込みは製品 `tasks/canvas.md` の段 7
