// SPDX-License-Identifier: Apache-2.0

import 'dart:io';
import 'dart:typed_data';

import 'package:onnxruntime_ffi/onnxruntime_ffi.dart';

import 'backend.dart';

/// The default backend: ONNX Runtime through
/// [onnxruntime_ffi](https://github.com/kiarina/onnxruntime_ffi).
///
/// onnxruntime_ffi's build hook bundles ONNX Runtime: the CPU build (1.32) on
/// macOS and Linux, the DirectML build (1.24.4, which also runs the CPU
/// provider) on Windows.
final class OnnxRuntimeBackend implements ArdyBackend {
  /// Uses [providers] in order (the CPU takes what they cannot run). When
  /// [providers] is null, picks automatically: DirectML on Windows when the
  /// library has it, otherwise the CPU. When creating a session with the
  /// chosen providers fails (for example no Direct3D 12 GPU), it falls back
  /// to the CPU unless [fallbackToCpu] is false.
  ///
  /// [runtime] defaults to the library bundled by onnxruntime_ffi's build
  /// hook; pass `OnnxRuntime.open(path)` to use another library.
  ///
  /// [intraOpThreads] defaults to the number of performance cores on CPUs
  /// that mix performance and efficiency cores (onnxruntime_ffi's
  /// `performanceCoreCount()`, such as 8 on a Core i9-12900K), and to ONNX
  /// Runtime's own choice elsewhere. On that i9 one window took 0.94–1.06 s
  /// with ONNX Runtime's default and 0.39–0.43 s with 8 threads. Pass 0 to
  /// always let ONNX Runtime decide.
  OnnxRuntimeBackend({
    OnnxRuntime? runtime,
    List<ExecutionProvider>? providers,
    int? intraOpThreads,
    this.fallbackToCpu = true,
  }) : _runtime = runtime ?? OnnxRuntime(),
       _ownsRuntime = runtime == null,
       intraOpThreads = intraOpThreads ?? performanceCoreCount() {
    this.providers = providers ?? _automaticProviders(_runtime);
  }

  /// A CPU-only backend.
  factory OnnxRuntimeBackend.cpu({OnnxRuntime? runtime, int? intraOpThreads}) =>
      OnnxRuntimeBackend(runtime: runtime, providers: const [], intraOpThreads: intraOpThreads);

  final OnnxRuntime _runtime;
  final bool _ownsRuntime;

  /// The providers sessions are created with (empty: CPU).
  late final List<ExecutionProvider> providers;

  /// The intra-op thread count sessions are created with (null or 0: ONNX
  /// Runtime decides).
  final int? intraOpThreads;
  final bool fallbackToCpu;

  /// The providers each opened graph actually got (after any fallback), by
  /// model path. Empty list means CPU.
  final Map<String, List<ExecutionProvider>> openedWith = {};

  /// The ONNX Runtime version in use, such as `1.32.0`.
  String get onnxRuntimeVersion => _runtime.version;

  static List<ExecutionProvider> _automaticProviders(OnnxRuntime runtime) {
    if (Platform.isWindows && runtime.availableProviders.contains('DmlExecutionProvider')) {
      return const [ExecutionProvider.directML()];
    }
    return const [];
  }

  @override
  String get name {
    final list = providers.isEmpty ? 'cpu' : providers.join(',');
    return 'onnxruntime_ffi ${_runtime.version} ($list)';
  }

  @override
  ArdyGraphRunner open(String modelPath) {
    Session create(List<ExecutionProvider> list) =>
        _runtime.createSession(modelPath, SessionOptions(providers: list, intraOpThreads: intraOpThreads == 0 ? null : intraOpThreads));
    Session session;
    try {
      session = create(providers);
      openedWith[modelPath] = providers;
    } on Exception {
      if (providers.isEmpty || !fallbackToCpu) rethrow;
      session = create(const []);
      openedWith[modelPath] = const [];
    }
    return _OnnxRuntimeRunner(session);
  }

  /// Closes the ONNX Runtime environment if this backend created it. Call
  /// after closing the `ArdyRuntime`s that use this backend.
  void close() {
    if (_ownsRuntime) _runtime.close();
  }
}

final class _OnnxRuntimeRunner implements ArdyGraphRunner {
  _OnnxRuntimeRunner(this._session);
  final Session _session;

  @override
  Map<String, TypedData> run(Map<String, ArdyTensor> inputs, Map<String, ArdyOutputKind> outputs) {
    final feeds = <String, Tensor>{
      for (final MapEntry(key: name, value: t) in inputs.entries)
        name: t.float32Data != null
            ? Tensor(TensorElementType.float32, t.float32Data!, t.shape)
            : Tensor(TensorElementType.int64, t.int64Data!, t.shape),
    };
    final results = _session.run(feeds, outputNames: outputs.keys.toList());
    return {
      for (final MapEntry(key: name, value: kind) in outputs.entries)
        name: switch (kind) {
          ArdyOutputKind.float32 => results[name]!.asFloat32List(),
          ArdyOutputKind.boolean => _bytes(results[name]!),
        },
    };
  }

  static Uint8List _bytes(Tensor t) {
    if (t.type != TensorElementType.boolean) throw StateError('expected a bool tensor, got ${t.type.name}');
    return t.data as Uint8List;
  }

  @override
  void close() => _session.close();
}
