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
final runtime = ArdyRuntime.load(modelDir, FonnxBackend()); // see "Backends"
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
- `generate` is synchronous and takes about 0.1 s per chunk on an Apple M4 Max CPU. In an app, run it on a background
  isolate (see `example/flutter_vrm/`).
- One runtime can serve many sessions (one per body). `session.continuation()` / `restore()` save and resume a stream,
  also through JSON.
- The same seed, prompts and lengths give the same motion as ARDY Mini's browser runtime (bit-exact on macOS arm64).

## Backends

The package does not depend on an ONNX Runtime binding. It defines a small interface, `ArdyBackend` →
`ArdyGraphRunner.run(inputs, outputs)` with named float32/int64 inputs and float32/bool outputs, and you choose the
binding:

- [`example/fonnx_backend.dart`](example/fonnx_backend.dart): about 60 lines on [fonnx](https://pub.dev/packages/fonnx)
  (ONNX Runtime 1.31 CPU, fetched by fonnx's build hook). Copy it into your app and add `fonnx` to your dependencies.
  It reaches into `package:fonnx/src/`, so pin the fonnx version.
- Your own: implement `ArdyBackend.open(path)` for any binding (for example one with the DirectML or CUDA execution
  provider).

This keeps apps that use another binding from downloading fonnx's ONNX Runtime.

## Performance

Apple M4 Max (Mac Studio, 16 CPU cores), ONNX Runtime 1.31.1 CPU through fonnx, Dart 3.13:

- Load: 0.6 s for the three graphs (already downloaded). Memory: about 1 GB per loaded runtime.
- One chunk (40 frames = 2 s of motion): about 0.12 s (text encoding 2–6 ms, denoising 10 steps, decoding, and
  retargeting 1 ms).
- Download: the fp32 model is about 720 MB compressed and 775 MB on disk.

**How many bodies at once** (`benchmark/concurrency.dart`): each body plays at 20 fps and keeps generating ahead of
its playhead like ARDY Mini's app; a prompt change regenerates from one second ahead. Each worker isolate loads one model
and serves its bodies in arrival order. "Steady": 20 s without prompt changes. "Changes": 40 s, a prompt change every
1.2 s, round robin. Stall: time playback waited for generation.

| Workers | Bodies | Steady: stall per body | Changes: stall per body (mean / max) | Change → on screen (median / max) | One chunk (median) |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 8 | 0 s | 0 s / 0 s | 0.95 s / 0.99 s | 118 ms |
| 1 | 12 | 0 s | 0 s / 0 s | 0.91 s / 1.03 s | 117 ms |
| 1 | 16 | 0 s | 0.08 s / 0.22 s | 0.94 s / 1.83 s | 117 ms |
| 1 | 20 | 3.4 s / 20 s | 8.1 s / 9.0 s | 1.65 s / 2.74 s | 117 ms |
| 2 | 16 | 0 s | 0 s / 0 s | 0.91 s / 1.16 s | 192–210 ms |
| 2 | 20 | 2.2 s / 20 s | 6.1 s / 7.1 s | 1.09 s / 3.04 s | 217–220 ms |

- **About 16 bodies in real time on one model, 12 with frequent prompt changes.** The limit is 2 s divided by one
  chunk's time (0.12 s ≈ 17), as in the WebView lab (where an M1 Max managed 2 bodies with WebGPU).
- A second worker isolate (a second model, about 1 GB more) does not help: ONNX Runtime already uses all cores, so two
  concurrent runs each take twice as long.
- "Change → on screen" is mostly the deliberate one-second replan buffer.
- Raw results: [benchmark/results/](benchmark/results/).

Methodology and more numbers (Windows, DirectML, Python, CoreML, the bit-exactness check):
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

- Tested on macOS (Apple silicon). The lab also ran the same port on Windows x64 (CPU and DirectML), where outputs
  differ from the macOS reference by up to 1e-4. Linux, iOS and Android have not been tried.
- Only the fp32 model variant is tested. English prompts only (the text encoder is English MiniLM).
- Text-only conditioning; no motion constraints or initial pose other than position and heading.
- The model can be slow on weaker CPUs (Core i9-12900K: 0.7–1.0 s per chunk in the lab); use a GPU execution
  provider through your own backend there.
- Retargeting maps ARDY's Core27 skeleton to the 24 VRM humanoid bones it covers (no fingers beyond the thumb
  metacarpal, no eyes or jaw).

## License

Apache-2.0 ([LICENSE](LICENSE), [NOTICE](NOTICE)). Files ported from ARDY Mini say so in their headers; ARDY Mini's
LICENSE and NOTICE are in [third_party/ardy-mini/](third_party/ardy-mini/). The model has separate terms (above).
