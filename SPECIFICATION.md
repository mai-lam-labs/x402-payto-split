# Scheme: `split` on `EVM`

Status: **Draft for review; not an accepted x402 standard.** `split` is a working name.  
Baseline: [`SPECIFICATION-v3.md`](SPECIFICATION-v3.md), copied byte-for-byte from x402 PR
[#2886](https://github.com/x402-foundation/x402/pull/2886) at commit
`f015d140edb1053afbeda5e14caf88685c7f4a8d`  
Reference build identifier: `x402.eip3009-forwarder-split.provisional-v4`

## Summary

`split` transfers a specific amount from a client and divides it, in one transaction, between the
resource server's recipient and one fee recipient. The client signs one EIP-3009
`ReceiveWithAuthorization` to a forwarder contract. The authorization nonce is a commitment to the
exact split, so nobody can change the recipients or the amounts after the client signs. Anyone may
submit the settlement.

This is the mechanism PR #2886 proposes, with two structural changes: it is a scheme of its own
instead of an asset transfer method inside `exact`, and it uses one forwarder contract for every
token and fee recipient instead of one deployment per pair. Section 1 lists every difference and
section 2 gives the reason for the first.

Example use cases:

- a facilitator or relay recovering the gas cost of each settlement;
- a marketplace taking a commission on each sale;
- a managed payment gateway charging a per-payment service fee.

## 1. Changes from revision 3

| Area | Revision 3 | This document |
|---|---|---|
| Scheme | `exact` with `extra.assetTransferMethod: "eip3009-forwarder-split"` | `split` |
| `payTo` | The forwarder | The merchant |
| Split fields | `extra.forwarderSplit` with `forwarder`, `merchant`, `merchantValue`, `feeReceiver`, `feeValue`, `commitVersion` | `extra.feeRecipient` and `extra.feeAmount`; the merchant is `payTo` and receives `amount − feeAmount` |
| Forwarder address | `payTo` and `extra.forwarderSplit.forwarder` | A published address; optional `extra.forwarder` may name it and no other value is valid |
| Forwarder deployment | One per token and fee receiver, set in the constructor | One constructor-free contract for every token and fee recipient |
| Commitment | Does not include the token | Includes the token |
| `settle` arguments | Token and fee receiver are constructor immutables | Token and fee receiver are arguments covered by the commitment |
| Commitment version | `commitVersion` on the wire, scoped to a deployment | A constant of the published contract; not on the wire |
| On-chain binding check | Read `token()`, `feeReceiver()` and `COMMIT_VERSION()` from the forwarder | Compare the forwarder's runtime code hash with the published hash |
| Signature entry point | `v, r, s` | `v, r, s` and opaque `bytes`, selected by `extra.signatureFormat` |
| Event | `from` and `nonce` indexed | `token`, `merchant` and `feeReceiver` indexed |
| Zero fee | Not addressed | `feeAmount` MAY be zero |
| Fee acceptance | Not addressed | Facilitator policy, checked at verification and at settlement |
| Simulation | SHOULD | MUST |
| Facilitator advertisement | None | `/supported` entry for the scheme, carrying `feeRecipient` |
| Error codes | None | Namespaced `invalid_split_evm_*` |
| Deterministic deployment | Not specified | Arachnid factory, zero salt, exact metadata-free initcode |

The on-chain names `merchant`, `merchantValue`, `feeReceiver` and `feeValue` are kept from revision
3 in the contract interface and the commitment. On the wire they are `payTo`,
`amount − extra.feeAmount`, `extra.feeRecipient` and `extra.feeAmount`.

## 2. Why a separate scheme

Existing x402 clients treat any `exact` requirement on EVM whose `assetTransferMethod` they do not
recognise as plain `eip3009`. They sign a `TransferWithAuthorization` of `amount` to `payTo`.
Revision 3 sets `payTo` to the forwarder, so such a client authorizes a plain transfer of the whole
payment to the forwarder. `transferWithAuthorization` has no payee guard: a facilitator that does
not know the method settles it, and so can anyone else who holds the signature. The tokens arrive
at the forwarder with no split, and the forwarder has no function that can release them.

`make repro-stranding` in this repository reproduces this with the unmodified x402 TypeScript SDK
and the real USDC runtime code. The facilitator reports `isValid: true` and `success: true`, the
payer is debited, and the merchant and fee recipient receive nothing. The same run shows that the
identical requirement under an unknown scheme identifier is skipped by the client and refused by
the facilitator.

A scheme identifier is the only field every existing client checks before signing. `split`
therefore:

- MUST be requested as `scheme: "split"` and MUST NOT be expressed as a method of `exact`;
- MUST be advertised by a facilitator before a resource server issues it (section 7);
- keeps `payTo` as the party that is paid, as every other x402 scheme does.

A resource server MAY offer a `split` entry and a plain `exact` entry in the same `accepts` array.
A client without `split` support then pays through `exact`.

## 3. Payment requirements

```jsonc
{
  "scheme": "split",
  "network": "eip155:8453",
  "amount": "5010000",                                      // total the client pays
  "asset": "0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913",
  "payTo": "0x2222222222222222222222222222222222222222",   // merchant; receives 5000000
  "maxTimeoutSeconds": 3600,
  "extra": {
    "name": "USD Coin",
    "version": "2",
    "feeRecipient": "0x3333333333333333333333333333333333333333",
    "feeAmount": "10000",
    "signatureFormat": "vrs"
  }
}
```

| Field | Required | Type | Meaning |
|---|---|---|---|
| `amount` | Yes | uint256 decimal string | Total the client authorizes: the merchant's amount plus the fee |
| `payTo` | Yes | address | The merchant. Receives `amount − extra.feeAmount` |
| `asset` | Yes | address | The EIP-3009 token. Passed to `settle` and covered by the commitment |
| `extra.name`, `extra.version` | Yes | string | The token's EIP-712 domain parameters |
| `extra.feeRecipient` | Yes | address | Recipient of the fee leg, copied from the facilitator's `/supported` entry |
| `extra.feeAmount` | Yes | uint256 decimal string | Amount paid to `feeRecipient`. MAY be `"0"`. MUST be less than `amount` |
| `extra.signatureFormat` | Yes | `"vrs"` \| `"bytes"` | Forwarder and token entry point the facilitator MUST use (section 4) |
| `extra.forwarder` | No | address | A published forwarder address (section 10). Absent means the default one. Any other value is invalid |

The scheme has one asset transfer method, EIP-3009 `ReceiveWithAuthorization`, and uses the
`authorization` payment flow (verify → resource → settle).

`extra.name` and `extra.version` are untrusted server input. Clients and facilitators SHOULD
validate token metadata on chain or against an operator-configured asset record.

A client MUST resolve the forwarder from its own list of published addresses. It MUST NOT sign an
authorization to an address it has only read from `extra.forwarder`. Before signing it SHOULD show
the fee recipient and fee amount with the total.

## 4. Signature formats

Both formats sign the same `ReceiveWithAuthorization` typed-data message and carry the result as
one hex `payload.signature`. They differ only in how the facilitator passes that signature to the
token through the forwarder.

#### `vrs`

- `payload.signature` MUST be a canonical 65-byte secp256k1 signature.
- The facilitator MUST parse it into `v`, `r` and `s` and call the forwarder's `v, r, s` overload.
- This format targets tokens that implement the standard EIP-3009 `v, r, s`
  `receiveWithAuthorization` entry point.
- A contract wallet that cannot produce a signature recoverable to `authorization.from` cannot use
  this format.

#### `bytes`

- `payload.signature` is opaque non-empty bytes; no length is implied.
- The facilitator MUST pass it unchanged to the forwarder's `bytes signature` overload.
- This format targets tokens that implement the bytes-signature EIP-3009 extension and define how
  EOAs and contract wallets are validated, such as Circle `FiatTokenV2_2` deployments using
  `SignatureChecker`.

The facilitator MUST select the overload from `signatureFormat`, then verify that its configured
policy permits that format for `asset`. It MUST NOT infer the overload from signature length: an
ERC-1271 signature may itself be 65 bytes. A server SHOULD use `bytes` for an asset whose deployed
token code has been validated to support the bytes overload; otherwise it MUST use `vrs`.

The forwarder does not deploy contract wallets. A facilitator MAY accept a payer whose wallet is
not yet deployed (an ERC-6492 signature) by executing the wallet's deployment before `settle` in
the same transaction and passing the inner signature. A facilitator that does so MUST restrict the
deployment targets it will call. A facilitator that does not MUST reject such a payment with
`invalid_split_evm_undeployed_wallet`.

## 5. Payment payload and commitment

```jsonc
{
  "x402Version": 2,
  "accepted": { "scheme": "split", "...": "..." },
  "payload": {
    "signature": "0x...",
    "authorization": {
      "from": "0xe05fcC23807536bEe418f142D19fa0d21BB0cfF7",
      "to": "0x2Bb6cd32C422fC870F43CaCA05348C98D7CaE9AD",   // the forwarder
      "value": "5010000",
      "validAfter": "1700000000",
      "validBefore": "1700003600",
      "nonce": "0x7c8d3990d6b0c2e2a8d1db6fa0b0790bc43029afcba2c751a8d4d0f998e3bab9",
      "intentSalt": "0x0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20"
    }
  }
}
```

`intentSalt` is a client-generated non-zero random `bytes32`. It is carried on the wire but is not
part of the EIP-712 `ReceiveWithAuthorization` type. It is an input to the derived `nonce`, which
is signed.

The nonce MUST be computed exactly as the forwarder computes it:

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

| Commitment input | Source |
|---|---|
| `COMMIT_VERSION` | Constant of the published forwarder (section 10) |
| `token` | `PaymentRequirements.asset` |
| `from`, `validAfter`, `validBefore`, `intentSalt` | `payload.authorization` |
| `merchant` | `PaymentRequirements.payTo` |
| `merchantValue` | `PaymentRequirements.amount − extra.feeAmount` |
| `feeReceiver` | `extra.feeRecipient` |
| `feeValue` | `extra.feeAmount` |
| `block.chainid` | The chain ID of the CAIP-2 `network` |
| `address(this)` | The resolved forwarder, equal to `authorization.to` |

The nonce is derived, never trusted. Every verifier and the forwarder MUST recompute it. The values
in the examples of sections 3 and 5 produce the nonce shown above. They are the commitment inputs
and nonce of [`vectors/eip3009-forwarder-split.json`](vectors/eip3009-forwarder-split.json). The
same directory holds a `bytes` vector and a set of invalid cases.

## 6. Facilitator verification

A facilitator MUST reject the payment unless every condition below holds. It SHOULD check the
rules that need neither the clock nor the chain (1 to 3 and 5 to 10) first and in this order, and
report the first one that fails. The invalid vectors assume that order.

1. `PaymentRequirements.scheme` and `accepted.scheme` are both `split`; `accepted.network` and
   `accepted.asset` equal those of the requirements; the network is `eip155:<chainId>`.
2. The payload has `signature` and an `authorization` carrying `from`, `to`, `value`, `validAfter`,
   `validBefore`, `nonce` and `intentSalt`.
3. `extra` carries `name`, `version`, `feeRecipient`, `feeAmount` and a `signatureFormat` this
   facilitator supports for `asset`. `extra.forwarder` is absent or a published forwarder address.
4. The resolved forwarder has the published runtime code hash on this chain.
5. `authorization.to` equals the resolved forwarder.
6. `payTo`, `feeRecipient`, `from` and `asset` are non-zero; `payTo != feeRecipient`; none of
   `payTo`, `feeRecipient` and `asset` is the forwarder; `asset` has code.
7. `feeAmount < amount`, and `authorization.value == amount`.
8. `intentSalt` is a non-zero `bytes32` value.
9. The commitment recomputed per section 5 equals `authorization.nonce`.
10. The EIP-712 domain uses `asset` and the chain, and the primary type is
    `ReceiveWithAuthorization`. For `vrs`, the signature is canonical, has a low `s`, and recovers
    to `from`. For `bytes`, the signature is non-empty.
11. `validAfter < now < validBefore`, with enough time left to submit settlement.
12. `authorizationState(from, nonce)` is unused and the payer's balance covers `value`.
13. `feeRecipient` and `feeAmount` are acceptable to this facilitator (see below).
14. The facilitator successfully simulates the exact forwarder overload with the exact settlement
    arguments and caller it will use.

Rule 14 is mandatory for both formats. For `bytes` it is also the authoritative check of the
token's contract-wallet signature behaviour, which a generic off-chain check cannot reproduce.

The forwarder accepts any `feeRecipient` and any `feeAmount`, including zero, and anyone may call
`settle`. Whether a payment is worth submitting is therefore the submitter's own policy. A
facilitator that charges for settlement MUST check that `feeRecipient` is an address it is paid at
and that `feeAmount` covers its current price, at `/verify` and again at settlement.

Verification MUST NOT mutate chain state. Settlement MUST repeat all state-sensitive verification,
because an authorization can be used, cancelled, expire, or lose sufficient balance after
`/verify`.

## 7. Facilitator advertisement

A facilitator that supports the scheme lists it in `/supported`:

```json
{
  "x402Version": 2,
  "scheme": "split",
  "network": "eip155:8453",
  "extra": {
    "feeRecipient": "0x3333333333333333333333333333333333333333",
    "forwarder": "0x2Bb6cd32C422fC870F43CaCA05348C98D7CaE9AD"
  }
}
```

- `extra.feeRecipient` is the address the facilitator is paid at on this network. A resource
  server using this kind MUST copy it into its requirements.
- `extra.forwarder` is the published forwarder the facilitator settles through. A facilitator MUST
  NOT advertise the kind unless that address holds the published runtime code on this network.
- A missing entry means no support. A resource server MUST NOT issue a `split` requirement for a
  network unless the facilitator it uses advertises the scheme there.

How the server learns the fee amount is the open question in section 14.

## 8. Settlement interface

A conformant forwarder exposes both overloads:

```solidity
interface IEip3009ForwarderSplit {
    function settle(
        address token,
        address from,
        address merchant,
        uint256 merchantValue,
        address feeReceiver,
        uint256 feeValue,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 intentSalt,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external;

    function settle(
        address token,
        address from,
        address merchant,
        uint256 merchantValue,
        address feeReceiver,
        uint256 feeValue,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 intentSalt,
        bytes calldata signature
    ) external;

    event Settled(
        address indexed token,
        address indexed merchant,
        address indexed feeReceiver,
        address from,
        bytes32 nonce,
        uint256 merchantValue,
        uint256 feeValue
    );
}
```

The facilitator calls the overload selected by `signatureFormat`. The forwarder:

1. validates the input guards and recomputes the nonce;
2. calls the corresponding `receiveWithAuthorization` overload on `token`, with `to` equal to the
   forwarder and `value = merchantValue + feeValue`;
3. transfers `merchantValue` to the merchant and, when it is non-zero, `feeValue` to the fee
   receiver;
4. emits `Settled` only after the transfers succeed.

The facilitator MUST check transaction success and the expected `Settled` event before reporting
successful settlement. It SHOULD also verify the expected ERC-20 transfer logs when the token emits
standard `Transfer` events. If the transaction is broadcast but its confirmation cannot be
established, the facilitator MAY return `settlement_pending` with the transaction hash. When the
same payment is then settled again, it SHOULD reconcile against the transaction it already
broadcast instead of verifying and broadcasting a second time.

## 9. Normative forwarder invariants

The forwarder:

1. MUST have no constructor arguments, owner, upgrade path, mutable configuration, arbitrary call
   facility or administrative withdrawal path.
2. MUST provide both settlement overloads in section 8.
3. MUST use only `ReceiveWithAuthorization`. `receiveWithAuthorization` requires the caller to be
   the payee, so only the forwarder can execute the authorization, and it always executes the split
   in the same transaction.
4. MUST include the token, both recipients, both amounts, the validity window, the salt, the chain
   and its own address in the nonce commitment.
5. MUST derive `value` internally as `merchantValue + feeValue`.
6. MUST reject zero token, sender, recipients, `merchantValue` and salt; identical recipients; the
   forwarder as token or recipient; and a token address without code. It MUST accept a zero
   `feeValue` and then make no transfer to the fee receiver.
7. MUST use SafeERC20-compatible transfer semantics and revert the entire transaction if either leg
   fails.
8. MUST resist reentrant settlement through the token or either transfer.
9. MUST retain no payment state or balance during a successful transaction.

Fee-on-transfer and rebasing tokens are out of scope, because the arithmetic assumes the amount
received equals the amount authorized.

## 10. Published forwarder

One forwarder serves every token, merchant and fee recipient on a chain. Its address is the same on
every chain. The current reference build is provisional:

| Input | Provisional value |
|---|---|
| Factory | Arachnid deterministic deployment proxy `0x4e59b44847b379578588920cA78FbF26c0B4956C` |
| Salt | `bytes32(0)` |
| Solidity | `0.8.30+commit.73712a01` |
| EVM / optimizer | Paris; enabled with 1,000,000 runs |
| Metadata | CBOR disabled; bytecode hash `none` |
| `COMMIT_VERSION` | `keccak256("x402.eip3009-forwarder-split.provisional-v4")` = `0x9709544c3de89b1f7a91a80a7b677cfd08140e745f1c5e55d93c1c6d1b132132` |
| Initcode hash | `0x02fab95ea98c3838b0800d026a9e594ff0f2a5b2fb9c0e478af801a5310a3d7e` |
| Runtime hash | `0xe88a45d363fd5edcd74b77c519a8814b7d982f722a888dd7a370f05f12fa9450` |
| Address | `0x2Bb6cd32C422fC870F43CaCA05348C98D7CaE9AD` |

The address fixes the bytecode, and the bytecode fixes `COMMIT_VERSION`, so the version is never
carried on the wire or read from the contract. A chain is supported only when the exact runtime
code exists at the published address. Clients pin the address. Facilitators also check the runtime
code hash before they advertise a network.

These values MUST NOT be presented as the final deployment. Finalization requires choosing the
final identifier, rebuilding, regenerating the address and vectors, and an independent review of
the exact bytecode. A later incompatible encoding gets a new contract and a new published address.

## 11. Error codes

The scheme uses the standard x402 error codes plus the following.

| Error code | Meaning |
|---|---|
| `invalid_split_evm_scheme` | The scheme is not `split` |
| `invalid_split_evm_network_mismatch` | The payload's network or asset does not match the requirements |
| `invalid_split_evm_payload_format` | The payload lacks `signature`, an authorization field or `intentSalt` |
| `invalid_split_evm_extra` | `extra` lacks a required field, or `feeAmount` is not less than `amount` |
| `invalid_split_evm_forwarder` | `extra.forwarder` is not a published address, or the runtime code hash does not match |
| `invalid_split_evm_recipient_mismatch` | `authorization.to` is not the forwarder |
| `invalid_split_evm_recipients` | `payTo`, `feeRecipient`, `from` or `asset` fails rule 6 of section 6 |
| `invalid_split_evm_amount_mismatch` | `authorization.value` does not equal `amount` |
| `invalid_split_evm_intent_salt` | `intentSalt` is zero or malformed |
| `invalid_split_evm_nonce_mismatch` | The recomputed commitment does not equal `authorization.nonce` |
| `invalid_split_evm_valid_after` | The authorization is not yet valid |
| `invalid_split_evm_valid_before` | The authorization has expired or leaves too little time to settle |
| `invalid_split_evm_signature` | The signature is invalid for the selected format |
| `invalid_split_evm_signature_format` | The format is not permitted for the asset |
| `invalid_split_evm_undeployed_wallet` | The signature is an ERC-6492 signature and this facilitator does not deploy wallets |
| `invalid_split_evm_fee_not_accepted` | The fee recipient or fee amount is not acceptable to this facilitator |
| `invalid_split_evm_authorization_used` | The authorization nonce is already used or cancelled |
| `invalid_split_evm_simulation_failed` | Simulation of the settlement call failed |
| `invalid_split_evm_transaction_reverted` | The settlement transaction reverted, or the expected `Settled` event is missing |

`insufficient_funds`, `invalid_network` and `settlement_pending` keep their standard names.

## 12. Security considerations

- **Clients without support.** A client that does not implement `split` has nothing registered for
  the scheme and signs nothing. This is the reason the mechanism is not part of `exact`
  (section 2).
- **Split immutability.** The payer signs a nonce binding the total, both recipients and both
  amounts. The split is visible in the 402 response and public on chain.
- **Raw signature.** The `receiveWithAuthorization` payee guard prevents anyone from executing the
  authorization except through the forwarder.
- **Third-party settlement.** Anyone who obtains a payload may settle it, before the resource is
  served if they choose. The funds still go only to the committed recipients in the committed
  amounts.
- **Chains without the forwarder.** An authorization signed for a chain where the forwarder is not
  deployed cannot be executed. Anyone can deploy the forwarder there later, and the authorization
  then becomes executable until it expires, again only as the committed split. This is why a
  facilitator must check the forwarder's code before it advertises a network (section 7).
- **Replay.** EIP-3009 nonces are single-use per `(from, nonce)`. A consumed nonce produces a
  settlement failure.
- **Cancellation.** `cancelAuthorization` can front-run settlement and waste the submitter's gas.
  It cannot redirect or take funds.
- **Token trust.** A malicious or incompatible token can reenter, misreport transfers, charge
  transfer fees or use unexpected signature semantics. Asset allowlisting, code provenance and
  exact-call simulation are therefore part of facilitator policy.
- **Contract wallets.** The `bytes` overload works only where the token implements compatible
  bytes-signature verification. Validity MUST be judged by the token's actual behaviour, not by a
  generic ERC-1271 call made by the facilitator.

## 13. Relationship to other schemes

`exact` defines an optional `extra.splits` array, currently encoded only for Solana. There the
client builds a transaction that the fee payer must co-sign, so a client that ignores the splits
produces something the fee payer refuses. An EIP-3009 authorization is self-contained and anyone
can submit it, which is why the same approach is unsafe on EVM (section 2).

`auth-capture` can charge a payment and pay a fee in one step. It ties the payment to the operator
the client signed for, expresses the fee as bounds in basis points, and needs the resource server
to sign each charge. `split` is the narrower alternative: an exact fee, no server signature, no
per-payment state, and settlement by anyone. [`SPLIT-VS-AUTH-CAPTURE.md`](SPLIT-VS-AUTH-CAPTURE.md)
compares the two in detail.

Dividing a payment among more than two recipients is out of scope and would be a separate scheme.

## 14. Open question: how the fee is agreed

The fee recipient and fee amount are fixed before the client signs, and the facilitator advertises
its fee recipient in `/supported`. What this document does not define is how a resource server
learns the fee amount a facilitator will accept for a given payment.

A facilitator whose fee follows the gas price cannot publish one static figure. The candidates are
a static amount per asset in `/supported`, a quote endpoint such as the one proposed in x402 issue
#1016, or an arrangement outside the protocol. Whichever is chosen has to say how long a figure
holds relative to the authorization's `validBefore`, and what a facilitator returns when it
declines a payment because the fee is too low.

## 15. Conformance artifacts

A reference implementation of this scheme MUST provide:

- exact Solidity source, compiler settings, initcode, runtime hash and deployment calldata;
- language-neutral vectors: a valid `vrs` payment, a valid `bytes` payment whose signature is 65
  opaque bytes, and invalid cases covering every committed field and each wire field;
- independent vector checks in the SDK and contract test suites;
- client requirement validation and typed-data construction;
- resource-server construction of requirements from a facilitator's advertisement and a fee;
- facilitator verification, exact-call simulation, settlement and receipt validation;
- end-to-end tests for `vrs` and `bytes`, including a real token implementation that exercises
  arbitrary ERC-1271 signature bytes;
- negative tests for every committed field, replay, expiry, cancellation, wrong runtime code,
  failed transfers and reentrancy;
- a reproduction of the stranding problem described in section 2.

## Version History

| Version | Date       | Changes                                             |
| ------- | ---------- | --------------------------------------------------- |
| v0.4    | 2026-11-28 | Security note on chains without the forwarder |
| v0.3    | 2026-11-28 | Undeployed-wallet error code; rule order; retry of a pending settlement; vector set |
| v0.2    | 2026-11-28 | Recast as the separate scheme `split`; `payTo` is the merchant; zero fee allowed |
| v0.1    | 2026-11-28 | Constructor-free universal forwarder refinement of PR #2886 revision 3 |
