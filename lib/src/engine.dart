// SPDX-FileCopyrightText: Copyright (c) 2026 intsuc
// SPDX-License-Identifier: Apache-2.0
//
// Ported from ARDY Mini (https://github.com/intsuc/ardy-mini, commit
// 5e9ce2da), web/src/runtime/engine.ts (BrowserArdyRuntime and
// BrowserArdyGenerationSession). Modified: translated to Dart, synchronous,
// and runs the graphs through an ArdyBackend instead of onnxruntime-web; the
// numerics (text encoding, DDIM loop, recentering, decoding, continuation
// state) are unchanged.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'backend.dart';
import 'manifest.dart';
import 'onnxruntime_backend.dart';
import 'random.dart';
import 'tokenizer.dart';
import 'windows.dart';

/// Milliseconds spent in one [ArdySession.generate] call up to a chunk.
final class ArdyTimings {
  /// Text encoding (only on the first chunk of a call).
  double text = 0;

  /// Denoising, cumulative over the call's chunks so far.
  double denoising = 0;

  /// Decoding of this chunk.
  double decoding = 0;

  /// Wall time from the start of the call to the end of this chunk.
  double total = 0;

  Map<String, double> toJson() => {'text': text, 'denoising': denoising, 'decoding': decoding, 'total': total};
}

/// One generated window (up to 40 frames) of motion on the Core27 skeleton.
///
/// Arrays omit the batch dimension and hold exactly [frameCount] frames,
/// row-major: `[frame][joint][...]`. Positions are in metres, Y up, the
/// body facing +Z at heading 0.
final class ArdyMotionChunk {
  ArdyMotionChunk._({
    required this.prompt,
    required this.seed,
    required this.fps,
    required this.startFrame,
    required this.frameCount,
    required this.jointCount,
    required this.normalizedMotion,
    required this.posedJoints,
    required this.localRotations,
    required this.globalRotations,
    required this.rootPositions,
    required this.footContacts,
    required this.globalRootHeading,
    required this.hybridTokens,
    required this.timings,
  });

  final String prompt;
  final int seed;
  final int fps;

  /// The session frame of this chunk's first frame.
  final int startFrame;
  final int frameCount;
  final int jointCount;

  /// `[frames, motion_dim]` normalized motion features.
  final Float32List normalizedMotion;

  /// `[frames, joints, 3]` joint positions in world space.
  final Float32List posedJoints;

  /// `[frames, joints, 3, 3]` parent-relative rotation matrices, row-major.
  final Float32List localRotations;

  /// `[frames, joints, 3, 3]` world rotation matrices, row-major.
  final Float32List globalRotations;

  /// `[frames, 3]` root positions.
  final Float32List rootPositions;

  /// `[frames, 4]` foot contacts (0 or 1) for LeftFoot, LeftToeBase,
  /// RightFoot, RightToeBase.
  final Uint8List footContacts;

  /// `[frames, 2]` root heading as (cos, sin).
  final Float32List globalRootHeading;

  /// The hybrid tokens this chunk appended to the continuation state.
  final Float32List hybridTokens;
  final ArdyTimings timings;
}

/// Everything needed to resume a session: see [ArdySession.continuation].
final class ArdyContinuationState {
  ArdyContinuationState({
    required this.frameCount,
    required this.hybridTokens,
    required this.hybridDim,
    required this.random,
    required this.initialTranslation,
    required this.initialHeading,
  });

  final int frameCount;
  final Float32List hybridTokens;
  final int hybridDim;
  final PortableRandomState random;
  final List<double> initialTranslation;
  final double initialHeading;

  Map<String, Object?> toJson() => {
    'frameCount': frameCount,
    'hybridDim': hybridDim,
    'hybridTokens': hybridTokens.toList(),
    'random': random.toJson(),
    'initialTranslation': initialTranslation,
    'initialHeading': initialHeading,
  };

  factory ArdyContinuationState.fromJson(Map<String, Object?> json) => ArdyContinuationState(
    frameCount: json['frameCount'] as int,
    hybridDim: json['hybridDim'] as int,
    hybridTokens: Float32List.fromList([for (final v in json['hybridTokens'] as List) (v as num).toDouble()]),
    random: PortableRandomState.fromJson((json['random'] as Map).cast<String, Object?>()),
    initialTranslation: [for (final v in json['initialTranslation'] as List) (v as num).toDouble()],
    initialHeading: (json['initialHeading'] as num).toDouble(),
  );
}

/// A loaded ARDY Mini model: the manifest, the tokenizer and three graphs.
///
/// One runtime can serve many [ArdySession]s (one per body). Calls are
/// synchronous and block the calling isolate; run generation on a background
/// isolate in an app.
final class ArdyRuntime {
  ArdyRuntime._(
    this.manifest,
    this.tokenizer,
    this._textEncoder,
    this._denoiser,
    this._decoder,
    this.loadMilliseconds,
    this.backend,
    this._ownedBackend,
  );

  /// Loads the model in [modelDirectory] (the directory holding `model.json`,
  /// the three `.onnx` files and `tokenizer/`; see `ArdyModelStore`) and opens
  /// the graphs with [backend] (default: a new [OnnxRuntimeBackend], which
  /// picks DirectML on Windows when available and the CPU otherwise).
  static ArdyRuntime load(String modelDirectory, [ArdyBackend? backend]) {
    final ownedBackend = backend == null ? OnnxRuntimeBackend() : null;
    final graphs = backend ?? ownedBackend!;
    final watch = Stopwatch()..start();
    final manifest = ArdyModelManifest.load(p.join(modelDirectory, 'model.json'));
    final tokenizer = ArdyTokenizer.fromFile(
      p.join(modelDirectory, 'tokenizer', 'tokenizer.json'),
      maxLength: manifest.tokenizerMaxLength,
    );
    final loadMs = <String, double>{};
    final opened = <ArdyGraphRunner>[];
    ArdyGraphRunner open(String name) {
      final started = watch.elapsedMicroseconds;
      final runner = graphs.open(p.join(modelDirectory, '$name.onnx'));
      opened.add(runner);
      loadMs[name] = (watch.elapsedMicroseconds - started) / 1000;
      return runner;
    }

    try {
      final decoder = open('decoder');
      final textEncoder = open('text_encoder');
      final denoiser = open('denoiser');
      loadMs['total'] = watch.elapsedMicroseconds / 1000;
      return ArdyRuntime._(manifest, tokenizer, textEncoder, denoiser, decoder, loadMs, graphs, ownedBackend);
    } catch (_) {
      for (final runner in opened) {
        runner.close();
      }
      ownedBackend?.close();
      rethrow;
    }
  }

  final ArdyModelManifest manifest;
  final ArdyTokenizer tokenizer;
  final ArdyGraphRunner _textEncoder;
  final ArdyGraphRunner _denoiser;
  final ArdyGraphRunner _decoder;

  /// The backend the graphs were opened with.
  final ArdyBackend backend;
  final OnnxRuntimeBackend? _ownedBackend;

  /// Milliseconds to open each graph, and `total`.
  final Map<String, double> loadMilliseconds;
  bool _closed = false;

  /// Starts a generation session. The same [seed] (an int or a string)
  /// gives the same motion as ARDY Mini's browser runtime for the same
  /// prompts and lengths. [initialTranslation] and [initialHeading] (radians)
  /// place the body before its first frame.
  ArdySession createSession({required Object seed, List<double>? initialTranslation, double? initialHeading}) {
    _checkOpen();
    return ArdySession._(this, seed, initialTranslation, initialHeading);
  }

  void _checkOpen() {
    if (_closed) throw StateError('ArdyRuntime is closed');
  }

  /// Closes the three graphs. Sessions of this runtime can no longer generate.
  void close() {
    if (_closed) return;
    _closed = true;
    _textEncoder.close();
    _denoiser.close();
    _decoder.close();
    _ownedBackend?.close();
  }
}

class _PreparedHistory {
  _PreparedHistory(this.history, this.globalTranslation, this.firstHeadingAngle);
  final Float32List? history;
  final Float32List globalTranslation;
  final double firstHeadingAngle;
}

({Float32List translation, double heading}) _finiteTransform(List<double>? translation, double? heading) {
  final resolved = translation ?? const [0.0, 0.0, 0.0];
  if (resolved.length != 3 || resolved.any((v) => !v.isFinite) || (heading != null && !heading.isFinite)) {
    throw ArgumentError('Initial root transform must contain finite values');
  }
  final rounded = Float32List.fromList(resolved);
  if (rounded.any((v) => !v.isFinite)) {
    throw RangeError('Initial root translation must be representable as float32');
  }
  return (translation: rounded, heading: heading == null ? 0.0 : math.atan2(math.sin(heading), math.cos(heading)));
}

double _ms(Stopwatch w, int startedUs) => (w.elapsedMicroseconds - startedUs) / 1000;

/// One body's generation stream: a seed, the motion generated so far, and
/// the random state. [generate] continues from the end; [branch] crops the
/// end so the next [generate] replaces it (for a prompt change).
final class ArdySession {
  ArdySession._(this._runtime, Object seed, List<double>? translation, double? heading)
    : _random = PortableRandom(seed) {
    final transform = _finiteTransform(translation, heading);
    _initialTranslation = transform.translation;
    _initialHeading = transform.heading;
  }

  final ArdyRuntime _runtime;
  PortableRandom _random;
  Float32List _globalHybrid = Float32List(0);
  int _frameCount = 0;
  late Float32List _initialTranslation;
  late double _initialHeading;

  /// Frames generated so far (after [branch], the kept frames).
  int get frameCount => _frameCount;

  /// The session's seed as an unsigned 32-bit integer.
  int get seed => _random.seed;

  ArdyModelManifest get _m => _runtime.manifest;

  /// Starts over with a new seed and placement.
  void reset({required Object seed, List<double>? initialTranslation, double? initialHeading}) {
    final transform = _finiteTransform(initialTranslation, initialHeading);
    _random = PortableRandom(seed);
    _globalHybrid = Float32List(0);
    _frameCount = 0;
    _initialTranslation = transform.translation;
    _initialHeading = transform.heading;
  }

  /// Crops the session to the last complete four-frame token at or before
  /// [frame], and returns the frame it actually kept. The next [generate]
  /// continues from there.
  int branch(int frame) {
    if (frame < 0 || frame > _frameCount) {
      throw RangeError('Branch frame is outside the generated session');
    }
    final d = _m.dimensions;
    final tokens = frame ~/ d.framesPerToken;
    _globalHybrid = Float32List.fromList(_globalHybrid.sublist(0, tokens * d.hybridDim));
    _frameCount = tokens * d.framesPerToken;
    return _frameCount;
  }

  /// A copy of the state needed to continue this session later, possibly in
  /// another process (see [ArdyContinuationState.toJson]).
  ArdyContinuationState continuation() => ArdyContinuationState(
    frameCount: _frameCount,
    hybridTokens: Float32List.fromList(_globalHybrid),
    hybridDim: _m.dimensions.hybridDim,
    random: _random.snapshot(),
    initialTranslation: [..._initialTranslation],
    initialHeading: _initialHeading,
  );

  /// Replaces this session's state with [state].
  void restore(ArdyContinuationState state) {
    final d = _m.dimensions;
    final transform = _finiteTransform(state.initialTranslation, state.initialHeading);
    final tokenCount = state.hybridTokens.length / d.hybridDim;
    final expectedTokenCount = (state.frameCount / d.framesPerToken).ceil();
    if (state.hybridDim != d.hybridDim ||
        state.hybridTokens.length % d.hybridDim != 0 ||
        state.frameCount < 0 ||
        tokenCount != expectedTokenCount) {
      throw RangeError('Continuation state does not match this model');
    }
    if (state.hybridTokens.any((v) => !v.isFinite)) {
      throw ArgumentError('Continuation contains non-finite hybrid tokens');
    }
    _random = PortableRandom(state.random.seed)..restore(state.random);
    _globalHybrid = Float32List.fromList(state.hybridTokens);
    _frameCount = state.frameCount;
    _initialTranslation = transform.translation;
    _initialHeading = transform.heading;
  }

  _PreparedHistory _prepareHistory(int requestedFrames) {
    final d = _m.dimensions;
    final r = _m.recenter;
    final fpt = d.framesPerToken;
    final available = math.min(_frameCount ~/ fpt, _globalHybrid.length ~/ d.hybridDim);
    final requested = [d.historyTokens, requestedFrames ~/ fpt, available].reduce(math.min);
    final positionX = r.positionIndices[0];
    final positionY = r.positionIndices[1];
    final positionZ = r.positionIndices[2];
    final headingCos = r.headingIndices[0];
    final headingSin = r.headingIndices[1];
    if (requested == 0) {
      if (available > 0) {
        final lastFrame = available * fpt - 1;
        final offset = (lastFrame ~/ fpt) * d.hybridDim + (lastFrame % fpt) * d.rootFeaturesPerFrame;
        double raw(int f) => _globalHybrid[offset + f] * r.rootStd[f] + r.rootMean[f];
        return _PreparedHistory(
          null,
          Float32List.fromList([raw(positionX), _initialTranslation[1], raw(positionZ)]),
          math.atan2(raw(headingSin), raw(headingCos)),
        );
      }
      return _PreparedHistory(null, Float32List.fromList(_initialTranslation), _initialHeading);
    }

    final firstToken = available - requested;
    final history = Float32List.fromList(_globalHybrid.sublist(firstToken * d.hybridDim, available * d.hybridDim));
    int rootOffset(int frame, int f) => (frame ~/ fpt) * d.hybridDim + (frame % fpt) * d.rootFeaturesPerFrame + f;
    double rawRoot(int frame, int f) => history[rootOffset(frame, f)] * r.rootStd[f] + r.rootMean[f];
    final historyFrames = requested * fpt;
    final lastFrame = historyFrames - 1;
    final centerX = rawRoot(lastFrame, positionX);
    final centerZ = rawRoot(lastFrame, positionZ);
    final firstCos = rawRoot(0, headingCos);
    final firstSin = rawRoot(0, headingSin);
    for (var frame = 0; frame < historyFrames; frame++) {
      for (final (f, center) in [
        (positionX, centerX),
        // The upstream engine removes the external y offset from stored
        // history; the decoder adds it back once.
        (positionY, _initialTranslation[1]),
        (positionZ, centerZ),
      ]) {
        final translated = rawRoot(frame, f) - center;
        history[rootOffset(frame, f)] = (translated - r.rootMean[f]) / r.rootStd[f];
      }
    }
    return _PreparedHistory(
      history,
      Float32List.fromList([centerX, _initialTranslation[1], centerZ]),
      math.atan2(firstSin, firstCos),
    );
  }

  Float32List _encodeText(String prompt) {
    final encoded = _runtime.tokenizer.encode(prompt);
    final i = _m.textEncoder.inputs;
    final name = _m.textEncoder.outputs['textConditions']!;
    final out = _runtime._textEncoder.run(
      {
        i['inputIds']!: ArdyTensor.int64(encoded.inputIds, [1, encoded.length]),
        i['attentionMask']!: ArdyTensor.int64(encoded.attentionMask, [1, encoded.length]),
        i['tokenTypeIds']!: ArdyTensor.int64(encoded.tokenTypeIds, [1, encoded.length]),
      },
      {name: ArdyOutputKind.float32},
    );
    final conditions = out[name] as Float32List;
    if (conditions.length != _m.dimensions.textConditionDim) {
      throw StateError('text_conditions has ${conditions.length} elements');
    }
    return conditions;
  }

  void _denoise(ArWindow window, Float32List text, _PreparedHistory prepared, double cfgWeight) {
    final d = _m.dimensions;
    final i = _m.denoiser.inputs;
    final predName = _m.denoiser.outputs['predX0']!;
    final start = window.generationTokenOffset * d.hybridDim;
    final end = (window.generationTokenOffset + window.generationTokens) * d.hybridDim;
    final timestep = Int64List(1);
    final feeds = {
      i['cfgWeight']!: ArdyTensor.float32(Float32List.fromList([cfgWeight]), [1]),
      i['x']!: ArdyTensor.float32(window.x, [1, d.maxTokens, d.hybridDim]),
      i['historyLength']!: ArdyTensor.int64(Int64List.fromList([window.historyFrames]), [1]),
      i['generationLength']!: ArdyTensor.int64(Int64List.fromList([window.generationFrames]), [1]),
      i['historyMask']!: ArdyTensor.float32(window.historyMask, [1, d.maxFrames]),
      i['generationMask']!: ArdyTensor.float32(window.generationMask, [1, d.maxFrames]),
      i['historyTokenMask']!: ArdyTensor.float32(window.historyTokenMask, [1, d.maxTokens]),
      i['generationTokenMask']!: ArdyTensor.float32(window.generationTokenMask, [1, d.maxTokens]),
      // The text encoder's output keeps its [1, 1, 2048] shape upstream.
      i['textConditions']!: ArdyTensor.float32(text, [1, 1, d.textConditionDim]),
      i['timestep']!: ArdyTensor.int64(timestep, [1]),
      i['firstHeadingAngle']!: ArdyTensor.float32(Float32List.fromList([prepared.firstHeadingAngle]), [1]),
    };
    for (var index = 0; index < _m.diffusion.timesteps.length; index++) {
      final step = ddimStepForIndex(_m.diffusion, index);
      timestep[0] = step.timestep;
      final pred = _runtime._denoiser.run(feeds, {predName: ArdyOutputKind.float32})[predName] as Float32List;
      applyDdimStepInPlace(window.x, pred, step, start, end);
    }
  }

  Map<String, TypedData> _decode(Float32List hybrid, int validTokens, Float32List translation) {
    final d = _m.dimensions;
    final i = _m.decoder.inputs;
    final o = _m.decoder.outputs;
    return _runtime._decoder.run(
      {
        i['hybridTokens']!: ArdyTensor.float32(hybrid, [1, d.maxTokens, d.hybridDim]),
        i['motionPadMask']!: ArdyTensor.float32(createMotionPadMask(d, validTokens), [1, d.maxFrames]),
        i['globalTranslation']!: ArdyTensor.float32(translation, [1, 3]),
      },
      {
        for (final entry in o.entries)
          entry.value: entry.key == 'footContacts' ? ArdyOutputKind.boolean : ArdyOutputKind.float32,
      },
    );
  }

  Float32List _globalHybridTokens(
    Float32List decodedMotion,
    Float32List decoderHybrid,
    int generatedFrameOffset,
    int generationTokenOffset,
    int tokenCount,
  ) {
    final d = _m.dimensions;
    final result = Float32List(tokenCount * d.hybridDim);
    for (var token = 0; token < tokenCount; token++) {
      final dst = token * d.hybridDim;
      final src = (generationTokenOffset + token) * d.hybridDim;
      for (var f = 0; f < d.framesPerToken; f++) {
        final sourceFrame = generatedFrameOffset + token * d.framesPerToken + f;
        final sourceMotion = sourceFrame * d.motionDim;
        result.setRange(
          dst + f * d.rootFeaturesPerFrame,
          dst + (f + 1) * d.rootFeaturesPerFrame,
          decodedMotion,
          sourceMotion,
        );
      }
      result.setRange(dst + d.nframeRootDim, dst + d.hybridDim, decoderHybrid, src + d.nframeRootDim);
    }
    return result;
  }

  /// Generates [durationFrames] frames (1 to the manifest's
  /// `maxGenerationFrames`, 200) of [prompt], continuing this session, in
  /// windows of 40 frames. Each window is passed to [onChunk] as soon as it
  /// is decoded, and all are returned.
  ///
  /// [cfgWeight] defaults to the model's (2.0); [historyFrames] (0–40) is how
  /// much of the previous motion conditions the next window.
  List<ArdyMotionChunk> generate(
    String prompt,
    int durationFrames, {
    double? cfgWeight,
    int? historyFrames,
    void Function(ArdyMotionChunk chunk)? onChunk,
  }) {
    _runtime._checkOpen();
    if (prompt.trim().isEmpty) throw ArgumentError('Prompt must not be empty');
    final d = _m.dimensions;
    if (durationFrames <= 0 || durationFrames > _m.maxGenerationFrames) {
      throw RangeError('Session generation must be 1–${_m.maxGenerationFrames} frames');
    }
    final cfg = cfgWeight ?? _m.defaultCfgWeight;
    if (!cfg.isFinite || cfg < 0 || cfg > 100) {
      throw RangeError('CFG weight must be finite and between 0 and 100');
    }
    final requestedHistory = historyFrames ?? d.historyFrames;
    if (requestedHistory < 0 || requestedHistory > d.historyFrames) {
      throw RangeError('History frame count is invalid');
    }
    // A partial token cannot be encoded back into a continuation; crop it.
    if (_frameCount % d.framesPerToken != 0) branch(_frameCount);

    final watch = Stopwatch()..start();
    final windowCount = (durationFrames / d.generationFrames).ceil();
    var started = watch.elapsedMicroseconds;
    final text = _encodeText(prompt);
    final textMs = _ms(watch, started);
    final o = _m.decoder.outputs;
    final chunks = <ArdyMotionChunk>[];
    var written = 0;
    var denoisingMs = 0.0;
    for (var w = 0; w < windowCount; w++) {
      final prepared = _prepareHistory(requestedHistory);
      final window = createArWindow(d, _random, prepared.history);
      started = watch.elapsedMicroseconds;
      _denoise(window, text, prepared, cfg);
      denoisingMs += _ms(watch, started);

      final validTokens = window.historyTokens + window.generationTokens;
      final decoderHybrid = Float32List(d.maxTokens * d.hybridDim)..setRange(0, validTokens * d.hybridDim, window.x);
      final recentered = recenterAndRequantize(
        decoderHybrid,
        validTokens,
        d,
        _m.recenter,
        _m.quantization,
        prepared.globalTranslation,
        math.max(0, validTokens - d.historyTokens),
      );
      started = watch.elapsedMicroseconds;
      final decoded = _decode(decoderHybrid, validTokens, recentered.globalTranslation);
      final decodingMs = _ms(watch, started);

      final frames = math.min(d.generationFrames, durationFrames - written);
      final offset = window.historyFrames;
      final tokens = (frames / d.framesPerToken).ceil();
      final hybridTokens = _globalHybridTokens(
        decoded[o['normalizedMotion']!] as Float32List,
        decoderHybrid,
        offset,
        window.generationTokenOffset,
        tokens,
      );
      _globalHybrid = Float32List(_globalHybrid.length + hybridTokens.length)
        ..setAll(0, _globalHybrid)
        ..setAll(_globalHybrid.length, hybridTokens);

      Float32List floats(String key, int stride) {
        final data = decoded[o[key]!];
        if (data is! Float32List || data.length != d.maxFrames * stride) {
          throw StateError('Decoder output $key has an unexpected size');
        }
        return Float32List.fromList(data.sublist(offset * stride, (offset + frames) * stride));
      }

      final contacts = decoded[o['footContacts']!];
      if (contacts is! Uint8List || contacts.length != d.maxFrames * 4) {
        throw StateError('Decoder output footContacts has an unexpected size');
      }
      final timings = ArdyTimings()
        ..text = w == 0 ? textMs : 0
        ..denoising = denoisingMs
        ..decoding = decodingMs;
      final chunk = ArdyMotionChunk._(
        prompt: prompt,
        seed: _random.seed,
        fps: d.fps,
        startFrame: _frameCount,
        frameCount: frames,
        jointCount: d.numJoints,
        normalizedMotion: floats('normalizedMotion', d.motionDim),
        posedJoints: floats('posedJoints', d.numJoints * 3),
        localRotations: floats('localRotations', d.numJoints * 9),
        globalRotations: floats('globalRotations', d.numJoints * 9),
        rootPositions: floats('rootPositions', 3),
        footContacts: Uint8List.fromList(contacts.sublist(offset * 4, (offset + frames) * 4)),
        globalRootHeading: floats('globalRootHeading', 2),
        hybridTokens: hybridTokens,
        timings: timings,
      );
      _frameCount += frames;
      written += frames;
      timings.total = watch.elapsedMicroseconds / 1000;
      chunks.add(chunk);
      onChunk?.call(chunk);
    }
    return chunks;
  }
}
