# `split` versus `auth-capture`

Status: working note. `split` is a proposed x402 scheme, specified in
[`scheme_split.md`](scheme_split.md) and [`scheme_split_evm.md`](scheme_split_evm.md). The
`auth-capture` facts below come from the x402 specifications at commit `07c4caf`, in
[`scheme_auth_capture.md`](forks/x402/specs/schemes/auth-capture/scheme_auth_capture.md) and
[`scheme_auth_capture_evm.md`](forks/x402/specs/schemes/auth-capture/scheme_auth_capture_evm.md).

## Summary

`auth-capture` can already pay a merchant and a fee recipient in one transaction, through its
`charge` operation. `split` proposes something narrower: the payer's one signature fixes both
amounts exactly, anyone may submit the settlement, and one contract with no per-payment state does
the work for every token, merchant and facilitator.

Use `auth-capture` when a payment needs a hold, a refund, a final amount below the authorized
maximum, Permit2, or a smart wallet that is not deployed yet. Use `split` when a merchant wants to
pay a known fee to whoever settles and needs nothing afterwards.

## How each one splits a payment

**`auth-capture` with `paymentFlow: "authorization"`**

1. The requirement names the merchant as `payTo`, the total as `amount`, a `feeRecipient`, fee
   bounds `minFeeBps` and `maxFeeBps`, and the address the facilitator will submit from.
2. The payer signs one `ReceiveWithAuthorization` to a canonical collector contract. The nonce
   commits to all of the above.
3. After the resource runs, the server adds the amount to charge, the fee, and a signature from its
   authorizer key.
4. The facilitator calls `charge` on the escrow. The fee goes to the fee recipient and the rest to
   the merchant.

**`split`**

1. The requirement names the merchant as `payTo`, the total as `amount`, the fee recipient and the
   fee amount. The merchant receives the total less the fee.
2. The payer signs one `ReceiveWithAuthorization` to the forwarder contract. The nonce commits to
   the token, both recipients, both amounts, the validity window, the chain and the forwarder.
3. Anyone calls `settle` on the forwarder with those values. The forwarder recomputes the nonce,
   pulls the total, and pays both recipients, or the whole transaction reverts.

Both are separate schemes, so a client that does not implement them skips the requirement instead
of signing something else.

## Differences

| | `auth-capture` charge | `split` |
|---|---|---|
| Who can settle | Only the submitter address named in the payer's signature | Anyone, with the reference forwarder; another forwarder may restrict its callers |
| Who receives the fee | The named fee recipient | The named fee recipient, or whoever submits the settlement when the payer commits to the zero address |
| How the fee is fixed | Bounds in basis points of the charged amount; exact only when the two bounds are equal, and then in steps of 1/10,000 of the amount | An exact amount; zero is allowed |
| What the merchant knows before the payer signs | The least it will receive | The least it will receive, which the reference forwarder pays exactly |
| What the payer authorizes | A maximum; the server may charge less | The exact total |
| Server's part at settlement | Signs every charge with an authorizer key, or delegates that to the facilitator with separate authentication | None |
| Tie to one facilitator | Yes, until the refund deadline passes | No |
| Contract state | The escrow records each payment so it can be refunded | None per payment |
| After settlement | Refund until `refundDeadline` | Nothing; the payment is final |
| Undeployed smart wallets (ERC-6492) | Required; the collector deploys the wallet | Not handled by the contract |
| Deployed smart wallets (ERC-1271) | Required | Only where the token has the `bytes` signature form, as USDC does |
| Tokens | ERC-3009 and Permit2 | ERC-3009 only |
| Status | Specification merged (v1.1), canonical addresses published, TypeScript and Go SDK code | Draft specification; reference contract, TypeScript SDK and end-to-end run in this repository; unaudited; provisional address only |

## The fee, for a facilitator that charges for gas

`auth-capture` fee terms are basis points that a facilitator advertises in `/supported` and a
server copies into its requirements. That suits a percentage commission. A fee that follows the gas
price is not a percentage of the payment, so the facilitator would have to advertise a range and
choose inside it at settlement. The specification allows this and says what it means: unequal
bounds "grant free choice up to `maxFeeBps`, since nothing onchain holds the facilitator to a
narrower value". The merchant then learns its share only after settlement.

In `split` the merchant's minimum and the fee's maximum are fixed before the payer signs, and the
reference forwarder pays exactly those amounts. A facilitator that finds the fee too low can
decline to settle, but nobody can settle for a larger fee. A facilitator suggests its fee through
a schedule in `/supported`: a flat amount, basis points of the price, a minimum and a maximum, for
each token and asset transfer method. The server computes the fee from it before issuing the
requirement.

## Could `auth-capture` be made permissionless?

Partly. Its `"custom"` operator type is a contract whose `charge` entry point any caller may
invoke. That contract would have to pin the charged amount and the fee itself, because the escrow
lets the caller choose both inside the signed bounds. It would be a new contract in any case, the
fee would still be in basis points, and the specification states that no operator address is
canonical: each facilitator admits operators through its own allowlist and must simulate and check
every relay.

## What `split` gives up

- Holds, partial charges and refunds.
- Permit2, and so tokens without ERC-3009.
- Deployment of a smart wallet during settlement. A facilitator could deploy the wallet in an
  earlier call of the same transaction, but the forwarder does not do it.
- Everything `auth-capture` already has: a merged specification, published addresses and SDK code.

A `split` settlement of USDC measured about 115,900 gas on a local chain running the real USDC
code, against 85,400 for a plain `exact` settlement. The `auth-capture` path has not been
measured.
