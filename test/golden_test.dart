// Compares the runtime with outputs of ARDY Mini's unmodified TypeScript
// engine (tool/reference). Needs the model and the reference outputs:
//
//   ARDY_MODEL_DIR=<model dir> ARDY_GOLDEN_DIR=<golden dir> dart test test/golden_test.dart
//
// See tool/reference/README.md. Skipped when the variables are not set.
@Tags(['model'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ardy_mini/ardy_mini.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

final _modelDir = Platform.environment['ARDY_MODEL_DIR'];

/// ARDY_BACKEND: `auto` (default: onnxruntime_ffi, DirectML on Windows when
/// available), `cpu` (onnxruntime_ffi on the CPU) or `directml`.
ArdyBackend _backend() => switch (Platform.environment['ARDY_BACKEND'] ?? 'auto') {
  'auto' => OnnxRuntimeBackend(),
  'cpu' => OnnxRuntimeBackend.cpu(),
  'directml' => OnnxRuntimeBackend(providers: const [ExecutionProvider.directML()], fallbackToCpu: false),
  final other => throw ArgumentError('ARDY_BACKEND=$other'),
};
final _goldenDir = Platform.environment['ARDY_GOLDEN_DIR'];

/// The reference was made on macOS arm64, where ONNX Runtime's CPU kernels
/// give the same bits as onnxruntime-node. Other CPUs differ slightly
/// (x64 Windows: up to 1e-4 in decoder outputs, 5e-6 in hybrid tokens).
final _exact = Platform.isMacOS && !Platform.version.contains('x64');
const _tolerance = 5e-4;

void main() {
  final skip = _modelDir == null || _goldenDir == null ? 'set ARDY_MODEL_DIR and ARDY_GOLDEN_DIR' : null;
  late Map<String, dynamic> index;
  late ArdyRuntime runtime;

  setUpAll(() {
    if (skip != null) return;
    index = jsonDecode(File(p.join(_goldenDir!, 'index.json')).readAsStringSync()) as Map<String, dynamic>;
    runtime = ArdyRuntime.load(_modelDir!, _backend());
    printOnFailure('backend: ${runtime.backend.name}');
    print('backend: ${runtime.backend.name}');
  });
  tearDownAll(() {
    if (skip == null) runtime.close();
  });

  test('tokenizer ids match the Hugging Face tokenizer', () {
    for (final c in index['tokenizer'] as List) {
      final encoded = runtime.tokenizer.encode(c['prompt'] as String);
      expect(encoded.inputIds.toList(), (c['input_ids'] as List).cast<int>(), reason: c['prompt'] as String);
      expect(encoded.attentionMask.toList(), (c['attention_mask'] as List).cast<int>());
      expect(encoded.tokenTypeIds.toList(), (c['token_type_ids'] as List).cast<int>());
    }
  }, skip: skip);

  test('generation matches the TypeScript engine', () {
    final info = index['runtime'] as Map<String, dynamic>;
    final session = runtime.createSession(seed: info['seed'] as int);
    final chunks = <ArdyMotionChunk>[];
    for (final step in info['steps'] as List) {
      chunks.addAll(session.generate(step['prompt'] as String, step['durationFrames'] as int));
    }
    final expectedChunks = index['chunks'] as List;
    expect(chunks.length, expectedChunks.length);
    final report = <String, Object>{};
    for (var c = 0; c < chunks.length; c++) {
      final chunk = chunks[c];
      final expected = expectedChunks[c] as Map<String, dynamic>;
      expect(chunk.startFrame, expected['start_frame']);
      expect(chunk.frameCount, expected['frame_count']);
      final mine = <String, TypedData>{
        'motion': chunk.normalizedMotion,
        'joints': chunk.posedJoints,
        'local_rotations': chunk.localRotations,
        'global_rotations': chunk.globalRotations,
        'root_positions': chunk.rootPositions,
        'foot_contacts': chunk.footContacts,
        'global_root_heading': chunk.globalRootHeading,
        'hybrid': chunk.hybridTokens,
      };
      for (final MapEntry(key: key, value: data) in mine.entries) {
        final name = 'chunk$c.$key';
        final bytes = File(p.join(_goldenDir!, '$name.bin')).readAsBytesSync();
        if (data is Uint8List) {
          expect(data, bytes, reason: name);
          continue;
        }
        final a = data as Float32List;
        final b = bytes.buffer.asFloat32List(bytes.offsetInBytes, bytes.length ~/ 4);
        expect(a.length, b.length, reason: name);
        var maxAbs = 0.0;
        for (var i = 0; i < a.length; i++) {
          maxAbs = math.max(maxAbs, (a[i] - b[i]).abs());
        }
        report[name] = maxAbs;
        if (_exact) {
          expect(maxAbs, 0, reason: '$name differs from the reference');
        } else {
          expect(maxAbs, lessThan(_tolerance), reason: name);
        }
      }
    }
    final random = index['continuation_random'] as Map<String, dynamic>;
    final state = session.continuation().random;
    expect(state.seed, random['seed']);
    expect(state.state, random['state']);
    print('max abs diff: ${jsonEncode(report)}');
  }, skip: skip);

  test('a restored continuation reproduces the next window', () {
    final a = runtime.createSession(seed: 7);
    a.generate('A person walks forward slowly.', 40);
    final saved = ArdyContinuationState.fromJson(jsonDecode(jsonEncode(a.continuation().toJson())));
    final next = a.generate('A person waves with the right hand.', 40).single;

    final b = runtime.createSession(seed: 0)..restore(saved);
    final again = b.generate('A person waves with the right hand.', 40).single;
    expect(again.startFrame, next.startFrame);
    expect(again.posedJoints, next.posedJoints);
  }, skip: skip);
}
