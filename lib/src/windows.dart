// SPDX-FileCopyrightText: Copyright (c) 2026 intsuc
// SPDX-License-Identifier: Apache-2.0
//
// Ported from ARDY Mini (https://github.com/intsuc/ardy-mini, commit
// 5e9ce2da), web/src/runtime/windows.ts and ddim.ts: the autoregressive
// window helpers and the DDIM step. Modified: translated to Dart. Values
// written into a Float32List are rounded to float32 exactly where the
// TypeScript calls Math.fround.

import 'dart:math' as math;
import 'dart:typed_data';

import 'manifest.dart';
import 'random.dart';

class ArWindow {
  ArWindow({
    required this.x,
    required this.historyMask,
    required this.generationMask,
    required this.historyTokenMask,
    required this.generationTokenMask,
    required this.historyFrames,
    required this.generationFrames,
    required this.historyTokens,
    required this.generationTokens,
    required this.generationTokenOffset,
  });
  final Float32List x;
  final Float32List historyMask;
  final Float32List generationMask;
  final Float32List historyTokenMask;
  final Float32List generationTokenMask;
  final int historyFrames;
  final int generationFrames;
  final int historyTokens;
  final int generationTokens;
  final int generationTokenOffset;
}

ArWindow createArWindow(ArdyDimensions d, PortableRandom random, Float32List? history) {
  var historyTokens = 0;
  if (history != null) {
    if (history.length % d.hybridDim != 0) {
      throw RangeError('History length is not divisible by hybrid_dim');
    }
    historyTokens = history.length ~/ d.hybridDim;
    if (historyTokens > d.historyTokens) {
      throw RangeError('Continuation history cannot exceed ${d.historyTokens} tokens');
    }
  }
  final historyFrames = historyTokens * d.framesPerToken;
  final generationTokenOffset = historyTokens;
  if (generationTokenOffset + d.generationTokens > d.maxTokens) {
    throw RangeError('History and generation do not fit in the AR window');
  }
  final x = Float32List(d.maxTokens * d.hybridDim);
  if (history != null) x.setAll(0, history);
  random.fillNormal(x, generationTokenOffset * d.hybridDim, (generationTokenOffset + d.generationTokens) * d.hybridDim);

  final historyMask = Float32List(d.maxFrames)..fillRange(0, historyFrames, 1);
  final generationMask = Float32List(d.maxFrames)..fillRange(historyFrames, historyFrames + d.generationFrames, 1);
  final historyTokenMask = Float32List(d.maxTokens)..fillRange(0, historyTokens, 1);
  final generationTokenMask = Float32List(d.maxTokens)
    ..fillRange(generationTokenOffset, generationTokenOffset + d.generationTokens, 1);
  return ArWindow(
    x: x,
    historyMask: historyMask,
    generationMask: generationMask,
    historyTokenMask: historyTokenMask,
    generationTokenMask: generationTokenMask,
    historyFrames: historyFrames,
    generationFrames: d.generationFrames,
    historyTokens: historyTokens,
    generationTokens: d.generationTokens,
    generationTokenOffset: generationTokenOffset,
  );
}

Float32List createMotionPadMask(ArdyDimensions d, int validTokens) {
  if (validTokens <= 0 || validTokens > d.maxTokens) {
    throw RangeError('Invalid valid-token count');
  }
  return Float32List(d.maxFrames)..fillRange(0, validTokens * d.framesPerToken, 1);
}

/// ECMAScript's Math.round is not PyTorch's ties-to-even rounding.
double roundTiesToEven(double value) {
  if (!value.isFinite) return value;
  final floor = value.floorToDouble();
  final fraction = value - floor;
  if (fraction < 0.5) return floor;
  if (fraction > 0.5) return floor + 1;
  return floor % 2 == 0 ? floor : floor + 1;
}

class RecenterResult {
  RecenterResult(this.globalTranslation, this.firstHeadingAngle);
  final Float32List globalTranslation;
  final double firstHeadingAngle;
}

RecenterResult recenterAndRequantize(
  Float32List hybrid,
  int validTokens,
  ArdyDimensions d,
  ArdyRecenter recenter,
  ArdyLatentQuantization quantization,
  Float32List globalTranslation,
  int nextHistoryStartToken,
) {
  if (hybrid.length != d.maxTokens * d.hybridDim) {
    throw RangeError('Hybrid window has the wrong element count');
  }
  if (validTokens <= 0 ||
      validTokens > d.maxTokens ||
      nextHistoryStartToken < 0 ||
      nextHistoryStartToken >= validTokens) {
    throw RangeError('Invalid recenter window bounds');
  }
  final validFrames = validTokens * d.framesPerToken;
  final positionX = recenter.positionIndices[0];
  final positionZ = recenter.positionIndices[2];
  final headingCos = recenter.headingIndices[0];
  final headingSin = recenter.headingIndices[1];

  int rootOffset(int frame, int feature) =>
      (frame ~/ d.framesPerToken) * d.hybridDim + (frame % d.framesPerToken) * d.rootFeaturesPerFrame + feature;
  double rawRoot(int frame, int feature) =>
      hybrid[rootOffset(frame, feature)] * recenter.rootStd[feature] + recenter.rootMean[feature];

  final centerFrame = validFrames - 1;
  // new Float32Array([...]) rounds the center to float32.
  final center = Float32List.fromList([rawRoot(centerFrame, positionX), 0, rawRoot(centerFrame, positionZ)]);
  for (var frame = 0; frame < validFrames; frame++) {
    for (final (feature, centerValue) in [(positionX, center[0]), (positionZ, center[2])]) {
      final translated = rawRoot(frame, feature) - centerValue;
      hybrid[rootOffset(frame, feature)] = (translated - recenter.rootMean[feature]) / recenter.rootStd[feature];
    }
  }

  final latentOffset = d.nframeRootDim;
  for (var token = 0; token < validTokens; token++) {
    final tokenOffset = token * d.hybridDim;
    for (var feature = 0; feature < d.latentDim; feature++) {
      final index = tokenOffset + latentOffset + feature;
      final raw = hybrid[index] * quantization.std[feature] + quantization.mean[feature];
      final halfWidth = (quantization.levels[feature] / 2).floorToDouble();
      final clamped = math.max(-1.0, math.min(1.0, raw));
      final discrete = roundTiesToEven(clamped * halfWidth) / halfWidth;
      hybrid[index] = (discrete - quantization.mean[feature]) / quantization.std[feature];
    }
  }

  final firstHistoryFrame = nextHistoryStartToken * d.framesPerToken;
  final rawCos = rawRoot(firstHistoryFrame, headingCos);
  final rawSin = rawRoot(firstHistoryFrame, headingSin);
  return RecenterResult(
    Float32List.fromList([
      globalTranslation[0] + center[0],
      globalTranslation[1] + center[1],
      globalTranslation[2] + center[2],
    ]),
    math.atan2(rawSin, rawCos),
  );
}

class DdimStep {
  DdimStep(this.timestep, this.alpha, this.alphaPrevious);
  final int timestep;
  final double alpha;
  final double alphaPrevious;
}

DdimStep ddimStepForIndex(ArdyDiffusion diffusion, int inferenceIndex) {
  final timestep = diffusion.timesteps[inferenceIndex];
  final alpha = diffusion.alphasCumprod[timestep];
  final alphaPrevious = diffusion.alphasCumprodPrev[timestep];
  if (!(alpha > 0 && alpha <= 1 && alphaPrevious > 0 && alphaPrevious <= 1)) {
    throw RangeError('Invalid DDIM alpha at timestep $timestep');
  }
  return DdimStep(timestep, alpha, alphaPrevious);
}

/// Deterministic DDIM update (eta=0). Slots outside [start, end) are untouched.
void applyDdimStepInPlace(Float32List sample, Float32List predictedX0, DdimStep step, int start, int end) {
  final sqrtAlpha = math.sqrt(step.alpha);
  final sqrtReciprocalMinusOne = math.sqrt(1 / step.alpha - 1);
  final sqrtPrevious = math.sqrt(step.alphaPrevious);
  final sqrtOneMinusPrevious = math.sqrt(1 - step.alphaPrevious);
  for (var i = start; i < end; i++) {
    final predicted = predictedX0[i];
    final epsilon = sqrtReciprocalMinusOne == 0 ? 0.0 : (sample[i] / sqrtAlpha - predicted) / sqrtReciprocalMinusOne;
    sample[i] = predicted * sqrtPrevious + epsilon * sqrtOneMinusPrevious;
  }
}
