# ardy_mini on fonnx

An alternative backend: [fonnx](https://pub.dev/packages/fonnx)'s ONNX Runtime (CPU) instead of onnxruntime_ffi.
`lib/fonnx_backend.dart` is the whole adapter; copy it if you already use fonnx. It imports fonnx's `src/`, which is
not fonnx's public API, so pin the fonnx version.

fonnx and onnxruntime_ffi both bundle a library named `libonnxruntime`, and an app cannot bundle both, so
`pubspec.yaml` sets onnxruntime_ffi's hook to `build: none`.

```sh
dart run bin/generate.dart <model dir> "A person waves with the right hand."
```
