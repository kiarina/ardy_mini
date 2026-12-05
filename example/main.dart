// Downloads the model (once), generates motion for a prompt, retargets it to
// a VRM humanoid and writes the per-frame bone rotations as JSON.
//
//   dart run example/main.dart --cache ~/.cache/ardy_mini \
//       --prompt "A person waves with the right hand." --seconds 4 --out wave.json
//
// Options:
//   --cache <dir>        where to keep the model (default: .ardy_mini_cache)
//   --model-dir <dir>    use an already decompressed model instead
//   --prompt <text>      repeatable; each prompt continues the previous one
//   --seconds <n>        seconds per prompt (default 4)
//   --seed <n>           (default 42)
//   --hips-height <m>    the target VRM's hips height above its feet (default 0.8)
//   --vrm0               the target is a VRM 0.x model
//   --out <file>         output JSON (default motion.json)
//   --provider <p>       auto (default: DirectML on Windows if available, else CPU) | cpu | directml
//   --download-only      stop after downloading
import 'dart:convert';
import 'dart:io';

import 'package:ardy_mini/ardy_mini.dart';

Future<void> main(List<String> args) async {
  String? option(String name, [String? fallback]) {
    final i = args.indexOf('--$name');
    return i >= 0 && i + 1 < args.length ? args[i + 1] : fallback;
  }

  final prompts = [
    for (var i = 0; i < args.length - 1; i++)
      if (args[i] == '--prompt') args[i + 1],
  ];
  if (prompts.isEmpty) prompts.add('A person waves with the right hand.');
  final seconds = double.parse(option('seconds', '4')!);
  final out = option('out', 'motion.json')!;

  var modelDir = option('model-dir');
  if (modelDir == null) {
    final store = ArdyModelStore(option('cache', '.ardy_mini_cache')!);
    var last = '';
    modelDir = await store.ensure(
      onProgress: (e) {
        final line = e.stage == ArdyDownloadStage.done
            ? 'model ready'
            : '${e.stage.name} ${e.path} ${(e.bytes / 1e6).toStringAsFixed(0)}'
                  '${e.totalBytes > 0 ? '/${(e.totalBytes / 1e6).toStringAsFixed(0)}' : ''} MB';
        if (line != last) stderr.write('\r$line\x1b[K');
        last = line;
      },
    );
    stderr.writeln();
    stderr.writeln('model: $modelDir');
  }
  if (args.contains('--download-only')) return;

  final runtime = ArdyRuntime.load(modelDir, _backend(option('provider', 'auto')!));
  stderr.writeln('loaded in ${runtime.loadMilliseconds['total']!.round()} ms with ${runtime.backend.name}');
  final session = runtime.createSession(seed: int.parse(option('seed', '42')!));
  final fps = runtime.manifest.dimensions.fps;
  final chunks = <ArdyMotionChunk>[];
  for (final prompt in prompts) {
    chunks.addAll(
      session.generate(
        prompt,
        (seconds * fps).round(),
        onChunk: (chunk) {
          stderr.writeln(
            'frames ${chunk.startFrame}–${chunk.startFrame + chunk.frameCount - 1} '
            '"${chunk.prompt}" in ${chunk.timings.total.round()} ms',
          );
        },
      ),
    );
  }
  runtime.close();

  final motion = ArdyMotion.fromChunks(chunks, skeleton: runtime.manifest.skeleton);
  final plan = createVrmRetargetPlan(
    runtime.manifest.skeleton,
    presentBones: vrmTargetParents.keys,
    targetHipsHeight: double.parse(option('hips-height', '0.8')!),
    metaVersion: args.contains('--vrm0') ? VrmMetaVersion.v0 : VrmMetaVersion.v1,
  );
  double round(double v) => (v * 1e5).round() / 1e5;
  final frames = [
    for (var f = 0; f < motion.frameCount; f++)
      () {
        final pose = retargetMotionFrame(motion, f.toDouble(), plan);
        final h = pose.hipsPosition;
        return {
          'hips': [round(h.x), round(h.y), round(h.z)],
          'rotations': [
            for (final r in pose.rotations)
              [round(r.rotation.x), round(r.rotation.y), round(r.rotation.z), round(r.rotation.w)],
          ],
        };
      }(),
  ];
  File(out).writeAsStringSync(
    jsonEncode({
      'fps': fps,
      'frameCount': motion.frameCount,
      'prompts': prompts,
      'bones': plan.bones,
      'frames': frames,
      'notices': runtime.manifest.notices,
    }),
  );
  stderr.writeln('wrote ${motion.frameCount} frames to $out');
}

ArdyBackend _backend(String provider) => switch (provider) {
  'auto' => OnnxRuntimeBackend(),
  'cpu' => OnnxRuntimeBackend.cpu(),
  'directml' => OnnxRuntimeBackend(providers: const [ExecutionProvider.directML()], fallbackToCpu: false),
  _ => throw ArgumentError('--provider $provider'),
};
