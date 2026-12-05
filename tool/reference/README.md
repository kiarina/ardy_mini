# Reference outputs from the original TypeScript

ARDY Mini's own TypeScript, run under Node, produces the values the Dart port is tested against. Requires Node 22.

```text
upstream/              web/src/vrm-retarget.ts and web/src/motion-data.ts of intsuc/ardy-mini@5e9ce2da, unmodified
src/engine.ts ...      web/src/runtime/{engine,windows,random,ddim,tokenizer}.ts of the same commit, unmodified
src/sessions.ts        replaces the browser's WebGPU sessions with onnxruntime-node on the CPU
src/model-assets.ts    reads the decompressed model from a directory
src/manifest.ts        loose types for model.json (the upstream file pulls in browser code)
src/protocol.ts        the one type the engine imports from the browser worker protocol
src/golden.ts          seed 42: "waves" for 80 frames, then "walks" for 40; writes outputs and tokenizer cases
src/retarget_expected.ts  writes ../../test/fixtures/retarget_reference.json (committed)
```

The upstream files are Apache-2.0, Copyright (c) 2026 intsuc; see `../../third_party/ardy-mini/`.

## Generation (golden) outputs

Not committed (about 0.5 MB of model output). Make them, then run the model test:

```sh
dart run example/main.dart --cache work/cache --download-only   # prints the model directory
cd tool/reference
npm ci
npx tsx src/golden.ts <model dir> ../../work/golden
cd ../..
ARDY_MODEL_DIR=<model dir> ARDY_GOLDEN_DIR=work/golden dart test test/golden_test.dart
```

On macOS arm64 the Dart runtime (onnxruntime_ffi with ONNX Runtime 1.32.0, or fonnx with 1.31.1, on the CPU) and
onnxruntime-node 1.31.1 give identical bits. On Windows x64 (DirectML and CPU, 1.24.4) the outputs differ by up to
1.1e-4 and the test allows 5e-4. `ARDY_BACKEND=auto|cpu|directml` picks the provider.

## Retargeting fixture

```sh
cd tool/reference && npm ci && npm run retarget
```
