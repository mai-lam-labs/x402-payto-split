# x402 `split` scheme

A proposed x402 payment scheme and its reference implementation. `split` divides one payment
between a merchant and one fee recipient in a single transaction: the payer signs one ERC-3009
`ReceiveWithAuthorization` whose nonce commits to the split, and it is settled through a forwarder
contract. The reference forwarder lets anyone settle it.

It is a response to [x402 PR #2886](https://github.com/x402-foundation/x402/pull/2886), which
proposes the same mechanism as a method of the `exact` scheme. The mechanism is kept. Two things
change:

- **One forwarder for everyone.** PR #2886 deploys a forwarder per token and fee receiver. Here
  one constructor-free contract takes the token and the fee receiver as arguments covered by the
  payer's commitment. The reference implementation has the same address on every compatible chain
  that carries the deterministic deployment proxy, and anyone can deploy it there.
- **A scheme of its own.** Existing x402 clients treat an `exact` requirement they do not fully
  recognise as a plain transfer to `payTo`. Under PR #2886 that is a transfer of the whole payment
  to the forwarder, which cannot release it. `make repro-stranding` shows this with the unmodified
  x402 SDK. A separate scheme identifier is skipped by clients that do not implement it.

## Documents

| Document | Content |
|---|---|
| [`scheme_split.md`](scheme_split.md) | The `split` scheme, in the form x402 uses for its scheme documents |
| [`scheme_split_evm.md`](scheme_split_evm.md) | Its EVM binding: requirements, payload, verification, settlement and the forwarder |
| [`RETROSPECTIVE.md`](RETROSPECTIVE.md) | Earlier fee-splitting proposals for EVM, the concerns raised against them, and every difference from PR #2886 revision 3 |
| [`SPLIT-VS-AUTH-CAPTURE.md`](SPLIT-VS-AUTH-CAPTURE.md) | How `split` differs from the fee-paying `charge` of the existing `auth-capture` scheme |
| [`FEE-REQUOTE.md`](FEE-REQUOTE.md) | A proposed addition, not part of the scheme: how a facilitator that declines a fee can say what it would accept |
| [`DESIGN.md`](DESIGN.md) | The reasoning behind the design, notes on the reference implementation, gas figures, and the tooling rules |
| [`TODO.md`](TODO.md) | What is implemented, what is verified, and what remains |

## What is here

- **Contract:** the forwarder reference implementation,
  [`contracts/src/ERC3009ForwarderSplit.sol`](contracts/src/ERC3009ForwarderSplit.sol), with a
  Forge suite that includes the real Ethereum USDC runtime code.
- **Deployment artifacts:** exact initcode, calldata and hashes under [`deployments/`](deployments/).
- **Vectors:** under [`vectors/`](vectors/): a valid payment for each asset transfer method, one
  with a zero fee recipient, and a set of invalid cases. The SDK checks all of them and the
  contract tests check the valid ones.
- **SDK:** client, resource server and facilitator for the scheme in the x402 fork, under
  [`forks/x402/typescript/packages/mechanisms/evm/src/split/`](forks/x402/typescript/packages/mechanisms/evm/src/split/).
  The fork's branch `feat/payto-split` is current upstream x402 plus two commits, the
  specification and the SDK. The fork's `exact` scheme is unmodified.
- **End-to-end run:** [`e2e/split.ts`](e2e/split.ts) drives client, server and facilitator against
  the USDC runtime and the forwarder deployed through the deterministic deployment proxy.
- **Reproduction:** [`repro/legacy-client-stranding.ts`](repro/legacy-client-stranding.ts) shows the
  stranding problem of PR #2886 and that a separate scheme avoids it.

## Status

Everything above is implemented and passes `make check`. Nothing is audited, the forwarder
address is provisional, and the specification is a draft, prepared for an upstream pull request
from the fork's branch `specs/split-scheme`. A facilitator publishes a suggested fee schedule in
`/supported`, and the reference resource server prices from it. A quote for one particular payment
is outside the scheme. [`TODO.md`](TODO.md) lists the remaining work, including what the reference
implementation does not yet do.

## Development environment

The host requires only `make` and Docker. Node, pnpm, Anvil, Forge and solc run in one pinned
container image, and the Makefile is the interface to all of it. Ordinary targets never download
anything: they use `--pull=never` and `--network none`. `make bootstrap` is the only step that
uses the network. Dependencies and tools are kept under `.cache/` and build products under
`dist/`, both gitignored. [`DESIGN.md`](DESIGN.md) has the rules in full.

`make bootstrap-plan` is read-only and shows the exact pins and what is already cached.
`make toolchain-status` checks presence without network access, and `make verify-tools` verifies
cached standalone binaries inside the pinned runner container.

`make verify-vendor` independently decodes and checks the byte count and SHA-256 of every
vendored on-chain runtime under `vendor/onchain/`. The USDC fixtures record their source chain,
block and real deployment addresses in a checked-in manifest.

`make deployment` compiles the contract and regenerates the provisional deployment manifest,
exact initcode and exact deployment calldata. It uses Arachnid's deterministic deployment proxy at
`0x4e59b44847b379578588920cA78FbF26c0B4956C` and a zero salt. The resulting forwarder address and
code hashes are recorded in
[`deployments/erc3009-forwarder-split.json`](deployments/erc3009-forwarder-split.json). The address
is provisional and changes whenever the contract does. Compiler metadata is omitted so comments
and source metadata cannot silently change the address.
`make deployment-check` rebuilds and checks all three checked-in files byte-for-byte, and fails if
the address or runtime hash pinned in the SDK differs from the build.

`make vectors` regenerates the vectors from `split` payment requirements: commitment inputs,
nonce, ERC-712 digest and signature, settlement calldata and the complete payload for each valid
vector, and the invalid cases as single changes to a valid one.
`make vectors-check`, the SDK's Vitest suite and Forge all consume the same checked-in files.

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
v1.10.1 archive, the official Solidity 0.8.39 static compiler and the pnpm 11.1.1 release, each
checked by byte count and SHA-256, installs the x402 EVM package's dependencies from the fork's
lockfile, builds the x402 core package, and fetches the upstream x402 commit the reproduction
compares against. Anything already in `.cache/` is not fetched again. Every other target runs
with `--network none`. [`.github/workflows/check.yml`](.github/workflows/check.yml) runs the same
four commands.

`make clean` removes `dist/` and leaves `.cache/` in place.

### Releases

`make release-artifacts` writes the files of a release to `dist/release/`, with `SHA256SUMS`: the
deployment manifest, creation code and deployment calldata; the runtime code, ABI and solc standard
JSON input derived from the build; the vectors; and the two specification documents. It compiles
the standard JSON input with the pinned solc and fails unless the result matches the Forge build
byte for byte. Two runs on the same commit produce identical files.

Pushing a tag `vMAJOR.MINOR.PATCH` runs [`.github/workflows/release.yml`](.github/workflows/release.yml).
It bootstraps without a cache, runs `make check` and `make repro-stranding`, writes the release
files, attests their build provenance, and publishes them as a release. Tags `v0.*` are
pre-releases. The release notes give the commands that verify the release attestation, the build
provenance and the checksums. Other tags, such as `v0.1.0-rc.1`, start nothing when pushed;
`gh workflow run release.yml --ref v0.1.0-rc.1` builds one as a draft release.

## Licence

Apache-2.0.
