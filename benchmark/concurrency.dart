// How many bodies can generate motion at once and still play in real time?
//
//   dart run benchmark/concurrency.dart --model-dir <dir> --bodies 8 [--workers 1] [--provider auto|cpu|directml]
//       [--steady 20] [--changes 40] [--every 1.2] [--out result.json]
//
// Each body plays its timeline at 20 fps and keeps ARDY generating ahead of
// the playhead like ARDY Mini's app: when fewer than 30 frames remain it
// appends 40 frames (2 s); when its prompt changes it branches from one second
// (20 frames) ahead of the playhead and generates 40 frames of the new prompt.
// Generation runs on worker isolates (one model each); a worker serves its
// bodies' requests one at a time, in arrival order. Every chunk is also
// retargeted to a VRM, so that cost is included.
//
// Phases, after every body has motion: `steady` (no prompt changes, only
// appends) and `changes` (every --every seconds the next body, round robin,
// gets a new prompt). Reported per phase: how long playback waited for
// generation (stall), and for prompt changes the time until the new motion
// is on screen (the playhead reaches the branch frame).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:ardy_mini/ardy_mini.dart';

const _prompts = [
  'A person waves with the right hand.',
  'A person walks forward slowly.',
  'A person jumps with both arms raised.',
  'A person dances energetically.',
  'A person sits down and rests.',
  'A person stretches both arms over the head.',
  'A person claps both hands.',
  'A person stands idle.',
];
const _fps = 20;
const _leadFrames = 30;
const _replanBufferFrames = 20;
const _windowFrames = 40;

class _Body {
  _Body(this.index);
  final int index;
  int frames = 0;
  double playhead = 0;
  String? prompt;
  String? pendingPrompt;
  int? pendingSinceUs;
  bool generating = false;
  double stallSeconds = 0;
  int stalls = 0;
  bool stalled = false;

  /// Prompt changes waiting to become visible: (from frame, change time).
  final waitingVisible = <({int fromFrame, int changedUs})>[];
}

class _Phase {
  _Phase(this.name);
  final String name;
  final stallSeconds = <int, double>{};
  final stalls = <int, int>{};
  final generationMs = <double>[];
  final queueMs = <double>[];
  final retargetMs = <double>[];
  final visibleMs = <double>[];
  final requests = <String, int>{};
  double seconds = 0;

  Map<String, Object?> toJson(int bodies) {
    final stall = [for (var b = 0; b < bodies; b++) stallSeconds[b] ?? 0.0];
    return {
      'phase': name,
      'seconds': _round(seconds),
      'stall_seconds_per_body_mean': _round(stall.reduce((a, b) => a + b) / bodies),
      'stall_seconds_per_body_max': _round(stall.reduce(math.max)),
      'stalls_total': stalls.values.fold<int>(0, (a, b) => a + b),
      'requests': requests,
      'generation_ms': _stats(generationMs),
      'queue_ms': _stats(queueMs),
      'retarget_ms': _stats(retargetMs),
      'change_to_visible_ms': _stats(visibleMs),
    };
  }
}

double _round(double v) => (v * 1000).round() / 1000;

Map<String, num>? _stats(List<double> values) {
  if (values.isEmpty) return null;
  final sorted = [...values]..sort();
  double pct(double p) => sorted[math.min(sorted.length - 1, (p * (sorted.length - 1)).round())];
  return {'n': sorted.length, 'median': _round(pct(0.5)), 'p90': _round(pct(0.9)), 'max': _round(sorted.last)};
}

Future<void> main(List<String> args) async {
  String option(String name, String fallback) {
    final i = args.indexOf('--$name');
    return i >= 0 && i + 1 < args.length ? args[i + 1] : fallback;
  }

  final modelDir = option('model-dir', '');
  if (modelDir.isEmpty) {
    stderr.writeln('usage: concurrency.dart --model-dir <dir> --bodies <n> [--workers <n>]');
    exit(64);
  }
  final bodyCount = int.parse(option('bodies', '4'));
  final workerCount = int.parse(option('workers', '1'));
  final steadySeconds = double.parse(option('steady', '20'));
  final changeSeconds = double.parse(option('changes', '40'));
  final every = double.parse(option('every', '1.2'));
  final provider = option('provider', 'auto');

  final clock = Stopwatch()..start();
  int now() => clock.elapsedMicroseconds;

  // Workers.
  final replies = ReceivePort();
  final workerPorts = List<SendPort?>.filled(workerCount, null);
  final ready = Completer<void>();
  final loadMs = <double>[];
  var backendName = '';
  final bodies = [for (var i = 0; i < bodyCount; i++) _Body(i)];
  _Phase? phase;
  final phases = <_Phase>[];
  void Function()? pump;

  replies.listen((message) {
    final m = message as Map;
    switch (m['type']) {
      case 'ready':
        workerPorts[m['worker'] as int] = m['port'] as SendPort;
        loadMs.add(m['loadMs'] as double);
        backendName = m['backend'] as String;
        if (!workerPorts.contains(null)) ready.complete();
      case 'chunk':
        final body = bodies[m['body'] as int];
        final start = m['startFrame'] as int;
        body.frames = start + (m['frameCount'] as int);
        body.playhead = math.min(body.playhead, body.frames.toDouble());
        body.generating = false;
        final p = phase;
        if (p != null) {
          p.generationMs.add(m['generationMs'] as double);
          p.queueMs.add((m['startedUs'] as int) / 1000 - (m['requestedUs'] as int) / 1000);
          p.retargetMs.add(m['retargetMs'] as double);
        }
        pump!();
    }
  });
  for (var w = 0; w < workerCount; w++) {
    await Isolate.spawn(_worker, [
      w,
      modelDir,
      replies.sendPort,
      clock.elapsedMicroseconds,
      DateTime.now().microsecondsSinceEpoch,
      provider,
    ]);
  }
  await ready.future;
  stderr.writeln('workers ready; load ms: ${loadMs.map((v) => v.round()).toList()}');

  void request(_Body body, String mode, String prompt, {int? branchFrame}) {
    body.generating = true;
    final p = phase;
    if (p != null) p.requests[mode] = (p.requests[mode] ?? 0) + 1;
    workerPorts[body.index % workerCount]!.send({
      'body': body.index,
      'mode': mode,
      'prompt': prompt,
      'branchFrame': branchFrame,
      'requestedUs': now(),
      'epochUs': DateTime.now().microsecondsSinceEpoch,
    });
  }

  pump = () {
    for (final body in bodies) {
      if (body.generating) continue;
      final pending = body.pendingPrompt;
      if (pending != null) {
        body.pendingPrompt = null;
        body.prompt = pending;
        if (body.frames == 0) {
          request(body, 'replace', pending);
        } else {
          final from = math.min(body.frames, body.playhead.floor() + _replanBufferFrames);
          // The session crops to a token boundary (4 frames).
          body.waitingVisible.add((fromFrame: from - from % 4, changedUs: body.pendingSinceUs!));
          request(body, 'branch', pending, branchFrame: from);
        }
        continue;
      }
      final current = body.prompt;
      if (current != null && body.frames - body.playhead < _leadFrames) request(body, 'append', current);
    }
  };

  var lastUs = now();
  void advance() {
    final t = now();
    final dt = (t - lastUs) / 1e6;
    lastUs = t;
    for (final body in bodies) {
      if (body.frames == 0) continue;
      var head = body.playhead + dt * _fps;
      if (head > body.frames) {
        final waited = (head - body.frames) / _fps;
        head = body.frames.toDouble();
        if (phase != null) {
          phase!.stallSeconds[body.index] = (phase!.stallSeconds[body.index] ?? 0) + waited;
          if (!body.stalled) phase!.stalls[body.index] = (phase!.stalls[body.index] ?? 0) + 1;
        }
        body.stalled = true;
      } else {
        body.stalled = false;
      }
      body.playhead = head;
      body.waitingVisible.removeWhere((w) {
        if (body.playhead < w.fromFrame) return false;
        phase?.visibleMs.add((t - w.changedUs) / 1000);
        return true;
      });
    }
    pump!();
  }

  void setPrompt(_Body body, String prompt) {
    body.pendingPrompt = prompt;
    body.pendingSinceUs = now();
    pump!();
  }

  final ticker = Timer.periodic(const Duration(milliseconds: 5), (_) => advance());

  // Start every body with a different prompt, then wait until all play.
  for (final body in bodies) {
    setPrompt(body, _prompts[body.index % _prompts.length]);
  }
  while (bodies.any((b) => b.frames == 0)) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  await Future<void>.delayed(const Duration(seconds: 2));

  Future<void> runPhase(String name, double seconds, {double? changeEvery}) async {
    final p = _Phase(name);
    phase = p;
    final started = now();
    var next = 0;
    var changeAt = 0.0;
    while ((now() - started) / 1e6 < seconds) {
      if (changeEvery != null && (now() - started) / 1e6 >= changeAt) {
        final body = bodies[next % bodies.length];
        // A prompt different from the body's current one.
        setPrompt(body, _prompts[(body.index + 1 + next ~/ bodies.length) % _prompts.length]);
        next++;
        changeAt += changeEvery;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    p.seconds = (now() - started) / 1e6;
    phases.add(p);
  }

  if (steadySeconds > 0) await runPhase('steady', steadySeconds);
  if (changeSeconds > 0) await runPhase('changes', changeSeconds, changeEvery: every);
  phase = null;
  ticker.cancel();

  final result = {
    'bodies': bodyCount,
    'workers': workerCount,
    'backend': backendName,
    'change_every_seconds': every,
    'load_ms': loadMs,
    'dart': Platform.version,
    'cpus': Platform.numberOfProcessors,
    'phases': [for (final p in phases) p.toJson(bodyCount)],
  };
  final text = const JsonEncoder.withIndent(' ').convert(result);
  final out = option('out', '');
  if (out.isNotEmpty) File(out).writeAsStringSync(text);
  stdout.writeln(text);
  for (final port in workerPorts) {
    port!.send(null);
  }
  replies.close();
}

/// A worker isolate: one runtime, one session per body.
Future<void> _worker(List<Object?> args) async {
  final index = args[0] as int;
  final reply = args[2] as SendPort;
  // Map this isolate's clock onto the main isolate's stopwatch.
  final mainStartEpochUs = (args[4] as int) - (args[3] as int);
  int mainNow() => DateTime.now().microsecondsSinceEpoch - mainStartEpochUs;

  final watch = Stopwatch()..start();
  final runtime = ArdyRuntime.load(args[1] as String, switch (args[5] as String) {
    'auto' => OnnxRuntimeBackend(),
    'cpu' => OnnxRuntimeBackend.cpu(),
    'directml' => OnnxRuntimeBackend(providers: const [ExecutionProvider.directML()], fallbackToCpu: false),
    final other => throw ArgumentError('--provider $other'),
  });
  final loadMs = watch.elapsedMicroseconds / 1000;
  final plan = createVrmRetargetPlan(
    runtime.manifest.skeleton,
    presentBones: vrmTargetParents.keys,
    targetHipsHeight: 0.8,
  );
  final sessions = <int, ArdySession>{};
  final port = ReceivePort();
  reply.send({
    'type': 'ready',
    'worker': index,
    'port': port.sendPort,
    'loadMs': loadMs,
    'backend': runtime.backend.name,
  });
  await for (final message in port) {
    if (message == null) break;
    final m = message as Map;
    final body = m['body'] as int;
    final startedUs = mainNow();
    final session = sessions.putIfAbsent(body, () => runtime.createSession(seed: 1000 + body));
    switch (m['mode']) {
      case 'replace':
        session.reset(seed: 1000 + body);
      case 'branch':
        session.branch(m['branchFrame'] as int);
    }
    final started = Stopwatch()..start();
    final chunk = session.generate(m['prompt'] as String, _windowFrames).single;
    final generationMs = started.elapsedMicroseconds / 1000;
    started.reset();
    final motion = ArdyMotion.fromChunks([chunk], skeleton: runtime.manifest.skeleton);
    for (var f = 0; f < motion.frameCount; f++) {
      retargetMotionFrame(motion, f.toDouble(), plan);
    }
    reply.send({
      'type': 'chunk',
      'body': body,
      'startFrame': chunk.startFrame,
      'frameCount': chunk.frameCount,
      'generationMs': generationMs,
      'retargetMs': started.elapsedMicroseconds / 1000,
      'requestedUs': m['requestedUs'],
      'startedUs': startedUs,
    });
  }
  runtime.close();
  port.close();
}
