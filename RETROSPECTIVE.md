# Fee splitting on EVM in x402: a retrospective

This document reviews the ways of paying a second party out of an x402 payment on EVM that have
been proposed or built, the concerns reviewers raised against each, and how the `split` scheme in
[`scheme_split.md`](scheme_split.md) and [`scheme_split_evm.md`](scheme_split_evm.md) answers
them. It was written on 2026-11-29 from the public
threads in [x402-foundation/x402](https://github.com/x402-foundation/x402) and from the designs
this repository went through first.

In short:

- Every earlier EVM approach either leaves the client's signature alone and puts trust or
  machinery on the merchant's side, or changes what the client signs while still calling the
  payment `exact`.
- The first kind was turned down for letting a facilitator move funds, or needs an account, a key
  or a deployment for each merchant. The second kind is misread by existing clients.
- `split` changes what the client signs and says so in the scheme identifier. It is the mechanism
  of PR #2886 with that one change and a single shared contract.

## The constraint

Under `exact` on EVM, a stock client signs an ERC-3009 `TransferWithAuthorization` of `amount` to
`payTo`. Anyone holding that signature can submit it, and the whole amount arrives at `payTo`.
Whatever pays a second party therefore has to be one of four things:

1. **Something at `payTo`** that pays out by a rule: a contract, or a key someone else holds.
2. **A permission over the merchant's funds**, given once or signed for each payment.
3. **Nothing on chain**: an account with the facilitator and a bill.
4. **A different signature from the client**, which commits to the split.

The first three work with clients as they are. Only the fourth makes the split something the
payer signed.

## What has been proposed

| Proposal | Kind | What the client signs | Who can redirect or withhold funds | Status |
|---|---|---|---|---|
| Account or prepaid credits with a facilitator ([#937 comment](https://github.com/x402-foundation/x402/issues/937#issuecomment-3756688899)) | 3 | Stock `exact` | Nobody on chain; the merchant trusts the facilitator's billing | In use by hosted facilitators |
| x402-exec settlement router ([#584](https://github.com/x402-foundation/x402/issues/584)) | 4 | `TransferWithAuthorization` to a router, with the nonce a commitment to the recipient, fee, hook and hook data | By design nobody; the router follows the commitment, and holds accrued fees until they are claimed | Closed 2026-06-10 with no maintainer discussion |
| `exact-split` ([#937](https://github.com/x402-foundation/x402/issues/937)) | 4, as a scheme | `TransferWithAuthorization` to a splitter contract that has the fee and the facilitator's wallet fixed in it, with the nonce `keccak256(seller, salt)` | Nobody, for a payment settled through the splitter | Open since 2026-01-09; a maintainer asked for an extension instead |
| `split` with facilitator distribution ([#1153](https://github.com/x402-foundation/x402/pull/1153)) | 1 | The same authorization as `exact` | The facilitator, which distributes the payment by its own means | Closed 2026-02-23 as against the trust-minimizing principle |
| `auth-capture` `charge` ([#1425](https://github.com/x402-foundation/x402/pull/1425)) | 4, as a scheme | An authorization to an escrow, bound to an operator, with the fee as bounds in basis points | The named operator, within the signed bounds | Merged 2026-05-13 |
| `extra.splits` in `exact` ([#3221](https://github.com/x402-foundation/x402/pull/3221), [#3968](https://github.com/x402-foundation/x402/pull/3968)) | 4, under `exact` | On Solana, a transaction with one transfer for each leg, co-signed by the fee payer | Nobody | Merged for Solana; no EVM encoding |
| `eip3009-forwarder-split` ([#2886](https://github.com/x402-foundation/x402/pull/2886)) | 4, under `exact` | `ReceiveWithAuthorization` to a forwarder, with the nonce a commitment to the split | Nobody | Open; its author will close it in favour of `split` |
| Splits v2 behind `payTo` (this proposal's author, archived) | 1 | Stock `exact` | Nobody; the split contract's terms are fixed in its address | Dropped |
| Merchant allowance to a shared settler (this proposal's author, archived) | 2 | Stock `exact` | Nobody beyond terms the merchant signs for each payment | Set aside |
| Receipt wallet held by the facilitator (this proposal's author, in development and unreleased) | 1 | Stock `exact` | The facilitator, which holds the key to `payTo` | Interim measure |
| **`split`** (this proposal) | 4, as a scheme | `ReceiveWithAuthorization` to one shared forwarder, with the nonce a commitment to the split | Nobody | Proposed |

[#1016](https://github.com/x402-foundation/x402/issues/1016) (facilitator fee disclosure) is not in
the table because it moves no funds. It defines how a fee is quoted and reported, and is
complementary to any of the rows. The fee schedule `split` publishes in `/supported` takes its
field names from it.

## Concerns raised, and where `split` stands on each

### "This should be an extension, not a scheme"

Raised by a maintainer on [#937](https://github.com/x402-foundation/x402/issues/937#issuecomment-3727855982):
with a scheme for each combination there would be `exact-split`, `upto-split` and so on.

- **An extension cannot change what a client signs.** The proposer of #937 reached this in the
  same thread, and an operator reported it from production: "an extension doesn't change what a
  stock client signs, so a stock client signs `accepts[0]` and the other legs go unpaid".
- **On EVM, committing to the split means changing the signature's `to` and `nonce`.** That is a
  change to how funds move, which is what a scheme is for.
- **Calling the changed signature `exact` is what breaks existing clients.** All three SDK clients
  treat an `exact` requirement on EVM with an unknown `assetTransferMethod` as plain `eip3009`.
  With `payTo` set to the forwarder, the payment is stranded there. This repository reproduces it
  with the unmodified TypeScript SDK (`make repro-stranding`), and the author of #2886 confirmed
  the client behaviour against the x402 1.2.0 client.
- **The concern is not fully answered.** `split` is `exact` with a fee leg. A fee leg for `upto`
  would be separate work, and this proposal does not attempt it.

### "Solana already does this inside `exact`"

`scheme_exact.md` now has a network-agnostic `extra.splits` extension, and says other networks may
specify their own encoding. An EVM encoding under `exact`, with `payTo` kept as the merchant, is
the strongest alternative to a separate scheme, and
[one operator asked for it](https://github.com/x402-foundation/x402/issues/937#issuecomment-5951657718).

- **On Solana an unaware client fails safely.** It builds a transaction without the split legs, and
  the fee payer refuses to co-sign it.
- **On EVM an unaware client produces a complete payment.** It signs a plain transfer of the total
  to `payTo`. A facilitator that implemented the extension would reject it, so that client could
  not pay at all. Anyone else holding the signature could still land it, which pays the merchant
  the total and the fee recipient nothing. No funds are stranded, but the split the server asked
  for does not happen.
- **Nothing rejects it today.** The overview says networks without the extension "MUST reject
  requirements that carry a non-empty `splits` array". At the commit this repository builds on
  (`07c4caf`), the EVM `exact` client and facilitator in the TypeScript, Go and Python SDKs do not
  read `extra.splits`.
- **`split` keeps the extension's amount rules.** The fee is an absolute amount in the same asset,
  `payTo` receives the remainder, and the remainder must be positive. It differs in field names
  (`extra.feeRecipient` and `extra.feeAmount`) and in allowing one leg only.

### "The facilitator must not be able to move funds"

Raised by a maintainer when closing [#1153](https://github.com/x402-foundation/x402/pull/1153#issuecomment-3942145282),
citing the principle that schemes "must not allow for the facilitator or resource server to move
funds, other than in accordance with client intentions".

- **In `split` the client's signature is the whole instruction.** The nonce commits to the token,
  both recipients, both amounts, the validity window, the chain and the forwarder.
- **A facilitator decides only whether to submit.** It cannot take more from the payer or pay
  the merchant less than the payer signed for. With the reference forwarder anyone else can
  submit the same settlement, with the same result. The one exception is the payer's own choice:
  a payer who commits to the zero address as fee recipient pays the fee to whoever submits.
- **The scheme does not require open settlement.** A forwarder may restrict who can call it, for
  example to one facilitator. It still may not redirect the payment.
- **The forwarder may not let any party change that result.** The reference implementation has no
  owner, no configuration, no withdrawal path and no stored state about any payment, and pays
  out all it receives.
- **The name is reused on purpose.** #1153 was also called `split`, and was closed because its
  facilitator distributed the funds. This scheme serves the same need without that trust, so it
  takes the name.
- **The receipt-wallet approach does not meet this principle,** which is why it is an interim
  measure and not a proposal.

### "Fees are between the merchant and the facilitator"

Raised on [#937](https://github.com/x402-foundation/x402/issues/937#issuecomment-3756688899): the
client should not be involved, and a merchant can pay its facilitator in a separate x402 payment
or from prepaid credits.

- **That requires an account with each facilitator.** A merchant cannot switch facilitator from one
  payment to the next, and a facilitator cannot serve a merchant it has never heard of.
- **The client's involvement is one signature of the kind it already makes.** It sees one total.
  The fee is shown to it, which the fee-disclosure discussion in #1016 treats as desirable.
- **The two models can coexist.** `feeAmount` may be zero, so a facilitator paid through an account
  can settle `split` payments without an on-chain fee.
- **A fee paid to whoever submits names no facilitator at all.** With a zero fee recipient the same
  requirement can be settled, and the fee collected, by any facilitator or by the merchant.

### "The merchant should not have to change its integration"

A goal stated on #937: the merchant returns its own address and the price it wants.

- **`payTo` is the merchant's own address.** The earlier forwarder designs set it to a contract.
- **The fee recipient and a suggested fee come from the facilitator's `/supported` entry,** and
  the resource server scheme reads them. The route's price is what the merchant receives, and the
  fee is added to it. The merchant queries neither the facilitator nor the chain for each payment.
- **The forwarder is named by the facilitator** and copied into the requirement. A client signs
  only to a forwarder it already trusts, so a merchant cannot introduce one.

### "How is the fee set, and can it vary?"

Open questions 2 and 3 of #937, and the subject of #1016.

- **The fee is an absolute amount fixed for each payment.** It is not a share, so it can track a
  cost that does not depend on the payment's size.
- **A facilitator suggests the figure in `/supported`.** For each token and asset transfer method it
  publishes a schedule of `flatFee`, `bps`, `minFee` and `maxFee`, the field names of #1016. The
  server computes the fee from it. The schedule is a suggestion: the facilitator still decides at
  verification and at settlement.
- **A quote for one particular payment is outside the scheme.** The author of #2886 drew the same
  line in [their reply](https://github.com/x402-foundation/x402/pull/2886#issuecomment-7244861040):
  a fixed rule in `/supported` works on Polygon, and a quote endpoint such as #1016 fits chains
  with volatile gas.
- **The committed fee is a ceiling.** The merchant's amount is a floor, and a forwarder may pass
  part of the fee to the merchant. The reference forwarder pays the committed fee in full, so
  with it the ceiling is what is charged. [`DESIGN.md`](DESIGN.md) sets out the constraints a
  figure has to work within.

### "More than two recipients"

Open question 4 of #937, the purpose of #1153, and a need
[reported from production](https://github.com/x402-foundation/x402/issues/937#issuecomment-5951657718)
for author, platform and co-author legs.

- **`split` has one fee leg.** It covers a facilitator's fee or a marketplace's commission.
- **A general N-way division is out of scope** and would be a separate proposal. The Solana
  extension allows up to eight legs, and an EVM equivalent would need its own commitment encoding.

### "An on-chain split costs more than a small payment"

Raised in the same production report: at sub-cent amounts a split for each payment costs more in
gas than the payment, and batching facilitators credit balances instead of transferring.

- **`split` is for payments settled individually on chain,** where the fee is what pays for that
  settlement. `batch-settlement` is the scheme for payments too small for that.
- **The forwarder adds two token transfers to the one a plain payment makes.** The extra gas is
  mostly theirs; [`DESIGN.md`](DESIGN.md#gas) has the measurements.

### "A transfer-type signature can be landed without the split"

Raised by the first reviewer of [#2886](https://github.com/x402-foundation/x402/pull/2886#pullrequestreview-4860035599).

- **The forwarder accepts only `ReceiveWithAuthorization`,** which the token lets only the payee
  execute.
- **That rule binds clients that follow the specification.** It took the scheme identifier to keep
  clients that do not know the mechanism from signing a transfer. This is the one point #2886's
  reviews did not reach, and the reason for this proposal.
- **The settlement router of #584 handles the same event differently:** it uses
  `TransferWithAuthorization` and has a recovery path for a transfer landed outside it. That
  requires the router to hold balances and settlement state, which `split` avoids.

### "The fee recipient can be left open"

[#3004](https://github.com/x402-foundation/x402/issues/3004) reports that a zero `feeRecipient` in
`auth-capture` lets the capture authorizer choose the recipient later, and is easy to
under-disclose.

- **`split` gives the zero address one defined meaning.** A zero fee recipient pays the fee to
  whoever submits the settlement. No party chooses a recipient afterwards.
- **The payer signs it knowingly.** The zero address is in the requirements and in the commitment.
  A client is told to show it as "whoever settles the payment" and may refuse such a requirement.
- **Every other value is an explicit address** that the settlement pays whoever submits it.

### Review points from #2886

Everything the two reviews of #2886 asked for is carried into `split`:

| Review point | In `split` |
|---|---|
| `intentSalt` has to travel on the wire | `payload.authorization.intentSalt` |
| `value` derived as the sum of the legs, so nothing is left over | `value` is the committed `amount`, and all of it is paid out (forwarder invariants 3 and 4) |
| Transfers revert as a whole | Forwarder invariant 4 |
| Fee-on-transfer and rebasing tokens scoped out | Stated with the invariants |
| The token in the commitment | Included |
| Verification matches `exact`: amount, asset, network, balance, unused nonce | Verification rules 1, 7 and 12 |
| The wire fee receiver has to match the one on chain | The fee recipient is a field of the `settle` argument covered by the commitment |
| Simulate before reporting a payment valid | Required (rule 14) |
| Token metadata from `extra` is untrusted | Stated under the requirements |
| Position against `auth-capture` | [`SPLIT-VS-AUTH-CAPTURE.md`](SPLIT-VS-AUTH-CAPTURE.md) |

## What `split` changes from #2886

| Area | #2886 revision 3 | `split` |
|---|---|---|
| Scheme | `exact` with `extra.assetTransferMethod: "eip3009-forwarder-split"` | `split` |
| `payTo` | The forwarder | The merchant |
| Split fields | `extra.forwarderSplit` with `forwarder`, `merchant`, `merchantValue`, `feeReceiver`, `feeValue`, `commitVersion` | `extra.feeRecipient`, `extra.feeAmount` and `extra.forwarder`; the merchant is `payTo` and receives `amount − feeAmount` |
| Forwarder address | `payTo` and `extra.forwarderSplit.forwarder` | `extra.forwarder`, required, copied from the facilitator's `/supported` entry; a client signs only to a forwarder it trusts |
| What a forwarder is | The contract of the proposal | Any contract that meets six invariants on the behaviour of `settle`; a reference implementation is provided |
| Forwarder deployment | One for each token and fee receiver, set in the constructor | One constructor-free contract for every token and fee recipient |
| Commitment | Does not include the token | The EIP-712 hash of a `Split` struct, which includes the token |
| `settle` arguments | Token and fee receiver are constructor immutables | Token and fee recipient are fields of the `Split` argument covered by the commitment |
| Commitment version | `commitVersion` on the wire, scoped to a deployment | The EIP-712 domain version, fixed by the scheme; the forwarder's address is the domain's `verifyingContract` and tells one forwarder's commitments from another's |
| `intentSalt` | Random; zero is rejected | An opaque `bytes32` chosen by the client; every value is valid |
| On-chain binding check | Read `token()`, `feeReceiver()` and `COMMIT_VERSION()` from the forwarder | Compare the forwarder's runtime code with the code the facilitator expects |
| Interface detection | None | ERC-165, with the identifier of the two `settle` overloads |
| Signature entry point | `v, r, s` | `v, r, s` and opaque `bytes`, selected by `extra.assetTransferMethod` |
| Event | `from` and `nonce` indexed | `asset`, `payTo` and `feeRecipient` indexed |
| Zero fee | Not addressed | `feeAmount` MAY be zero |
| Fee recipient | Fixed in the forwarder's constructor | An address, or the zero address for whoever submits the settlement |
| Fee acceptance | Not addressed | Facilitator policy, at verification and at settlement |
| Simulation | SHOULD | MUST |
| Facilitator advertisement | None | `/supported` entry for the scheme, carrying the forwarder, the fee recipient and, for each token and asset transfer method, a suggested fee schedule |
| Error codes | None | Namespaced `invalid_split_evm_*` |
| Deterministic deployment | Not specified | For the reference implementation: Arachnid factory, zero salt, exact metadata-free initcode |

The contract interface and the commitment use the wire names, `asset`, `payTo`, `amount`,
`feeRecipient` and `feeAmount`, where #2886 has `merchant`, `merchantValue`, `feeReceiver` and
`feeValue`, and commit to the total rather than the merchant's share. Revision 3 is the text at
commit [`f015d14`](https://github.com/cipherwebllc/x402/tree/f015d140edb1053afbeda5e14caf88685c7f4a8d)
of the PR author's branch.

## Earlier designs by this proposal's author

All three keep the stock client. The first two were built and measured before this repository
turned to #2886's mechanism; their gas is in [`DESIGN.md`](DESIGN.md#measured-once).

- **Splits v2 behind `payTo`.** `payTo` was a Splits push split at an address computed from its
  terms, and whoever called `distribute` received the reward. It needed nothing new on chain.
  It was dropped because the reward is a share of the payment, at most 6.5535%, never an amount,
  and every change of terms is a new address.
- **Merchant allowance to a shared settler.** The merchant gave one shared contract an allowance
  and signed terms for each payment. The contract landed the client's transfer and took the fee
  from the merchant, and could forward the rest to a cold address. It was set aside for #2886's
  mechanism, which needs no key on the merchant's server and no merchant signature for each
  payment.
- **A receipt wallet held by the facilitator.** `payTo` is a key the facilitator derives from the
  merchant's payout address. One transaction lands the client's transfer, pays the merchant and
  pays the fee. The merchant needs no account and stock clients work. The merchant trusts the
  facilitator with the key, and a transfer landed outside a settlement stays in the wallet, which
  only the facilitator can move. This is the trust that #1153 was closed for.

## Still open

- **Wire parity with `extra.splits`.** Whether the fee should be written as a one-entry `splits`
  array, to match the Solana field names.
- **A fee quote for one particular payment,** which stays with #1016.
- **Gas measurement** of the forwarder on a public network.
- **An independent audit** of the reference forwarder, and its final address.
