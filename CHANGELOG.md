## 0.1.0

- Model download and verification: the fp32 ARDY Mini model at a pinned Hugging Face commit, checked against a pinned
  `SHA256SUMS` and the hashes in `model.json`, decompressed into a cache directory, resumable.
- Runtime and generation sessions ported from ARDY Mini's TypeScript engine: seed, chunked generation, branch, and
  continuation state. Bit-exact with the TypeScript engine on macOS arm64 (ONNX Runtime CPU).
- The MiniLM BERT WordPiece tokenizer in Dart.
- Retargeting to VRM humanoid bones (normalized local rotations and hips position), ported from ARDY Mini's
  `vrm-retarget.ts`.
- Runs on ONNX Runtime through onnxruntime_ffi by default (`OnnxRuntimeBackend`): the CPU on macOS and Linux,
  DirectML on Windows when available, with a CPU fallback. Checked on macOS arm64 (CPU, bit-exact) and Windows x64
  (DirectML and CPU, within 1.1e-4 of the macOS reference). On CPUs that mix performance and efficiency cores, the
  CPU thread count defaults to the performance cores (2.4 times faster on a Core i9-12900K).
- Pluggable backend interface (`ArdyBackend`); a fonnx adapter is in `example/fonnx/`.
