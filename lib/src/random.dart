// SPDX-FileCopyrightText: Copyright (c) 2026 intsuc
// SPDX-License-Identifier: Apache-2.0
//
// Ported from ARDY Mini (https://github.com/intsuc/ardy-mini, commit
// 5e9ce2da), web/src/runtime/random.ts. Modified: translated to Dart.
// Mulberry32 uniforms and Marsaglia polar Gaussians, so a seed gives the same
// noise as the browser runtime. Math.imul is the low 32 bits of Dart's 64-bit
// product.

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

const _uint32Range = 0x100000000;
// JavaScript's Number.EPSILON.
const _epsilon = 2.220446049250313e-16;

int _imul(int a, int b) => (a * b) & 0xFFFFFFFF;

/// Hashes a seed like the upstream runtime: an int (or double) is taken
/// modulo 2^32, a string is hashed with FNV-1a over its UTF-8 bytes.
int seedToUint32(Object seed) {
  if (seed is int) return seed & 0xFFFFFFFF;
  if (seed is double) return seed.truncate() & 0xFFFFFFFF;
  if (seed is! String) throw ArgumentError.value(seed, 'seed', 'must be an int or a String');
  var hash = 0x811c9dc5;
  for (final byte in utf8.encode(seed)) {
    hash ^= byte;
    hash = _imul(hash, 0x01000193);
  }
  return hash & 0xFFFFFFFF;
}

/// A snapshot of [PortableRandom].
final class PortableRandomState {
  PortableRandomState(this.seed, this.state, this.spareNormal);

  factory PortableRandomState.fromJson(Map<String, Object?> json) =>
      PortableRandomState(json['seed'] as int, json['state'] as int, (json['spareNormal'] as num?)?.toDouble());

  final int seed;
  final int state;
  final double? spareNormal;

  Map<String, Object?> toJson() => {'seed': seed, 'state': state, 'spareNormal': spareNormal};
}

/// ARDY Mini's portable random generator.
final class PortableRandom {
  PortableRandom(Object seed) : seed = seedToUint32(seed) {
    _state = this.seed;
  }

  final int seed;
  late int _state;
  double? _spareNormal;

  PortableRandomState snapshot() => PortableRandomState(seed, _state, _spareNormal);

  void restore(PortableRandomState snapshot) {
    final spare = snapshot.spareNormal;
    if (snapshot.seed != seed ||
        snapshot.state < 0 ||
        snapshot.state >= _uint32Range ||
        (spare != null && !spare.isFinite)) {
      throw ArgumentError('Portable random snapshot is invalid');
    }
    _state = snapshot.state;
    _spareNormal = snapshot.spareNormal;
  }

  int nextUint32() {
    _state = (_state + 0x6d2b79f5) & 0xFFFFFFFF;
    var value = _state;
    value = _imul(value ^ (value >>> 15), value | 1);
    value ^= (value + _imul(value ^ (value >>> 7), value | 61)) & 0xFFFFFFFF;
    return (value ^ (value >>> 14)) & 0xFFFFFFFF;
  }

  double nextFloat() => (nextUint32() + 1) / (_uint32Range + 1);

  double nextNormal() {
    final spare = _spareNormal;
    if (spare != null) {
      _spareNormal = null;
      return spare;
    }
    double x, y, radiusSquared;
    do {
      x = 2 * nextFloat() - 1;
      y = 2 * nextFloat() - 1;
      radiusSquared = x * x + y * y;
    } while (radiusSquared <= _epsilon || radiusSquared >= 1);
    final scale = math.sqrt((-2 * math.log(radiusSquared)) / radiusSquared);
    _spareNormal = y * scale;
    return x * scale;
  }

  /// Writing into a Float32List rounds to float32, like Math.fround.
  void fillNormal(Float32List target, [int start = 0, int? end]) {
    final stop = end ?? target.length;
    for (var i = start; i < stop; i++) {
      target[i] = nextNormal();
    }
  }
}
