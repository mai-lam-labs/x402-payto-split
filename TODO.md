# TODO

What is verified, and what remains. A checked item is a claim a reviewer should verify against
the source and the tests, not proof.

## Verified

Both commands run offline in the pinned container, last on 2026-11-30, and the CI workflow runs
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
- [ ] Open the specification PR from `specs/split-scheme` as a draft, then link it from #937 and
      #2886. The author of #2886 offered to close it in the new PR's favour.
- [ ] Where the forwarder lives is for the maintainers to decide: this repository, referenced by
      address as `auth-capture` references its escrow, or upstream's contract tree with the
      implementation PR.
- [ ] An upstream implementation PR also needs an integration test, registration in the cross-SDK
      `e2e/` suite, an entry in the examples, a README and a changeset. The two generator scripts
      read files outside the fork. After the specification PR merges, the branch is rebased onto
      upstream and signed again.
- [ ] The comment posted on PR #2886 says the specification lists every difference from revision
      3 "in section 1". That table is now in `RETROSPECTIVE.md`; say so when linking the new PR
      from #2886.

## Specification

- [ ] The reference implementation's address and runtime code hash are "to be determined". Before
      finalization: rebuild, regenerate the address, hashes and vectors, and put both values into
      the specification.
- [ ] A fee quote for one particular payment is outside the scheme. [`FEE-REQUOTE.md`](FEE-REQUOTE.md)
      proposes a stateless requote after a decline at `/verify`. It is not in the scheme or the
      SDK, and it needs a change to how the x402 core matches requirements.
- [ ] Propose the forwarder interface as an ERC. No existing one was found. ERC-3009 is a draft,
      and ERC-7758 has the same title and authors and is in review.

## Reference forwarder

- [ ] Fuzz and property tests for the independence of commitment fields, the arithmetic and the
      guards.
- [ ] Stateful invariants: no successful settlement retains a balance, and no failed settlement
      consumes an authorization.
- [ ] An independent security review before any address is presented as final. The provisional
      build must not be deployed as final infrastructure.
- [ ] Gas is measured on a local chain only ([`DESIGN.md`](DESIGN.md)). Measure one settlement on
      a public test network, and a contract-wallet payer through `eip3009-bytes`.

## SDK

- [x] `extra.assetTransferMethod` (`eip3009`, `eip3009-bytes`) replaces `extra.signatureFormat`
      in the SDK, vectors and e2e. The vector labels `vrs`, `bytes` and `submitter`, and the file
      `erc3009-forwarder-split.bytes.json`, keep their names.
- [x] The receipt must carry the token's `AuthorizationUsed` for the payer and nonce, and a
      `Settled` that satisfies invariant 4 (merchant amount at least the committed one, amounts
      summing to the total).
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

- [ ] The invalid cases are consumed only by the SDK. Forge does not run them.
- [ ] Cases that depend on chain state (a used authorization, the balance, the forwarder's code)
      are not in the vectors. The end-to-end run covers them.
- [ ] Two invalid cases (a signature from another key, and one over the transfer type) are refused
      by the reference facilitator's optional offchain recovery. A verifier without one refuses
      them at simulation, with a different reason.

## Deployment

- [ ] A networked, explicit Make target that checks the factory and the forwarder's runtime code
      on a given RPC endpoint, without host tools or secrets.
- [ ] The supported chains, with the deterministic deployment proxy confirmed on each.
- [ ] The supported assets, the provenance of their token code, and the asset transfer
      methods each permits.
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
