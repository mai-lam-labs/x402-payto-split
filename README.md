# x402 `split` scheme

A proposed x402 payment scheme and its reference implementation. `split` divides one payment
between a merchant and one fee recipient in a single transaction: the payer signs one EIP-3009
`ReceiveWithAuthorization` whose nonce commits to the exact split, and anyone may settle it through
one forwarder contract.

It is a response to [x402 PR #2886](https://github.com/x402-foundation/x402/pull/2886), which
proposes the same mechanism as a method of the `exact` scheme. The mechanism is kept. Two things
change:

- **One forwarder for everyone.** PR #2886 deploys a forwarder per token and fee receiver. Here
  one constructor-free contract, at the same address on every chain, takes the token and the fee
  receiver as arguments covered by the payer's commitment.
- **A scheme of its own.** Existing x402 clients treat an `exact` requirement they do not fully
  recognise as a plain transfer to `payTo`. Under PR #2886 that is a transfer of the whole payment
  to the forwarder, which cannot release it. `make repro-stranding` shows this with the unmodified
  x402 SDK. A separate scheme identifier is skipped by clients that do not implement it.

## Documents

| Document | Content |
|---|---|
| [`SPECIFICATION.md`](SPECIFICATION.md) | The `split` scheme on EVM, with every difference from PR #2886 revision 3 listed in section 1 |
| [`SPECIFICATION-v3.md`](SPECIFICATION-v3.md) | PR #2886 revision 3, byte for byte; source commit and checksum in [`SPECIFICATION-v3.source.json`](SPECIFICATION-v3.source.json) |
| [`SPLIT-VS-AUTH-CAPTURE.md`](SPLIT-VS-AUTH-CAPTURE.md) | How `split` differs from the fee-paying `charge` of the existing `auth-capture` scheme |
| [`DESIGN.md`](DESIGN.md) | Design notes and the tooling rules |
| [`TODO.md`](TODO.md) | What is implemented, what is verified, and what remains |

## What is here

- **Contract:** [`contracts/src/Eip3009ForwarderSplit.sol`](contracts/src/Eip3009ForwarderSplit.sol),
  with a Forge suite that includes the real Ethereum USDC runtime code.
- **Deployment artifacts:** exact initcode, calldata and hashes under [`deployments/`](deployments/).
- **Vector:** [`vectors/eip3009-forwarder-split.json`](vectors/eip3009-forwarder-split.json),
  checked by both the SDK and the contract tests.
- **SDK:** client, resource server and facilitator for the scheme in the x402 fork, under
  [`forks/x402/typescript/packages/mechanisms/evm/src/split/`](forks/x402/typescript/packages/mechanisms/evm/src/split/).
  The fork's `exact` scheme is unmodified.
- **End-to-end run:** [`e2e/split.ts`](e2e/split.ts) drives client, server and facilitator against
  the USDC runtime and the forwarder at its published address.
- **Reproduction:** [`repro/legacy-client-stranding.ts`](repro/legacy-client-stranding.ts) shows the
  stranding problem of PR #2886 and that a separate scheme avoids it.

## Status

Everything above is implemented and passes `make check`. Nothing is audited, the forwarder
address is provisional, and the specification is a draft that has not been submitted upstream.
One design question is open: how a resource server learns the fee a facilitator expects
(section 14 of the specification). [TODO.md](TODO.md) lists the remaining work.

## Development environment

The host requires only `make` and Docker. The checked-in Makefile is the operational interface;
Node, npm/pnpm, Anvil, Forge, solc and every later language toolchain run only in pinned images
using `docker run --rm`.

The repository is bind-mounted into each container. Dependencies, package-manager caches,
compiler caches and generated artifacts are also bind-mounted to explicit, gitignored paths in
this checkout (primarily `.cache/` and `dist/`). The project does not use named or anonymous
Docker volumes and does not keep persistent containers.

The tooling is bandwidth-conscious. Normal commands use `--pull=never` and never download an
image or binary implicitly; once dependencies are cached they also use `--network none`. A
separate, explicit bootstrap command reports what is missing and the expected download size
before fetching it. Where practical, pinned standalone binaries
(for example a Foundry release) run inside the same cached slim Linux image rather than pulling
another large tool-specific image.

`make bootstrap-plan` is read-only and shows the exact pins and what is already cached.
`make toolchain-status` checks presence without network access, and `make verify-tools` verifies
cached standalone binaries inside the pinned runner container.

`make verify-vendor` independently decodes and checks the byte count and SHA-256 of every
vendored on-chain runtime under `vendor/onchain/`. The USDC fixtures record their source chain,
block and real deployment addresses in a checked-in manifest.

`make deployment` compiles the contract and regenerates the provisional deployment manifest,
exact initcode and exact deployment calldata. The build's identifier is
`x402.eip3009-forwarder-split.provisional-v4`. It uses Arachnid's deterministic deployment proxy at
`0x4e59b44847b379578588920cA78FbF26c0B4956C`, a zero salt, and the provisional forwarder address
`0x2Bb6cd32C422fC870F43CaCA05348C98D7CaE9AD`. This is not presented as a final address. Compiler
metadata is omitted so comments and source metadata cannot silently change the address.
`make deployment-check` rebuilds and checks all three checked-in files byte-for-byte, and fails if
the address or runtime hash pinned in the SDK differs from the build.

`make vectors` regenerates the vector from a `split` payment requirement: commitment inputs,
nonce, EIP-712 digest and signature, settlement calldata and the complete payload.
`make vectors-check`, the SDK's Vitest suite and Forge all consume the same checked-in file.

`make e2e` starts Anvil inside the runner container, installs the vendored USDC runtime at its
mainnet addresses, deploys the forwarder through Arachnid's factory, and runs the reference
client, resource server and facilitator against it. `make check` includes it.
`make repro-stranding` runs the unmodified upstream SDK against a requirement shaped as PR #2886
revision 3 specifies; it uses host `git` to read the upstream versions of the SDK files this
checkout has changed.

### From a clean checkout

```sh
git clone --recurse-submodules <this repository>
make bootstrap-plan   # read-only: what is pinned and what is missing
make bootstrap        # the only step that uses the network
make check            # offline
make repro-stranding  # offline
```

`make bootstrap` pulls the pinned runner image if it is absent, downloads the pinned Foundry
v1.10.1 archive, the official Solidity 0.8.30 static compiler and the pnpm 11.1.1 release, each
checked by byte count and SHA-256, installs the x402 EVM package's dependencies from the fork's
lockfile, builds the x402 core package, and fetches the upstream x402 commit the reproduction
compares against. Anything already in `.cache/` is not fetched again. Every other target runs
with `--network none`. [`.github/workflows/check.yml`](.github/workflows/check.yml) runs the same
four commands.

`.cache/` is exclusively for local dependency/tool caches and is never release material.
`dist/` is reserved for deliberate build products or reports. It must not contain package caches,
virtual environments, downloaded tools, or routine logs. `make clean` removes `dist/` without
touching the reusable cache.

## Licence

Apache-2.0.
