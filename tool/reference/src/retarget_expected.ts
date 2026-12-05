// Runs ARDY Mini's unmodified vrm-retarget.ts and motion-data.ts
// (tool/reference/upstream, intsuc/ardy-mini@5e9ce2da) on fixed synthetic
// motions and writes inputs and outputs for test/retarget_test.dart.
//
// Usage (from tool/reference): npx tsx src/retarget_expected.ts ../../test/fixtures/retarget_reference.json
import { writeFileSync } from "node:fs";

import {
  CORE27_SKELETON,
  normalizeSkeletonMetadata,
  normalizeStructuredMotion,
  type StructuredMotionResult,
} from "../upstream/motion-data";
import {
  createVrmRetargetPlan,
  multiplyQuaternions,
  retargetMotionFrame,
  slerpQuaternions,
  type QuaternionTuple,
  type VrmMetaVersion,
} from "../upstream/vrm-retarget";

const [outPath] = process.argv.slice(2);
if (!outPath) throw new Error("usage: retarget_expected.ts <out.json>");

// Mulberry32, so the inputs are reproducible.
let state = 20261205;
function random(): number {
  state = (state + 0x6d2b79f5) >>> 0;
  let t = state;
  t = Math.imul(t ^ (t >>> 15), t | 1);
  t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
  return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
}

function randomQuaternion(): QuaternionTuple {
  const q: [number, number, number, number] = [random() - 0.5, random() - 0.5, random() - 0.5, random() - 0.5];
  const n = Math.hypot(...q);
  return [q[0] / n, q[1] / n, q[2] / n, q[3] / n];
}

function quaternionMatrix([x, y, z, w]: QuaternionTuple): number[] {
  return [
    1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w),
    2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w),
    2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y),
  ];
}

const J = CORE27_SKELETON.jointNames.length;

// Rotations that exercise every branch of the matrix → quaternion
// conversion: half turns about x, y and z have trace -1.
const special: QuaternionTuple[] = [
  [1, 0, 0, 0],
  [0, 1, 0, 0],
  [0, 0, 1, 0],
  [0, 0, 0, 1],
];

function rotations(frames: number, components: 4 | 9, smooth: boolean): Float32Array {
  const values: number[] = [];
  const base = Array.from({ length: J }, () => randomQuaternion());
  for (let f = 0; f < frames; f += 1) {
    for (let j = 0; j < J; j += 1) {
      let q: QuaternionTuple;
      if (f === 0 && j < special.length) q = special[j];
      else if (smooth) q = slerpQuaternions(base[j], randomQuaternion(), 0.0001 * f);
      else q = randomQuaternion();
      values.push(...(components === 4 ? q : quaternionMatrix(q)));
    }
  }
  return Float32Array.from(values);
}

function positions(frames: number): Float32Array {
  return Float32Array.from({ length: frames * J * 3 }, () => (random() - 0.5) * 4);
}

interface Case {
  name: string;
  frames: number;
  motion: Record<string, unknown>;
  plan: { presentBones: string[]; targetHipsHeight: number; metaVersion: VrmMetaVersion; sourceHipsHeight?: number };
  cursors: number[];
}

const ALL_BONES = [
  "hips", "spine", "chest", "upperChest", "neck", "head",
  "leftShoulder", "leftUpperArm", "leftLowerArm", "leftHand", "leftThumbMetacarpal",
  "rightShoulder", "rightUpperArm", "rightLowerArm", "rightHand", "rightThumbMetacarpal",
  "leftUpperLeg", "leftLowerLeg", "leftFoot", "leftToes",
  "rightUpperLeg", "rightLowerLeg", "rightFoot", "rightToes",
];
const SOME_BONES = ALL_BONES.filter(
  (bone) => !["chest", "upperChest", "leftThumbMetacarpal", "rightToes", "leftShoulder"].includes(bone),
);
const CURSORS = [0, 0.5, 1, 1.25, 2.75, 3.999, 4, -1, 100];

const cases: Case[] = [
  {
    name: "global matrices, all bones, VRM 1",
    frames: 5,
    motion: { positions: positions(5), globalRotations: rotations(5, 9, false) },
    plan: { presentBones: ALL_BONES, targetHipsHeight: 0.82, metaVersion: "1" },
    cursors: CURSORS,
  },
  {
    name: "local quaternions, some bones missing, VRM 0",
    frames: 5,
    motion: { positions: positions(5), localRotations: rotations(5, 4, false) },
    plan: { presentBones: SOME_BONES, targetHipsHeight: 1.1, metaVersion: "0", sourceHipsHeight: 0.9 },
    cursors: CURSORS,
  },
  {
    name: "local matrices, nearly equal neighbours (linear slerp path), VRM 1",
    frames: 5,
    motion: { positions: positions(5), localRotations: rotations(5, 9, true) },
    plan: { presentBones: ALL_BONES, targetHipsHeight: 0.95, metaVersion: "1" },
    cursors: CURSORS,
  },
  {
    name: "positions only",
    frames: 2,
    motion: { positions: positions(2) },
    plan: { presentBones: ["hips", "spine"], targetHipsHeight: 0.5, metaVersion: "0" },
    cursors: [0, 0.5, 1],
  },
];

const skeleton = normalizeSkeletonMetadata({
  name: "cskel27",
  joint_names: [...CORE27_SKELETON.jointNames],
  parents: [...CORE27_SKELETON.parents],
  root_index: 0,
});

const output = {
  generator: "tool/reference/src/retarget_expected.ts (intsuc/ardy-mini@5e9ce2da vrm-retarget.ts)",
  skeleton: { ...skeleton },
  quaternionOps: Array.from({ length: 6 }, () => {
    const a = randomQuaternion();
    const b = randomQuaternion();
    const t = random();
    return { a, b, t, product: multiplyQuaternions(a, b), slerp: slerpQuaternions(a, b, t) };
  }),
  cases: cases.map((c) => {
    const motion: StructuredMotionResult = normalizeStructuredMotion(
      { ...c.motion, frameCount: c.frames },
      { skeleton },
    );
    const plan = createVrmRetargetPlan(skeleton, c.plan);
    return {
      name: c.name,
      frames: c.frames,
      positions: Array.from(motion.positions),
      localRotations: motion.localRotations
        ? { components: motion.localRotations.shape[2], values: Array.from(motion.localRotations.values) }
        : null,
      globalRotations: motion.globalRotations
        ? { components: motion.globalRotations.shape[2], values: Array.from(motion.globalRotations.values) }
        : null,
      plan: c.plan,
      expectedPlan: {
        bindings: plan.bindings.map((b) => ({ ...b })),
        hipsSourceJointIndex: plan.hipsSourceJointIndex,
        positionScale: plan.positionScale,
      },
      frames_out: c.cursors.map((cursor) => {
        const frame = retargetMotionFrame(motion, cursor, plan);
        return { cursor, hipsPosition: frame.hipsPosition, rotations: frame.rotations.map((r) => ({ ...r })) };
      }),
    };
  }),
};
writeFileSync(outPath, JSON.stringify(output) + "\n");
console.log(`wrote ${outPath}`);
