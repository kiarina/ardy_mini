# ardy_mini

**Unofficial** pure-Dart runtime for [ARDY Mini](https://huggingface.co/intsuc/Llama-3-ARDY-Mini-Core40-Browser)
(English text → human motion), with retargeting to VRM humanoid bones.

- **Provenance.** ARDY Mini is [intsuc](https://github.com/intsuc/ardy-mini)'s browser derivative of NVIDIA's
  [ARDY](https://github.com/nv-tlabs/ardy). This package ports ARDY Mini's TypeScript generation engine and VRM
  retargeting (commit `5e9ce2da`, Apache-2.0) to Dart. It is not made, affiliated with or endorsed by intsuc, NVIDIA or
  Meta.
- **The model is not included.** The weights are downloaded at run time from Hugging Face at a pinned commit
  (`1c21362e`) and are governed by their own terms: see the model's
  [MODEL_TERMS.md](https://huggingface.co/intsuc/Llama-3-ARDY-Mini-Core40-Browser/blob/1c21362effeecec0454bfc0d818661525ae6b387/MODEL_TERMS.md).
  **Built with Meta Llama 3.** Licensed by NVIDIA Corporation under the NVIDIA Open Model License.
  If you ship an app that uses the model, show these notices and links to the license texts
  (`ArdyRuntime.manifest.notices`, and `MODEL_TERMS.md`, `NOTICE` and `LICENSES/` in the download directory).

## What it does

```text
ArdyModelStore     downloads the fp32 model (about 720 MB), verifies every file, decompresses it into a cache
ArdyRuntime        opens the text encoder, the denoiser and the decoder through an ArdyBackend (your ONNX Runtime)
ArdySession        one body's motion stream: generate(prompt, frames) in 40-frame chunks, branch, continuation state
ArdyTokenizer      the MiniLM BERT WordPiece tokenizer, in Dart
retargetMotionFrame  Core27 joint rotations → VRM normalized local rotations per humanoid bone + hips position
```

It generates 20 fps motion on ARDY's 27-joint skeleton. Each window is 40 frames (2 s), conditioned on the previous
40 frames, so a session can run forever and change prompts on the fly.

## Usage

```dart
import 'package:ardy_mini/ardy_mini.dart';

final modelDir = await ArdyModelStore('/path/to/cache').ensure(onProgress: print);
final runtime = ArdyRuntime.load(modelDir); // ONNX Runtime: CPU, or DirectML on Windows (see "Backends")
final session = runtime.createSession(seed: 42);

final chunks = session.generate('A person waves with the right hand.', 80); // two 40-frame chunks
// Prompt change: keep the first second, replace the rest.
session.branch(20);
chunks.addAll(session.generate('A person walks forward slowly.', 40));

// Retarget to a VRM that has these bones and whose hips are 0.8 m above its feet.
final plan = createVrmRetargetPlan(
  runtime.manifest.skeleton,
  presentBones: vrmTargetParents.keys, // the humanoid bone names your model has
  targetHipsHeight: 0.8,
);
final motion = ArdyMotion.fromChunks(session.generate('A person jumps.', 40));
for (var frame = 0; frame < motion.frameCount; frame++) {
  final pose = retargetMotionFrame(motion, frame.toDouble(), plan); // fractional frames interpolate
  for (final (:bone, :rotation) in pose.rotations) {
    // e.g. flutter_vrm: humanoid.setNormalizedRotation(VrmHumanBone.values.byName(bone),
    //                       Quaternion(rotation.x, rotation.y, rotation.z, rotation.w));
  }
  // humanoid.setHipsPosition(Vector3(pose.hipsPosition.x, pose.hipsPosition.y, pose.hipsPosition.z));
}
runtime.close();
```

- The rotations follow three-vrm's normalized-rig convention (VRM 1.0 model space, relative to the T-pose), so they
  map directly to [flutter_vrm](https://pub.dev/packages/flutter_vrm)'s `setNormalizedRotation` and to three-vrm's
  normalized bone nodes. Pass `metaVersion: VrmMetaVersion.v0` for VRM 0.x models.
- `generate` is synchronous and takes about 0.12 s per chunk on an Apple M4 Max CPU. In an app, run it on a background
  isolate (see `example/flutter_vrm/`).
- One runtime can serve many sessions (one per body). `session.continuation()` / `restore()` save and resume a stream,
  also through JSON.
- The same seed, prompts and lengths give the same motion as ARDY Mini's TypeScript engine on ONNX Runtime's CPU
  provider (bit-exact on macOS arm64; within about 1e-4 on Windows x64).

## Backends

`ArdyRuntime.load(dir)` runs the graphs on ONNX Runtime through
[onnxruntime_ffi](https://github.com/kiarina/onnxruntime_ffi), whose build hook bundles the library:

| Platform | Library | Default provider |
|---|---|---|
| macOS arm64, Linux | CPU build 1.32.0 | CPU |
| Windows x64 | DirectML build 1.24.4 (+ DirectML.dll) | DirectML if a Direct3D 12 GPU is there, else the CPU |

```dart
ArdyRuntime.load(dir); // automatic, as above
ArdyRuntime.load(dir, OnnxRuntimeBackend.cpu()); // CPU only
ArdyRuntime.load(dir, OnnxRuntimeBackend(providers: [ExecutionProvider.directML(deviceId: 1)]));
ArdyRuntime.load(dir, OnnxRuntimeBackend(runtime: OnnxRuntime.open('/path/to/libonnxruntime.so')));
```

If a session cannot be created with the chosen provider, `OnnxRuntimeBackend` falls back to the CPU
(`fallbackToCpu: false` turns that off; `openedWith` tells what each graph got). onnxruntime_ffi's hook can be set to
bundle the CPU build on Windows too (`hooks: user_defines: onnxruntime_ffi: build: cpu` in your app's pubspec).

The backend is an interface, `ArdyBackend` → `ArdyGraphRunner.run(inputs, outputs)` with named float32/int64 inputs and
float32/bool outputs, so any binding can be plugged in. [`example/fonnx/`](example/fonnx/) runs the model on
[fonnx](https://pub.dev/packages/fonnx) instead (about 60 lines). An app cannot bundle both fonnx's and
onnxruntime_ffi's `libonnxruntime`, so that example sets onnxruntime_ffi's hook to `build: none`.

## Performance

- Load: 0.6 s for the three graphs on an Apple M4 Max CPU (already downloaded), 1.5 s on a Core i9-12900K CPU, 2–3 s
  with DirectML. Memory: about 1 GB per loaded runtime.
- One chunk (40 frames = 2 s of motion): 0.12 s on the M4 Max CPU (text encoding 2–6 ms, denoising 10 steps,
  decoding, and retargeting 1 ms); 0.41 s on the Core i9-12900K CPU with 8 threads (its performance cores, the default;
  0.7–1.0 s with ONNX Runtime's own thread count); on an RTX 3080 Ti with DirectML 0.05 s with the GPU free, but
  0.37–0.51 s with 11.4–11.6 of its 12 GB used by other apps (see below).
- Download: the fp32 model is about 720 MB compressed and 775 MB on disk.

**How many bodies at once** (`benchmark/concurrency.dart`): each body plays at 20 fps and keeps generating ahead of
its playhead like ARDY Mini's app; a prompt change regenerates from one second ahead. Each worker isolate loads one model
and serves its bodies in arrival order. "Steady": 20 s without prompt changes. "Changes": 40 s, a prompt change every
1.2 s, round robin. Stall: time playback waited for generation, per body (mean / max).

| Machine, provider | Workers | Bodies | Steady: stall | Changes: stall | Change → on screen (median / max) | One chunk (median) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| M4 Max, CPU (onnxruntime_ffi, ORT 1.32.0) | 1 | 12 | 0 | 0 | 0.90 s / 1.02 s | 116 ms |
| | 1 | 16 | 0 | 0 | 0.93 s / 1.17 s | 115 ms |
| | 1 | 20 | 3.1 s / 3.3 s | 7.5 s / 8.5 s | 1.49 s / 2.97 s | 116 ms |
| M4 Max, CPU (fonnx, ORT 1.31.1) | 1 | 16 | 0 | 0.08 s / 0.22 s | 0.94 s / 1.83 s | 117 ms |
| | 2 | 16 | 0 | 0 | 0.91 s / 1.16 s | 192–210 ms |
| | 2 | 20 | 2.2 s / 2.5 s | 6.1 s / 7.1 s | 1.09 s / 3.04 s | 217–220 ms |
| RTX 3080 Ti, DirectML (ORT 1.24.4), GPU memory 11.4 / 12 GB in use | 1 | 4 | 0 | 0 – 0.7 s / 1.0 s | 0.97–1.40 s / 1.0–2.1 s | 374–409 ms |
| | 1 | 6 | 3.1 s / 3.4 s | 10.9 s / 11.6 s | 1.56 s / 2.49 s | 384 ms |
| | 1 | 8 | 7.4 s / 8.0 s | 18.2 s / 18.9 s | 2.09 s / 3.34 s | 387 ms |
| Core i9-12900K, CPU (ORT 1.24.4), 8 threads (default since 0.1.0) | 1 | 1 | 0 | 0 | — | 408 ms |
| | 1 | 2 | 0 | 0 | — | 410 ms |
| Core i9-12900K, CPU (ORT 1.24.4), ONNX Runtime's default threads | 1 | 1 | 0 | 0 | 0.95 s / 0.97 s | 700 ms |
| | 1 | 2 | 0.5 s / 0.5 s | 9.8 s / 10.0 s | 1.79 s / 2.81 s | 1,036 ms |

- **Apple M4 Max CPU: about 16 bodies in real time on one model, also with frequent prompt changes; 20 is too many.**
  The limit is 2 s divided by one chunk's time (0.12 s ≈ 17). A second worker isolate (a second model, about 1 GB
  more) does not help: ONNX Runtime already uses all cores, so two concurrent runs each take twice as long.
- **RTX 3080 Ti with DirectML: 4 bodies** in this run, because the GPU was nearly full: other desktop apps held 11.4
  of its 12 GB (`nvidia-smi`, before and after every run, two runs ten minutes apart), and one chunk took 0.37–0.41 s
  instead of the 0.05 s the lab measured on the same GPU. The onnxruntime_ffi project saw the same slowdown with
  Python's onnxruntime-directml under the same conditions. With the GPU free, expect roughly 2 s / 0.05 s; not
  measured here.
- **Core i9-12900K CPU: at least 2 bodies with 8 threads** (one per performance core; the default on CPUs that mix
  performance and efficiency cores, via onnxruntime_ffi's `performanceCoreCount()`). With ONNX Runtime's own thread
  count, which also uses the efficiency cores, one chunk took 0.7–1.0 s and only 1 body kept up. With the GPU nearly
  full, the CPU (0.41 s) was faster than DirectML (0.49 s in the same session). The Windows numbers are from the
  interactive desktop session; over plain SSH the CPU was about 5 times slower in the lab.
- "Change → on screen" is mostly the deliberate one-second replan buffer.
- Raw results: [benchmark/results/](benchmark/results/).

Methodology and more numbers (Python, CoreML, the bit-exactness check):
[labs/2026/12/05/ardy-mini-native-onnx](https://github.com/kiarina/labs/tree/main/2026/12/05/ardy-mini-native-onnx).

## Examples

- [`example/main.dart`](example/main.dart): downloads the model, generates motion for prompts, writes per-frame VRM bone
  rotations as JSON. `dart run example/main.dart --cache .cache --prompt "A person dances happily." --seconds 4`
- [`example/flutter_vrm/`](example/flutter_vrm/): a Flutter app that shows the motion on a VRM with flutter_vrm and
  lets you type prompts (not part of the published package).

## Testing

```sh
dart test   # no model needed: random, tokenizer, retargeting (against the TypeScript), model download
```

`test/golden_test.dart` compares generation with ARDY Mini's unmodified TypeScript engine run under Node; see
[tool/reference/README.md](tool/reference/README.md).

## Limitations

- Tested on macOS (Apple silicon, CPU: bit-exact with the TypeScript engine) and Windows x64 (DirectML and CPU: within
  1.1e-4 of the macOS reference, the same foot contacts). Linux, iOS and Android have not been tried.
- Only the fp32 model variant is tested. English prompts only (the text encoder is English MiniLM).
- Text-only conditioning; no motion constraints or initial pose other than position and heading.
- On CPUs that mix performance and efficiency cores, keep the thread count at the performance cores (the default):
  ONNX Runtime's own count was 2.4 times slower on a Core i9-12900K. DirectML speed depends heavily on free GPU memory;
  with the GPU nearly full the CPU was faster.
- Retargeting maps ARDY's Core27 skeleton to the 24 VRM humanoid bones it covers (no fingers beyond the thumb
  metacarpal, no eyes or jaw).

## License

Apache-2.0 ([LICENSE](LICENSE), [NOTICE](NOTICE)). Files ported from ARDY Mini say so in their headers; ARDY Mini's
LICENSE and NOTICE are in [third_party/ardy-mini/](third_party/ardy-mini/). The model has separate terms (above).
