// Shows ardy_mini's motion on a VRM with flutter_vrm.
//
//   VRM_PATH=<model.vrm> ARDY_CACHE=<dir> flutter run -d macos
//
// ARDY_MODEL_DIR=<dir> uses an already decompressed model instead of
// ARDY_CACHE (default: ~/.cache/ardy_mini). PROMPT sets the first prompt.
// SCREENSHOT=<file.png> saves the view after SCREENSHOT_AFTER seconds
// (default 8) and quits.
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ardy_mini/ardy_mini.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_scene/scene.dart' hide Material;
import 'package:flutter_vrm/flutter_vrm.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'generator.dart';

void main() => runApp(const MaterialApp(debugShowCheckedModeBanner: false, home: MotionPage()));

class MotionPage extends StatefulWidget {
  const MotionPage({super.key});

  @override
  State<MotionPage> createState() => _MotionPageState();
}

class _MotionPageState extends State<MotionPage> {
  final scene = Scene();
  final camera = PerspectiveCamera(fovRadiansY: 30 * vm.degrees2Radians, fovNear: 0.05, fovFar: 100);
  final _sceneKey = GlobalKey();
  final _input = TextEditingController(text: 'A person dances happily.');
  VrmAvatar? avatar;
  Generator? generator;
  String status = 'starting';
  List<VrmHumanBone> bones = const [];

  // The timeline: per frame hips (3) + quaternions (4 per bone).
  final frames = <Float32List>[];
  double playhead = 0;
  String? prompt;
  String? _pendingPrompt;
  bool generating = false;
  int stalls = 0;
  bool _stalled = false;
  double lastGenerationMs = 0;
  vm.Vector3 _focus = vm.Vector3(0, 0.9, 0);

  /// Frames ahead of the playhead a prompt change keeps (ARDY Mini's app
  /// replans one second ahead), and when to append the next window.
  static const replanFrames = 20;
  static const leadFrames = 30;

  @override
  void initState() {
    super.initState();
    _init().catchError((Object e, StackTrace st) {
      debugPrint('$e\n$st');
      setState(() => status = 'failed: $e');
    });
  }

  Future<void> _init() async {
    final env = Platform.environment;
    final vrmPath = env['VRM_PATH'] ?? '';
    if (!File(vrmPath).existsSync()) {
      setState(() => status = 'Set VRM_PATH to a .vrm file');
      return;
    }
    await Scene.initializeStaticResources();
    scene.directionalLight = DirectionalLight(
      direction: vm.Vector3(-0.3, -1, -0.5)..normalize(),
      intensity: 3,
      castsShadow: true,
    );
    scene.add(
      Node(
        mesh: Mesh(
          CuboidGeometry(vm.Vector3(30, 0.02, 30)),
          PhysicallyBasedMaterial()
            ..baseColorFactor = vm.Vector4(0.55, 0.58, 0.6, 1)
            ..roughnessFactor = 0.9
            ..metallicFactor = 0,
        ),
        localTransform: vm.Matrix4.translation(vm.Vector3(0, -0.01, 0)),
      ),
    );
    for (var x = -6; x <= 6; x += 2) {
      for (var z = -6; z <= 6; z += 2) {
        scene.add(
          Node(
            mesh: Mesh(
              CuboidGeometry(vm.Vector3(0.06, 0.03, 0.06)),
              UnlitMaterial()..baseColorFactor = vm.Vector4(0.2, 0.25, 0.3, 1),
            ),
            localTransform: vm.Matrix4.translation(vm.Vector3(x.toDouble(), 0, z.toDouble())),
          ),
        );
      }
    }
    final a = await VrmAvatar.fromBytes(await File(vrmPath).readAsBytes());
    scene.add(a.root);
    a.update(0);
    setState(() => avatar = a);

    // The retarget plan needs the bones the model has and its hips height.
    final hips = a.humanoid.restModelPosition(VrmHumanBone.hips)!;
    final feet = [
      for (final b in [VrmHumanBone.leftToes, VrmHumanBone.leftFoot, VrmHumanBone.rightToes, VrmHumanBone.rightFoot])
        ?a.humanoid.restModelPosition(b)?.y,
    ];
    final ground = feet.isEmpty ? 0.0 : feet.reduce(math.min);

    var modelDir = env['ARDY_MODEL_DIR'];
    if (modelDir == null) {
      final store = ArdyModelStore(env['ARDY_CACHE'] ?? '${env['HOME']}/.cache/ardy_mini');
      modelDir = await store.ensure(
        onProgress: (e) {
          if (e.stage != ArdyDownloadStage.done) {
            setState(() => status = '${e.stage.name} ${e.path} ${(e.bytes / 1e6).round()} MB');
          }
        },
      );
    }
    setState(() => status = 'loading the model');
    final g = await Generator.start(
      modelDirectory: modelDir,
      presentBones: [for (final b in a.humanoid.bones) b.name],
      hipsHeight: hips.y - ground,
    );
    bones = [for (final b in g.bones) VrmHumanBone.values.byName(b)];
    setState(() {
      generator = g;
      status = 'model loaded in ${g.loadMilliseconds.round()} ms';
    });
    _setPrompt(env['PROMPT'] ?? _input.text);

    final shot = env['SCREENSHOT'];
    if (shot != null) {
      await Future<void>.delayed(Duration(seconds: int.tryParse(env['SCREENSHOT_AFTER'] ?? '') ?? 8));
      await _saveScreenshot(shot);
      exit(0);
    }
  }

  void _setPrompt(String text) {
    if (text.trim().isEmpty) return;
    _pendingPrompt = text.trim();
    _pump();
  }

  void _pump() {
    final g = generator;
    if (g == null || generating) return;
    final pending = _pendingPrompt;
    if (pending != null) {
      _pendingPrompt = null;
      prompt = pending;
      _generate(pending, branchFrame: frames.isEmpty ? null : math.min(frames.length, playhead.floor() + replanFrames));
    } else if (prompt != null && frames.length - playhead < leadFrames) {
      _generate(prompt!);
    }
  }

  Future<void> _generate(String text, {int? branchFrame}) async {
    generating = true;
    try {
      final result = await generator!.generate(text, branchFrame: branchFrame);
      final stride = result.values.length ~/ result.frameCount;
      if (result.startFrame < frames.length) frames.removeRange(result.startFrame, frames.length);
      for (var f = 0; f < result.frameCount; f++) {
        frames.add(Float32List.sublistView(result.values, f * stride, (f + 1) * stride));
      }
      lastGenerationMs = result.milliseconds;
    } finally {
      generating = false;
    }
    _pump();
  }

  void _onTick(Duration elapsed, double frameDt) {
    final a = avatar;
    if (a == null) return;
    final dt = frameDt.clamp(0.0, 0.1);
    if (frames.isNotEmpty) {
      final last = frames.length - 1;
      final next = playhead + dt * (generator?.fps ?? 20);
      if (next > last) {
        if (!_stalled) stalls++;
        _stalled = true;
        playhead = last.toDouble();
      } else {
        _stalled = false;
        playhead = next;
      }
      _pump();
      final i0 = playhead.floor();
      final i1 = math.min(i0 + 1, last);
      final t = playhead - i0;
      final f0 = frames[i0], f1 = frames[i1];
      for (var k = 0; k < bones.length; k++) {
        final o = 3 + 4 * k;
        final q = slerpQuaternions(
          (x: f0[o], y: f0[o + 1], z: f0[o + 2], w: f0[o + 3]),
          (x: f1[o], y: f1[o + 1], z: f1[o + 2], w: f1[o + 3]),
          t,
        );
        a.humanoid.setNormalizedRotation(bones[k], vm.Quaternion(q.x, q.y, q.z, q.w));
      }
      a.humanoid.setHipsPosition(
        vm.Vector3(f0[0] + (f1[0] - f0[0]) * t, f0[1] + (f1[1] - f0[1]) * t, f0[2] + (f1[2] - f0[2]) * t),
      );
    }
    a.mtoonLighting.fromScene(scene);
    a.update(dt, camera: camera);
    final hips = a.humanoid.worldPosition(VrmHumanBone.hips);
    if (hips != null) _focus += (vm.Vector3(hips.x, 0.9, hips.z) - _focus) * math.min(1.0, dt * 3);
    camera
      ..position = _focus + vm.Vector3(1.2, 0.35, -4.0)
      ..target = _focus;
    setState(() {});
  }

  Future<void> _saveScreenshot(String path) async {
    final boundary = _sceneKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    await File(path).writeAsBytes(data!.buffer.asUint8List());
  }

  @override
  Widget build(BuildContext context) {
    final line =
        '$status\n'
        'motion: ${prompt ?? '-'}   frame ${playhead.toStringAsFixed(0)}/${frames.length}'
        '${generating ? '  generating' : ''}   last ${lastGenerationMs.round()} ms   stalls $stalls';
    return Scaffold(
      body: Stack(
        children: [
          Positioned.fill(
            child: RepaintBoundary(
              key: _sceneKey,
              child: SceneView(scene, camera: camera, onTick: _onTick),
            ),
          ),
          Positioned(
            left: 12,
            top: 12,
            right: 12,
            child: Text(
              line,
              style: const TextStyle(fontFamily: 'Menlo', fontSize: 12, color: Colors.white),
            ),
          ),
          Positioned(
            left: 12,
            right: 12,
            bottom: 12,
            child: Material(
              color: Colors.black54,
              child: TextField(
                controller: _input,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(
                  contentPadding: EdgeInsets.all(12),
                  hintText: 'Describe a motion in English and press Enter',
                  hintStyle: TextStyle(color: Colors.white54),
                ),
                onSubmitted: _setPrompt,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
