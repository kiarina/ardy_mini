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
- `onnxruntime_ffi`（agent の `tasks/onnxruntime-ffi-package.md`。別のエージェントが並行して作っている）に依存する予定。口が固まるまでは依存しない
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
6. [ ] 何体まで同時に作れるかを測る。**Mac の CPU は済み**（下の「進捗」と README）。**Windows（DirectML）は未**（`onnxruntime_ffi` の実装をつないでから、親のタスクが別の PC で測る）
7. [ ] ライセンス: 写したコードは Apache-2.0 のまま（済み。元の `LICENSE`・`NOTICE` は `third_party/ardy-mini/`、各ファイルの頭に SPDX と写した元・変えたこと）。
   README の冒頭に非公式・出どころ・「Built with Meta Llama 3」・NVIDIA の表示・`MODEL_TERMS.md` への入り口（済み）。
   **残り: 公開の文面と版をオーナーに見せてから pub.dev に出す**
8. [ ] **`onnxruntime_ffi` の実装（`ArdyBackend`）をつなぐ。** その口が固まったら、`example/fonnx_backend.dart` と同じ形の実装を足す。
   置き場所は、(a) `onnxruntime_ffi` に依存する別の library（`package:ardy_mini/onnxruntime_ffi_backend.dart`）にして既定にする、(b) example に置く、のどちらか。
   (a) なら fonnx の例は外してよい。CPU と DirectML を選べるようにし、golden のテストもそれで流す
9. [ ] Windows で golden のテスト（許す差 5e-4、接地は一致）と、DirectML で何体まで同時に作れるか（`benchmark/concurrency.dart`）を測り、README と下の「進捗」に足す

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
- `dart pub publish --dry-run`: 0 warnings（117 KB）

## 未検証の懸念

- Windows・Linux・iOS・Android では動かしていない（lab では Windows x64 で同じ写しが動いた）
- fp16 版は試していない（`ArdyModelSource(variant: 'fp16')` で取れるはずだが未確認）
- ロックのファイルは別のプロセスどうしにしか効かない（macOS・Linux の fcntl のロックはプロセス単位）。同じプロセスの 2 つの isolate が同時に `ensure` すると重なりうる
- `example/fonnx_backend.dart` は fonnx の `src/`（公開の API でない）を使う。fonnx の版を上げると壊れうる

## 踏んだ落とし穴

- `vrm-retarget.ts` の `sampleGlobalJointRotations` は結果を `Float32Array` に書くので、大域の回転が float32 に丸まる（上の「進捗」）
- ダウンロードで `await for` で受けて `IOSink.add` すると、ディスクを待たずにメモリへ溜まる。`addStream` で書く
- Hugging Face の `resolve` は CDN へ 302 で飛ばす。Range を付け直すため、リダイレクトは自分でたどる

## 次の一手

1. `onnxruntime_ffi` の口が固まったら、手順 8 の実装をつなぐ
2. Windows で golden と同時の体数を測る（手順 9）
3. 公開の文面（README・pubspec の説明・版 `0.1.0`）と dry-run の結果をオーナーに見せ、了承を得てから pub.dev に出す
