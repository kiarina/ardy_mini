# ardy_mini + flutter_vrm example

A macOS Flutter app that generates motion with ardy_mini on a background isolate and plays it on a VRM with
[flutter_vrm](https://pub.dev/packages/flutter_vrm). Type an English prompt and press Enter; the new motion starts one
second ahead, like ARDY Mini's own app. Not part of the published package.

```sh
cd example/flutter_vrm
VRM_PATH=/path/to/model.vrm ARDY_CACHE=/path/to/cache flutter run -d macos
```

- `ARDY_MODEL_DIR` uses an already decompressed model instead of downloading into `ARDY_CACHE`
  (default `~/.cache/ardy_mini`).
- `PROMPT` sets the first prompt. `SCREENSHOT=out.png` saves the view after `SCREENSHOT_AFTER` seconds (default 8)
  and quits.
- No VRM is included. VRoid's sample models (for example Seed-san) work.
- `lib/fonnx_backend.dart` is a copy of `../fonnx_backend.dart`.
