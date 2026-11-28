# Upstream references

Pinned source references used while building the experimental implementation. These are inputs
for comparison, not vendored dependencies.

## x402 proposal

- [PR #2886](https://github.com/x402-foundation/x402/pull/2886)
- [`cipherwebllc/x402` specification branch at `f015d14`](https://github.com/cipherwebllc/x402/tree/f015d140edb1053afbeda5e14caf88685c7f4a8d)
- [Proposed canonical-forwarder review](https://github.com/x402-foundation/x402/pull/2886#issuecomment-7228180799)

The exact revision-3 specification at that commit is checked in byte-for-byte as
[`SPECIFICATION-v3.md`](SPECIFICATION-v3.md), with provenance in
[`SPECIFICATION-v3.source.json`](SPECIFICATION-v3.source.json). This repository's proposal, the
`split` scheme, is specified in [`SPECIFICATION.md`](SPECIFICATION.md).

The fork branch currently contains the revision-3 specification proposal. It is useful for
tracking the exact wire contract, while our local `forks/x402` remains the implementation base.

## OpenPay production implementation

Inspected at [`fee9047`](https://github.com/cipherwebllc/openpay/tree/fee9047339328502db988131b936ddabfd3a176e):

- [`Eip3009Forwarder.sol`](https://github.com/cipherwebllc/openpay/blob/fee9047339328502db988131b936ddabfd3a176e/contracts/src/Eip3009Forwarder.sol)
- [contract tests](https://github.com/cipherwebllc/openpay/blob/fee9047339328502db988131b936ddabfd3a176e/contracts/test/Eip3009Forwarder.t.sol)
- [TypeScript commitment and typed-data construction](https://github.com/cipherwebllc/openpay/blob/fee9047339328502db988131b936ddabfd3a176e/lib/relay/forwarderIntent.ts)
- [x402 requirements construction](https://github.com/cipherwebllc/openpay/blob/fee9047339328502db988131b936ddabfd3a176e/lib/x402/requirements.ts)
- [buyer SDK payment implementation](https://github.com/cipherwebllc/openpay/blob/fee9047339328502db988131b936ddabfd3a176e/packages/x402-sdk/src/payment.mjs)

This is valuable production evidence and test material. Its contract is the deployment-specific
form described by PR #2886: constructor-fixed token and fee receiver, commitment v1 without the
asset address, `v/r/s` signatures, and deployment-specific indexed events. The implementation in
this repository intentionally starts from it but applies the single shared forwarder, asset-bound
commitment, dual-signature-path and event changes, and recasts the mechanism as its own scheme,
as `SPECIFICATION.md` section 1 lists.

## JPYC gateway

- [`cipherwebllc/x402-jpyc-gateway` at `56ea018`](https://github.com/cipherwebllc/x402-jpyc-gateway/tree/56ea018183fc23ab6f891010be85e7dadb78a513)

This is a small application/gateway integration rather than the primary forwarder source. It is
useful later for comparing the resource-server and facilitator boundary.

The repositories are deliberately not cloned into this project: OpenPay and the x402 fork are
large, and pinned raw files can be consulted through GitHub only when needed.
