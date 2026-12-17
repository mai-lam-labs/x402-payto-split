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
  rules, and a payment it reports settled was settled by the forwarder, whoever submitted it. It
  gives the same answer however many times it is asked.

**Left open**

- Which forwarders exist, how each is built and deployed, and who may call it.
- Which forwarders a client trusts, a resource server names and a facilitator supports.
- Whom a facilitator serves, on what terms, for what fee, and whether it settles a given payment.
- What the intent salt means, and whether a resource server binds payments to requests with it.
- How a resource server keeps track of what it has delivered.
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

The cost is reach. A resource server can offer a `split` entry next to a plain `exact` one, and the
x402 SDK's client skips a scheme it has no implementation for and pays through `exact`. Not every
client does. thirdweb's SDK parses every entry of `accepts` against a scheme type of
[`"exact" | "upto"`](https://github.com/thirdweb-dev/js/blob/0619d8832264f711cd0fd1ebb2fc7fafdf6ff518/packages/thirdweb/src/x402/types.ts#L144-L147) and
[throws if any entry fails](https://github.com/thirdweb-dev/js/blob/0619d8832264f711cd0fd1ebb2fc7fafdf6ff518/packages/thirdweb/src/x402/schemas.ts#L172-L200), so a 402 that lists `split` cannot
be paid by its client at all, through `exact` either. Its display code skips such entries; its
payment code does not. The same happens to any scheme it has not listed, including x402's own
`batch-settlement` and `auth-capture`. Safety is unaffected, because a client that throws signs
nothing, but a merchant adding a `split` entry today turns those clients away. The x402 core
specification asks clients to skip an `accepts` entry whose `paymentFlow` they do not recognize,
and says nothing of an unsupported scheme.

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
`amount − feeAmount`. `intentSalt` is the resource server's reference for the purchase, set in
`extra.intentSalt` ([The intent salt](#the-intent-salt)). The scheme gives it no meaning, and every
`bytes32` is valid, zero included.

EIP-712 rather than a bespoke `abi.encode` hash, as an earlier draft had
([issue #1](https://github.com/mai-lam-labs/x402-payto-split/issues/1)): every EIP-712 library
computes the same value, which matters for implementations in other languages, and the chain and
forwarder binding becomes a named, typed domain. It does not change what a wallet shows today. The
payer signs the token's `ReceiveWithAuthorization`, in which the nonce is an opaque `bytes32`. A
wallet given the `Split` typed data could recompute the nonce and show the split, where a bespoke
encoding would need split-specific code. It adds a little gas to each settlement ([Gas](#gas)). The
forwarder does not implement ERC-5267 `eip712Domain()`: every field of the domain is already known
to the client, and the forwarder verifies no signature under it.

## Settled payments and the intent salt

[Issue #4](https://github.com/mai-lam-labs/x402-payto-split/issues/4) changed what settlement
reports and gave every payment a reference. The reasoning is here; the rules are in
[`scheme_split_evm.md`](scheme_split_evm.md#settled-payments).

### Settlement reports what happened

`exact` requires a consumed authorization to produce a settlement failure. That is the safe answer
when a used nonce cannot be traced to a payment, but it reports failure for a payment that went
exactly where the payer signed: one that someone else submitted first, or one the facilitator
itself settled before its reply to the resource server was lost. The payer is then charged and not
served, and a client that signs again pays twice.

`split` can trace a used nonce. The nonce is the EIP-712 hash of the whole `Split`, and a forwarder
refuses an authorization the token reports as used (invariant 7), so it emits at most one `Settled`
log for a nonce. A used nonce with that log shows the payment was made, whoever submitted it, and a
used nonce without one shows it was not, because ERC-3009 nonces are shared with
`cancelAuthorization` and every other authorization function of the token. So a payment is settled
when that log exists, and `/settle` reports it the same way every time it is asked:

- the facilitator looks for the log only when the nonce is used at settlement, before broadcasting
  or after its own transaction reverts. An unused nonce means no log exists;
- `SettleResponse` keeps the core shape. `transaction` is the transaction that emitted the log, and
  with the nonce, which the resource server already holds, it identifies the log. Its receipt gives
  the block and log index to anyone who wants them;
- `/verify` stays strict, so a payment that has settled is not verified again;
- the facilitator no longer requires the token's `AuthorizationUsed` event: with invariant 7 the
  `Settled` log already means the payment was collected.

The reference facilitator takes a `settledLogs` reader for the lookup. The token accepts an
authorization only inside its validity window, so the log's block has a timestamp after
`validAfter` and before `validBefore`. Clients sign `validAfter` as zero, so the facilitator bounds
the window itself: it refuses a `validBefore` more than `maxValiditySeconds` away (20 minutes by
default), and searches from that long before `validBefore`. `splitSettledLogReader(publicClient,
{ blockTime })` turns that span of time into blocks. `blockTime` is the chain's shortest average
time between blocks, which only the facilitator can know; too long a value can miss a log, too
short a value searches more blocks. Once the window has closed, the reader reads the timestamp of
the block where its range starts and ends the range where the window's last block can be, so a
late request searches the same span as an early one. It asks for logs in pages of
`maxBlockRange` blocks, newest first, to stay inside RPC providers' limits, and reads the latest
block uncached: an older one would miss a settlement made since. The default is 10 blocks,
because some free RPC plans allow no more and a wider request is refused, which is reported as
`invalid_split_evm_settlement_unknown`. A facilitator whose RPC allows more should raise it, above
all on a chain with fast blocks: a low value costs only more requests. If an RPC
endpoint answers the log query from a node that is behind the one that reported the nonce used, a
payment settled moments ago can be reported as `invalid_split_evm_authorization_used`; asking again
once that node has caught up finds it.

A used nonce is looked up whatever else the payment now fails at settlement, so a request made
after the window has closed, or after the facilitator has changed its fee policy, still gets the
settled response. If the lookup fails, or the nonce cannot be read after the facilitator's own
transaction reverts, it reports `invalid_split_evm_settlement_unknown` rather than a definite
failure.

### Both payment flows

`split` says what `exact` says: it uses the `authorization` flow (verify → resource → settle) by
default, and MAY use `upfront` (settle → resource → respond). The facilitator behaves the same in
both and never reads `extra.paymentFlow`; the split server declares both flows, as `exact`'s does,
and a route chooses one. In `authorization`, the strict `/verify` turns a payment away once it has
settled. In `upfront` there is no `/verify`, so a payment presented again is reported as settled,
and whether it buys anything again is the merchant's, as below.

### Delivery belongs to the resource server

Reporting a settled payment as settled to every request means settlement no longer stops one
payment being served twice. That was never the facilitator's to know. It cannot tell a resource
server's retry from a second customer presenting the same payload, in the default flow it is
asked only after the resource has run, and a merchant using two facilitators would have two
memories. The resource
server sees each request before the resource runs, so it keeps track of delivery: it claims the
payment's nonce, or its salt, atomically across every process that accepts payments for its
`payTo`, and decides what a later presentation gets. The specification asks for the claim (SHOULD)
and leaves the rest to the merchant.

Once a settlement is broadcast, the whole payment can be rebuilt from the transaction and the 402.
A resource server that returns a result again for a re-presented payment needs something that is
not on chain, and x402's
[`payment-identifier`](https://github.com/x402-foundation/x402/blob/4ca731b487f9b78888baddbaf6a0fa949021ba74/specs/extensions/payment_identifier.md)
extension already carries it: an `id` the client generates, reuses on retries, and sends with the
payment, outside the signature and so outside the settlement calldata.

### The intent salt

Without a reference, a payment is a bearer instrument: until it settles, it pays for any request it
is presented with, at any resource server that accepts its terms. `exact` names this for payments
the client submits itself and requires those to be bound to the request; its EVM methods sign a
random nonce that refers to nothing.

`extra.intentSalt` is the resource server's reference for the purchase. It is required, and the
client signs with it as given. The salt and the nonce answer to different parties: the salt is an
agreement between the client and the merchant about what the payment is for, and the nonce, the
hash of the settlement terms and the salt, is an agreement between the merchant and the facilitator
about what is settled. The facilitator never interprets the salt, so the scheme imposes no
structure on it: an order ID, a quote, a MAC over the request, or a random value are all valid.

- **The salt is not in the payload.** The client echoes it in `accepted.extra.intentSalt`, and the
  facilitator builds the commitment from the resource server's requirement, so a payment signed
  over any other salt fails as a nonce mismatch. `authorization` has exactly `exact`'s fields: the
  requirement fixes what is bought, and the payer fixes who pays and when.
- **Fresh for each purchase.** Two payments that agree in the salt and every other input have one
  nonce, and only one can settle. A salt derived only from the method and URL would give every
  purchase through a `POST` endpoint the same salt, so the reference default is random.
- **Binding is the resource server's check.** It compares the echoed salt with the one it issued
  for the request. A client with its own record of the purchase, such as an order it placed, can
  check the salt before signing, which catches a 402 altered in transit.
- **The `payment-identifier` `id` can be committed.** A client that sends the same `id` with its
  first request, in an IETF `Idempotency-Key` header, lets the resource server set the salt to a
  hash of the `id`, the method and the resource. The same `id` then gives the same salt, the salt
  is checkable without state, and a payment rebuilt from the chain without its `id` does not match.
  The salt must not be the `id` itself, because the salt becomes public. A hash of a guessable `id`
  can be guessed, so the `id` is the client's to make unguessable, as the extension's
  recommendation of a UUID v4 reflects. The request body is not in the salt: reusing a key with a
  different body is the client's error, which the extension's fingerprint answers with 409.
- **A used nonce means this purchase.** The nonce commits to the salt, so when the salt was issued
  for one purchase, nobody but the payer can use the nonce except by settling this payment: the
  only other ways are the payer cancelling the authorization or spending the same nonce on another
  authorization of its own. `invalid_split_evm_authorization_used` from `/verify` is therefore a
  fast answer, one `authorizationState` read, to whether this purchase went through, and a client
  that presents the pre-image of a bound salt, such as its `payment-identifier` `id`, shows that the
  purchase is its own. `/settle` is the slow answer: it finds the `Settled` log, which tells
  settlement from cancellation and names the transaction. `exact` cannot offer the fast answer,
  because its random nonce refers to no purchase: a used nonce says the authorization paid for
  something at that `payTo`, not what.
- **A named fee recipient can mean two payments for one purchase.** If the resource server issues a
  second requirement for the same purchase with another fee recipient and the same salt, the client
  signs a second payment and both can settle. The merchant reconciles them by the salt. A forwarder
  that recorded each (payer, `payTo`, salt) could allow one payment per purchase, at the cost of a
  storage write per payment. It is not part of the scheme.

The reference resource server issues a random salt for each 402 from its
`enrichPaymentRequiredResponse` hook, and when a payment arrives it adopts the salt the payment
echoes for the same requirement, so by default payments are not bound to requests. An optional
`intentSalt` function overrides both, for a server that derives the salt and checks it. The SDK
carries nothing merchant-specific: the end-to-end suite's resource server is the one that derives
the salt from `Idempotency-Key`, checks it, claims the salt and keeps the result.

Adopting the echo needs the payment in that hook, and the x402 core's HTTP server built the
requirements for a paid request without passing the payment it had already decoded, although
`createPaymentRequiredResponse` takes it and passes it to scheme hooks, and the same file's other
calls pass it. The fork passes it (`paymentPayload ?? undefined`) with a test. Cardano's issuer in
the same SDK works around the omission by decoding the payment from the HTTP transport context.

### Solana reached the same answers

`exact`'s Solana binding arrives at the same semantics from the other side. There the client signs
the whole transaction, so what `split` has to build on EVM comes with the transaction:

| | `exact` on Solana | `split` on EVM |
|---|---|---|
| The merchant's reference, signed by the client | [`extra.memo`](https://github.com/x402-foundation/x402/blob/4ca731b487f9b78888baddbaf6a0fa949021ba74/specs/schemes/exact/scheme_exact_svm.md?plain=1#L77), a "seller-defined" string the client "MUST use … instead of a random nonce", for "payment references (e.g., invoice IDs)" | `extra.intentSalt`, committed in the nonce |
| Every leg bound by the client's signature, atomically | [`extra.splits`](https://github.com/x402-foundation/x402/blob/4ca731b487f9b78888baddbaf6a0fa949021ba74/specs/schemes/exact/scheme_exact_svm.md?plain=1#L473): one `TransferChecked` per leg in the signed transaction | the forwarder, and the split committed in the nonce |
| A client that ignores the split fails closed | the fee payer must co-sign and refuses a transaction whose legs don't match | a scheme of its own: an `exact` client signs nothing for it |
| The same payment settled again | Solana deduplicates the transaction, so ["the facilitator could return `success` to each caller"](https://github.com/x402-foundation/x402/blob/4ca731b487f9b78888baddbaf6a0fa949021ba74/specs/schemes/exact/scheme_exact_svm.md?plain=1#L632-L646) | `/settle` finds the `Settled` log and reports it to every request |
| Duplicate delivery | merchants or facilitators "SHOULD maintain a short-term, in-memory cache" of settlements in flight | the resource server SHOULD claim the payment |

The Solana binding describes repeated success as a race a malicious client can exploit, and
answers it with the cache; `split` takes repeated success as the rule and puts the same check with
the resource server. Both leave `exact`'s scheme-wide replay rule, that a consumed primitive must
fail, behind for the network where the payment can be identified.

Where they differ:

- **Shape.** `extra.splits` is an array of up to eight entries; `split` carries one fee as
  `extra.feeRecipient` and `extra.feeAmount`, which is one entry.
- **A zero fee.** A split leg must be positive; a zero fee is a split with no entry.
- **Whoever submits.** On Solana only the fee payer can submit, so a fee to the submitter is a leg
  to `extra.feePayer`, which `exact` lists as "fee-payer cost recovery".
- **The ceiling.** A split leg settles for exactly its amount; `split`'s fee is at most the
  committed amount (invariant 4). The reference forwarder pays it exactly.

A Solana binding of `split` would be `exact`'s transaction with one split leg, the intent salt as
the Memo, and the zero fee recipient meaning the fee payer. It is not part of this proposal.

## The specification and the reference forwarder

The specification describes a forwarder only by the behaviour of `settle`: seven invariants, stated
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
    bytes32 indexed nonce,
    address indexed payTo,
    address indexed feeRecipient,
    address asset,
    address from,
    uint256 amount,
    uint256 feeAmount
);
```

In `Settled`, `feeRecipient` is the address the fee was paid to and `feeAmount` the fee paid. The
nonce is indexed so that a settlement can be found by its commitment alone; the commitment already
binds the asset, the chain and the forwarder, so the asset is not indexed. The reference forwarder
emits the event before it collects and pays, so that no event follows an external call. A
settlement that fails reverts, and the event with it.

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
tokens do not: they emit `AuthorizationAlreadyUsed` and return without moving anything. Without the
check the forwarder would then pay out of its own balance and emit `Settled` for a payment it did
not collect, and anyone holding a settled authorization still inside its validity window could
repeat the call to sweep a balance left at the forwarder, to the addresses that payment names. With
the check, a repeated or canceled authorization reverts whatever the token does, a balance at the
forwarder is neither needed nor moved by a settlement, and `Settled` always means the payer was
charged. The specification makes the check invariant 7, which is what lets a `Settled` log stand
for exactly one payment ([Settled payments](#settled-payments-and-the-intent-salt)). An answer that
does not decode as a boolean reverts the settlement. The check costs about 2,000 gas ([Gas](#gas)),
and the forwarder has no withdrawal function, so a balance sent to it by mistake stays there with
every token.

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

Measured on 2026-12-07 with Anvil 1.10.1, on the build recorded in
[`deployments/erc3009-forwarder-split.json`](deployments/erc3009-forwarder-split.json). Paris,
Prague and Osaka give identical figures, so the first column holds for every fork Ethereum has run
since the Merge. Amsterdam is the execution half of Glamsterdam, as Foundry 1.10.1 implements it.

| Settlement | Paris to Osaka | Amsterdam |
|---|---|---|
| Plain `exact`: `transferWithAuthorization` to the merchant | 85,421 | 183,241 |
| `split`, `eip3009`, named fee recipient | 118,267 | 223,887 |
| `split`, `eip3009`, fee paid to the submitter | 118,007 | 223,627 |
| `split`, `eip3009`, zero fee | 107,284 | 205,704 |
| `split`, `eip3009-bytes`, named fee recipient (EOA payer) | 118,786 | 224,406 |

A `split` settlement with a fee costs 32,846 gas more than a plain `exact` one up to Osaka, and
40,646 more under Amsterdam.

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
| Other opcodes | 5,643 | 14,964 | 9,321 | `settle`'s own code, the `authorizationState` check, and USDC running two more transfers |
| Refunds and credits | 0 | −22,700 | −22,700 | The forwarder's balance back to zero (19,900); the guard flag back to its resting value (2,800) |
| **Total** | **85,421** | **118,267** | **32,846** | |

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
- **`Settled` indexing the nonce** instead of the asset moved the figures by between −20 and +20
  gas a settlement, from the reordered emit; the event costs the same.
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

Paying whoever submits makes the fee open to whoever settles first. The payer and the merchant are
unaffected by who that is: the payment goes where the payer signed, and a facilitator that finds
someone else settled first reports the payment as settled by that transaction
([Settled payments](#settled-payments-and-the-intent-salt)). A facilitator that wants the fee for
itself names an address. The fee is paid to the immediate caller of `settle`: a facilitator that
submits through another contract has the fee paid to that contract.

## Further security notes

These add to the security considerations of the EVM binding.

- **Chains without the forwarder.** An authorization signed for a chain where the forwarder is not
  deployed cannot be executed. Where the chain carries the deterministic deployment proxy, anyone
  can deploy the reference implementation there later, and the authorization then becomes
  executable until it expires, again only as the committed split. This is why a facilitator must
  check the forwarder's code before it advertises a network.
- **Cancellation.** `cancelAuthorization` can consume the nonce before settlement. The payment then
  fails as a used authorization with no `Settled` log, and nothing moves.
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
