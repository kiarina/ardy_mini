## 0.1.0-dev

- Model download and verification: the fp32 ARDY Mini model at a pinned Hugging Face commit, checked against a pinned
  `SHA256SUMS` and the hashes in `model.json`, decompressed into a cache directory, resumable.
- Runtime and generation sessions ported from ARDY Mini's TypeScript engine: seed, chunked generation, branch, and
  continuation state. Bit-exact with the TypeScript engine on macOS arm64 (ONNX Runtime CPU).
- The MiniLM BERT WordPiece tokenizer in Dart.
- Retargeting to VRM humanoid bones (normalized local rotations and hips position), ported from ARDY Mini's
  `vrm-retarget.ts`.
- Pluggable ONNX Runtime backend (`ArdyBackend`); a fonnx adapter is in `example/`.
