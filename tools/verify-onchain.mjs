import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import { dirname, resolve } from "node:path";

const manifestPath = resolve(process.argv[2] ?? "vendor/onchain/ethereum/manifest.json");
const directory = dirname(manifestPath);
const manifest = JSON.parse(await readFile(manifestPath, "utf8"));

for (const [name, entry] of Object.entries(manifest.contracts)) {
  const encoded = (await readFile(resolve(directory, entry.file), "utf8")).trim();
  if (!/^0x(?:[0-9a-fA-F]{2})+$/.test(encoded)) throw new Error(`${name}: invalid hex`);

  const runtime = Buffer.from(encoded.slice(2), "hex");
  const sha256 = createHash("sha256").update(runtime).digest("hex");
  if (runtime.length !== entry.bytes) {
    throw new Error(`${name}: ${runtime.length} bytes, expected ${entry.bytes}`);
  }
  if (sha256 !== entry.sha256) {
    throw new Error(`${name}: sha256 ${sha256}, expected ${entry.sha256}`);
  }
  process.stdout.write(`${name}: ${runtime.length} bytes, sha256 OK\n`);
}

