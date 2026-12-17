# TODO

What is verified, and what remains. A checked item is a claim a reviewer should verify against
the source and the tests, not proof.

## Verified

Both commands run offline in the pinned container, last on 2026-12-17, and the CI workflow runs
them on every push:

- `make check` exits 0: tool and vendor checksums; formatting; deployment and vector staleness;
  the Forge suites; the x402 EVM package's type-check, lint rules, published build and whole unit
  suite; and every end-to-end case.
- `make repro-stranding` exits 0: the stranding problem of PR #2886, with the unmodified upstream
  SDK. It also needs host `git`.

Not repeated for the current state: a run from a copy with no caches.

## Upstream submission

- [x] The specification is the two files upstream expects, [`scheme_split.md`](scheme_split.md)
      and [`scheme_split_evm.md`](scheme_split_evm.md). The fork's branch `specs/split-scheme`
      adds them under `specs/schemes/split/` in one signed commit on current upstream.
- [x] The fork's branch `feat/payto-split` is that commit plus one signed commit with the SDK
      implementation. This repository pins it.
- [x] The specification PR is
      [x402 PR #4532](https://github.com/x402-foundation/x402/pull/4532), linked from #937 and
      #2886. Its commit carries the EIP-712 commitment and, from revision r3, idempotent settlement
      and the intent salt ([#4](https://github.com/mai-lam-labs/x402-payto-split/issues/4)). Its
      description cites v0.4.0. The author of #2886 offered to close it in #4532's favour.
- [ ] Where the forwarder lives is for the maintainers to decide: this repository, referenced by
      address as `auth-capture` references its escrow, or upstream's contract tree with the
      implementation PR.
- [ ] An upstream implementation PR also needs an integration test, registration in the cross-SDK
      `e2e/` suite, an entry in the examples, a README and a changeset. The two generator scripts
      read files outside the fork. After the specification PR merges, the branch is rebased onto
      upstream and signed again.

## Specification

- [x] The nonce is the EIP-712 hash of the forwarder's `Split` struct, whose fields carry the wire
      names, with `amount` as the total
      ([issue #1](https://github.com/mai-lam-labs/x402-payto-split/issues/1)). The contract, the
      SDK, the vectors and the specification agree, and a review found no blocking issue.
- [x] A payment is settled when the forwarder's `Settled` log for its nonce exists, whoever
      submitted it, and settlement reports it the same way every time it is asked. The forwarder's
      `authorizationState` check is invariant 7, `Settled` indexes the nonce, and the resource
      server sets `extra.intentSalt`, its reference for the purchase
      ([#4](https://github.com/mai-lam-labs/x402-payto-split/issues/4)). The contract, the SDK, the
      vectors and the specification agree.
- [ ] The reference implementation's address and runtime code hash are "to be determined". Before
      finalization: rebuild, regenerate the address, hashes and vectors, and put both values into
      the specification.
- [ ] A fee quote for one particular payment is outside the scheme. [`FEE-REQUOTE.md`](FEE-REQUOTE.md)
      proposes a stateless requote after a decline at `/verify`. It is not in the scheme or the
      SDK, and it needs a change to how the x402 core matches requirements.
- [ ] Propose the forwarder interface as an ERC. No existing one was found. ERC-3009 is a draft,
      and ERC-7758 has the same title and authors and is in review.

## Reference forwarder

- [x] The forwarder refuses an authorization the token reports as used or canceled before it
      collects, so a token that returns on a used authorization instead of reverting cannot have
      a balance at the forwarder paid out
      ([#3](https://github.com/mai-lam-labs/x402-payto-split/issues/3)). The Forge suite covers
      such a token, the deployed PYUSD runtime, and every shape of answer to `authorizationState`.
- [x] Invariants over every starting state, enumerated for USDC and PYUSD: the forwarder's balance
      never changes, an authorization settles only once and only when unused and in its window,
      a success moves exactly the committed amounts, and a failure moves nothing and leaves the
      authorization as it was (`contracts/test/SettlementStates.t.sol`).
- [ ] An independent security review before any address is presented as final. The provisional
      build must not be deployed as final infrastructure.
- [ ] Gas is measured on a local chain only (`make gas`, [`DESIGN.md`](DESIGN.md#gas)). Measure one
      settlement on a public test network, and a contract-wallet payer through `eip3009-bytes`.

## SDK

- [x] `extra.assetTransferMethod` (`eip3009`, `eip3009-bytes`) replaces `extra.signatureFormat`
      in the SDK, vectors and e2e. The vector labels `vrs`, `bytes` and `submitter`, and the file
      `erc3009-forwarder-split.bytes.json`, keep their names.
- [x] The receipt must carry a `Settled` that satisfies invariant 4: exactly the committed total,
      and at most the committed fee. On a used nonce, before broadcasting or after its own
      transaction reverts, the facilitator finds the forwarder's `Settled` log by the nonce and
      reports that transaction, and otherwise reports the authorization used.
- [x] The server issues a random intent salt for each 402 and adopts the one a payment echoes; an
      optional function supplies it instead. This needs the payment in the scheme's hook on a paid
      request, which the x402 core's HTTP server did not pass: the fork passes it, a one-line core
      change with a test, which an upstream implementation PR carries.
- [x] The facilitator searches for a `Settled` log over the payment's validity window, bounded by
      its `maxValiditySeconds`, turned into blocks with the chain's block time and asked for in
      pages that fit RPC limits. A failed lookup reports `invalid_split_evm_settlement_unknown`.
- [x] Both payment flows: the server declares `upfront` as well as `authorization`, as `exact`'s
      does. The end-to-end suite covers `upfront`.
- [ ] A resource server's claim on a payment, its result store and the `Idempotency-Key` salt are
      in the end-to-end suite only, not in a framework package.
- [ ] The resource server reads `/supported` when it is initialized and does not refresh it. A
      schedule that changes between the 402 response and the paid request makes the payment fail
      to match.
- [ ] Only a test wallet exercises the `eip3009-bytes` method. Confirm with real smart-wallet
      signers.
- [ ] The scheme is exercised through the SDK's HTTP layer, not through a framework package or
      real sockets between separate processes.
- [ ] Retry reconciliation after a pending settlement is covered by a unit test only.

Deliberate, matching the `exact` facilitator in the same package:

- Time checks use the facilitator's clock with a six-second margin. An authorization the chain
  considers expired is caught by simulation. A `validBefore` later than `maxTimeoutSeconds` allows
  is not refused.
- Mixed-case addresses with a wrong checksum are accepted and normalized.

Deliberate for a reference implementation:

- The facilitator accepts only the fee recipient it advertises. One that names an address refuses
  a payment that pays whoever submits, although it could collect that fee.

## Vectors

- [x] Each valid vector carries the commitment as EIP-712 typed data that any EIP-712
      implementation can hash as it stands, with the domain separator and struct hash beside it.
- [ ] The invalid cases are consumed only by the SDK. Forge does not run them.
- [ ] Cases that depend on chain state (a used authorization, the balance, the forwarder's code)
      are not in the vectors. The end-to-end run covers them.
- [ ] Two invalid cases (a signature from another key, and one over the transfer type) are refused
      by the reference facilitator's optional offchain recovery. A verifier without one refuses
      them at simulation, with a different reason.

## Deployment

- [x] Release [v0.4.0](https://github.com/mai-lam-labs/x402-payto-split/releases/tag/v0.4.0)
      publishes the deployment files, ABI, runtime code, solc standard JSON input, vectors and
      specification, with attested build provenance. It is an immutable pre-release with a
      release attestation, as v0.2.0 and v0.3.0 are. It supersedes v0.3.0, whose specification
      reports a payment settled by another party as failed and whose `Settled` event does not
      index the nonce; v0.2.0, whose forwarder does not check `authorizationState` before
      collecting; and v0.1.0, which predates the EIP-712 commitment and immutable releases.
- [ ] A networked, explicit Make target that checks the factory and the forwarder's runtime code
      on a given RPC endpoint, without host tools or secrets.
- [ ] The supported chains, with the deterministic deployment proxy confirmed on each.
- [x] On Ethereum: USDC, PYUSD, USDP and USDG, with the provenance of their token code and the
      asset transfer methods each permits, in [`DESIGN.md`](DESIGN.md#token-compatibility).
- [ ] The supported assets on every other supported chain.
- [ ] After review: deploy first to a test network, verify source and bytecode on explorers, and
      publish the deployment transactions.

## Tooling

- [ ] pnpm links each package's `node_modules` inside the fork's tree, and the core build output
      lands in `packages/core/dist`. Both are ignored by the fork's `.gitignore` but are not under
      `.cache/`.
- [ ] `make repro-stranding`, `make x402-upstream-commit` and `make bootstrap-plan` use host `git`.
- [ ] `e2e/` and `repro/` are not covered by a formatter or a linter.

## Deferred

- Go and Python implementations, after the TypeScript path and the vectors are stable.
- Permit2 as a further asset transfer method, for tokens without ERC-3009.
- Payments divided among more than two recipients: a separate scheme.
- The client-compatible, merchant-funded design: a separate extension, not part of this scheme.
