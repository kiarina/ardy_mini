// SPDX-License-Identifier: Apache-2.0
//
// An ArdyBackend on fonnx (https://pub.dev/packages/fonnx), which binds ONNX
// Runtime through dart:ffi and fetches a CPU build of it in its build hook.
//
// ardy_mini uses onnxruntime_ffi by default. To use fonnx instead, copy this
// file, add `fonnx: ^1.2.1` to your dependencies and set onnxruntime_ffi's
// hook to `build: none` (see ../pubspec.yaml). It uses fonnx's
// OrtSessionGraph from `package:fonnx/src/`, which is not part of fonnx's
// public API, so pin the fonnx version you test with.

import 'dart:typed_data';

import 'package:ardy_mini/ardy_mini.dart';
// ignore: implementation_imports
import 'package:fonnx/src/ort_session_graph.dart';

/// ONNX Runtime through fonnx, on the CPU execution provider (fonnx does not
/// expose provider selection).
class FonnxBackend implements ArdyBackend {
  @override
  String get name => 'fonnx';

  @override
  ArdyGraphRunner open(String modelPath) => _FonnxRunner(OrtSessionGraph(modelPath));
}

class _FonnxRunner implements ArdyGraphRunner {
  _FonnxRunner(this._graph);
  final OrtSessionGraph _graph;

  @override
  Map<String, TypedData> run(Map<String, ArdyTensor> inputs, Map<String, ArdyOutputKind> outputs) {
    final owned = <OwnedOrtValue>[];
    try {
      final names = <String>[];
      for (final MapEntry(key: name, value: tensor) in inputs.entries) {
        names.add(name);
        owned.add(
          tensor.float32Data != null
              ? _graph.floatTensor(tensor.float32Data!, tensor.shape)
              : _graph.int64Tensor(tensor.int64Data!, tensor.shape),
        );
      }
      final outputNames = outputs.keys.toList();
      final values = _graph.run(
        inputNames: names,
        inputValues: [for (final o in owned) o.value],
        outputNames: outputNames,
      );
      final result = <String, TypedData>{};
      for (var i = 0; i < outputNames.length; i++) {
        // floatData views the output buffer as float32; copy before release.
        final view = _graph.floatData(values[i]);
        result[outputNames[i]] = switch (outputs[outputNames[i]]!) {
          ArdyOutputKind.float32 => Float32List.fromList(view),
          // A bool tensor has one byte per element: the first `length` bytes.
          ArdyOutputKind.boolean => Uint8List.fromList(view.buffer.asUint8List(view.offsetInBytes, view.length)),
        };
        _graph.releaseValue(values[i]);
      }
      return result;
    } finally {
      for (final o in owned) {
        o.release();
      }
    }
  }

  @override
  void close() => _graph.close();
}
