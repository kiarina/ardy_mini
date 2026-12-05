// Runs ARDY Mini's unmodified engine (engine.ts and its helpers, copied from
// intsuc/ardy-mini@5e9ce2da) with ONNX Runtime for Node on the CPU, and writes
// the outputs a port must reproduce.
//
// Usage: npx tsx src/golden.ts <model dir> <out dir>
import { createHash } from "node:crypto";
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";

import { BrowserArdyRuntime, type RuntimeGenerationChunk } from "./engine";
import { ModelAssets } from "./model-assets";
import { LocalTokenizer } from "./tokenizer";

const [modelDir, outDir] = process.argv.slice(2);
if (!modelDir || !outDir) throw new Error("usage: golden.ts <model dir> <out dir>");
mkdirSync(outDir, { recursive: true });

const index: Record<string, unknown> = {};

function dump(name: string, data: Float32Array | Uint8Array, shape: number[]): void {
  const bytes = new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
  writeFileSync(join(outDir, `${name}.bin`), bytes);
  index[name] = {
    dtype: data instanceof Float32Array ? "float32" : "uint8",
    shape,
    sha256: createHash("sha256").update(bytes).digest("hex"),
  };
}

const TOKENIZER_PROMPTS = [
  "A person waves with the right hand.",
  "A person jumps up and down with both arms raised.",
  "  Someone walks   forward slowly, then turns LEFT!  ",
  "A person's dance: spin, clap & bow (twice).",
  "Café naïve résumé — über cool",
  "A person does a cartwheel 3 times; 2nd one is sloppy.",
  "人が手を振る",
  "a".repeat(300),
];

async function main(): Promise<void> {
  const assets = new ModelAssets(modelDir);

  const tokenizer = await LocalTokenizer.create(assets);
  index.tokenizer = await Promise.all(
    TOKENIZER_PROMPTS.map(async (prompt) => {
      const encoded = await tokenizer.encode(prompt);
      return {
        prompt,
        input_ids: Array.from(encoded.inputIds, Number),
        attention_mask: Array.from(encoded.attentionMask, Number),
        token_type_ids: Array.from(encoded.tokenTypeIds, Number),
      };
    }),
  );

  const runtime = await BrowserArdyRuntime.create(assets);
  const session = runtime.createGenerationSession({ seed: 42 });
  const steps = [
    { prompt: "A person waves with the right hand.", durationFrames: 80 },
    { prompt: "A person walks forward slowly.", durationFrames: 40 },
  ];
  const chunks: Array<Record<string, unknown>> = [];
  let chunkIndex = 0;
  for (const step of steps) {
    await session.generate({
      ...step,
      onChunk: (chunk: RuntimeGenerationChunk) => {
        const tag = `chunk${chunkIndex}`;
        const frames = chunk.frameCount;
        const joints = runtime.manifest.dimensions.num_joints;
        dump(`${tag}.motion`, chunk.motion, chunk.motionShape);
        dump(`${tag}.joints`, chunk.joints, chunk.jointsShape);
        dump(`${tag}.hybrid`, chunk.hybridTokens, chunk.hybridShape);
        if (chunk.localRotations) dump(`${tag}.local_rotations`, chunk.localRotations, [1, frames, joints, 3, 3]);
        if (chunk.globalRotations) dump(`${tag}.global_rotations`, chunk.globalRotations, [1, frames, joints, 3, 3]);
        if (chunk.rootPositions) dump(`${tag}.root_positions`, chunk.rootPositions, [1, frames, 3]);
        if (chunk.footContacts) dump(`${tag}.foot_contacts`, chunk.footContacts, [1, frames, 4]);
        if (chunk.globalRootHeading) dump(`${tag}.global_root_heading`, chunk.globalRootHeading, [1, frames, 2]);
        chunks.push({
          tag,
          prompt: chunk.prompt,
          start_frame: chunk.startFrame,
          frame_count: frames,
          timings_ms: chunk.timingsMs,
        });
        chunkIndex += 1;
      },
    });
  }
  index.chunks = chunks;
  index.continuation_random = session.continuation().random;
  index.runtime = { onnxruntime_node: "1.31.1", seed: 42, steps };
  writeFileSync(join(outDir, "index.json"), JSON.stringify(index, null, 1));
  await runtime.dispose();
  console.log(JSON.stringify(chunks.map((c) => [c.tag, c.start_frame, c.frame_count])));
}

main().catch((error) => {
  console.error(error);
  process.exit(1);
});
