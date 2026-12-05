// SPDX-FileCopyrightText: Copyright (c) 2026 intsuc
// SPDX-License-Identifier: Apache-2.0
//
// Ported from ARDY Mini (https://github.com/intsuc/ardy-mini, commit
// 5e9ce2da), web/src/motion-data.ts: the Core27 constants and
// normalizeSkeletonMetadata. Modified: translated to Dart; only the skeleton
// part of the file is ported.

/// Joint names of ARDY's Core27 skeleton, in the decoder's joint order.
const core27JointNames = <String>[
  'Hips',
  'Spine',
  'Spine1',
  'Spine2',
  'Spine3',
  'Neck',
  'Head',
  'RightShoulder',
  'RightArm',
  'RightForeArm',
  'RightHand',
  'RightHandEnd',
  'RightHandThumb1',
  'LeftShoulder',
  'LeftArm',
  'LeftForeArm',
  'LeftHand',
  'LeftHandEnd',
  'LeftHandThumb1',
  'RightUpLeg',
  'RightLeg',
  'RightFoot',
  'RightToeBase',
  'LeftUpLeg',
  'LeftLeg',
  'LeftFoot',
  'LeftToeBase',
];

/// Parent joint index of each Core27 joint (-1 for the root).
const core27Parents = <int>[
  -1, 0, 1, 2, 3, 4, 5, 4, 7, 8, 9, 10, 10, 4, 13, 14, 15, 16, 16, 0, 19, 20, 21, 0, 23, 24, 25, //
];

/// The joints of the decoder's four foot-contact channels.
const core27FootContactJoints = <int>[25, 26, 21, 22];

const _maxSkeletonJoints = 1024;

/// A source skeleton: joint names, parents and foot-contact channels.
final class ArdySkeleton {
  const ArdySkeleton._({
    required this.id,
    required this.name,
    required this.jointNames,
    required this.parents,
    required this.rootJointIndex,
    required this.contactJointIndices,
    required this.contactNames,
  });

  /// ARDY's Core27 skeleton.
  static const core27 = ArdySkeleton._(
    id: 'cskel27',
    name: 'Core27',
    jointNames: core27JointNames,
    parents: core27Parents,
    rootJointIndex: 0,
    contactJointIndices: core27FootContactJoints,
    contactNames: ['LeftFoot', 'LeftToeBase', 'RightFoot', 'RightToeBase'],
  );

  /// Validates a skeleton from model.json (`joint_names`, `parents`,
  /// `root_index`) or the camelCase form. `null` gives [core27].
  factory ArdySkeleton.fromJson(Object? input) {
    if (input == null) return core27;
    if (input is! Map) throw ArgumentError('Skeleton metadata must be an object.');
    Object? valueAt(List<String> keys) {
      for (final key in keys) {
        if (input[key] != null) return input[key];
      }
      return null;
    }

    final jointNames = _stringList(valueAt(['jointNames', 'joint_names']), 'Skeleton joint names');
    final parents = _intList(input['parents'], 'Skeleton parents');
    if (jointNames.isEmpty || jointNames.length > _maxSkeletonJoints) {
      throw RangeError('Skeleton joint count must be between 1 and $_maxSkeletonJoints.');
    }
    if (parents.length != jointNames.length) {
      throw RangeError('Skeleton parents length ${parents.length} does not match ${jointNames.length} joint names.');
    }
    if (jointNames.toSet().length != jointNames.length) {
      throw RangeError('Skeleton joint names must be unique.');
    }
    final rootValue = valueAt(['rootJointIndex', 'root_index']);
    final rootJointIndex = rootValue is num && rootValue == rootValue.truncate() ? rootValue.toInt() : -1;
    if (rootJointIndex < 0 || rootJointIndex >= jointNames.length) {
      throw RangeError('Skeleton root joint index is outside the joint array.');
    }
    final roots = [
      for (var j = 0; j < parents.length; j++)
        if (parents[j] == -1) j,
    ];
    if (roots.length != 1 || roots.first != rootJointIndex) {
      throw RangeError('Skeleton parents must contain exactly one -1 entry at the declared root joint.');
    }
    for (var joint = 0; joint < parents.length; joint++) {
      final parent = parents[joint];
      if (parent < -1 || parent >= jointNames.length || parent == joint) {
        throw RangeError('Skeleton parent $parent is invalid for joint $joint.');
      }
    }
    final visitState = List.filled(jointNames.length, 0);
    void visit(int joint) {
      if (visitState[joint] == 1) throw RangeError('Skeleton parent links contain a cycle.');
      if (visitState[joint] == 2) return;
      visitState[joint] = 1;
      final parent = parents[joint];
      if (parent != -1) visit(parent);
      visitState[joint] = 2;
    }

    for (var joint = 0; joint < jointNames.length; joint++) {
      visit(joint);
    }

    final rawContactIndices = valueAt([
      'contactJointIndices',
      'contact_joint_indices',
      'footContactJointIndices',
      'foot_contact_joint_indices',
    ]);
    var hasCore27Layout = jointNames.length == core27JointNames.length;
    for (var i = 0; hasCore27Layout && i < jointNames.length; i++) {
      hasCore27Layout = jointNames[i] == core27JointNames[i] && parents[i] == core27Parents[i];
    }
    final contactJointIndices = rawContactIndices == null
        ? (hasCore27Layout ? [...core27FootContactJoints] : <int>[])
        : _intList(rawContactIndices, 'Skeleton contact joint indices');
    if (contactJointIndices.toSet().length != contactJointIndices.length) {
      throw RangeError('Skeleton contact joint indices must be unique.');
    }
    for (var channel = 0; channel < contactJointIndices.length; channel++) {
      final joint = contactJointIndices[channel];
      if (joint < 0 || joint >= jointNames.length) {
        throw RangeError('Skeleton contact joint index $joint at channel $channel is invalid.');
      }
    }
    final rawContactNames = valueAt(['contactNames', 'contact_names', 'footContactNames', 'foot_contact_names']);
    final contactNames = rawContactNames == null
        ? [for (final joint in contactJointIndices) jointNames[joint]]
        : _stringList(rawContactNames, 'Skeleton contact names');
    if (contactNames.length != contactJointIndices.length) {
      throw RangeError(
        'Skeleton contact names length ${contactNames.length} does not match '
        '${contactJointIndices.length} contact joints.',
      );
    }
    final id = _requiredString(valueAt(['id', 'name']), 'Skeleton id');
    final name = _requiredString(input['name'] ?? id, 'Skeleton name');
    return ArdySkeleton._(
      id: id,
      name: name,
      jointNames: List.unmodifiable(jointNames),
      parents: List.unmodifiable(parents),
      rootJointIndex: rootJointIndex,
      contactJointIndices: List.unmodifiable(contactJointIndices),
      contactNames: List.unmodifiable(contactNames),
    );
  }

  final String id;
  final String name;
  final List<String> jointNames;
  final List<int> parents;
  final int rootJointIndex;
  final List<int> contactJointIndices;
  final List<String> contactNames;

  int get jointCount => jointNames.length;
}

String _requiredString(Object? value, String label) {
  if (value is! String || value.trim().isEmpty) throw ArgumentError('$label must be a non-empty string.');
  if (value.length > 256) throw RangeError('$label must not exceed 256 characters.');
  return value.trim();
}

List<String> _stringList(Object? value, String label) {
  if (value is! List) throw ArgumentError('$label must be an array of strings.');
  return [for (var i = 0; i < value.length; i++) _requiredString(value[i], '$label[$i]')];
}

List<int> _intList(Object? value, String label) {
  if (value is! List) throw ArgumentError('$label must be an array of integers.');
  return [
    for (var i = 0; i < value.length; i++)
      if (value[i] is num && value[i] == (value[i] as num).truncate())
        (value[i] as num).toInt()
      else
        throw ArgumentError('$label[$i] must be an integer.'),
  ];
}
