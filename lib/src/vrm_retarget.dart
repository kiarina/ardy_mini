// SPDX-FileCopyrightText: Copyright (c) 2026 intsuc
// SPDX-License-Identifier: Apache-2.0
//
// Ported from ARDY Mini (https://github.com/intsuc/ardy-mini, commit
// 5e9ce2da), web/src/vrm-retarget.ts, plus the RotationTrack and
// StructuredMotionResult shapes of web/src/motion-data.ts. Modified:
// translated to Dart; quaternions and vectors are records; ArdyMotion is
// built from generated chunks instead of normalizeStructuredMotion. The
// retargeting math is unchanged.

import 'dart:math' as math;
import 'dart:typed_data';

import 'engine.dart';
import 'skeleton.dart';

/// A quaternion `(x, y, z, w)`.
typedef ArdyQuaternion = ({double x, double y, double z, double w});

/// A vector `(x, y, z)`.
typedef ArdyVector3 = ({double x, double y, double z});

const ArdyQuaternion _identity = (x: 0.0, y: 0.0, z: 0.0, w: 1.0);

/// JavaScript's Number.EPSILON.
const _epsilon = 2.220446049250313e-16;

/// The VRM specification version of the target model.
///
/// VRM 0.x models are rotated by pi around Y when loaded (three-vrm's
/// `VRMUtils.rotateVRM0`), so their normalized rig needs the inverse basis
/// change too.
enum VrmMetaVersion { v0, v1 }

/// Distance from the Core27 hips origin to the lowest neutral-pose toe: the
/// source-rig scale used when translating ARDY root motion to a VRM.
const core27RestHipsHeight = 0.9544128252334833;

/// One Core27 joint driving one VRM humanoid bone.
final class VrmRetargetBindingDefinition {
  const VrmRetargetBindingDefinition(this.sourceJointName, this.targetBone);
  final String sourceJointName;

  /// A VRM humanoid bone name (`hips`, `leftUpperArm`, ...).
  final String targetBone;
}

/// Core27 has one more spine segment than the VRM humanoid hierarchy. Spine2
/// is deliberately omitted: its rotation is folded into the Spine3 →
/// upperChest local rotation by retargeting through source-global rotations.
const core27VrmBindings = <VrmRetargetBindingDefinition>[
  VrmRetargetBindingDefinition('Hips', 'hips'),
  VrmRetargetBindingDefinition('Spine', 'spine'),
  VrmRetargetBindingDefinition('Spine1', 'chest'),
  VrmRetargetBindingDefinition('Spine3', 'upperChest'),
  VrmRetargetBindingDefinition('Neck', 'neck'),
  VrmRetargetBindingDefinition('Head', 'head'),
  VrmRetargetBindingDefinition('LeftShoulder', 'leftShoulder'),
  VrmRetargetBindingDefinition('LeftArm', 'leftUpperArm'),
  VrmRetargetBindingDefinition('LeftForeArm', 'leftLowerArm'),
  VrmRetargetBindingDefinition('LeftHand', 'leftHand'),
  VrmRetargetBindingDefinition('LeftHandThumb1', 'leftThumbMetacarpal'),
  VrmRetargetBindingDefinition('RightShoulder', 'rightShoulder'),
  VrmRetargetBindingDefinition('RightArm', 'rightUpperArm'),
  VrmRetargetBindingDefinition('RightForeArm', 'rightLowerArm'),
  VrmRetargetBindingDefinition('RightHand', 'rightHand'),
  VrmRetargetBindingDefinition('RightHandThumb1', 'rightThumbMetacarpal'),
  VrmRetargetBindingDefinition('LeftUpLeg', 'leftUpperLeg'),
  VrmRetargetBindingDefinition('LeftLeg', 'leftLowerLeg'),
  VrmRetargetBindingDefinition('LeftFoot', 'leftFoot'),
  VrmRetargetBindingDefinition('LeftToeBase', 'leftToes'),
  VrmRetargetBindingDefinition('RightUpLeg', 'rightUpperLeg'),
  VrmRetargetBindingDefinition('RightLeg', 'rightLowerLeg'),
  VrmRetargetBindingDefinition('RightFoot', 'rightFoot'),
  VrmRetargetBindingDefinition('RightToeBase', 'rightToes'),
];

/// The part of the VRM humanoid hierarchy the bindings use (bone → parent).
const vrmTargetParents = <String, String?>{
  'hips': null,
  'spine': 'hips',
  'chest': 'spine',
  'upperChest': 'chest',
  'neck': 'upperChest',
  'head': 'neck',
  'leftShoulder': 'upperChest',
  'leftUpperArm': 'leftShoulder',
  'leftLowerArm': 'leftUpperArm',
  'leftHand': 'leftLowerArm',
  'leftThumbMetacarpal': 'leftHand',
  'rightShoulder': 'upperChest',
  'rightUpperArm': 'rightShoulder',
  'rightLowerArm': 'rightUpperArm',
  'rightHand': 'rightLowerArm',
  'rightThumbMetacarpal': 'rightHand',
  'leftUpperLeg': 'hips',
  'leftLowerLeg': 'leftUpperLeg',
  'leftFoot': 'leftLowerLeg',
  'leftToes': 'leftFoot',
  'rightUpperLeg': 'hips',
  'rightLowerLeg': 'rightUpperLeg',
  'rightFoot': 'rightLowerLeg',
  'rightToes': 'rightFoot',
};

/// A binding resolved for one VRM model.
final class VrmRetargetBinding {
  const VrmRetargetBinding._(this.sourceJointName, this.sourceJointIndex, this.targetBone, this.parentSourceJointIndex);
  final String sourceJointName;
  final int sourceJointIndex;
  final String targetBone;

  /// The source joint mapped to the nearest target-hierarchy parent that is
  /// actually present in this VRM; null means the normalized rig's root.
  final int? parentSourceJointIndex;
}

/// A model-specific binding plan from [createVrmRetargetPlan].
final class VrmRetargetPlan {
  const VrmRetargetPlan._({
    required this.bindings,
    required this.hipsSourceJointIndex,
    required this.metaVersion,
    required this.positionScale,
    required this.sourceHipsHeight,
    required this.targetHipsHeight,
  });
  final List<VrmRetargetBinding> bindings;
  final int hipsSourceJointIndex;
  final VrmMetaVersion metaVersion;
  final double positionScale;
  final double sourceHipsHeight;
  final double targetHipsHeight;

  /// The target bones in the order [retargetMotionFrame] returns them.
  List<String> get bones => [for (final b in bindings) b.targetBone];
}

double _positiveFinite(double value, String label) {
  if (!value.isFinite || value <= 0) throw RangeError('$label must be a positive finite number.');
  return value;
}

/// Builds a binding plan for one VRM model.
///
/// [presentBones] are the humanoid bone names the model has (`hips` is
/// required); missing optional bones are skipped and their children bind to
/// the nearest present ancestor. [targetHipsHeight] is the model's hips
/// height above its feet in the rest pose, in metres; root motion is scaled
/// by `targetHipsHeight / sourceHipsHeight`.
VrmRetargetPlan createVrmRetargetPlan(
  ArdySkeleton skeleton, {
  required Iterable<String> presentBones,
  required double targetHipsHeight,
  VrmMetaVersion metaVersion = VrmMetaVersion.v1,
  double sourceHipsHeight = core27RestHipsHeight,
}) {
  _positiveFinite(targetHipsHeight, 'Target hips height');
  _positiveFinite(sourceHipsHeight, 'Source hips height');
  final present = presentBones.toSet();
  if (!present.contains('hips')) throw RangeError('The VRM does not expose its required hips bone.');
  final sourceJointByName = {for (var i = 0; i < skeleton.jointNames.length; i++) skeleton.jointNames[i]: i};
  final candidates = [
    for (final definition in core27VrmBindings)
      if (sourceJointByName[definition.sourceJointName] case final index? when present.contains(definition.targetBone))
        (definition: definition, sourceJointIndex: index),
  ];
  final hips = candidates.where((c) => c.definition.targetBone == 'hips').firstOrNull;
  if (hips == null) throw RangeError('The source skeleton does not contain a Hips joint.');
  final candidateByTarget = {for (final c in candidates) c.definition.targetBone: c};
  final bindings = [
    for (final candidate in candidates)
      () {
        var targetParent = vrmTargetParents[candidate.definition.targetBone];
        int? parentSourceJointIndex;
        while (targetParent != null) {
          final parentCandidate = candidateByTarget[targetParent];
          if (parentCandidate != null) {
            parentSourceJointIndex = parentCandidate.sourceJointIndex;
            break;
          }
          targetParent = vrmTargetParents[targetParent];
        }
        return VrmRetargetBinding._(
          candidate.definition.sourceJointName,
          candidate.sourceJointIndex,
          candidate.definition.targetBone,
          parentSourceJointIndex,
        );
      }(),
  ];
  return VrmRetargetPlan._(
    bindings: List.unmodifiable(bindings),
    hipsSourceJointIndex: hips.sourceJointIndex,
    metaVersion: metaVersion,
    positionScale: targetHipsHeight / sourceHipsHeight,
    sourceHipsHeight: sourceHipsHeight,
    targetHipsHeight: targetHipsHeight,
  );
}

/// JavaScript's Math.hypot for four values (scaled to avoid overflow).
double _hypot4(double a, double b, double c, double d) {
  final max = [a.abs(), b.abs(), c.abs(), d.abs()].reduce(math.max);
  if (max == double.infinity) return double.infinity;
  if (max == 0) return 0;
  final x = a / max, y = b / max, z = c / max, w = d / max;
  return math.sqrt(x * x + y * y + z * z + w * w) * max;
}

ArdyQuaternion normalizeQuaternion(ArdyQuaternion q) {
  final magnitude = _hypot4(q.x, q.y, q.z, q.w);
  if (magnitude <= _epsilon) return _identity;
  return (x: q.x / magnitude, y: q.y / magnitude, z: q.z / magnitude, w: q.w / magnitude);
}

/// The Hamilton product `left * right`, normalized.
ArdyQuaternion multiplyQuaternions(ArdyQuaternion left, ArdyQuaternion right) {
  final (x: lx, y: ly, z: lz, w: lw) = left;
  final (x: rx, y: ry, z: rz, w: rw) = right;
  return normalizeQuaternion((
    x: lw * rx + lx * rw + ly * rz - lz * ry,
    y: lw * ry - lx * rz + ly * rw + lz * rx,
    z: lw * rz + lx * ry - ly * rx + lz * rw,
    w: lw * rw - lx * rx - ly * ry - lz * rz,
  ));
}

ArdyQuaternion invertQuaternion(ArdyQuaternion q) {
  final n = normalizeQuaternion(q);
  return (x: -n.x, y: -n.y, z: -n.z, w: n.w);
}

/// Spherical interpolation along the shorter arc; [alpha] is clamped to
/// [0, 1].
ArdyQuaternion slerpQuaternions(ArdyQuaternion start, ArdyQuaternion end, double alpha) {
  final t = math.max(0.0, math.min(1.0, alpha));
  final from = normalizeQuaternion(start);
  var to = normalizeQuaternion(end);
  var cosine = from.x * to.x + from.y * to.y + from.z * to.z + from.w * to.w;
  if (cosine < 0) {
    to = (x: -to.x, y: -to.y, z: -to.z, w: -to.w);
    cosine = -cosine;
  }
  if (cosine > 0.9995) {
    return normalizeQuaternion((
      x: from.x + (to.x - from.x) * t,
      y: from.y + (to.y - from.y) * t,
      z: from.z + (to.z - from.z) * t,
      w: from.w + (to.w - from.w) * t,
    ));
  }
  final angle = math.acos(math.max(-1.0, math.min(1.0, cosine)));
  final sine = math.sin(angle);
  final startWeight = math.sin((1 - t) * angle) / sine;
  final endWeight = math.sin(t * angle) / sine;
  return normalizeQuaternion((
    x: from.x * startWeight + to.x * endWeight,
    y: from.y * startWeight + to.y * endWeight,
    z: from.z * startWeight + to.z * endWeight,
    w: from.w * startWeight + to.w * endWeight,
  ));
}

ArdyQuaternion _matrix3Quaternion(Float32List v, int o) {
  final m00 = v[o], m01 = v[o + 1], m02 = v[o + 2];
  final m10 = v[o + 3], m11 = v[o + 4], m12 = v[o + 5];
  final m20 = v[o + 6], m21 = v[o + 7], m22 = v[o + 8];
  final trace = m00 + m11 + m22;
  double x, y, z, w;
  if (trace > 0) {
    final scale = math.sqrt(trace + 1) * 2;
    w = 0.25 * scale;
    x = (m21 - m12) / scale;
    y = (m02 - m20) / scale;
    z = (m10 - m01) / scale;
  } else if (m00 > m11 && m00 > m22) {
    final scale = math.sqrt(1 + m00 - m11 - m22) * 2;
    w = (m21 - m12) / scale;
    x = 0.25 * scale;
    y = (m01 + m10) / scale;
    z = (m02 + m20) / scale;
  } else if (m11 > m22) {
    final scale = math.sqrt(1 + m11 - m00 - m22) * 2;
    w = (m02 - m20) / scale;
    x = (m01 + m10) / scale;
    y = 0.25 * scale;
    z = (m12 + m21) / scale;
  } else {
    final scale = math.sqrt(1 + m22 - m00 - m11) * 2;
    w = (m10 - m01) / scale;
    x = (m02 + m20) / scale;
    y = (m12 + m21) / scale;
    z = 0.25 * scale;
  }
  return normalizeQuaternion((x: x, y: y, z: z, w: w));
}

/// Per-frame, per-joint rotations: quaternions `(x, y, z, w)` or row-major
/// 3×3 matrices.
final class ArdyRotationTrack {
  ArdyRotationTrack(this.values, this.frameCount, this.jointCount, this.components) {
    if (components != 4 && components != 9) throw ArgumentError.value(components, 'components', 'must be 4 or 9');
    if (values.length != frameCount * jointCount * components) {
      throw RangeError('Rotation track must contain frames × joints × $components values.');
    }
  }

  final Float32List values;
  final int frameCount;
  final int jointCount;

  /// 4 (quaternion xyzw) or 9 (row-major 3×3 matrix).
  final int components;
}

/// Generated motion on a source skeleton, ready to sample and retarget.
final class ArdyMotion {
  ArdyMotion({
    required this.skeleton,
    required this.positions,
    required this.frameCount,
    this.fps = 20,
    this.localRotations,
    this.globalRotations,
  }) {
    if (frameCount < 1 || positions.length != frameCount * skeleton.jointCount * 3) {
      throw RangeError('Motion joint positions must contain frames × ${skeleton.jointCount} × 3 values.');
    }
  }

  /// Joins consecutive chunks (for example everything one
  /// `ArdySession.generate` call returned) into one motion. Frame 0 is the
  /// first chunk's first frame.
  factory ArdyMotion.fromChunks(List<ArdyMotionChunk> chunks, {ArdySkeleton skeleton = ArdySkeleton.core27}) {
    if (chunks.isEmpty) throw ArgumentError('No chunks');
    Float32List join(Float32List Function(ArdyMotionChunk) pick) {
      if (chunks.length == 1) return pick(chunks.first);
      final result = Float32List(chunks.fold(0, (n, c) => n + pick(c).length));
      var offset = 0;
      for (final chunk in chunks) {
        result.setAll(offset, pick(chunk));
        offset += pick(chunk).length;
      }
      return result;
    }

    final frames = chunks.fold(0, (n, c) => n + c.frameCount);
    final joints = skeleton.jointCount;
    return ArdyMotion(
      skeleton: skeleton,
      positions: join((c) => c.posedJoints),
      frameCount: frames,
      fps: chunks.first.fps.toDouble(),
      localRotations: ArdyRotationTrack(join((c) => c.localRotations), frames, joints, 9),
      globalRotations: ArdyRotationTrack(join((c) => c.globalRotations), frames, joints, 9),
    );
  }

  final ArdySkeleton skeleton;

  /// `[frames, joints, 3]` world positions.
  final Float32List positions;
  final int frameCount;
  final double fps;
  final ArdyRotationTrack? localRotations;

  /// When present, authoritative for [sampleGlobalJointRotations].
  final ArdyRotationTrack? globalRotations;
}

ArdyQuaternion _rotationAtFrame(ArdyRotationTrack track, int frame, int joint) {
  final offset = (frame * track.jointCount + joint) * track.components;
  if (track.components == 4) {
    final v = track.values;
    return normalizeQuaternion((x: v[offset], y: v[offset + 1], z: v[offset + 2], w: v[offset + 3]));
  }
  return _matrix3Quaternion(track.values, offset);
}

/// Samples a rotation at a fractional frame (slerp between neighbours).
ArdyQuaternion sampleRotationTrack(ArdyRotationTrack track, double frameCursor, int joint) {
  if (!frameCursor.isFinite) throw RangeError('Rotation frame cursor must be finite.');
  if (joint < 0 || joint >= track.jointCount) throw RangeError('Rotation joint index is outside the track.');
  final cursor = math.max(0.0, math.min(track.frameCount - 1.0, frameCursor));
  final frame0 = cursor.floor();
  final frame1 = math.min(frame0 + 1, track.frameCount - 1);
  final first = _rotationAtFrame(track, frame0, joint);
  return frame0 == frame1 ? first : slerpQuaternions(first, _rotationAtFrame(track, frame1, joint), cursor - frame0);
}

/// Samples every joint's source-global rotation. A global track is
/// authoritative; otherwise globals are rebuilt from the local track. Null
/// when the motion has neither. Like the upstream (a Float32Array), the
/// results are rounded to float32.
List<ArdyQuaternion>? sampleGlobalJointRotations(ArdyMotion motion, double frameCursor) {
  final jointCount = motion.skeleton.jointCount;
  final output = Float32List(jointCount * 4);
  void write(int joint, ArdyQuaternion q) => output
    ..[joint * 4] = q.x
    ..[joint * 4 + 1] = q.y
    ..[joint * 4 + 2] = q.z
    ..[joint * 4 + 3] = q.w;
  ArdyQuaternion read(int joint) =>
      (x: output[joint * 4], y: output[joint * 4 + 1], z: output[joint * 4 + 2], w: output[joint * 4 + 3]);

  final global = motion.globalRotations;
  final local = motion.localRotations;
  if (global != null) {
    for (var joint = 0; joint < jointCount; joint++) {
      write(joint, sampleRotationTrack(global, frameCursor, joint));
    }
  } else if (local != null) {
    final state = Uint8List(jointCount);
    ArdyQuaternion resolve(int joint) {
      if (state[joint] == 2) return read(joint);
      if (state[joint] == 1) throw RangeError('Source skeleton parent links contain a cycle.');
      state[joint] = 1;
      final localRotation = sampleRotationTrack(local, frameCursor, joint);
      final parent = motion.skeleton.parents[joint];
      final result = parent == -1 ? localRotation : multiplyQuaternions(resolve(parent), localRotation);
      write(joint, result);
      state[joint] = 2;
      return result;
    }

    for (var joint = 0; joint < jointCount; joint++) {
      resolve(joint);
    }
  } else {
    return null;
  }
  return [for (var joint = 0; joint < jointCount; joint++) read(joint)];
}

/// Interpolates one source joint's world position at a fractional frame.
ArdyVector3 sampleJointPosition(ArdyMotion motion, double frameCursor, int joint) {
  if (!frameCursor.isFinite) throw RangeError('Position frame cursor must be finite.');
  if (joint < 0 || joint >= motion.skeleton.jointCount) {
    throw RangeError('Position joint index is outside the motion.');
  }
  final cursor = math.max(0.0, math.min(motion.frameCount - 1.0, frameCursor));
  final frame0 = cursor.floor();
  final frame1 = math.min(frame0 + 1, motion.frameCount - 1);
  final alpha = cursor - frame0;
  final stride = motion.skeleton.jointCount * 3;
  final o0 = frame0 * stride + joint * 3;
  final o1 = frame1 * stride + joint * 3;
  final v = motion.positions;
  return (
    x: v[o0] + (v[o1] - v[o0]) * alpha,
    y: v[o0 + 1] + (v[o1 + 1] - v[o0 + 1]) * alpha,
    z: v[o0 + 2] + (v[o1 + 2] - v[o0 + 2]) * alpha,
  );
}

/// The source position in the VRM normalized rig's space.
ArdyVector3 toVrmPosition(ArdyVector3 position, VrmMetaVersion metaVersion) =>
    metaVersion == VrmMetaVersion.v0 ? (x: -position.x, y: position.y, z: -position.z) : position;

/// The source rotation in the VRM normalized rig's space (normalized).
ArdyQuaternion toVrmQuaternion(ArdyQuaternion quaternion, VrmMetaVersion metaVersion) {
  final n = normalizeQuaternion(quaternion);
  return metaVersion == VrmMetaVersion.v0 ? (x: -n.x, y: n.y, z: -n.z, w: n.w) : n;
}

/// One VRM bone's normalized local rotation.
typedef VrmBoneRotation = ({String bone, ArdyQuaternion rotation});

/// A retargeted pose for a VRM normalized humanoid rig.
final class VrmRetargetFrame {
  const VrmRetargetFrame(this.hipsPosition, this.rotations);

  /// Absolute position for the normalized hips node (not a rest-pose
  /// delta), in metres.
  final ArdyVector3 hipsPosition;

  /// Normalized local rotations (relative to the T-pose, parent-relative), in
  /// the order of [VrmRetargetPlan.bones]. Empty when the motion has no
  /// rotations.
  final List<VrmBoneRotation> rotations;
}

/// Retargets the motion at [frameCursor] (fractional frames interpolate)
/// to the VRM normalized rig of [plan]'s model.
///
/// Each rotation can be given directly to a normalized-rig API, such as
/// three-vrm's normalized bone nodes or flutter_vrm's
/// `setNormalizedRotation`; [VrmRetargetFrame.hipsPosition] to the
/// normalized hips position.
VrmRetargetFrame retargetMotionFrame(ArdyMotion motion, double frameCursor, VrmRetargetPlan plan) {
  for (final binding in plan.bindings) {
    if (binding.sourceJointIndex >= motion.skeleton.jointCount ||
        motion.skeleton.jointNames[binding.sourceJointIndex] != binding.sourceJointName) {
      throw RangeError('The VRM retarget plan does not match the motion skeleton.');
    }
  }
  final sourceHips = sampleJointPosition(motion, frameCursor, plan.hipsSourceJointIndex);
  final hipsPosition = toVrmPosition((
    x: sourceHips.x * plan.positionScale,
    y: sourceHips.y * plan.positionScale,
    z: sourceHips.z * plan.positionScale,
  ), plan.metaVersion);
  final sourceGlobals = sampleGlobalJointRotations(motion, frameCursor);
  if (sourceGlobals == null) return VrmRetargetFrame(hipsPosition, const []);
  final rotations = <VrmBoneRotation>[
    for (final binding in plan.bindings)
      (
        bone: binding.targetBone,
        rotation: toVrmQuaternion(
          multiplyQuaternions(
            invertQuaternion(switch (binding.parentSourceJointIndex) {
              null => _identity,
              final parent => sourceGlobals[parent],
            }),
            sourceGlobals[binding.sourceJointIndex],
          ),
          plan.metaVersion,
        ),
      ),
  ];
  return VrmRetargetFrame(hipsPosition, List.unmodifiable(rotations));
}
