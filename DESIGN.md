# Design: the `split` scheme

The reasoning behind the scheme, and notes on its reference implementation. The normative text is
[`scheme_split.md`](scheme_split.md) and [`scheme_split_evm.md`](scheme_split_evm.md).
[`RETROSPECTIVE.md`](RETROSPECTIVE.md) lists every difference from PR #2886 revision 3 and
reviews the earlier proposals.

## Target flow

1. The facilitator advertises the `split` scheme in `/supported`: the forwarder it settles
   through, where it wants its fee paid, and the tokens and asset transfer methods it accepts with a
   suggested fee schedule for each.
2. The server takes the merchant's price, computes the fee from that schedule, and issues a
   requirement with `scheme: "split"`. `payTo` is the merchant, `amount` is the total, and `extra`
   carries the forwarder, the fee recipient and the fee amount.
3. The client checks `extra.forwarder` against the forwarders it trusts, derives the commitment
   nonce itself, and signs ERC-3009 `ReceiveWithAuthorization` to the forwarder.
4. The facilitator verifies the requirement, commitment, signature shape, fee and chain state, and
   simulates the settlement call.
5. The facilitator, or anyone else, calls the forwarder. It receives the total and transfers both
   legs in the same transaction, or reverts everything.

## What the scheme fixes and what it leaves open

The specification fixes what parties with no prior arrangement need in order to trust a payment,
and leaves everything else open.

**Fixed by the scheme**

- **What the client signs.** The requirement, the payload and the commitment. A client knows what
  it has authorized, whichever forwarder and facilitator are involved.
- **What a forwarder guarantees.** It takes the committed total from the client and pays all of
  it out, with the merchant receiving at least its committed amount
  ([Invariants](scheme_split_evm.md#invariants)).
- **What a facilitator advertises.** The forwarder it settles through and the tokens and
  asset transfer methods it accepts, in `/supported`. A resource server issues nothing beyond that.
- **What a facilitator's answers mean.** A payment it reports valid satisfies the verification
  rules, and a payment it reports settled was settled by the forwarder.

**Left open**

- Which forwarders exist, how each is built and deployed, and who may call it.
- Which forwarders a client trusts, a resource server names and a facilitator supports.
- Whom a facilitator serves, on what terms, for what fee, and whether it settles a given payment.
- What fee a facilitator expects, and how a resource server learns it. The schedule in
  `/supported` is a suggestion.

**Offered as the default**

The forwarder reference implementation, which anyone can deploy and call, and the suggested fee
schedule in `/supported`. Together they let a resource server quote a price, a client
pay it and a facilitator settle it with no agreement beforehand, and with neither the resource
server nor the client reading the chain. The specification expects them to be the common case and
does not require them.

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

The commitment carries no version. The encoding is part of the scheme, and the forwarder's own
address is one of its inputs, which is what tells one forwarder's commitments from another's.
`intentSalt` is an opaque `bytes32` chosen by the client. Every value is valid, zero included.

## The specification and the reference forwarder

The specification describes a forwarder only by the behaviour of `settle`: six invariants, stated
without reference to how a forwarder is built. They fix what the payer pays, require all of
it to be paid out, and set a floor on what the merchant receives. They do not require that anyone
may call `settle`, or that the fee recipient receives the whole committed fee. The reference
implementation does both: it is open to any caller and pays exactly the committed amounts.

The contract in this repository is that reference implementation. It has no constructor
arguments, owner or upgrade path, and its only storage is a reentrancy flag. Its runtime code
and CREATE2 inputs determine one address on every compatible chain that carries the deterministic
deployment proxy. The SDK pins that address and the expected runtime code hash.

The current provisional deployment inputs are:

- Arachnid deterministic deployment proxy:
  `0x4e59b44847b379578588920cA78FbF26c0B4956C`;
- salt: `bytes32(0)` so the address is determined only by the standard factory and exact initcode;
- compiler: Solidity 0.8.39, the IR pipeline, Paris EVM, optimizer enabled with 1,000,000 runs,
  CBOR/IPFS metadata disabled.

The resulting address, initcode hash and runtime code hash are recorded in
[`deployments/erc3009-forwarder-split.json`](deployments/erc3009-forwarder-split.json), beside the
exact initcode and the `salt || initcode` transaction calldata. `make deployment-check` verifies
all of them against the build. A chain must have the expected proxy runtime at the factory address
before deployment. These values are not a final deployment: the specification gives the reference
implementation's address as "to be determined".

Both `settle` overloads take the terms of the payment as one `Split` struct, as x402's own
Permit2 proxy takes its permit and witness. The struct's nine fields are static, so it is encoded
exactly as nine separate arguments would be: the commitment and the calldata after the selector
are the same bytes either way, and only the selectors differ. The IR pipeline is used because it
compiles calldata struct access without the cost the legacy pipeline adds. In a comparison on
Solidity 0.8.30 the struct form cost about 2,700 gas more than separate arguments under the
legacy pipeline and about 425 more under IR, and the IR build of the struct form was cheaper and
smaller than the legacy build of the flat one.

These compiler settings belong to this repository's own build of the forwarder. The x402 fork's
contract build settings are not changed, and nothing here asks upstream to change its compiler
version or pipeline.

The contract exposes two settlement entry points:

- the standard ERC-3009 `v, r, s` form;
- a `bytes signature` form for assets whose token contract implements that non-standard
  overload and validates EOA or contract-wallet signatures.

The second path does not make smart-wallet support universal. It is an asset capability and must
be verified using the token's behavior, normally by simulating the exact settlement call.

A requirement declares `extra.assetTransferMethod` as either `eip3009` or `eip3009-bytes`, the
field `exact` uses to select among its payload formats. The facilitator calls that exact overload
and rejects a method it does not list for the asset. It never infers the overload from signature
length: an opaque ERC-1271 signature can itself be 65 bytes. A validated bytes-capable token may
use `eip3009-bytes` for either EOAs or contract wallets; a standard-only ERC-3009 token uses
`eip3009`.

An `eip3009` signature is 65 bytes: `r`, `s`, then `v`. The SDK passes all three to the forwarder
unchanged. Which values are acceptable, including a high `s` or an unusual `v`, is the token's
decision, and the simulation of the settlement call is the authoritative check. The reference
facilitator also recovers the signer of an `eip3009` signature offchain, which the specification
permits but does not require, so that a signature from the wrong key is refused before any chain
call.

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

In `Settled`, `feeReceiver` is the address the fee was paid to. The reference forwarder emits the
event before it collects and pays, so that no event follows an external call. A settlement that
fails reverts, and the event with it.

The reference forwarder rejects a zero token, payer, merchant or merchant amount, itself as the
token or as a recipient, and a token address without code. These guards are its own. They stop a
call that could only be a mistake before anything moves, and the `feeReceiver == address(this)`
check keeps a fee from being left in the forwarder. The specification does not require them: its
verification rules no longer mention the forwarder as a recipient, and a facilitator meets that
case as a failed simulation.

What the reference forwarder deliberately accepts:

- **A zero fee.** It then makes no transfer to the fee receiver. Whether a fee is worth settling
  is the submitter's decision.
- **A zero salt.** Every `bytes32` is a valid `intentSalt`.
- **The merchant as the fee receiver.** The two legs then go to one address.
- **A zero fee receiver.** The payer commits to the zero address, and the fee is paid to whoever
  calls `settle`.

It has a reentrancy guard on both `settle` overloads, as defence in depth. The guard is not what
makes a settlement safe with a sound token: each call derives the amount it pulls from its own
arguments and pays out exactly that amount before it returns, and a sound ERC-3009 token marks an
authorization used before it makes any call out. Circle's implementation validates the signature,
marks the authorization used and then transfers, and its contract-wallet check uses `staticcall`.
What the guard adds is protection against a token that calls out first, which could otherwise
have the same authorization settled twice from inside that call. The Forge suite covers a nested
settlement, the same authorization presented again from inside a sound token, and the same from
inside such a broken token: all three are refused, and the outer settlement completes once.

The forwarder does not measure what it receives. It pays out the amount it asked the token to
collect, which a compatible token delivers exactly. With a token that delivers less, such as one
charging a fee on transfer, the settlement reverts when the forwarder holds no balance of that
token, which is its normal state; if it does hold one, the difference is paid from it. Measuring
the balance before and after was considered and left out: it costs every payment two more calls
into the token, it cannot stop a token that misreports its balances, and a balance left at the
forwarder has no owner the contract answers to. The suite checks that such a token fails.

The guard's flag rests at a non-zero value and returns to it. A flag that returned to zero would
earn a storage refund, and the forwarder's token balance returning to zero already earns one.
Together they exceed the refund limit: measured, a zero-based flag cost about 11,100 gas for each
settlement and the non-zero form costs about 2,300.

Forge's linter does not recognise a reentrancy guard and reports the guard's own flag, so
`foundry.toml` excludes that one lint (`reentrancy-no-eth`). The contract itself carries no lint
exemptions: `Settled` is emitted before any external call.

## Gas

Whole-transaction gas for one settlement of USDC against the vendored USDC code, on a local Anvil
chain, with every recipient already holding USDC. Measured on 2026-11-29 on the build recorded in
[`deployments/erc3009-forwarder-split.json`](deployments/erc3009-forwarder-split.json). Anvil
1.10.1 and a nightly build gave the same Prague figures; Amsterdam is the nightly's implementation.

| Settlement | Prague | Amsterdam |
|---|---|---|
| Plain `exact`: `transferWithAuthorization` to the merchant | 85,421 | 183,241 |
| `split`, `eip3009`, named fee recipient | 115,851 | 221,471 |
| `split`, `eip3009`, fee paid to the submitter | 115,603 | 221,223 |
| `split`, `eip3009`, zero fee | 104,908 | 203,328 |
| `split`, `eip3009-bytes`, named fee recipient (EOA payer) | 116,407 | 222,027 |

A `split` settlement with a fee costs about 30,400 gas more than a plain `exact` one under Prague,
and about 38,200 more under Amsterdam. The reentrancy guard accounts for 2,334 of that under both
schedules. Nothing has been measured on a public network.

## The fee: what is fixed and what is suggested

The fee recipient and the fee amount are fixed before the payer signs. The committed fee is the
most the fee recipient can receive, and the reference forwarder pays exactly that. The scheme
lets a forwarder take less and pass the difference to the merchant, as a facilitator told "take
at most this much for gas" would. A facilitator that finds the fee too low declines, at
verification or at settlement. It cannot settle for more.

Three things follow from that:

- **With the reference forwarder the ceiling is always charged.** It pays the committed fee in
  full, and where anyone may settle, whoever settles has no reason to take less. A resource
  server that wants a margin against a rising gas price adds it to the fee. Charging less than
  the ceiling needs a forwarder built to do so.
- **The fee is chosen before the payer is known.** The resource server sets it when it issues the
  `402`. The asset transfer method is known, because each entry in `accepts` names one, but the
  cost of validating one particular wallet's `eip3009-bytes` signature is not. A schedule
  therefore prices `eip3009-bytes` with a fixed allowance.
- **A decline does not cancel the authorization.** When the facilitator declines at verification,
  nothing has moved and the resource server can issue new requirements with a different fee. When
  it declines at settlement, the resource server still holds a valid authorization, and until
  `validBefore` anyone the forwarder lets call `settle` can submit it. With a named fee recipient,
  whoever submits pays the gas and the named recipient still receives the fee. With a zero fee
  recipient, whoever submits collects the fee.

The facilitator publishes what it expects in `/supported`: for each token and asset transfer
method, a schedule of `flatFee`, `bps`, `minFee` and `maxFee`, names taken from x402 issue #1016. The
suggested fee is `min(maxFee, max(minFee, flatFee + ceil(price × bps / 10000)))`, where the price
is what `payTo` receives. The schedule is a suggestion, not a commitment. A schedule that seldom
changes suits a chain where gas costs are steady. Where the gas price moves, the facilitator
chooses how much headroom its schedule carries and how often it changes, and declines a payment
the fee no longer covers. A quote for one particular payment is outside the scheme: it belongs to
a mechanism such as the one proposed in issue #1016, or to an arrangement between the two parties.

In the reference implementation:

- **The server** reads the schedule for the asset and format and adds the fee on top of the
  route's price. It issues nothing for an asset or a format the facilitator does not list. A
  configured fee, or an injected fee provider, replaces the schedule.
- **The facilitator** accepts a fee that is at least what its own schedule suggests, unless it is
  configured with a policy of its own. It accepts only the fee recipient it advertises.
- **The fee recipient** defaults to the zero address on both sides. A facilitator that names no
  address is paid as whoever submits: the fee goes to the signer that sends the settlement.

Paying whoever submits makes the fee a bounty. Where pending transactions are public, another
party can copy a facilitator's transaction and collect it. The payer and the merchant are
unaffected. The facilitator loses the fee and the gas of its reverted transaction, so on such a
network it submits privately or names an address. The fee is paid to the immediate caller of
`settle`: a facilitator that submits through another contract has the fee paid to that contract.

A payment already settled by another party is reported as a used authorization, never as a
success: `exact` requires that a consumed authorization produce a settlement failure.

## Further security notes

These add to the security considerations of the EVM binding.

- **Chains without the forwarder.** An authorization signed for a chain where the forwarder is not
  deployed cannot be executed. Where the chain carries the deterministic deployment proxy, anyone
  can deploy the reference implementation there later, and the authorization then becomes
  executable until it expires, again only as the committed split. This is why a facilitator must
  check the forwarder's code before it advertises a network.
- **Cancellation.** `cancelAuthorization` can front-run settlement and waste the submitter's gas.
  It cannot redirect or take funds.
- **Contract wallets.** The `bytes` overload works only where the token implements compatible
  bytes-signature verification. Whether a signature is valid is judged by the token's actual
  behaviour, through simulation, not by a generic ERC-1271 call made by the facilitator.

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
checked-in Makefile is the sole operational interface. Nothing invokes host-installed Node, npm,
pnpm, Anvil, Forge, Cast, solc, Go or Python.

Every command follows these rules:

- it runs in a container image pinned by immutable digest, with `docker run --rm` and no
  persistent container;
- it uses `--pull=never`, so it never fetches an image implicitly;
- it uses `--network none`. `make bootstrap` is the only target allowed network access, and
  `make bootstrap-plan` lists what is pinned and what is missing without fetching anything;
- it uses bind mounts only, never named or anonymous Docker volumes;
- dependencies, tools and caches live under the gitignored `.cache/`, and build products under
  `dist/`;
- it runs as the invoking user, so bind-mounted files are not left owned by root.

A clean checkout plus Docker is enough to reproduce every generated bytecode file and every test
result.

One runner image serves every tool. Foundry, the Solidity compiler and pnpm are standalone
release files, each pinned in the Makefile by version, URL, byte count and SHA-256. Bootstrap
downloads each once from inside the runner, verifies it before installing it, and keeps it in the
project cache. Where an archive contains executables, the extracted executables are verified too.
Package installation uses the fork's committed lockfile. A change of pin is a dependency update,
never a side effect of running a target.

The end-to-end run and the reproduction start Anvil inside the same container and reach it over
loopback, so they need no network and no second image.

Tests whose result depends on a production token implementation vendor its exact on-chain runtime
code, linked libraries and proxy at a stated chain block. A checked-in manifest pins addresses,
decoded byte counts and SHA-256 hashes. The test chain installs that code at its production
addresses, initializes fresh proxy storage through the token's own public initializer sequence,
and exercises the forwarder through the proxy. Interface-compatible mocks remain useful for fault
injection, but they are not treated as evidence of USDC compatibility.
