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
  it out, with the fee recipient receiving at most the committed fee and the merchant the rest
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

## The commitment

The commitment is the EIP-712 hash of a `Split` message
([`scheme_split_evm.md`](scheme_split_evm.md#commitment)):

```
EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)
Split(address asset,address from,address payTo,uint256 amount,address feeRecipient,uint256 feeAmount,uint256 validAfter,uint256 validBefore,bytes32 intentSalt)
```

The domain is `ERC3009ForwarderSplit`, version `1`, the chain and the forwarder. The forwarder's
own address is the domain's `verifyingContract`, which is what tells one forwarder's commitments
from another's. The fields carry the wire names. `amount` is the total, which is also the
ERC-3009 `value` the payer signs, so the forwarder passes it through and the merchant's share is
`amount − feeAmount`. `intentSalt` is an opaque `bytes32` chosen by the client. Every value is
valid, zero included.

EIP-712 rather than a bespoke `abi.encode` hash, as an earlier draft had
([issue #1](https://github.com/mai-lam-labs/x402-payto-split/issues/1)): every EIP-712 library
computes the same value, which matters for implementations in other languages, and the chain and
forwarder binding becomes a named, typed domain. It does not change what a wallet shows today. The
payer signs the token's `ReceiveWithAuthorization`, in which the nonce is an opaque `bytes32`. A
wallet given the `Split` typed data could recompute the nonce and show the split, where a bespoke
encoding would need split-specific code. It adds a little gas to each settlement ([Gas](#gas)). The
forwarder does not implement ERC-5267 `eip712Domain()`: every field of the domain is already known
to the client, and the forwarder verifies no signature under it.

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
exactly as nine separate arguments would be: the calldata after the selector is the same bytes
either way, and the same encoding after the type hash is the struct's EIP-712 `encodeData`. The
IR pipeline is used because it compiles calldata struct access without most of the cost the
legacy pipeline adds ([Gas](#gas)).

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

Both paths collect `amount` only through `receiveWithAuthorization`, transfer both legs with
SafeERC20 semantics and emit:

```solidity
event Settled(
    address indexed asset,
    address indexed payTo,
    address indexed feeRecipient,
    address from,
    bytes32 nonce,
    uint256 amount,
    uint256 feeAmount
);
```

In `Settled`, `feeRecipient` is the address the fee was paid to and `feeAmount` the fee paid. The
reference forwarder emits the event before it collects and pays, so that no event follows an
external call. A settlement that fails reverts, and the event with it.

The reference forwarder rejects a zero asset, payer or `payTo`, a fee that is not less than
`amount` (which would leave the merchant nothing), itself as the asset or as a recipient, and an
asset address without code. These guards are its own. They stop a call that could only be a
mistake before anything moves, and the `feeRecipient == address(this)` check keeps a fee from
being left in the forwarder. The specification does not require them: its
verification rules do not mention the forwarder as a recipient, and a facilitator meets that case
as a failed simulation.

What the reference forwarder deliberately accepts:

- **A zero fee.** It then makes no transfer to the fee recipient. Whether a fee is worth settling
  is the submitter's decision.
- **A zero salt.** Every `bytes32` is a valid `intentSalt`.
- **The merchant as the fee recipient.** The two legs then go to one address.
- **A zero fee recipient.** The payer commits to the zero address, and the fee is paid to whoever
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

Before collecting, the forwarder asks the token's `authorizationState` whether the authorization
was already used or canceled, and reverts with `AuthorizationUsedOrCanceled` if it was. ERC-3009
does not require a token to revert when a used authorization is presented again, and the Paxos
tokens do not: they emit `AuthorizationAlreadyUsed` and return without moving anything. Without
the check the forwarder would then pay out of its own balance and emit `Settled` for a payment it
did not collect, and anyone holding a settled authorization still inside its validity window could
repeat the call to sweep a balance left at the forwarder, to the addresses that payment names.
With the check, a repeated or canceled authorization reverts whatever the token does, a balance at
the forwarder is neither needed nor moved by a settlement, and `Settled` always means the payer
was charged. An answer that does not decode as a boolean reverts the settlement. The check costs
about 2,000 gas ([Gas](#gas)), and the forwarder has no withdrawal function, so a balance sent to
it by mistake stays there with every token.

The guard's flag rests at a non-zero value and returns to it. A flag that returned to zero would
earn a storage refund, and the forwarder's token balance returning to zero already earns one.
Together they exceed the refund limit, which made a zero-based flag several times more expensive
([Gas](#gas)).

Forge's linter does not recognise a reentrancy guard and reports the guard's own flag, so
`foundry.toml` excludes that one lint (`reentrancy-no-eth`). The contract itself carries no lint
exemptions: `Settled` is emitted before any external call.

### Token compatibility

The forwarder needs ERC-3009 `authorizationState` and `receiveWithAuthorization` in the form the
requirement selects, and a token that moves exactly the authorized amount. On Ethereum, as read on
2026-12-03:

| Token | Proxy | Implementation | Used or canceled authorization | Evidence |
|---|---|---|---|---|
| USDC | `0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48` | `FiatTokenV2_2`, `0x43506849D7C04F9138D1A2050bbF3A0c054402dd` | Reverts | Vendored runtime, Forge integration suite, end-to-end run |
| PYUSD | `0x6c3ea9036406852006290770BEdFcAbA0e23A0e8` | `PYUSD`, `0x8C35CaA5FD5bDC64b6B11344aD57594A3676256a` | Returns, emitting `AuthorizationAlreadyUsed` | Vendored runtime, Forge integration suite, a used authorization simulated on Ethereum |
| USDP | `0x8E870D67F660D95d5be530380D0eC0bd388289E1` | `0xf459Ff5EC7d1F371CB34754BDA5FE5FCE2c9054d` | Returns, emitting `AuthorizationAlreadyUsed` | Source of `PaxosTokenV2`, shared with PYUSD; the event and both selectors in the deployed code |
| USDG | `0xe343167631d89B6Ffc58B88d6b7fB0228795491D` | `0xFACd5ff359aDf87822374275699Dd518aAf9a65F`, which routes ERC-3009 calls to `TokenExtensionsFacet` | Returns, emitting `AuthorizationAlreadyUsed` | Source of `TokenExtensionsFacet` and `ClaimableRewardsBase`; a call with an unused nonce reaches its signature check |

All four implement both forms of `receiveWithAuthorization`, and with the check all four refuse a
repeated settlement. All four move exactly the amount given and make no call out during a
transfer. USDG's yield is not a rebase: `balanceOf` leaves out unclaimed rewards, which are paid
from a separate source when claimed.

All four can be paused, and each issuer can freeze or blacklist an account. A settlement that
involves a paused token or a frozen payer, `payTo`, fee recipient or submitter reverts, and the
authorization stays unused: once the condition is lifted it settles, if it is still inside its
window, exactly as committed. An issuer that freezes the forwarder stops every settlement in that
token through it. For USDC and PYUSD, the Forge suite enumerates every combination of the
authorization's state, the token's state, a balance held by the forwarder and the overload, and
checks after each call that the forwarder's balance is unchanged, that the call settled only from
an unused authorization inside its window and only once, and that it moved exactly the committed
amounts or nothing.

Circle's source is `circlefin/stablecoin-evm` at `fc85788`, and Paxos's is
`paxosglobal/paxos-token-contracts` at `a9728cb`. Only USDC and PYUSD run in the test suites. A
token behind a proxy can be upgraded, so the table holds for the implementations it names.

## Gas

Every gas figure for this repository is in this section. `make gas` measures them: one settlement
of USDC of each kind on a local Anvil chain running the vendored USDC code, under each hardfork in
`GAS_HARDFORKS` (Paris, Prague, Osaka and Amsterdam by default), and prints the tables below. Every
recipient already holds USDC, and one settlement of each kind is made before any is measured.
Calldata cost moves by a few tens of gas with the bytes of the salt and the signature. Nothing has
been measured on a public network.

Measured on 2026-12-03 with Anvil 1.10.1, on the build recorded in
[`deployments/erc3009-forwarder-split.json`](deployments/erc3009-forwarder-split.json). Paris,
Prague and Osaka give identical figures, so the first column holds for every fork Ethereum has run
since the Merge. Amsterdam is the execution half of Glamsterdam, as Foundry 1.10.1 implements it.

| Settlement | Paris to Osaka | Amsterdam |
|---|---|---|
| Plain `exact`: `transferWithAuthorization` to the merchant | 85,421 | 183,241 |
| `split`, `eip3009`, named fee recipient | 118,247 | 223,867 |
| `split`, `eip3009`, fee paid to the submitter | 118,019 | 223,639 |
| `split`, `eip3009`, zero fee | 107,304 | 205,724 |
| `split`, `eip3009-bytes`, named fee recipient (EOA payer) | 118,786 | 224,406 |

A `split` settlement with a fee costs 32,826 gas more than a plain `exact` one up to Osaka, and
40,626 more under Amsterdam.

### Where the difference goes

`make gas` traces the first two rows and attributes each opcode's own gas to a category. Up to
Osaka:

| Category | `exact` | `split` | Difference | What the difference is |
|---|---|---|---|---|
| Intrinsic (21,000 and calldata) | 23,524 | 24,400 | 876 | Three more words of calldata |
| SSTORE | 25,800 | 51,900 | 26,100 | The forwarder's balance from zero to the total (20,000) and down twice more (200); the fee recipient's balance (2,900); the guard flag set and reset (3,000) |
| SLOAD | 15,400 | 23,800 | 8,400 | First reads of the forwarder's balance, the fee recipient's balance and the guard flag (3 × 2,100), USDC's checks in two more calls, and the `authorizationState` check read again by the collection (300) |
| LOG | 3,256 | 9,667 | 6,411 | Two more `Transfer` events (2 × 1,756) and `Settled` (2,899) |
| Calls | 5,800 | 6,500 | 700 | Two more calls into USDC and the `authorizationState` check, all warm |
| Account access | 5,200 | 7,900 | 2,700 | The forwarder's first touch of USDC, cold |
| KECCAK256 | 798 | 1,836 | 1,038 | The EIP-712 commitment and the balance and authorization slots of more accounts |
| Other opcodes | 5,643 | 14,944 | 9,301 | `settle`'s own code, the `authorizationState` check, and USDC running two more transfers |
| Refunds and credits | 0 | −22,700 | −22,700 | The forwarder's balance back to zero (19,900); the guard flag back to its resting value (2,800) |
| **Total** | **85,421** | **118,247** | **32,826** | |

Most of the difference is the two more token transfers and their events. The forwarder's balance
going from zero to the total and back nets about 300, the guard about 2,300 and the
`authorizationState` check about 2,000.

Amsterdam changes these costs:

| Operation | Up to Osaka | Amsterdam |
|---|---|---|
| Creating a storage slot (zero to non-zero) | 20,000 | 108,020 |
| Changing a non-zero slot | 2,900 | 10,100 |
| Refund for restoring a non-zero slot's original value | 2,800 | 10,000 |
| A slot created and cleared in the same transaction | 19,900 refunded at the end | 97,820 credited back when it is cleared, and 10,000 refunded at the end |
| Cold account access | 2,600 | 3,000 |
| Intrinsic transaction gas | 21,000 | 15,000 |

Most of a plain `exact` settlement's cost under Amsterdam is the slot ERC-3009 creates to mark the
authorization used, which `split` pays too. What `split` adds grows by 7,800, nearly all of it the
fee recipient's balance write (7,200) and the cold access to USDC (400 to 600). The forwarder's
balance and the guard cost about what they did, because their higher write costs come back as
higher credits and refunds. In the Amsterdam breakdown that `make gas` prints, the credit for the
forwarder's balance appears among the refunds and credits.

### Measured once

These were measured for a decision and are not repeated by `make gas`.

- **The EIP-712 commitment** adds 425 gas to every `eip3009` settlement over the earlier
  `abi.encode` commitment, under both schedules.
- **The `authorizationState` check** added 1,951 to 1,991 gas to each kind of settlement, under
  both schedules, against the same build without it. Its first touch of USDC is cold, but the
  collection would make that access anyway, so the check costs no cold access of its own.
- **The reentrancy guard** nets 2,334. A flag resting at zero cost about 11,100 for each
  settlement, because its refund and the forwarder's balance refund together exceed the refund
  limit.
- **The struct argument.** In a comparison on Solidity 0.8.30, the struct form of `settle` cost
  about 2,700 more than separate arguments under the legacy pipeline and about 425 more under IR,
  and the IR build of the struct form was cheaper and smaller than the legacy build of the flat
  one.
- **A forwarder that already holds the token** settles at exactly the same cost, under both
  schedules, so nothing is gained by leaving a balance in it.
- **The author's earlier designs** ([`RETROSPECTIVE.md`](RETROSPECTIVE.md#earlier-designs-by-this-proposals-author)),
  under Prague: Splits v2 behind `payTo` added about 52,000 gas to a settlement, and the merchant
  allowance to a shared settler about 32,000, or about 44,000 with the forward to a cold address.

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
