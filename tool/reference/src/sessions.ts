// Replaces ARDY Mini's WebGPU session factory with ONNX Runtime for Node
// (CPU), so the unmodified engine can produce reference outputs off-browser.
import * as ort from "onnxruntime-node";
import { join } from "node:path";
import type { ModelAssets } from "./model-assets";

export { ort };

export interface RuntimeSessions {
  textEncoder: ort.InferenceSession;
  denoiser: ort.InferenceSession;
  decoder: ort.InferenceSession;
}

export async function createRuntimeSessions(assets: ModelAssets): Promise<RuntimeSessions> {
  const open = (name: string) =>
    ort.InferenceSession.create(join(assets.directory, `${name}.onnx`), {
      executionProviders: ["cpu"],
      logSeverityLevel: 3,
    });
  return {
    decoder: await open("decoder"),
    textEncoder: await open("text_encoder"),
    denoiser: await open("denoiser"),
  };
}

export async function disposeRuntimeSessions(sessions: RuntimeSessions): Promise<void> {
  await Promise.all([
    sessions.textEncoder.release(),
    sessions.denoiser.release(),
    sessions.decoder.release(),
  ]);
}
