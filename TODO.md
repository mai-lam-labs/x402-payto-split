# Reference implementation roadmap and audit checklist

This file is both the implementation roadmap and a review checklist. It describes the state claimed
by this repository; a reviewer should verify each checked item against the linked source and tests
rather than treating the checkbox as proof.

Status convention:

- `[x]`: implemented locally; a reviewer should verify the claim and its coverage.
- `[ ]`: incomplete, undecided, awaiting review, or intentionally deferred.
- "Provisional": implemented for the current draft, expected to change when the scheme is
  finalized.

Verification commands. Both run offline in the pinned container:

- `make check`: tool, vendor and specification checksums; formatting; deployment and vector
  staleness; the Forge suite; SDK type-check and unit tests; and the end-to-end run.
- `make repro-stranding`: the stranding problem of PR #2886, with the unmodified upstream SDK.
  It also needs host `git`.

## 0. Verified state on 2026-11-28

- [x] `make check` exits 0: 4 Forge suites with 23 tests; the x402 EVM package's lint rules on the
      changed files, its published build with the three `split` entry points, and its whole unit
      suite (68 files, 2,222 tests, including the split tests); and the end-to-end run with all 7
      cases.
- [x] A copy of the repository with no caches, dependencies or build output passes
      `make bootstrap`, `make check` and `make repro-stranding`, leaving no root-owned files. The
      bootstrap ran with networking disabled, from the pinned downloads and the pnpm store already
      on this machine. The network fetches themselves were not exercised.
- [x] `make repro-stranding` exits 0: cases A and B strand the funds, control case C moves nothing.
- [ ] The baseline commits in this repository and on the fork's `feat/payto-split` branch are
      local until pushed.
- [ ] [`.github/workflows/check.yml`](.github/workflows/check.yml) has never run. It needs the
      fork's changes pushed to the submodule's remote first.

## 1. Reproducible, bandwidth-conscious tooling

Implemented:

- [x] The Makefile is the sole operational entry point for build, generation and test work.
- [x] Normal targets use a digest-pinned Node slim image, `docker run --rm`, bind mounts,
      `--pull=never` and `--network none`.
- [x] No named or anonymous Docker volumes are used.
- [x] Foundry v1.10.1 archive URL, size and SHA-256 are pinned; the extracted Anvil, Forge, Cast
      and Chisel executables have pinned SHA-256 values.
- [x] The official solc 0.8.30 URL, size and SHA-256 are pinned.
- [x] Foundry, Anvil, Cast, solc, Node and package commands run inside containers.
- [x] Vendored on-chain runtime files and the upstream v3 specification snapshot have offline
      checksum-verification targets.
- [x] `make e2e` and `make repro-stranding` start Anvil inside the same container and reach it over
      loopback, so they need no network and no second image.
- [x] `make bootstrap` is the one networked target chain: image pull, Foundry, solc, the pinned
      pnpm release, the x402 EVM package's dependencies from the fork's lockfile, the x402 core
      build, and the upstream x402 commit. Nothing already in `.cache/` is fetched again.
- [x] `make bootstrap-plan` reports each pinned artifact and whether it is present.
- [x] Bind-mount points are created by the invoking user before Docker runs, so a fresh checkout
      gets no root-owned directories.
- [x] The clean-checkout sequence is documented in the README and in the CI workflow.

Outstanding:

- [ ] pnpm links each package's `node_modules` inside the fork's tree, and the core build output
      lands in `packages/core/dist`. Both are ignored by the fork's `.gitignore` but are not under
      `.cache/`.
- [ ] `bootstrap-plan` cannot state the dependency download size; it depends on the pnpm store.
- [ ] `make repro-stranding`, `make x402-upstream-commit` and `bootstrap-plan` use host `git`.
- [ ] This working checkout still has an empty root-owned `forks/x402/typescript/node_modules`
      from before the mount-point fix. It is harmless and needs root to remove.
- [ ] `e2e/` and `repro/` are not covered by a formatter or linter.

Evidence: [`Makefile`](Makefile), [`foundry.toml`](foundry.toml), [`tools/`](tools/).

## 2. Specification

Implemented:

- [x] PR #2886 revision 3 is preserved byte for byte at [`SPECIFICATION-v3.md`](SPECIFICATION-v3.md),
      pinned to commit `f015d140edb1053afbeda5e14caf88685c7f4a8d`.
- [x] [`SPECIFICATION.md`](SPECIFICATION.md) specifies the mechanism as the separate scheme `split`
      on EVM, with every difference from revision 3 listed in its section 1.
- [x] `payTo` is the merchant; the fee is `extra.feeRecipient` and `extra.feeAmount`; a zero fee is
      valid; there is one fee leg.
- [x] The forwarder is a published address. `commitVersion` is not on the wire.
- [x] Facilitator advertisement in `/supported`, verification rules, error codes and security
      considerations are specified.
- [x] [`SPLIT-VS-AUTH-CAPTURE.md`](SPLIT-VS-AUTH-CAPTURE.md) compares the scheme with
      `auth-capture` charge.

Open:

- [ ] **Fee negotiation** (specification section 14): how a resource server learns the fee a
      facilitator expects, how long a figure holds, and what a facilitator returns when it declines.
      This is the one open design question.
- [ ] The specification is under review by the project owner and has not been submitted upstream.
- [ ] `split` is a working name.
- [ ] The specification is one document. Upstream expects a scheme overview and a per-network file.
- [ ] The error codes in section 11 were chosen here and have no upstream precedent to match.
- [ ] Before finalization: choose the final identifier, rebuild, and regenerate the address, hashes
      and vector.

## 3. Solidity forwarder and deployment artifacts

Implemented:

- [x] Constructor-free forwarder with no owner, upgrade path or mutable payment configuration.
- [x] The commitment covers version, token, payer, both recipients, both amounts, validity window,
      intent salt, chain ID and forwarder address.
- [x] Standard `v, r, s` and opaque `bytes signature` settlement overloads.
- [x] A zero fee is accepted and makes no transfer to the fee receiver.
- [x] Checked arithmetic, input and code guards, reentrancy protection, SafeERC20-compatible
      transfer handling and atomic rollback.
- [x] Tests cover every committed field, replay, validity bounds, zero salt, invalid recipients,
      raw-signature bypass, malicious-token reentry, event topics, failed split legs and a zero fee.
- [x] Tests exercise EOA settlement through both overloads and arbitrary ERC-1271 bytes against the
      vendored Ethereum USDC proxy, `FiatTokenV2_2` and linked `SignatureChecker` runtime code.
- [x] Metadata-free deterministic bytecode is built with pinned compiler settings.
- [x] Exact provisional initcode, `salt || initcode` calldata, manifest and runtime hash are
      checked in under [`deployments/`](deployments/).
- [x] A Forge test installs the Arachnid factory runtime and deploys through its calldata interface.

Outstanding:

- [ ] The fee receiver must be non-zero and differ from the merchant even when the fee is zero.
      Decide whether a zero fee should need no fee receiver; changing it changes the bytecode.
- [ ] Add fuzz and property tests for commitment-field independence, arithmetic and guards.
- [ ] Add stateful invariants: no successful settlement retains a balance, and no failed
      settlement consumes authorization state.
- [ ] Review token return-data handling, unusual ERC-20 behaviours, reentrancy protection and
      external-call ordering independently.
- [ ] Obtain an independent security review before any address is presented as final.
- [ ] Do not deploy the provisional build as final infrastructure.

Evidence: [`contracts/src/Eip3009ForwarderSplit.sol`](contracts/src/Eip3009ForwarderSplit.sol),
[`contracts/test/`](contracts/test/), [`vendor/onchain/ethereum/`](vendor/onchain/ethereum/),
[`deployments/eip3009-forwarder-split.json`](deployments/eip3009-forwarder-split.json).

## 4. Language-neutral vector

Implemented:

- [x] A valid `vrs` vector: it starts from a `split` payment requirement and records the commitment
      inputs, nonce, EIP-712 digest and signature, settlement calldata and the complete payload.
- [x] A valid `bytes` vector with a contract-wallet payer and a 65-byte signature that is not
      ECDSA.
- [x] An invalid vector with 46 cases, each a single change to a valid vector and the reason it is
      refused: every committed field, each wire field, the signature forms, the validity window and
      the fee recipient.
- [x] Forge checks both valid vectors without the SDK: the wire-to-commitment mapping, the nonce,
      the EIP-712 digest, the calldata of the selected overload and, for `vrs`, recovery of the
      signer.
- [x] The SDK derives the same values from the wire requirement, and its facilitator accepts both
      valid vectors and refuses every invalid case for the stated reason.
- [x] Regeneration and staleness checks for all three files run through the Makefile.

Outstanding:

- [ ] The invalid cases are consumed only by the SDK. Forge does not run them.
- [ ] Cases that depend on chain state (used authorization, balance, forwarder code) are not in the
      vector; the end-to-end run covers them.
- [ ] Regenerate when the final identifier is fixed.

Evidence: [`vectors/`](vectors/),
[`vectors.test.ts`](forks/x402/typescript/packages/mechanisms/evm/test/unit/split/vectors.test.ts),
[`ForwarderSplitVector.t.sol`](contracts/test/ForwarderSplitVector.t.sol),
[`split.test.ts`](forks/x402/typescript/packages/mechanisms/evm/test/unit/split/split.test.ts).

## 5. TypeScript SDK: shared and client

Implemented:

- [x] The scheme lives in its own directory,
      [`src/split/`](forks/x402/typescript/packages/mechanisms/evm/src/split/). The fork's `exact`
      scheme files are unmodified upstream.
- [x] Requirement validation shared by client, server and facilitator, with the specification's
      error codes.
- [x] The client signs only `scheme: "split"`, only to a published forwarder, and refuses
      malformed requirements before signing.
- [x] The settlement overload is chosen from `signatureFormat`, never from signature length.
- [x] The address and runtime hash pinned in the SDK are checked against the contract build by
      `make deployment-check`.
- [x] Exported from the package root and as `split/client`, `split/server` and `split/facilitator`.

Outstanding:

- [ ] Confirm client behaviour with real smart-wallet signers; only a test wallet is exercised.
- [ ] Add a changeset, a scheme README and documentation in the fork.
- [ ] Add the scheme to the upstream barrel-export test.

## 6. TypeScript resource server

Implemented:

- [x] The route price is what the merchant receives; the server adds the fee on top.
- [x] The fee recipient and forwarder come from the facilitator's `/supported` entry; with neither,
      no requirement is issued.
- [x] The fee comes from configuration: a fixed amount or an injected provider.
- [x] Assets that are not EIP-3009 tokens are refused.
- [x] Unit tests cover fee handling, signature format, missing advertisement and invalid input.

Outstanding:

- [ ] A fee provider that returns a different figure between the 402 response and the paid request
      will make the payment fail to match. This depends on the fee-negotiation question.
- [ ] Exercise the scheme through a real HTTP framework package, not only the SDK's HTTP layer.

Evidence: [`src/split/server/scheme.ts`](forks/x402/typescript/packages/mechanisms/evm/src/split/server/scheme.ts),
[`server.test.ts`](forks/x402/typescript/packages/mechanisms/evm/test/unit/split/server.test.ts).

## 7. TypeScript facilitator

Implemented:

- [x] Every verification rule of specification section 6, with its error code.
- [x] A facilitator can only be created after the forwarder's runtime code hash has been checked on
      its chain, so it cannot be registered, and therefore advertised, where the forwarder is
      missing. The hash is checked again on every verification.
- [x] The EIP-3009 payload fields are validated by the same function the `exact` scheme uses.
- [x] `vrs`: canonical ECDSA that recovers to the payer. `bytes`: opaque, only for assets configured
      as bytes-capable.
- [x] Fee policy: the fee must be paid to the facilitator's address and pass its `acceptFee` check.
- [x] The exact settlement call is simulated from the submitting address for both formats.
- [x] Settlement repeats verification, submits, waits for the receipt and requires the expected
      `Settled` event.
- [x] A retried settle reconciles against the transaction already broadcast, using the same
      pending-settlement store and helper as the `exact` facilitator.
- [x] Unit tests cover each rule, RPC failure, the settlement outcomes and the retry.

Outstanding:

- [ ] ERC-6492 signatures are refused with `invalid_split_evm_undeployed_wallet`; wallets are not
      deployed during settlement.
- [ ] ERC-20 `Transfer` logs are not checked in the receipt (a SHOULD in the specification).
Deliberate, matching the `exact` facilitator in the same package:

- Time checks use the facilitator's clock with a six-second margin. An authorization the chain
  considers expired is caught by simulation.
- Mixed-case addresses with a wrong checksum are accepted and normalized.

Deliberate for a reference implementation:

- Without an `acceptFee` policy the facilitator accepts any fee, including zero. That is the
  configuration of a facilitator that does not charge; one that does must supply the policy.

Evidence: [`src/split/facilitator/scheme.ts`](forks/x402/typescript/packages/mechanisms/evm/src/split/facilitator/scheme.ts),
[`facilitator.test.ts`](forks/x402/typescript/packages/mechanisms/evm/test/unit/split/facilitator.test.ts).

## 8. End-to-end run

Implemented in [`e2e/split.ts`](e2e/split.ts), on the vendored USDC runtime with the forwarder
deployed through Arachnid's factory at its published address:

- [x] An EOA pays over the SDK's HTTP layer with a `v, r, s` signature; balances, the `Settled`
      event and the overload are asserted.
- [x] Replay of the same payment is refused.
- [x] A contract wallet pays with an arbitrary 65-byte signature through the `bytes` overload, and
      the same signature is refused under `vrs`.
- [x] The payer's signature cannot be submitted as a plain transfer or executed against the token
      by a third party; anyone can settle it through the forwarder.
- [x] Requirements changed after signing are refused.
- [x] Fee policy: wrong recipient and low fee are refused; a zero fee settles where permitted.
- [x] Cancellation, a failing split leg, a forwarder address with other code and chain-time expiry
      are refused, and a failed settlement submits nothing.
- [x] A client with only `exact` signs nothing, and a server issues nothing when its facilitator
      does not advertise the scheme.

Outstanding:

- [ ] Retry reconciliation after a pending settlement is covered by a unit test only.
- [ ] Real HTTP sockets between separate client, server and facilitator processes.

## 9. Evidence for the response to PR #2886

- [x] [`repro/legacy-client-stranding.ts`](repro/legacy-client-stranding.ts): the unmodified
      TypeScript SDK signs and settles a plain transfer to the forwarder under a revision-3
      requirement, and skips the same requirement under an unknown scheme.
- [x] The Go and Python clients have the same fallback by reading; they were not executed.
- [ ] The forwarder used is this repository's, not the PR author's production contract.
      [`REFERENCES.md`](REFERENCES.md) links that contract's source; whether it has any way to
      release stray tokens has not been checked.
- [ ] Draft the response to the PR: the two problems, the proposed scheme, the differences from
      revision 3, the reference implementation, and the open fee question.
- [ ] Per the upstream contribution guide, a new scheme starts with an issue or discussion.

## 10. Supported chains and deployment lifecycle

- [x] Arachnid's deterministic deployment proxy, zero salt and exact checked-in initcode produce
      the provisional address.
- [x] Factory, compiler settings, hashes, calldata and address are recorded.
- [ ] Add a networked, explicit Make target that checks the factory and forwarder runtime on a
      requested RPC without exposing secrets or using host tools.
- [ ] Define the supported-chain matrix and verify Arachnid factory availability per chain.
- [ ] Define the supported-asset matrix, token code provenance and permitted signature formats.
- [ ] After finalization and review, regenerate the artifacts and deploy first to a test chain.
- [ ] Verify source and bytecode on explorers and publish deployment transaction hashes.

## 11. Upstream readiness

- [ ] Push the fork's `feat/payto-split` branch first, then this repository, whose submodule
      points at that branch's commit.
- [ ] Rebase the fork onto the upstream revision selected for the implementation PR.
- [ ] Confirm the CI workflow passes on GitHub once both are pushed.
- [ ] Prepare a specification-only PR first, then a single-SDK implementation PR.
- [ ] Keep Solidity and deployment review separable from SDK changes.

## 12. Deferred

- [ ] Go and Python implementations, after the TypeScript path and the vector stabilize.
- [ ] Permit2 as a second asset transfer method, for tokens without EIP-3009.
- [ ] Payments divided among more than two recipients: a separate scheme.
- [ ] The client-compatible merchant-funded design: a separate extension, not part of this scheme.
