// Minimal stand-in for ARDY Mini's browser asset store: files come from a
// directory that already holds the decompressed, hash-checked model.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import type { BrowserModelManifest } from "./manifest";

export class ModelAssets {
  readonly manifest: BrowserModelManifest;
  constructor(readonly directory: string) {
    this.manifest = JSON.parse(readFileSync(join(directory, "model.json"), "utf8"));
  }
  async read(path: string): Promise<Uint8Array> {
    return readFileSync(join(this.directory, path));
  }
  release(_path: string): void {}
}
