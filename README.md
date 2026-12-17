# x402 `split` scheme

A proposed x402 payment scheme and its reference implementation. `split` divides one payment
between a merchant and one fee recipient in a single transaction: the payer signs one ERC-3009
`ReceiveWithAuthorization` whose nonce is the EIP-712 hash of the split, and it is settled through
a forwarder contract. The reference forwarder lets anyone settle it.

It is a response to [x402 PR #2886](https://github.com/x402-foundation/x402/pull/2886), which
proposes the same mechanism as a method of the `exact` scheme. The mechanism is kept. Three things
change:

- **One forwarder for everyone.** PR #2886 deploys a forwarder per token and fee receiver. Here
  one constructor-free contract takes the token and the fee recipient as fields of its argument,
  covered by the payer's commitment. The reference implementation has the same address on every
  compatible chain that carries the deterministic deployment proxy, and anyone can deploy it
  there.
- **A scheme of its own.** Existing x402 clients treat an `exact` requirement they do not fully
  recognise as a plain transfer to `payTo`. Under PR #2886 that is a transfer of the whole payment
  to the forwarder, which cannot release it. `make repro-stranding` shows this with the unmodified
  x402 SDK. A separate scheme identifier is skipped by clients that do not implement it.
- **A settled payment is reported as settled.** Under `exact` a payment that someone else
  submitted first, or that settled before its reply was lost, is reported as failed. Here the
  forwarder emits one `Settled` log per payment, so settlement gives the same answer whoever
  submitted it and however often it is asked, and the resource server's intent salt in the
  signature says which request a payment is for
  ([`DESIGN.md`](DESIGN.md#settled-payments-and-the-intent-salt)).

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
address is provisional, and the specification is a draft, proposed upstream in
[x402 PR #4532](https://github.com/x402-foundation/x402/pull/4532). Release
[v0.4.0](https://github.com/mai-lam-labs/x402-payto-split/releases/tag/v0.4.0) is a pre-release
of the forwarder's deployment files, with attested build provenance. A facilitator publishes a
suggested fee schedule in `/supported`, and the reference resource server prices from it. A quote
for one particular payment is outside the scheme. [`TODO.md`](TODO.md) lists the remaining work,
including what the reference implementation does not yet do.

## Development environment

The host needs only `make` and Docker. Node, pnpm, Anvil, Forge and solc run in one pinned
container image, driven by the Makefile. `make bootstrap` is the only target that uses the
network; every other runs with `--pull=never` and `--network none`. Tools and dependencies live
in `.cache/` and build output in `dist/`, both gitignored. [`DESIGN.md`](DESIGN.md) has the rules
in full.

### From a clean checkout

```sh
git clone --recurse-submodules <this repository>
make bootstrap        # the only step that uses the network
make check            # offline
make repro-stranding  # offline
```

CI runs the same commands ([`.github/workflows/check.yml`](.github/workflows/check.yml)).
`make bootstrap` fetches the runner image, Foundry v1.10.1, Solidity 0.8.39 and pnpm 11.1.1, each
checked by size and SHA-256, installs the x402 dependencies from the fork's lockfile, builds the
x402 core package, and fetches the upstream commit the reproduction compares against. Anything
already in `.cache/` is reused.

### Makefile Targets

`make check` runs the tool and vendor checksums, the formatting, deployment and vector checks, the
Forge suites, the SDK's type-check, lint, build and unit tests, and `make e2e`.

| Target | What it does |
|---|---|
| `make deployment` | Regenerates the deployment manifest, initcode and calldata for Arachnid's deterministic deployment proxy (`0x4e59b44847b379578588920cA78FbF26c0B4956C`) with a zero salt. `make deployment-check` verifies them byte for byte, and the address and runtime hash the SDK pins. |
| `make vectors` | Regenerates the vectors. `make vectors-check` verifies them; the SDK and Forge tests read the same files. |
| `make e2e` | Runs the reference client, resource server and facilitator on Anvil, with the vendored USDC runtime at its mainnet addresses and the forwarder deployed through the proxy. |
| `make gas` | Measures settlement gas on the same local chain under each hardfork in `GAS_HARDFORKS`, and prints the tables for [`DESIGN.md`](DESIGN.md#gas). Not part of `make check`. |
| `make repro-stranding` | Runs the unmodified upstream SDK against a requirement shaped as PR #2886 revision 3 specifies. Uses host `git`. |
| `make clean` | Removes `dist/` and leaves `.cache/`. |

### Releases

`make release-artifacts` writes a release's files to `dist/release/` with `SHA256SUMS`: the
deployment files, runtime code, ABI, solc standard JSON input, vectors and the two specification
documents. It recompiles the standard JSON input with the pinned solc and fails unless the result
matches the Forge build byte for byte, so two runs on one commit produce identical files.

Pushing a tag `vMAJOR.MINOR.PATCH` runs [`.github/workflows/release.yml`](.github/workflows/release.yml):
a bootstrap without cache, `make check` and `make repro-stranding`, then the release files, their
attested build provenance and the release itself, a pre-release for `v0.*`. Its notes give the
verification commands. Other tags start nothing when pushed;
`gh workflow run release.yml --ref <tag>` builds a draft release from one.

## Licence

Apache-2.0.
