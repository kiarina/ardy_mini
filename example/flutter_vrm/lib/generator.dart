// Runs ardy_mini on a background isolate: one runtime, one session, and the
// retarget plan of the shown VRM. Each request returns retargeted frames.
import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ardy_mini/ardy_mini.dart';

import 'fonnx_backend.dart';

/// Frames of one generation: per frame the hips position (3 values) then a
/// quaternion (x, y, z, w) per bone of [Generator.bones].
class GeneratedFrames {
  GeneratedFrames(this.startFrame, this.frameCount, this.values, this.milliseconds);
  final int startFrame;
  final int frameCount;
  final Float32List values;
  final double milliseconds;
}

class Generator {
  Generator._(this._commands, this.bones, this.fps, this.loadMilliseconds, this._replies);

  /// Loads the model in [modelDirectory] on a new isolate and plans the
  /// retargeting for a VRM with [presentBones] and [hipsHeight].
  static Future<Generator> start({
    required String modelDirectory,
    required List<String> presentBones,
    required double hipsHeight,
    int seed = 42,
  }) async {
    final replies = ReceivePort();
    final errors = ReceivePort();
    await Isolate.spawn(_main, [
      replies.sendPort,
      modelDirectory,
      presentBones,
      hipsHeight,
      seed,
    ], onError: errors.sendPort);
    final queue = StreamQueue(replies, errors);
    final ready = await queue.next() as Map;
    return Generator._(
      ready['port'] as SendPort,
      (ready['bones'] as List).cast<String>(),
      ready['fps'] as int,
      ready['loadMs'] as double,
      queue,
    );
  }

  final SendPort _commands;
  final StreamQueue _replies;
  final List<String> bones;
  final int fps;
  final double loadMilliseconds;

  /// Continues the motion with [prompt] (40 frames). With [branchFrame], the
  /// motion after that frame is replaced instead.
  Future<GeneratedFrames> generate(String prompt, {int? branchFrame}) async {
    _commands.send({'prompt': prompt, 'branchFrame': branchFrame});
    final reply = await _replies.next() as Map;
    return GeneratedFrames(
      reply['startFrame'] as int,
      reply['frameCount'] as int,
      (reply['values'] as TransferableTypedData).materialize().asFloat32List(),
      reply['ms'] as double,
    );
  }

  static Future<void> _main(List<Object?> args) async {
    final reply = args[0] as SendPort;
    final watch = Stopwatch()..start();
    final runtime = ArdyRuntime.load(args[1] as String, FonnxBackend());
    final loadMs = watch.elapsedMicroseconds / 1000;
    final plan = createVrmRetargetPlan(
      runtime.manifest.skeleton,
      presentBones: (args[2] as List).cast<String>(),
      targetHipsHeight: args[3] as double,
    );
    final session = runtime.createSession(seed: args[4] as int);
    final commands = ReceivePort();
    reply.send({
      'port': commands.sendPort,
      'bones': plan.bones,
      'fps': runtime.manifest.dimensions.fps,
      'loadMs': loadMs,
    });
    await for (final message in commands) {
      final m = message as Map;
      final started = Stopwatch()..start();
      final branchFrame = m['branchFrame'] as int?;
      if (branchFrame != null) session.branch(branchFrame);
      final chunks = session.generate(m['prompt'] as String, runtime.manifest.dimensions.generationFrames);
      final motion = ArdyMotion.fromChunks(chunks, skeleton: runtime.manifest.skeleton);
      final stride = 3 + 4 * plan.bones.length;
      final values = Float32List(motion.frameCount * stride);
      for (var f = 0; f < motion.frameCount; f++) {
        final pose = retargetMotionFrame(motion, f.toDouble(), plan);
        var o = f * stride;
        values[o++] = pose.hipsPosition.x;
        values[o++] = pose.hipsPosition.y;
        values[o++] = pose.hipsPosition.z;
        for (final r in pose.rotations) {
          values[o++] = r.rotation.x;
          values[o++] = r.rotation.y;
          values[o++] = r.rotation.z;
          values[o++] = r.rotation.w;
        }
      }
      reply.send({
        'startFrame': chunks.first.startFrame,
        'frameCount': motion.frameCount,
        'values': TransferableTypedData.fromList([values]),
        'ms': started.elapsedMicroseconds / 1000,
      });
    }
  }
}

/// Replies in order; an isolate error fails the pending request.
class StreamQueue {
  StreamQueue(ReceivePort replies, ReceivePort errors) {
    replies.listen((m) => _pending.isEmpty ? _early.add(m) : _pending.removeAt(0).complete(m));
    errors.listen((e) {
      for (final c in _pending) {
        c.completeError(StateError('generator isolate failed: $e'));
      }
      _pending.clear();
      _error = e;
    });
  }

  final _pending = <Completer<Object?>>[];
  final _early = <Object?>[];
  Object? _error;

  Future<Object?> next() {
    if (_error != null) return Future.error(StateError('generator isolate failed: $_error'));
    if (_early.isNotEmpty) return Future.value(_early.removeAt(0));
    final c = Completer<Object?>();
    _pending.add(c);
    return c.future;
  }
}
