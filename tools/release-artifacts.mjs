// Writes the files of a release into dist/release/ and their checksums into SHA256SUMS.
//
// Runs offline in the pinned container after `forge build`. Besides copying the checked-in
// deployment files, vectors and specification, it derives three files from the build: the ABI,
// the runtime code, and the solc standard JSON input. It compiles that input with plain solc and
// refuses to write anything unless the result is byte-identical to the Forge build, so the input
// is enough to reproduce and verify the contract without this repository's tooling.

import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { copyFile, mkdir, readFile, rm, writeFile } from "node:fs/promises";
import { join } from "node:path";

const [solcPath, tag] = process.argv.slice(2);
if (!solcPath) throw new Error("usage: release-artifacts.mjs SOLC_PATH [TAG]");
if (tag !== undefined && !/^v\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$/.test(tag)) {
  throw new Error(`release tag ${tag} is not of the form vMAJOR.MINOR.PATCH`);
}

const NAME = "erc3009-forwarder-split";
const CONTRACT = "ERC3009ForwarderSplit";
const ARTIFACT = `dist/foundry/${CONTRACT}.sol/${CONTRACT}.json`;
const OUT = "dist/release";

// Checked-in files and their names in the release. The deployment manifest and the main vector
// share a file name in the repository, so release names say which is which.
const COPIED = [
  [`deployments/${NAME}.json`, `${NAME}.deployment.json`],
  [`deployments/${NAME}.initcode.hex`, `${NAME}.initcode.hex`],
  [`deployments/${NAME}.calldata.hex`, `${NAME}.calldata.hex`],
  [`vectors/${NAME}.json`, `${NAME}.vector.json`],
  [`vectors/${NAME}.bytes.json`, `${NAME}.vector.bytes.json`],
  [`vectors/${NAME}.submitter.json`, `${NAME}.vector.submitter.json`],
  [`vectors/${NAME}.invalid.json`, `${NAME}.vector.invalid.json`],
  ["scheme_split.md", "scheme_split.md"],
  ["scheme_split_evm.md", "scheme_split_evm.md"],
];
const DERIVED = [`${NAME}.abi.json`, `${NAME}.runtime.hex`, `${NAME}.standard-input.json`];
const NAMES = [...COPIED.map(([, name]) => name), ...DERIVED].sort();
if (new Set(NAMES).size !== NAMES.length) throw new Error("two release files share a name");

const json = value => `${JSON.stringify(value, null, 2)}\n`;

const artifact = JSON.parse(await readFile(ARTIFACT, "utf8"));
const metadata = artifact.metadata;
const [[sourcePath, contractName]] = Object.entries(metadata.settings.compilationTarget);
if (contractName !== CONTRACT) throw new Error(`unexpected compilation target ${contractName}`);

// The input solc received, rebuilt from the build's own metadata: the same sources and settings.
// `compilationTarget` is metadata output, not an input setting, so it is dropped.
const { compilationTarget, ...settings } = metadata.settings;
void compilationTarget;
const sources = {};
for (const path of Object.keys(metadata.sources).sort()) {
  sources[path] = { content: await readFile(path, "utf8") };
}
const standardInput = {
  language: metadata.language,
  sources,
  settings: {
    ...settings,
    outputSelection: { "*": { "*": ["abi", "evm.bytecode.object", "evm.deployedBytecode.object"] } },
  },
};

const compiled = JSON.parse(
  execFileSync(solcPath, ["--standard-json"], {
    input: JSON.stringify(standardInput),
    maxBuffer: 64 * 1024 * 1024,
  }).toString(),
);
const errors = (compiled.errors ?? []).filter(error => error.severity === "error");
if (errors.length > 0) throw new Error(errors.map(error => error.formattedMessage).join("\n"));
const output = compiled.contracts?.[sourcePath]?.[CONTRACT];
if (!output) throw new Error(`solc produced no ${CONTRACT} from ${sourcePath}`);

const strip = hex => hex.replace(/^0x/, "").toLowerCase();
if (strip(output.evm.bytecode.object) !== strip(artifact.bytecode.object)) {
  throw new Error("the standard JSON input does not reproduce the Forge build's initcode");
}
if (strip(output.evm.deployedBytecode.object) !== strip(artifact.deployedBytecode.object)) {
  throw new Error("the standard JSON input does not reproduce the Forge build's runtime code");
}
const initCode = (await readFile(`deployments/${NAME}.initcode.hex`, "utf8")).trim();
if (strip(initCode) !== strip(artifact.bytecode.object)) {
  throw new Error("deployments/ is stale; run make deployment");
}

await rm(OUT, { recursive: true, force: true });
await mkdir(OUT, { recursive: true });
for (const [path, name] of COPIED) await copyFile(path, join(OUT, name));
await writeFile(join(OUT, `${NAME}.abi.json`), json(artifact.abi));
await writeFile(join(OUT, `${NAME}.runtime.hex`), `0x${strip(artifact.deployedBytecode.object)}\n`);
await writeFile(join(OUT, `${NAME}.standard-input.json`), json(standardInput));

let sums = "";
for (const name of NAMES) {
  const digest = createHash("sha256").update(await readFile(join(OUT, name))).digest("hex");
  sums += `${digest}  ${name}\n`;
}
await writeFile(join(OUT, "SHA256SUMS"), sums);
process.stdout.write(sums);

// The release notes, written beside dist/release/ so that they are not an asset themselves.
if (tag !== undefined) {
  const manifest = JSON.parse(await readFile(`deployments/${NAME}.json`, "utf8"));
  const { compiler } = manifest;
  const repo = "mai-lam-labs/x402-payto-split";
  const provisional = manifest.status !== "final";
  const notes = [
    provisional
      ? "**Provisional and unaudited.** This is a pre-release of the reference forwarder for the " +
        "x402 `split` scheme. Do not deploy it as final infrastructure: the address changes " +
        "whenever the contract does."
      : "The reference forwarder for the x402 `split` scheme.",
    "",
    "| | |",
    "|---|---|",
    `| Forwarder address | \`${manifest.deployment.address}\` |`,
    `| Deployed through | ${manifest.factory.name}, \`${manifest.factory.address}\`, salt \`${manifest.salt}\` |`,
    `| Runtime code keccak256 | \`${manifest.runtimeCode.keccak256}\` |`,
    `| ERC-165 interface id | \`${manifest.interfaceId}\` |`,
    `| Compiler | solc \`${compiler.version}\`, IR pipeline, EVM \`${compiler.evmVersion}\`, ` +
      `${compiler.optimizer.runs} optimizer runs, no metadata |`,
    `| Specification version | ${manifest.specificationVersion} |`,
    "",
    "## Files",
    "",
    `- \`${NAME}.deployment.json\`: the deployment manifest, with every hash above.`,
    `- \`${NAME}.initcode.hex\`, \`${NAME}.calldata.hex\`: the exact creation code, and the exact ` +
      "calldata to send to the deployment proxy.",
    `- \`${NAME}.runtime.hex\`: the runtime code, to compare with \`eth_getCode\` on any chain.`,
    `- \`${NAME}.abi.json\`: the forwarder's ABI.`,
    `- \`${NAME}.standard-input.json\`: the solc standard JSON input. Compiled with solc ` +
      `\`${compiler.version}\` it reproduces the code above byte for byte, and it is what explorers ` +
      "need to verify the source.",
    `- \`${NAME}.vector*.json\`: language-neutral test vectors, valid and invalid.`,
    "- `scheme_split.md`, `scheme_split_evm.md`: the specification this release implements.",
    "- `SHA256SUMS`: checksums of all of the above.",
    "",
    "## Verifying",
    "",
    "```sh",
    `gh release verify ${tag} -R ${repo}`,
    `gh release verify-asset ${tag} ${NAME}.runtime.hex -R ${repo}`,
    `gh attestation verify ${NAME}.runtime.hex -R ${repo} \\`,
    `  --signer-workflow ${repo}/.github/workflows/release.yml \\`,
    `  --source-ref refs/tags/${tag} --deny-self-hosted-runners`,
    "sha256sum -c SHA256SUMS",
    "```",
    "",
    `The first two check GitHub's attestation of this release. The third checks the build ` +
      `provenance: that the file was built by this repository's release workflow from tag ` +
      `\`${tag}\`. Running \`make bootstrap && make release-artifacts\` at the tag rebuilds every ` +
      "file with the same checksums.",
    "",
  ].join("\n");
  await writeFile("dist/release-notes.md", notes);
}
