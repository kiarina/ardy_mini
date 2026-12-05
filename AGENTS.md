# AGENTS.md

このリポジトリで作業するエージェント向けのガイドラインです。

## 作業前に読むもの

- `README.md`（公開向けの説明。非公式であること・出どころ・ライセンスの表示・API・速さ）
- `lib/ardy_mini.dart` と `lib/src/`（Dart の契約。ここが正典）
- `tasks/`（残っている作業。1 タスク 1 ファイル）
- `CHANGELOG.md`、`NOTICE`、`third_party/ardy-mini/`

実証の来歴は labs の `2026/12/05/ardy-mini-native-onnx`（生成の流れを Dart に写し、元の TypeScript と Mac でビット一致させた lab）と
`2026/11/26/ardy-vrm-agent`（WebView の WebGPU で動かし、VRM へ写した lab。何体まで同時に動くかの測り方もここ）。
この repo はそれをもとに作り（2026-12-05）、以後はここが所有する。lab とは同期しない。最初の利用者は Spirits Garden の推論ノード。

## 設計の決まり

- Flutter に依存しない Dart のパッケージ。flutter_vrm にも依存しない。VRM への写しの出力は「VRM の正規化された骨の局所の回転（骨の名前の文字列）と
  hips の位置」までで、flutter_vrm の `setNormalizedRotation` / `setHipsPosition` にそのまま渡せる（three-vrm と同じ約束。VRM 1.0 のモデル空間）
- **ONNX Runtime の結合は差し替える。** パッケージは `ArdyBackend` / `ArdyGraphRunner`（名前つきの float32・int64 のテンソルでグラフを走らせ、
  float32・bool の出力を受ける）だけを決め、ONNX Runtime のパッケージに依存しない。fonnx の実装は `example/fonnx_backend.dart` に置き、
  依存は dev_dependencies だけ（fonnx の build hook が onnxruntime を取ってくるので、使わない利用者にまで負わせない。fonnx の `src/` を import するので公開の API でもない）。
  `onnxruntime_ffi` の実装（CPU・DirectML）は、その口が固まってから足す（`tasks/ardy-mini-package.md`）
- 写したファイル（`engine.dart`・`windows.dart`・`random.dart`・`skeleton.dart`・`vrm_retarget.dart`）は Apache-2.0 のまま。頭に SPDX と
  「intsuc/ardy-mini@5e9ce2da の何から写し、どう変えたか」を書く。元の `LICENSE`・`NOTICE` は `third_party/ardy-mini/` に置き、`NOTICE` で触れる
- 数値は元の TypeScript とビット単位で合わせる。TypeScript の `Math.fround` と `Float32Array` への書き込みは、Dart では `Float32List` に書く所で
  同じに丸める（`sampleGlobalJointRotations` が float32 に丸めるのもそのため）。乱数の `Math.imul` は 64 ビットの積の下位 32 ビット。
  文のエンコーダーの出力は `[1, 1, 2048]` の形のまま denoiser に渡す
- モデルの重みはパッケージにもリポジトリにも入れない。取る版は `ArdyModelSource.pinned`（commit と `SHA256SUMS` の SHA-256）で固定する。
  `SHA256SUMS` → 各ファイル → `model.json` の hash → 展開したグラフ、の順に確かめる
- 分かち書きの Unicode の表は `tool/unicode_tables.py` で作る（Python 3.13、Unicode 15.1）。生成物を直接直さない
- NVIDIA・Meta・intsuc の名前は出どころとライセンスの表示のほかに使わない（宣伝文句にしない）
- 認証値・個人環境のパス・ホスト名・PC 名を公開物に混ぜない。機は「Mac Studio M4 Max」のように機種で書く

## 検証

- `dart analyze` と `dart test`（モデルは要らない。乱数・分かち書き・VRM への写し・モデルの取得）
- VRM への写しの正解は、元の TypeScript を Node で動かして作る（`tool/reference/` の `npm run retarget` → `test/fixtures/retarget_reference.json`）。
  差は JavaScript の `Math.hypot` の最後の桁だけ（許す差 1e-12）
- 生成の照合（`test/golden_test.dart`）は、モデルと元の TypeScript の出力を用意して `ARDY_MODEL_DIR`・`ARDY_GOLDEN_DIR` を渡す（手順は `tool/reference/README.md`）。
  macOS arm64 ではビット一致を求める。x64 の Windows は lab で最大 1e-4 の差だった（許す差 5e-4）
- 何体まで同時に作れるかは `benchmark/concurrency.dart`。測り方と結果は README の「Performance」
- Windows・DirectML の計測は別の PC で行う（手順はユーザーの環境のもので、ここには書かない）

## 公開

pub.dev への公開は取り消せない（discontinue しかできない）。**公開はオーナーの了承を得てから。** 公開の前に名前・版・README の非公式・出どころ・
ライセンスの表示・`dart pub publish --dry-run` の結果をオーナーに見せる。**`.pubignore` があると `.gitignore` は見られない**ので、生成物も
`.pubignore` に書く。公開したら `git tag -a v<版> -m "ardy_mini <版>"` を打って push する。
commit メッセージは英語。
