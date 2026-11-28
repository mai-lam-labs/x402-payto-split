# Design: the `split` scheme

Working design notes for the reference implementation. The normative text is
[`SPECIFICATION.md`](SPECIFICATION.md); section 1 of it lists every difference from PR #2886
revision 3.

## Target flow

1. The facilitator advertises the `split` scheme in `/supported`, with the address it is paid at
   and the forwarder it settles through.
2. The server takes the merchant's price, adds the fee, and issues a requirement with
   `scheme: "split"`. `payTo` is the merchant, `amount` is the total, and `extra` carries the fee
   recipient and fee amount.
3. The client resolves the forwarder from its own list of published addresses, derives the
   commitment nonce, and signs EIP-3009 `ReceiveWithAuthorization` to the forwarder.
4. The facilitator verifies the requirement, commitment, signature, fee and chain state, and
   simulates the settlement call.
5. The facilitator, or anyone else, calls the forwarder. It receives the total and transfers both
   legs in the same transaction, or reverts everything.

## Why a scheme of its own

PR #2886 expresses this mechanism as `extra.assetTransferMethod` inside `exact`, with `payTo` set
to the forwarder. Every existing x402 client treats an `exact` method it does not recognise as
plain `eip3009` and signs a `TransferWithAuthorization` to `payTo`. That signature has no payee
guard, so an unaware facilitator, or anyone who holds it, can move the whole payment to the
forwarder with no split. The forwarder has no way to release it.

A scheme identifier is the one field every client checks before signing, so the mechanism is its
own scheme. `payTo` is the merchant, as in every other x402 scheme. `make repro-stranding`
demonstrates both the failure and the control case.

The commitment is:

```solidity
keccak256(abi.encode(
    COMMIT_VERSION,
    token,
    from,
    merchant,
    merchantValue,
    feeReceiver,
    feeValue,
    validAfter,
    validBefore,
    intentSalt,
    block.chainid,
    address(this)
))
```

On the wire, `merchant` is `payTo`, `merchantValue` is `amount − extra.feeAmount`, `feeReceiver` is
`extra.feeRecipient` and `feeValue` is `extra.feeAmount`.

`COMMIT_VERSION` is a constant of the published contract. It is never carried on the wire or read
from the contract: the published address fixes the bytecode, and the bytecode fixes the constant.
The current build uses the non-final identifier
`keccak256("x402.eip3009-forwarder-split.provisional-v4")`. The final identifier and resulting
address must be regenerated when the scheme is finalized. An incompatible encoding after that gets
a new contract and a new published address.

## Canonical contract

The forwarder has no constructor arguments, owner, mutable configuration or intended retained
balance. Its runtime code and CREATE2 inputs determine one address on each supported chain.
Clients pin that address. Facilitators additionally pin the expected runtime code hash when they
enable a chain.

The current provisional deployment inputs are:

- Arachnid deterministic deployment proxy:
  `0x4e59b44847b379578588920cA78FbF26c0B4956C`;
- salt: `bytes32(0)` so the address is determined only by the standard factory and exact initcode;
- compiler: Solidity 0.8.30, Paris EVM, optimizer enabled with 1,000,000 runs, CBOR/IPFS metadata
  disabled;
- provisional-v4 initcode hash:
  `0x02fab95ea98c3838b0800d026a9e594ff0f2a5b2fb9c0e478af801a5310a3d7e`;
- provisional-v4 target address: `0x2Bb6cd32C422fC870F43CaCA05348C98D7CaE9AD`;
- provisional-v4 runtime code hash:
  `0xe88a45d363fd5edcd74b77c519a8814b7d982f722a888dd7a370f05f12fa9450`.

The exact initcode and `salt || initcode` transaction calldata are checked in under
`deployments/`. A supported chain must have the expected Arachnid proxy runtime at the factory
address before deployment. During development, a facilitator must require the provisional profile's
published runtime hash at its published target address before advertising that exact profile. These
values are not the final standard's canonical deployment.

The contract exposes two settlement entry points:

- the standard EIP-3009 `v, r, s` form;
- a `bytes signature` form for assets whose token contract implements that non-standard
  overload and validates EOA or contract-wallet signatures.

The second path does not make smart-wallet support universal. It is an asset capability and must
be verified using the token's behavior, normally by simulating the exact settlement call.

A requirement declares `extra.signatureFormat` as either `vrs` or `bytes`. The
facilitator calls that exact overload and rejects formats not permitted by its configured capability
policy for the asset. It never infers the overload from signature length: an opaque ERC-1271
signature can itself be 65 bytes. A validated bytes-capable token may use the bytes path for either
EOAs or contract wallets; a standard-only EIP-3009 token uses `vrs`.

Both paths derive `value` as `merchantValue + feeValue`, call only
`receiveWithAuthorization`, transfer both legs with SafeERC20 semantics and emit:

```solidity
event Settled(
    address indexed token,
    address indexed merchant,
    address indexed feeReceiver,
    address from,
    bytes32 nonce,
    uint256 merchantValue,
    uint256 feeValue
);
```

At minimum the contract rejects a zero salt, zero recipients, a zero merchant amount,
`merchant == address(this)`, `feeReceiver == address(this)` and the accounting footgun
`merchant == feeReceiver`. The `feeReceiver == address(this)` check is essential: otherwise the fee
leg remains in the forwarder.

A zero fee is valid. The forwarder then makes no transfer to the fee receiver. Whether a fee is
worth settling is the submitter's decision, not a rule of the contract.

The forwarder does not deploy contract wallets. A facilitator may deploy a payer's wallet in an
earlier call of the same transaction; the reference facilitator does not, and refuses ERC-6492
signatures.

## The fee: what is fixed and what is open

The fee recipient and the fee amount are fixed before the payer signs. The facilitator advertises
its fee recipient in `/supported`, the server copies it, and the facilitator checks at verification
and again at settlement that the fee is paid to it and that the amount is one it accepts. A
facilitator that finds the fee too low declines; it cannot settle on other terms.

How the server learns the amount is the one open question of the scheme. The reference server
takes an injected fee provider: a fixed figure, a table, or a call to a facilitator's quote
service such as the one discussed in x402 issue #1016. A figure from a provider must still be
acceptable when the payment is verified and settled.

The route's configured price is what the merchant receives. The server adds the fee on top.

## A different design: the merchant-funded fee

An earlier design in this project kept the existing `TransferWithAuthorization` and had the
merchant fund the fee. It can also use one contract per chain, but it is not the same kind of
contract.

| | `split` | Client-compatible merchant fee |
|---|---|---|
| Authorization recipient | The forwarder | Merchant |
| Client signature | `ReceiveWithAuthorization` | Existing `TransferWithAuthorization` |
| Who fixes the fee | Payer, through the nonce commitment | Merchant, through separate signed terms |
| Merchant setup | None | Token allowance and signing authority |
| Client sees fee split | Yes | No protocol-level disclosure |
| Raw-signature front-running | Prevented by the receive/payee guard | Can land gross funds at the merchant and skip the fee |
| Contract role | Receives and atomically splits payer funds | Settles to merchant, then collects the merchant-funded fee |

The client-compatible version remains a viable separate extension. Its fee is not secret, since
the on-chain transfers are public, but it is absent from the payer-facing requirement and
signature. It is economically a merchant-funded reimbursement, whereas `split` is a
payer-authorized split.

The two mechanisms should use separate minimal contracts. Combining them would enlarge the audit
surface of the contract clients are expected to pin and would blur two different fee and trust
models.

## Repository scope

The implementation is TypeScript only and covers:

- the Solidity forwarder and its deterministic deployment;
- a commitment and wire-format vector;
- the x402 client, resource server and facilitator for the scheme;
- an end-to-end run against the real USDC runtime code;
- a reproduction of the stranding problem in PR #2886.

Other SDK languages and production deployment follow only after this path and the upstream
specification are stable.

## Tooling and reproducibility

The host supplies `make` and Docker and nothing from a language or blockchain toolchain. The
checked-in Makefile is the sole operational interface. In particular, the implementation must
never invoke host-installed Node, npm, pnpm, Anvil, Forge, Cast, solc, Go or Python.

Every command follows these rules:

- run in a container image pinned by immutable digest;
- use `--pull=never` for normal work so a command cannot unexpectedly consume bandwidth;
- use `--network none` after bootstrap wherever the operation needs only the bind-mounted
  dependency and tool caches;
- use `docker run --rm`, with no persistent container;
- use bind mounts only—never named or anonymous Docker volumes;
- mount the checkout as the source workspace;
- bind dependency trees and caches from explicit gitignored project paths such as
  `.cache/node_modules`, `.cache/npm`, `.cache/pnpm`, `.cache/foundry` and `.cache/solc`;
- bind only intentional build products and reports to `dist/` when they need to survive the
  container; package caches, virtual environments, downloaded tools and routine logs belong in
  `.cache/` or disappear with the container;
- run as the invoking host UID/GID so bind-mounted files are not left owned by root;
- expose all build, test, formatting and code-generation operations through checked-in Docker
  commands driven by the Makefile rather than assuming tools on `PATH`.

Mounting `.cache/node_modules` over the container workspace's `node_modules` path keeps Node
resolution conventional without creating a root-level dependency tree. A clean checkout plus
Docker must be sufficient to reproduce every generated contract bytecode file and test result.

Tests whose result depends on a production token implementation vendor its exact on-chain runtime
code, linked libraries and proxy at a stated chain block. A checked-in manifest pins addresses,
decoded byte counts and SHA-256 hashes. The test chain installs that code at its production
addresses, initializes fresh proxy storage through the token's own public initializer sequence,
and exercises the forwarder through the proxy. Interface-compatible mocks remain useful for fault
injection, but they are not treated as evidence of USDC compatibility.

### Bandwidth budget

Tool isolation does not require one Docker image per executable. Prefer one already-cached slim
glibc runner and mount pinned standalone release binaries from `.cache/tools` into it. Each
binary archive has a checked-in version, URL, SHA-256 and expected byte size; bootstrap downloads
it once from inside the runner, verifies it before extraction, and retains it in the project
cache. No host downloader or executable is used.

Where possible, one runner invocation starts the bind-mounted Anvil binary in the background,
runs the Node/Forge tests against its loopback interface, and stops it with a shell trap. That
avoids another image and does not require cross-container networking.

The initial tool plan is:

- reuse the locally cached
  `node:24-bookworm-slim@sha256:55fb5f5a527ea2c5c4a95f963e48ef90aa38c7b346054fdc8ee9957a2b55d205`
  image as the Node environment and general glibc runner;
- use the checksum-pinned stable Foundry v1.10.1 archive for Anvil, Forge, Cast and Chisel; mount
  those project-cached binaries into the same runner instead of pulling a Foundry image;
- use the official 16,791,816-byte Solidity 0.8.30 static compiler, pinned to build
  `commit.73712a01` and SHA-256
  `f3e987dc6ecebd4bd350c48edcbc320b46cf9e3109bd3fc3d88f1acaf4c428f7`, inside the same
  cached Node slim runner. This avoids retaining a separate compiler image and gives Forge an
  explicit compiler path that cannot trigger an implicit download;
- defer Go, Python, Rust and their images until those implementations enter scope. In
  particular, do not involve the cached 1.24 GB Go image in the TypeScript-first milestone.

Package installation follows the same rule: exact lockfiles, a bind-mounted package cache,
prefer-offline package-manager settings, and no lockfile re-resolution during ordinary builds.
The bootstrap path is the only command allowed network access. It must list missing artifacts
and request an explicit opt-in before downloading them.

All downloaded standalone files are pinned by SHA-256 before a download target is added. When an
archive contains executables, both the archive and the extracted executables are verified. Image
references use immutable content digests, and package ecosystems use committed lockfiles. A pin
change is treated as a dependency update, not an incidental consequence of running a target.

Cached executable files are never invoked directly by the host, including for version checks.
The Makefile runs them inside the pinned runner container.
