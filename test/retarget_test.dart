// Checks the Dart port of vrm-retarget.ts against values printed by the
// unmodified TypeScript (tool/reference/src/retarget_expected.ts).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ardy_mini/ardy_mini.dart';
import 'package:test/test.dart';

// JavaScript and Dart differ only in the last bits of Math.hypot.
const _tolerance = 1e-12;

Float32List _floats(Object? list) => Float32List.fromList([for (final v in list as List) (v as num).toDouble()]);

ArdyQuaternion _quaternion(Object? list) {
  final v = [for (final e in list as List) (e as num).toDouble()];
  return (x: v[0], y: v[1], z: v[2], w: v[3]);
}

Matcher _closeToQuaternion(ArdyQuaternion expected) => predicate<ArdyQuaternion>(
  (q) =>
      (q.x - expected.x).abs() <= _tolerance &&
      (q.y - expected.y).abs() <= _tolerance &&
      (q.z - expected.z).abs() <= _tolerance &&
      (q.w - expected.w).abs() <= _tolerance,
  'close to $expected',
);

void main() {
  final fixture = jsonDecode(File('test/fixtures/retarget_reference.json').readAsStringSync()) as Map<String, dynamic>;
  final skeleton = ArdySkeleton.fromJson(fixture['skeleton']);

  test('skeleton metadata normalizes like the TypeScript', () {
    final expected = fixture['skeleton'] as Map<String, dynamic>;
    expect(skeleton.id, expected['id']);
    expect(skeleton.jointNames, expected['jointNames']);
    expect(skeleton.parents, expected['parents']);
    expect(skeleton.contactJointIndices, expected['contactJointIndices']);
    expect(skeleton.contactNames, expected['contactNames']);
    expect(skeleton.jointNames, ArdySkeleton.core27.jointNames);
  });

  test('quaternion product and slerp', () {
    for (final op in fixture['quaternionOps'] as List) {
      final a = _quaternion(op['a']);
      final b = _quaternion(op['b']);
      expect(multiplyQuaternions(a, b), _closeToQuaternion(_quaternion(op['product'])));
      expect(slerpQuaternions(a, b, (op['t'] as num).toDouble()), _closeToQuaternion(_quaternion(op['slerp'])));
    }
  });

  for (final c in fixture['cases'] as List) {
    test('retargetMotionFrame: ${c['name']}', () {
      final frames = c['frames'] as int;
      ArdyRotationTrack? track(Object? json) => json == null
          ? null
          : ArdyRotationTrack(_floats((json as Map)['values']), frames, skeleton.jointCount, json['components'] as int);
      final motion = ArdyMotion(
        skeleton: skeleton,
        positions: _floats(c['positions']),
        frameCount: frames,
        localRotations: track(c['localRotations']),
        globalRotations: track(c['globalRotations']),
      );
      final planJson = c['plan'] as Map<String, dynamic>;
      final plan = createVrmRetargetPlan(
        skeleton,
        presentBones: (planJson['presentBones'] as List).cast<String>(),
        targetHipsHeight: (planJson['targetHipsHeight'] as num).toDouble(),
        metaVersion: planJson['metaVersion'] == '0' ? VrmMetaVersion.v0 : VrmMetaVersion.v1,
        sourceHipsHeight: (planJson['sourceHipsHeight'] as num?)?.toDouble() ?? core27RestHipsHeight,
      );
      final expectedPlan = c['expectedPlan'] as Map<String, dynamic>;
      expect(plan.hipsSourceJointIndex, expectedPlan['hipsSourceJointIndex']);
      expect(plan.positionScale, (expectedPlan['positionScale'] as num).toDouble());
      expect([
        for (final b in plan.bindings)
          {
            'sourceJointName': b.sourceJointName,
            'sourceJointIndex': b.sourceJointIndex,
            'targetBone': b.targetBone,
            'parentSourceJointIndex': b.parentSourceJointIndex,
          },
      ], expectedPlan['bindings']);

      for (final f in c['frames_out'] as List) {
        final cursor = (f['cursor'] as num).toDouble();
        final pose = retargetMotionFrame(motion, cursor, plan);
        final hips = [for (final v in f['hipsPosition'] as List) (v as num).toDouble()];
        expect(pose.hipsPosition.x, closeTo(hips[0], _tolerance));
        expect(pose.hipsPosition.y, closeTo(hips[1], _tolerance));
        expect(pose.hipsPosition.z, closeTo(hips[2], _tolerance));
        final rotations = f['rotations'] as List;
        expect(pose.rotations.length, rotations.length, reason: 'cursor $cursor');
        for (var i = 0; i < rotations.length; i++) {
          expect(pose.rotations[i].bone, rotations[i]['targetBone']);
          expect(
            pose.rotations[i].rotation,
            _closeToQuaternion(_quaternion(rotations[i]['rotation'])),
            reason: '${c['name']} cursor $cursor ${pose.rotations[i].bone}',
          );
        }
      }
    });
  }

  test('a plan needs hips', () {
    expect(() => createVrmRetargetPlan(skeleton, presentBones: ['spine'], targetHipsHeight: 1), throwsRangeError);
    expect(() => createVrmRetargetPlan(skeleton, presentBones: ['hips'], targetHipsHeight: 0), throwsRangeError);
  });
}
