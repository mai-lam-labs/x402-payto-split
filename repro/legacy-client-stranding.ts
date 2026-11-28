/**
 * Reproduction: an x402 client that does not implement `eip3009-forwarder-split` strands the
 * payer's funds at the forwarder.
 *
 * The payment requirement below has the shape x402 PR #2886 revision 3 specifies: scheme `exact`,
 * `payTo` set to the forwarder, and `extra.assetTransferMethod: "eip3009-forwarder-split"`. The
 * client and the facilitator are the x402 TypeScript SDK at the pinned upstream commit, with no
 * knowledge of that method. The token is the vendored Ethereum mainnet USDC runtime, installed at
 * its mainnet addresses on a local chain with chain ID 1.
 *
 * Three cases are run:
 *   A. a facilitator that does not know the method verifies and settles the payment;
 *   B. no facilitator settles; a third party submits the signature the client produced;
 *   C. control: the same requirement under an unknown scheme identifier. The client signs nothing
 *      and the facilitator refuses.
 *
 * The script exits 0 when A and B leave the funds at the forwarder and C moves nothing, and
 * non-zero otherwise. Run it with `make repro-stranding`.
 */
import { x402Client } from "../forks/x402/typescript/packages/core/src/client/index.ts";
import { x402Facilitator } from "../forks/x402/typescript/packages/core/src/facilitator/index.ts";
import { ExactEvmScheme as ExactEvmClient } from "../forks/x402/typescript/packages/mechanisms/evm/src/exact/client/scheme.ts";
import { ExactEvmScheme as ExactEvmFacilitator } from "../forks/x402/typescript/packages/mechanisms/evm/src/exact/facilitator/scheme.ts";
import {
  NETWORK,
  USDC,
  check,
  parseAbi,
  parseSignature,
  recoverTypedDataAddress,
  setUpLocalChain,
  type Address,
  type Hex,
} from "../e2e/local-chain.ts";

const MERCHANT: Address = "0x2222222222222222222222222222222222222222";
const FEE_RECEIVER: Address = "0x3333333333333333333333333333333333333333";
const MERCHANT_VALUE = 100_000n; // 0.10 USDC
const FEE_VALUE = 10_000n; // 0.01 USDC
const GROSS = MERCHANT_VALUE + FEE_VALUE;

const authorizationFields = [
  { name: "from", type: "address" },
  { name: "to", type: "address" },
  { name: "value", type: "uint256" },
  { name: "validAfter", type: "uint256" },
  { name: "validBefore", type: "uint256" },
  { name: "nonce", type: "bytes32" },
] as const;

/** Runs the three cases and exits non-zero when any expected outcome does not hold. */
async function main(): Promise<void> {
  const { publicClient, facilitatorSigner, bystander, payer, forwarder, usdc, balance, mined } =
    await setUpLocalChain();
  const commitVersion = await publicClient.readContract({
    address: forwarder,
    abi: parseAbi(["function COMMIT_VERSION() view returns (bytes32)"]),
    functionName: "COMMIT_VERSION",
  });

  // --- The 402 response a server implementing PR #2886 revision 3 would send ---------------------
  const requirements = {
    scheme: "exact",
    network: NETWORK,
    amount: GROSS.toString(),
    payTo: forwarder,
    maxTimeoutSeconds: 600,
    asset: USDC,
    extra: {
      name: "USD Coin",
      version: "2",
      decimals: 6,
      assetTransferMethod: "eip3009-forwarder-split",
      forwarderSplit: {
        forwarder,
        merchant: MERCHANT,
        merchantValue: MERCHANT_VALUE.toString(),
        feeReceiver: FEE_RECEIVER,
        feeValue: FEE_VALUE.toString(),
        commitVersion,
      },
    },
  };
  const paymentRequired = {
    x402Version: 2,
    error: "PAYMENT-SIGNATURE header is required",
    resource: { url: "https://merchant.example/resource" },
    accepts: [requirements],
  };

  // --- The unmodified SDK client and facilitator --------------------------------------------------
  const client = new x402Client().register("eip155:*", new ExactEvmClient(payer));
  const facilitator = new x402Facilitator().register(
    NETWORK,
    new ExactEvmFacilitator(facilitatorSigner),
  );

  const signedAs = async (
    payload: { authorization: Record<string, string>; signature: Hex },
    primaryType: string,
  ) =>
    recoverTypedDataAddress({
      domain: { name: "USD Coin", version: "2", chainId: 1, verifyingContract: USDC },
      types: { [primaryType]: authorizationFields },
      primaryType,
      message: {
        from: payload.authorization.from,
        to: payload.authorization.to,
        value: BigInt(payload.authorization.value),
        validAfter: BigInt(payload.authorization.validAfter),
        validBefore: BigInt(payload.authorization.validBefore),
        nonce: payload.authorization.nonce,
      },
      signature: payload.signature,
    } as never);

  console.log(`x402 SDK commit:  ${process.env.X402_COMMIT ?? "unknown"}`);
  console.log(`Forwarder:        ${forwarder}`);
  console.log(`Payer:            ${payer.address}`);
  console.log(`Requirement:      ${JSON.stringify(requirements)}`);

  // --- Case A: a facilitator that does not know the method ---------------------------------------
  console.log("\nCase A: the SDK facilitator verifies and settles");
  const payerBefore = await balance(payer.address);
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const paymentA = (await client.createPaymentPayload(paymentRequired as never)) as any;
  const bodyA = paymentA.payload;

  check(
    bodyA.authorization.to.toLowerCase() === forwarder.toLowerCase(),
    "client addressed the authorization to the forwarder",
  );
  check(BigInt(bodyA.authorization.value) === GROSS, "client authorized the gross amount");
  check(!("intentSalt" in bodyA.authorization), "payload carries no intentSalt");
  check(
    (await signedAs(bodyA, "TransferWithAuthorization")).toLowerCase() ===
      payer.address.toLowerCase(),
    "signature is a valid TransferWithAuthorization from the payer",
  );
  check(
    (await signedAs(bodyA, "ReceiveWithAuthorization")).toLowerCase() !==
      payer.address.toLowerCase(),
    "signature is not a ReceiveWithAuthorization",
  );

  const verify = await facilitator.verify(paymentA, requirements as never);
  console.log(`  verify response: ${JSON.stringify(verify)}`);
  check(verify.isValid === true, "facilitator /verify accepted the payment");

  const settle = await facilitator.settle(paymentA, requirements as never);
  console.log(`  settle response: ${JSON.stringify(settle)}`);
  check(settle.success === true, "facilitator /settle reported success");

  check((await balance(payer.address)) === payerBefore - GROSS, "payer was debited the gross amount");
  check((await balance(forwarder)) === GROSS, "forwarder holds the gross amount");
  check((await balance(MERCHANT)) === 0n, "merchant received nothing");
  check((await balance(FEE_RECEIVER)) === 0n, "fee receiver received nothing");

  // --- Case B: nobody settles; a third party submits the signature -------------------------------
  console.log("\nCase B: a third party submits the client's signature directly to the token");
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const paymentB = (await client.createPaymentPayload(paymentRequired as never)) as any;
  const authB = paymentB.payload.authorization;
  const signatureB = parseSignature(paymentB.payload.signature);
  await mined(
    await bystander.writeContract({
      ...usdc,
      functionName: "transferWithAuthorization",
      args: [
        authB.from,
        authB.to,
        BigInt(authB.value),
        BigInt(authB.validAfter),
        BigInt(authB.validBefore),
        authB.nonce,
        Number(signatureB.v ?? BigInt(signatureB.yParity + 27)),
        signatureB.r,
        signatureB.s,
      ],
    }),
  );
  check((await balance(payer.address)) === payerBefore - 2n * GROSS, "payer was debited again");
  check((await balance(forwarder)) === 2n * GROSS, "forwarder now holds both payments");
  check((await balance(MERCHANT)) === 0n, "merchant still received nothing");
  check((await balance(FEE_RECEIVER)) === 0n, "fee receiver still received nothing");
  check(
    await publicClient.readContract({
      ...usdc,
      functionName: "authorizationState",
      args: [authB.from, authB.nonce],
    }),
    "the authorization is consumed and cannot be redirected",
  );

  // --- Case C (control): the same terms under a scheme identifier the SDK does not know -----------
  console.log('\nCase C (control): the same requirement with scheme "split" instead of "exact"');
  const splitRequirements = { ...requirements, scheme: "split" };
  const balancesBefore = [await balance(payer.address), await balance(forwarder)];

  let clientRefusal = "";
  try {
    await client.createPaymentPayload({
      ...paymentRequired,
      accepts: [splitRequirements],
    } as never);
  } catch (error) {
    clientRefusal = (error as Error).message;
  }
  console.log(`  client error: ${clientRefusal.slice(0, 96)}`);
  check(
    clientRefusal !== "",
    "client refused and signed nothing when only the unknown scheme was offered",
  );

  // A server may offer both. The client then pays through the entry it understands.
  const plainRequirements = {
    scheme: "exact",
    network: NETWORK,
    amount: MERCHANT_VALUE.toString(),
    payTo: MERCHANT,
    maxTimeoutSeconds: 600,
    asset: USDC,
    extra: { name: "USD Coin", version: "2" },
  };
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const mixed = (await client.createPaymentPayload({
    ...paymentRequired,
    accepts: [splitRequirements, plainRequirements],
  } as never)) as any;
  check(mixed.accepted.scheme === "exact", "offered both, client chose the plain exact entry");
  check(
    mixed.payload.authorization.to.toLowerCase() === MERCHANT.toLowerCase(),
    "that authorization pays the merchant, not the forwarder",
  );

  let facilitatorRefused = false;
  try {
    const response = await facilitator.verify(
      { ...paymentA, accepted: splitRequirements } as never,
      splitRequirements as never,
    );
    console.log(`  facilitator verify response: ${JSON.stringify(response)}`);
    facilitatorRefused = response.isValid !== true;
  } catch (error) {
    console.log(`  facilitator error: ${(error as Error).message.slice(0, 96)}`);
    facilitatorRefused = true;
  }
  check(facilitatorRefused, "facilitator refused a payment for the unknown scheme");
  check(
    (await balance(payer.address)) === balancesBefore[0] &&
      (await balance(forwarder)) === balancesBefore[1],
    "no funds moved in the control case",
  );

  console.log(
    `\nReproduced: ${2n * GROSS} USDC base units are held by the forwarder, which has no function that can release them.`,
  );
}

main().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
