// Generates a few seconds of motion on fonnx's ONNX Runtime (CPU).
//
//   dart run bin/generate.dart <model dir> ["prompt"]
import 'package:ardy_mini/ardy_mini.dart';
import 'package:ardy_mini_fonnx_example/fonnx_backend.dart';

void main(List<String> args) {
  final runtime = ArdyRuntime.load(args[0], FonnxBackend());
  print('loaded in ${runtime.loadMilliseconds['total']!.round()} ms with ${runtime.backend.name}');
  final session = runtime.createSession(seed: 42);
  for (final chunk in session.generate(args.length > 1 ? args[1] : 'A person waves with the right hand.', 80)) {
    print('frames ${chunk.startFrame}–${chunk.startFrame + chunk.frameCount - 1} in ${chunk.timings.total.round()} ms');
  }
  runtime.close();
}
