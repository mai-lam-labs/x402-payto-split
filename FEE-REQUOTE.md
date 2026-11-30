# Fee requote for `split`

Status: **proposal.** It is not part of [`scheme_split.md`](scheme_split.md) or
[`scheme_split_evm.md`](scheme_split_evm.md), and nothing in this repository implements it. It
would be an optional addition to the EVM binding.

## Problem

A resource server names the fee when it issues the `402`, before it knows who will pay. For the
`eip3009-bytes` asset transfer method, what a settlement costs depends on the payer's wallet, and
the facilitator learns that only when it simulates the payment at `/verify`. A schedule can allow for
this with a fixed margin, and for most payments that is enough.

When it is not enough, the facilitator declines with `invalid_split_evm_fee_not_accepted`. The
resource server then answers `402` with the same fee as before, so that payer can never succeed.

## Proposal

Three rules, all optional. A facilitator or a resource server that does not follow them behaves
as the binding already describes.

1. **The facilitator says what it would accept.** A facilitator that declines a payment with
   `invalid_split_evm_fee_not_accepted` at `/verify` MAY include `extra.feeAmount` in its
   response: the fee, as a uint256 decimal string in base units of the asset, that it would accept
   for this payer, asset and asset transfer method. It is a statement about now, not a commitment.
2. **The resource server may quote it.** In the `402` that follows, the resource server MAY issue
   a requirement with that fee: `extra.feeAmount` is the requoted fee, and `amount` is raised by
   the same difference, so the merchant's amount is unchanged. It MAY decline to requote, and MAY
   refuse a requote above a limit of its own.
3. **The resource server accepts a larger fee.** A resource server MAY accept a payment whose
   `accepted` requirement differs from the requirement it would itself issue only in
   `extra.feeAmount` and `amount`, provided that:

   - `accepted.amount − accepted.extra.feeAmount` equals the merchant's amount of its own
     requirement; and
   - `accepted.extra.feeAmount` is not less than the fee of its own requirement.

   It then verifies and settles with the `accepted` requirement, not its own.

Nothing changes for the client. It signs the requirement in the `402` it is given, as it always
does. It sees the higher total, and it MAY refuse.

## Example

The merchant's price is 5,000,000. The facilitator's schedule suggests 25,000 for `eip3009-bytes`.

1. The resource server issues `amount: "5025000"`, `extra.feeAmount: "25000"`. A contract wallet
   pays.
2. The facilitator simulates the settlement, finds this wallet's signature costly to validate, and
   declines:

   ```json
   {
     "isValid": false,
     "invalidReason": "invalid_split_evm_fee_not_accepted",
     "payer": "0x1271127112711271127112711271127112711271",
     "extra": { "feeAmount": "60000" }
   }
   ```

3. The resource server answers `402` with `amount: "5060000"`, `extra.feeAmount: "60000"`. Every
   other field is as before.
4. The wallet signs that requirement and pays again.
5. The resource server builds its own requirement for the request, which still has a fee of
   25,000. The payment's `accepted` differs from it only by a larger fee, and the merchant's
   amount is 5,000,000 in both, so it accepts the payment and passes `accepted` to the
   facilitator.
6. The facilitator verifies and settles. The merchant receives 5,000,000.

## Why it needs no state

Rule 3 is a comparison between two requirements: the one the client echoes and the one the
resource server builds for the request anyway. The resource server does not have to remember that
it requoted, or for whom.

## Why it is safe

- **The merchant** receives exactly its price. That is what rule 3 pins.
- **The client** signs a total it can see. A requote can only ask; it cannot take.
- **The facilitator** still decides at `/verify` and at settlement. A requoted payment can be
  declined again.
- **The lower bound in rule 3** stops a payment that the facilitator's schedule already says is
  too low from being sent on at all. It is a courtesy, not a protection: the facilitator would
  decline it.
- **A client that raises the fee by itself** pays more of its own money to the fee recipient the
  resource server named. Nobody else is affected.

## What it needs from the x402 core

These are observations about the TypeScript SDK at the commit this repository builds on.

- **`VerifyResponse.extra` exists.** The core specification describes it as scheme-specific
  additional data, so rule 1 needs nothing new.
- **Matching compares `amount` exactly.** A scheme can exempt keys of `extra` from the comparison
  of the echoed requirement, but not `amount`, and in `split` the total moves with the fee. Rule 3
  needs a way for a scheme to supply its own comparison.
- **The resource server passes its own requirement to the facilitator.** With a requoted fee the
  commitment is over the client's echoed values, so the facilitator must be given `accepted` once
  the resource server has accepted it.

## Alternatives

- **A larger fixed margin for `eip3009-bytes`.** This is what the scheme does today and it stays the
  default. Every payer with a cheap wallet pays for the expensive ones, and some wallets will
  still exceed any margin.
- **The resource server remembers the quote for a payer.** It works with the core as it is, at
  the cost of state on every resource server.
- **Make `amount` the merchant's price, with the fee on top.** The fee would then be a key of
  `extra` that a scheme can already exempt from matching. But `amount` is what the client pays
  everywhere else in x402.
- **An asset transfer method for each kind of wallet,** each with its own schedule. It needs every
  wallet kind to be named in advance.

## Open questions

- Should a requote be offered when the facilitator declines at settlement? By then the resource
  may have been served, so this proposal covers `/verify` only.
- Should the resource server be allowed to change the requoted figure before it relays it, other
  than refusing it?
- How many times should a client follow a requote for one request? Once seems enough.
