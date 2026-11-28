import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";

const manifestPath = process.argv[2] ?? "SPECIFICATION-v3.source.json";
const manifest = JSON.parse(await readFile(manifestPath, "utf8"));
const contents = await readFile(manifest.snapshot);
const sha256 = createHash("sha256").update(contents).digest("hex");

if (contents.byteLength !== manifest.bytes) {
  throw new Error(
    `${manifest.snapshot}: expected ${manifest.bytes} bytes, got ${contents.byteLength}`,
  );
}
if (sha256 !== manifest.sha256) {
  throw new Error(`${manifest.snapshot}: expected sha256 ${manifest.sha256}, got ${sha256}`);
}

console.log(`${manifest.snapshot}: ${contents.byteLength} bytes, sha256 OK`);
