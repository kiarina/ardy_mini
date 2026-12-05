// SPDX-License-Identifier: Apache-2.0

/// An unofficial pure-Dart runtime for ARDY Mini (English text to human
/// motion) with retargeting to VRM humanoid bones.
///
/// - [ArdyModelStore] downloads and verifies the model.
/// - [ArdyRuntime.load] opens it with an [ArdyBackend]: by default
///   [OnnxRuntimeBackend] (CPU, or DirectML on Windows).
/// - [ArdySession.generate] turns prompts into motion chunks.
/// - [createVrmRetargetPlan] and [retargetMotionFrame] map the motion to VRM
///   normalized bone rotations.
library;

export 'src/backend.dart';
export 'src/engine.dart';
export 'src/manifest.dart';
export 'src/model_store.dart';
export 'src/onnxruntime_backend.dart';
export 'package:onnxruntime_ffi/onnxruntime_ffi.dart' show ExecutionProvider, OnnxRuntime;
export 'src/random.dart' show PortableRandom, PortableRandomState, seedToUint32;
export 'src/skeleton.dart';
export 'src/tokenizer.dart';
export 'src/vrm_retarget.dart';
