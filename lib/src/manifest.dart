// SPDX-License-Identifier: Apache-2.0
//
// The parts of ARDY Mini's published model.json that generation reads.

import 'dart:convert';
import 'dart:io';

import 'skeleton.dart';

List<double> _doubles(Object? v) => [for (final e in v as List) (e as num).toDouble()];
List<int> _ints(Object? v) => [for (final e in v as List) (e as num).toInt()];

/// Sizes of the model (`dimensions` in model.json).
class ArdyDimensions {
  ArdyDimensions(Map<String, dynamic> j)
    : fps = j['fps'] as int,
      generationFrames = j['generation_frames'] as int,
      generationTokens = j['generation_tokens'] as int,
      historyFrames = j['history_frames'] as int,
      historyTokens = j['history_tokens'] as int,
      hybridDim = j['hybrid_dim'] as int,
      latentDim = j['latent_dim'] as int,
      maxFrames = j['max_frames'] as int,
      maxTokens = j['max_tokens'] as int,
      motionDim = j['motion_dim'] as int,
      nframeRootDim = j['nframe_root_dim'] as int,
      framesPerToken = j['num_frames_per_token'] as int,
      numJoints = j['num_joints'] as int,
      rootFeaturesPerFrame = j['root_features_per_frame'] as int,
      textConditionDim = j['text_condition_dim'] as int;
  final int fps;
  final int generationFrames;
  final int generationTokens;
  final int historyFrames;
  final int historyTokens;
  final int hybridDim;
  final int latentDim;
  final int maxFrames;
  final int maxTokens;
  final int motionDim;
  final int nframeRootDim;
  final int framesPerToken;
  final int numJoints;
  final int rootFeaturesPerFrame;
  final int textConditionDim;
}

class ArdyDiffusion {
  ArdyDiffusion(Map<String, dynamic> j)
    : timesteps = _ints(j['timesteps']),
      alphasCumprod = _doubles(j['alphas_cumprod']),
      alphasCumprodPrev = _doubles(j['alphas_cumprod_prev']);
  final List<int> timesteps;
  final List<double> alphasCumprod;
  final List<double> alphasCumprodPrev;
}

class ArdyRecenter {
  ArdyRecenter(Map<String, dynamic> j)
    : positionIndices = _ints(j['position_indices']),
      headingIndices = _ints(j['heading_indices']),
      rootMean = _doubles(j['root_mean']),
      rootStd = _doubles(j['root_std']);
  final List<int> positionIndices;
  final List<int> headingIndices;
  final List<double> rootMean;
  final List<double> rootStd;
}

class ArdyLatentQuantization {
  ArdyLatentQuantization(Map<String, dynamic> j)
    : levels = _ints(j['levels']),
      mean = _doubles(j['mean']),
      std = _doubles(j['std']);
  final List<int> levels;
  final List<double> mean;
  final List<double> std;
}

class ArdyGraphSpec {
  ArdyGraphSpec(Map<String, dynamic> j)
    : inputs = (j['inputs'] as Map).cast<String, String>(),
      outputs = (j['outputs'] as Map).cast<String, String>();
  final Map<String, String> inputs;
  final Map<String, String> outputs;
}

/// The model's `model.json`: dimensions, diffusion schedule, graph names,
/// skeleton and notices.
class ArdyModelManifest {
  ArdyModelManifest(this.json)
    : dimensions = ArdyDimensions(json['dimensions'] as Map<String, dynamic>),
      diffusion = ArdyDiffusion(json['diffusion'] as Map<String, dynamic>),
      recenter = ArdyRecenter(json['recenter'] as Map<String, dynamic>),
      quantization = ArdyLatentQuantization(json['latent_quantization'] as Map<String, dynamic>),
      defaultCfgWeight = ((json['generation'] as Map)['default_cfg_weight'] as num).toDouble(),
      maxGenerationFrames = (json['generation'] as Map)['max_frames'] as int,
      skeleton = ArdySkeleton.fromJson(json['skeleton']),
      notices = [for (final n in (json['notices'] as List? ?? const [])) n as String],
      tokenizerMaxLength = (json['tokenizer'] as Map)['max_length'] as int,
      textEncoder = ArdyGraphSpec((json['graphs'] as Map)['text_encoder'] as Map<String, dynamic>),
      denoiser = ArdyGraphSpec((json['graphs'] as Map)['denoiser'] as Map<String, dynamic>),
      decoder = ArdyGraphSpec((json['graphs'] as Map)['decoder'] as Map<String, dynamic>);

  factory ArdyModelManifest.load(String path) =>
      ArdyModelManifest(jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>);

  final Map<String, dynamic> json;
  final ArdyDimensions dimensions;
  final ArdyDiffusion diffusion;
  final ArdyRecenter recenter;
  final ArdyLatentQuantization quantization;
  final double defaultCfgWeight;

  /// The most frames one `ArdySession.generate` call may produce.
  final int maxGenerationFrames;

  /// The source skeleton of the decoder outputs (Core27).
  final ArdySkeleton skeleton;

  /// The attribution notices the model ships (for an about or license screen).
  final List<String> notices;
  final int tokenizerMaxLength;
  final ArdyGraphSpec textEncoder;
  final ArdyGraphSpec denoiser;
  final ArdyGraphSpec decoder;
}
