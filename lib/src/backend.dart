// SPDX-License-Identifier: Apache-2.0

import 'dart:typed_data';

/// An input tensor: float32 or int64 data with its shape.
final class ArdyTensor {
  ArdyTensor.float32(Float32List this.float32Data, this.shape) : int64Data = null;
  ArdyTensor.int64(Int64List this.int64Data, this.shape) : float32Data = null;

  final Float32List? float32Data;
  final Int64List? int64Data;
  final List<int> shape;
}

/// The element type the caller expects for an output.
enum ArdyOutputKind {
  /// Returned as a [Float32List].
  float32,

  /// An ONNX `bool` tensor, returned as a [Uint8List] with one byte (0 or 1)
  /// per element.
  boolean,
}

/// One loaded ONNX graph.
///
/// The runtime only needs "run this graph on named tensors and give me these
/// named outputs". Implementations wrap an ONNX Runtime binding.
abstract interface class ArdyGraphRunner {
  /// Runs the graph. [outputs] maps each requested output name to its kind;
  /// the result has one entry per requested output, holding data the caller
  /// may keep (not a view into memory the runner will reuse or free).
  Map<String, TypedData> run(Map<String, ArdyTensor> inputs, Map<String, ArdyOutputKind> outputs);

  /// Releases the graph.
  void close();
}

/// Opens ONNX graphs. The runtime opens three: `text_encoder.onnx`,
/// `denoiser.onnx` and `decoder.onnx`.
abstract interface class ArdyBackend {
  /// A short name for logs and reports.
  String get name;

  ArdyGraphRunner open(String modelPath);
}
