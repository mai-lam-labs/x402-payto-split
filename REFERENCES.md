# References

Sources this work was compared against. None is a dependency.

## x402 PR #2886

- [PR #2886](https://github.com/x402-foundation/x402/pull/2886), which proposed the mechanism as a
  method of the `exact` scheme.
- [Revision 3 of its specification](https://github.com/cipherwebllc/x402/tree/f015d140edb1053afbeda5e14caf88685c7f4a8d),
  the text the differences in [`RETROSPECTIVE.md`](RETROSPECTIVE.md) are measured against.
- [The author's reply](https://github.com/x402-foundation/x402/pull/2886#issuecomment-7244861040)
  asking for the mechanism to be proposed as a separate scheme.

## OpenPay's forwarder

The PR author's production implementation, read at commit
[`fee9047`](https://github.com/cipherwebllc/openpay/tree/fee9047339328502db988131b936ddabfd3a176e):

- [`Eip3009Forwarder.sol`](https://github.com/cipherwebllc/openpay/blob/fee9047339328502db988131b936ddabfd3a176e/contracts/src/Eip3009Forwarder.sol)
- [contract tests](https://github.com/cipherwebllc/openpay/blob/fee9047339328502db988131b936ddabfd3a176e/contracts/test/Eip3009Forwarder.t.sol)
- [commitment and typed-data construction](https://github.com/cipherwebllc/openpay/blob/fee9047339328502db988131b936ddabfd3a176e/lib/relay/forwarderIntent.ts)
- [x402 requirements construction](https://github.com/cipherwebllc/openpay/blob/fee9047339328502db988131b936ddabfd3a176e/lib/x402/requirements.ts)
- [buyer SDK payment implementation](https://github.com/cipherwebllc/openpay/blob/fee9047339328502db988131b936ddabfd3a176e/packages/x402-sdk/src/payment.mjs)

It is the form PR #2886 describes: the token and the fee receiver are fixed in the constructor,
the commitment does not include the token, and signatures are `v, r, s` only. The forwarder in
this repository starts from it. [`RETROSPECTIVE.md`](RETROSPECTIVE.md) lists what changed.

## x402

The SDK code is developed against the fork in [`forks/x402`](forks/x402), branch
`feat/payto-split`. The reproduction in `repro/` runs the SDK as upstream published it at the
commit the Makefile pins as `X402_UPSTREAM_COMMIT`.
