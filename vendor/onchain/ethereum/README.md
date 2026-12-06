# Vendored Ethereum runtime code

These fixtures are exact runtime bytecode fetched from Ethereum at block `26404422`. They are
installed at their on-chain addresses in local tests; they are not recompiled substitutes.

The USDC proxy's implementation slot at that block points to `FiatTokenV2_2` at
`0x43506849D7C04F9138D1A2050bbF3A0c054402dd`. That implementation links Circle's
`SignatureChecker` at `0x800C32EaA2a6c93cF4CB51794450ED77fBfbB172`.

The PYUSD proxy's implementation slot at that block points to `PYUSD` at
`0x8C35CaA5FD5bDC64b6B11344aD57594A3676256a`. PYUSD returns without reverting when a used or
canceled authorization is presented to `receiveWithAuthorization`, where USDC reverts. The tests
use it to show that the forwarder refuses such an authorization before collecting.

[`manifest.json`](manifest.json) pins the source chain, block, address, decoded byte count and
SHA-256 of each runtime. `make verify-vendor` decodes every checked-in hex file and checks those
pins offline inside the project runner.

