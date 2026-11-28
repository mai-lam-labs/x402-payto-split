import { createHash } from "node:crypto";
import { createReadStream } from "node:fs";
import { mkdir, open, rename, rm, stat } from "node:fs/promises";
import { dirname } from "node:path";

const [url, destination, expectedHash, expectedBytesText] = process.argv.slice(2);

if (!url || !destination || !/^[0-9a-f]{64}$/.test(expectedHash ?? "")) {
  throw new Error("usage: fetch.mjs URL DESTINATION SHA256 EXPECTED_BYTES");
}

const expectedBytes = Number(expectedBytesText);
if (!Number.isSafeInteger(expectedBytes) || expectedBytes <= 0) {
  throw new Error(`invalid expected byte count: ${expectedBytesText}`);
}

async function sha256(path) {
  const hash = createHash("sha256");
  for await (const chunk of createReadStream(path)) hash.update(chunk);
  return hash.digest("hex");
}

try {
  const existing = await stat(destination);
  const existingHash = await sha256(destination);
  if (existing.size !== expectedBytes || existingHash !== expectedHash) {
    throw new Error(
      `cached file does not match pin: ${destination} (${existing.size} bytes, ${existingHash})`,
    );
  }
  console.log(`cached and verified: ${destination}`);
  process.exit(0);
} catch (error) {
  if (error?.code !== "ENOENT") throw error;
}

await mkdir(dirname(destination), { recursive: true });
const temporary = `${destination}.part`;
const response = await fetch(url, { redirect: "follow" });
if (!response.ok || !response.body) {
  throw new Error(`download failed: HTTP ${response.status} ${response.statusText}`);
}

const advertisedBytes = Number(response.headers.get("content-length"));
if (Number.isSafeInteger(advertisedBytes) && advertisedBytes !== expectedBytes) {
  throw new Error(`server advertised ${advertisedBytes} bytes, expected ${expectedBytes}`);
}

const output = await open(temporary, "w", 0o644);
const hash = createHash("sha256");
let received = 0;
let nextProgress = 16 * 1024 * 1024;

try {
  for await (const chunk of response.body) {
    const bytes = Buffer.from(chunk);
    await output.write(bytes);
    hash.update(bytes);
    received += bytes.length;
    if (received >= nextProgress) {
      console.log(`received ${received} / ${expectedBytes} bytes`);
      nextProgress += 16 * 1024 * 1024;
    }
  }
} finally {
  await output.close();
}

const actualHash = hash.digest("hex");
if (received !== expectedBytes || actualHash !== expectedHash) {
  await rm(temporary, { force: true });
  throw new Error(
    `download does not match pin: ${received} bytes and ${actualHash}; expected ${expectedBytes} and ${expectedHash}`,
  );
}

await rename(temporary, destination);
console.log(`downloaded and verified: ${destination}`);
