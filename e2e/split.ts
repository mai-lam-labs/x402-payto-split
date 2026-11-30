/**
 * End-to-end run of the `split` scheme on a local chain.
 *
 * Client, resource server and facilitator are the reference implementation in the x402 fork. The
 * token is the vendored Ethereum mainnet USDC runtime and the forwarder reference implementation
 * sits at the address its deterministic deployment gives. Nothing is mocked except the HTTP socket: requests go through the SDK's HTTP layer
 * with an in-process adapter.
 *
 * The script exits 0 when every check holds and non-zero otherwise. Run it with `make e2e`.
 */
import { x402Client, x402HTTPClient } from "../forks/x402/typescript/packages/core/src/client/index.ts";
import { x402Facilitator } from "../forks/x402/typescript/packages/core/src/facilitator/index.ts";
import {
  x402HTTPResourceServer,
  x402ResourceServer,
} from "../forks/x402/typescript/packages/core/src/server/index.ts";
import { ExactEvmScheme as ExactEvmClient } from "../forks/x402/typescript/packages/mechanisms/evm/src/exact/client/scheme.ts";
import { ExactEvmScheme as ExactEvmFacilitator } from "../forks/x402/typescript/packages/mechanisms/evm/src/exact/facilitator/scheme.ts";
import { SplitEvmScheme as SplitClient } from "../forks/x402/typescript/packages/mechanisms/evm/src/split/client/index.ts";
import { SplitEvmScheme as SplitFacilitator } from "../forks/x402/typescript/packages/mechanisms/evm/src/split/facilitator/index.ts";
import { SplitEvmScheme as SplitServer } from "../forks/x402/typescript/packages/mechanisms/evm/src/split/server/index.ts";
import {
  encodeSplitSettlement,
  splitForwarderAbi,
} from "../forks/x402/typescript/packages/mechanisms/evm/src/split/index.ts";
import {
  NETWORK,
  ROOT,
  USDC,
  check,
  hashTypedData,
  parseAbi,
  parseSignature,
  setUpLocalChain,
  toFunctionSelector,
  type Address,
  type Hex,
} from "./local-chain.ts";
import { readFileSync } from "node:fs";

const MERCHANT: Address = "0x2222222222222222222222222222222222222222";
const FEE_RECIPIENT: Address = "0x3333333333333333333333333333333333333333";
const OTHER_FEE_RECIPIENT: Address = "0x4444444444444444444444444444444444444444";
const PRICE = 100_000n; // what the merchant receives: 0.10 USDC
const FEE = 10_000n; // what the facilitator charges: 0.01 USDC
const TOTAL = PRICE + FEE;
const ZERO_ADDRESS: Address = "0x0000000000000000000000000000000000000000";
const SETTLE_SHARED = "(address,address,address,uint256,address,uint256,uint256,uint256,bytes32)";
/** What the facilitator publishes in `/supported`: USDC, both methods, a flat fee. */
const ASSETS = {
  [NETWORK]: { [USDC]: { eip3009: { flatFee: FEE.toString() }, "eip3009-bytes": { flatFee: FEE.toString() } } },
};

// eslint-disable-next-line @typescript-eslint/no-explicit-any
type Loose = any;

/** Runs every end-to-end case and exits non-zero when a check fails. */
async function main(): Promise<void> {
  const chain = await setUpLocalChain();
  const { publicClient, testClient, deployer, bystander, payer, forwarder, usdc, balance, mined } =
    chain;

  // --- Facilitator: paid at FEE_RECIPIENT, lists USDC for both methods with a flat fee of FEE.
  // It has no fee policy of its own, so it accepts a fee that meets its published schedule.
  const splitFacilitator = await SplitFacilitator.create(chain.facilitatorSigner, {
    feeRecipient: FEE_RECIPIENT,
    assets: ASSETS,
  });
  const facilitator = new x402Facilitator().register(NETWORK, splitFacilitator);
  const facilitatorClient = {
    verify: (payload: Loose, requirements: Loose) => facilitator.verify(payload, requirements),
    settle: (payload: Loose, requirements: Loose) => facilitator.settle(payload, requirements),
    getSupported: () => Promise.resolve(facilitator.getSupported()),
  };

  // --- Resource servers: one per asset transfer method. Neither is told a fee or a fee recipient:
  // both come from the facilitator's `/supported` entry.
  const route = {
    "/api/protected": {
      accepts: { scheme: "split", payTo: MERCHANT, price: "$0.10", network: NETWORK },
      description: "Protected resource",
      mimeType: "application/json",
    },
  };
  const makeServer = async (assetTransferMethod: "eip3009" | "eip3009-bytes", through: Loose = facilitatorClient) => {
    const resourceServer = new x402ResourceServer(through as never);
    resourceServer.register(NETWORK, new SplitServer({ assetTransferMethod }) as never);
    await resourceServer.initialize();
    return {
      resourceServer,
      http: new x402HTTPResourceServer(resourceServer, route as never),
    };
  };
  const vrsServer = await makeServer("eip3009");
  const bytesServer = await makeServer("eip3009-bytes");

  /**
   * Makes one HTTP request against a server, optionally carrying a payment header.
   *
   * @param server - The HTTP resource server
   * @param paymentSignature - Value of the PAYMENT-SIGNATURE header, if any
   * @returns The server's decision
   */
  const request = (server: x402HTTPResourceServer, paymentSignature?: string) =>
    server.processHTTPRequest({
      adapter: {
        getHeader: (name: string) =>
          name.toUpperCase() === "PAYMENT-SIGNATURE" ? paymentSignature : undefined,
        getMethod: () => "GET",
        getPath: () => "/api/protected",
        getUrl: () => "https://merchant.example/api/protected",
        getAcceptHeader: () => "application/json",
        getUserAgent: () => "split-e2e/1.0",
      },
      path: "/api/protected",
      method: "GET",
    } as never) as Promise<Loose>;

  /**
   * Performs the whole paid request: 402, payment, verification and settlement.
   *
   * @param server - The HTTP resource server
   * @param client - The paying client
   * @returns The requirement the client accepted, the payload and its header
   */
  const pay = async (server: x402HTTPResourceServer, client: x402HTTPClient) => {
    const challenge = await request(server);
    check(challenge.type === "payment-error" && challenge.response.status === 402, "server answered 402");
    const paymentRequired = client.getPaymentRequiredResponse(
      (name: string) => challenge.response.headers[name],
      challenge.response.body,
    );
    const payload = (await client.createPaymentPayload(paymentRequired)) as Loose;
    const header = (await client.encodePaymentSignatureHeader(payload))["PAYMENT-SIGNATURE"];
    const verified = await request(server, header);
    check(verified.type === "payment-verified", "server verified the payment through the facilitator");
    const settlement = (await server.processSettlement(
      verified.paymentPayload,
      verified.paymentRequirements,
      200,
    )) as Loose;
    check(settlement.success === true, "server settled the payment through the facilitator");
    check(Boolean(settlement.headers?.["PAYMENT-RESPONSE"]), "server returned a PAYMENT-RESPONSE header");
    return { requirements: paymentRequired.accepts[0] as Loose, payload, header };
  };

  /**
   * Builds a requirement and a signed payment without going through HTTP.
   *
   * @param client - The paying client
   * @param overrides - Changes applied to the server's requirement before the client signs
   * @returns The requirement and the signed payment
   */
  const signFor = async (client: x402Client, overrides: (r: Loose) => Loose = r => r) => {
    const [built] = (await vrsServer.resourceServer.buildPaymentRequirements({
      scheme: "split",
      payTo: MERCHANT,
      price: "$0.10",
      network: NETWORK,
    } as never)) as Loose[];
    const requirements = overrides(built);
    const payload = (await client.createPaymentPayload({
      x402Version: 2,
      resource: { url: "https://merchant.example/api/protected" },
      accepts: [requirements],
    } as never)) as Loose;
    return { requirements, payload };
  };

  /**
   * Asserts that the facilitator refuses a payment for a specific reason.
   *
   * @param payload - The payment
   * @param requirements - The requirement it is checked against
   * @param reason - The expected `invalidReason`
   * @param label - What the case shows
   * @param using - The facilitator to ask
   */
  const expectRefusal = async (
    payload: Loose,
    requirements: Loose,
    reason: string,
    label: string,
    using: Loose = facilitator,
  ) => {
    const response = await using.verify(payload, requirements);
    check(response.isValid === false && response.invalidReason === reason, `${label} (${reason})`);
  };

  const settledEvents = async () =>
    publicClient.getContractEvents({
      address: forwarder,
      abi: splitForwarderAbi,
      eventName: "Settled",
      fromBlock: 0n,
    } as never) as Promise<Loose[]>;

  const eoaClient = new x402Client().register("eip155:*", new SplitClient(payer));

  // ============================================================================================
  console.log("Case 1: an EOA pays over HTTP with a v, r, s signature");
  const before1 = { payer: await balance(payer.address), merchant: await balance(MERCHANT) };
  const paid1 = await pay(vrsServer.http, new x402HTTPClient(eoaClient));
  check(paid1.requirements.scheme === "split", "requirement uses scheme split");
  check(paid1.requirements.payTo === MERCHANT, "requirement names the merchant as payTo");
  check(paid1.requirements.amount === TOTAL.toString(), "requirement amount is price plus fee");
  check(
    paid1.requirements.extra.feeRecipient === FEE_RECIPIENT &&
      paid1.requirements.extra.feeAmount === FEE.toString(),
    "requirement carries the fee recipient and the fee from the facilitator's /supported entry",
  );
  check(paid1.requirements.extra.forwarder === forwarder, "the requirement names the facilitator's forwarder");
  check(paid1.payload.payload.authorization.to === forwarder, "client signed to that forwarder");
  check((await balance(payer.address)) === before1.payer - TOTAL, "payer paid the total");
  check((await balance(MERCHANT)) === before1.merchant + PRICE, "merchant received the price");
  check((await balance(FEE_RECIPIENT)) === FEE, "fee recipient received the fee");
  check((await balance(forwarder)) === 0n, "forwarder kept nothing");
  const events1 = await settledEvents();
  check(
    events1.length === 1 &&
      events1[0].args.token === USDC &&
      events1[0].args.merchant === MERCHANT &&
      events1[0].args.feeReceiver === FEE_RECIPIENT &&
      events1[0].args.from === payer.address &&
      events1[0].args.nonce === paid1.payload.payload.authorization.nonce &&
      events1[0].args.merchantValue === PRICE &&
      events1[0].args.feeValue === FEE,
    "forwarder emitted the expected Settled event",
  );
  const tx1 = await publicClient.getTransaction({ hash: events1[0].transactionHash });
  check(
    tx1.input.slice(0, 10) === toFunctionSelector(`settle(${SETTLE_SHARED},uint8,bytes32,bytes32)`),
    "facilitator called the v, r, s overload",
  );

  // ============================================================================================
  console.log("\nCase 2: the same payment cannot be used twice");
  const replay = await request(vrsServer.http, paid1.header);
  check(replay.type === "payment-error", "server refused the replayed payment header");
  await expectRefusal(
    paid1.payload,
    paid1.requirements,
    "invalid_split_evm_authorization_used",
    "facilitator refused the replay",
  );

  // ============================================================================================
  console.log("\nCase 3: a contract wallet pays with an arbitrary 65-byte signature");
  const walletArtifact = JSON.parse(
    readFileSync(
      `${ROOT}dist/foundry/UsdcIntegration.t.sol/ArbitrarySignatureWallet.json`,
      "utf8",
    ),
  ) as { bytecode: { object: Hex } };
  const wallet = (await mined(await deployer.sendTransaction({ data: walletArtifact.bytecode.object })))
    .contractAddress as Address;
  await chain.mint(wallet, TOTAL);
  const arbitrarySignature = `0x${"ab".repeat(65)}` as Hex;
  const walletSigner = {
    address: wallet,
    // The wallet accepts whatever bytes its owner approved for a digest. They are not ECDSA.
    signTypedData: async (typedData: Loose) => {
      await mined(
        await bystander.writeContract({
          address: wallet,
          abi: parseAbi(["function approve(bytes32,bytes)"]),
          functionName: "approve",
          args: [hashTypedData(typedData), arbitrarySignature],
        }),
      );
      return arbitrarySignature;
    },
  };
  const walletClient = new x402Client().register("eip155:*", new SplitClient(walletSigner));

  const refusedAsVrs = await signFor(walletClient);
  await expectRefusal(
    refusedAsVrs.payload,
    refusedAsVrs.requirements,
    "invalid_split_evm_signature",
    "under eip3009 the 65-byte wallet signature is refused, so length does not select the overload",
  );

  const before3 = { merchant: await balance(MERCHANT), fee: await balance(FEE_RECIPIENT) };
  const paid3 = await pay(bytesServer.http, new x402HTTPClient(walletClient));
  check(paid3.requirements.extra.assetTransferMethod === "eip3009-bytes", "requirement selects the eip3009-bytes method");
  check((await balance(wallet)) === 0n, "wallet paid the total");
  check((await balance(MERCHANT)) === before3.merchant + PRICE, "merchant received the price");
  check((await balance(FEE_RECIPIENT)) === before3.fee + FEE, "fee recipient received the fee");
  const events3 = await settledEvents();
  const tx3 = await publicClient.getTransaction({ hash: events3[events3.length - 1].transactionHash });
  check(
    tx3.input.slice(0, 10) === toFunctionSelector(`settle(${SETTLE_SHARED},bytes)`),
    "facilitator called the bytes overload",
  );

  // ============================================================================================
  console.log("\nCase 4: the payer's signature is only usable as the committed split");
  const open = await signFor(eoaClient);
  const auth = open.payload.payload.authorization;
  const sig = parseSignature(open.payload.payload.signature);
  const rawArgs = [
    auth.from,
    auth.to,
    BigInt(auth.value),
    BigInt(auth.validAfter),
    BigInt(auth.validBefore),
    auth.nonce,
    Number(sig.v ?? BigInt(sig.yParity + 27)),
    sig.r,
    sig.s,
  ] as const;
  const reverts = async (functionName: string) => {
    try {
      await publicClient.simulateContract({
        address: USDC,
        abi: parseAbi([
          `function ${functionName}(address,address,uint256,uint256,uint256,bytes32,uint8,bytes32,bytes32)`,
        ]),
        functionName,
        args: rawArgs,
        account: bystander.account,
      } as never);
      return false;
    } catch {
      return true;
    }
  };
  check(await reverts("transferWithAuthorization"), "it cannot be submitted as a plain transfer");
  check(await reverts("receiveWithAuthorization"), "a third party cannot execute it against the token");

  const tamperedFee = {
    ...open.requirements,
    extra: { ...open.requirements.extra, feeAmount: (FEE * 2n).toString() },
  };
  await expectRefusal(
    open.payload,
    tamperedFee,
    "invalid_split_evm_nonce_mismatch",
    "changing the fee after signing is refused",
  );
  await expectRefusal(
    open.payload,
    { ...open.requirements, payTo: bystander.account.address },
    "invalid_split_evm_nonce_mismatch",
    "changing the merchant after signing is refused",
  );

  const before4 = { merchant: await balance(MERCHANT), fee: await balance(FEE_RECIPIENT) };
  await mined(
    await bystander.sendTransaction({
      to: forwarder,
      data: encodeSplitSettlement(
        {
          token: USDC,
          from: auth.from,
          merchant: MERCHANT,
          merchantValue: PRICE,
          feeReceiver: FEE_RECIPIENT,
          feeValue: FEE,
          validAfter: BigInt(auth.validAfter),
          validBefore: BigInt(auth.validBefore),
          intentSalt: auth.intentSalt,
          chainId: 1n,
          forwarder,
        },
        open.payload.payload.signature,
        "eip3009",
      ),
    }),
  );
  check(
    (await balance(MERCHANT)) === before4.merchant + PRICE &&
      (await balance(FEE_RECIPIENT)) === before4.fee + FEE,
    "anyone can settle it, and the funds go to the committed recipients",
  );

  // ============================================================================================
  console.log("\nCase 5: the facilitator's fee policy");
  const wrongRecipient = await signFor(eoaClient, r => ({
    ...r,
    extra: { ...r.extra, feeRecipient: OTHER_FEE_RECIPIENT },
  }));
  await expectRefusal(
    wrongRecipient.payload,
    wrongRecipient.requirements,
    "invalid_split_evm_fee_not_accepted",
    "a fee paid to another address is refused",
  );
  const lowFee = await signFor(eoaClient, r => ({
    ...r,
    amount: (PRICE + 1n).toString(),
    extra: { ...r.extra, feeAmount: "1" },
  }));
  await expectRefusal(
    lowFee.payload,
    lowFee.requirements,
    "invalid_split_evm_fee_not_accepted",
    "a fee below the facilitator's schedule is refused",
  );

  const freeFacilitator = new x402Facilitator().register(
    NETWORK,
    // A schedule with no fee: the configuration of a facilitator that does not charge.
    await SplitFacilitator.create(chain.facilitatorSigner, {
      feeRecipient: FEE_RECIPIENT,
      assets: { [NETWORK]: { [USDC]: { eip3009: {} } } },
    }),
  );
  const zeroFee = await signFor(eoaClient, r => ({
    ...r,
    amount: PRICE.toString(),
    extra: { ...r.extra, feeAmount: "0" },
  }));
  const before5 = { merchant: await balance(MERCHANT), fee: await balance(FEE_RECIPIENT) };
  const zeroSettle = await freeFacilitator.settle(zeroFee.payload, zeroFee.requirements);
  check(zeroSettle.success === true, "a facilitator whose schedule asks no fee settles a zero-fee payment");
  check(
    (await balance(MERCHANT)) === before5.merchant + PRICE &&
      (await balance(FEE_RECIPIENT)) === before5.fee,
    "the merchant received the whole amount and no fee was paid",
  );

  // ============================================================================================
  console.log("\nCase 6: state that changes after signing");
  const cancelled = await signFor(eoaClient);
  const cancelSignature = parseSignature(
    await payer.signTypedData({
      domain: { name: "USD Coin", version: "2", chainId: 1, verifyingContract: USDC },
      types: {
        CancelAuthorization: [
          { name: "authorizer", type: "address" },
          { name: "nonce", type: "bytes32" },
        ],
      },
      primaryType: "CancelAuthorization",
      message: { authorizer: payer.address, nonce: cancelled.payload.payload.authorization.nonce },
    }),
  );
  await mined(
    await bystander.writeContract({
      ...usdc,
      functionName: "cancelAuthorization",
      args: [
        payer.address,
        cancelled.payload.payload.authorization.nonce,
        Number(cancelSignature.v ?? BigInt(cancelSignature.yParity + 27)),
        cancelSignature.r,
        cancelSignature.s,
      ],
    }),
  );
  await expectRefusal(
    cancelled.payload,
    cancelled.requirements,
    "invalid_split_evm_authorization_used",
    "a cancelled authorization is refused",
  );

  const pending = await signFor(eoaClient);
  const payerBefore6 = await balance(payer.address);

  let snapshot = await testClient.snapshot();
  await mined(await deployer.writeContract({ ...usdc, functionName: "blacklist", args: [MERCHANT] }));
  await expectRefusal(
    pending.payload,
    pending.requirements,
    "invalid_split_evm_simulation_failed",
    "a split leg that would fail is caught by simulation",
  );
  const failedSettle = await facilitator.settle(pending.payload, pending.requirements);
  check(
    failedSettle.success === false && failedSettle.transaction === "",
    "settlement repeats verification and submits nothing",
  );
  check((await balance(payer.address)) === payerBefore6, "the payer was not charged");
  await testClient.revert({ id: snapshot });

  snapshot = await testClient.snapshot();
  await testClient.setCode({ address: forwarder, bytecode: "0x00" });
  let created = true;
  try {
    await SplitFacilitator.create(chain.facilitatorSigner, {
      feeRecipient: FEE_RECIPIENT,
      assets: ASSETS,
    });
  } catch {
    created = false;
  }
  check(!created, "a facilitator cannot be created, and so cannot advertise, on a chain without the forwarder");
  await expectRefusal(
    pending.payload,
    pending.requirements,
    "invalid_split_evm_forwarder",
    "a forwarder address holding other code is refused",
  );
  await testClient.revert({ id: snapshot });

  snapshot = await testClient.snapshot();
  await testClient.increaseTime({ seconds: 86_400 });
  await testClient.mine({ blocks: 1 });
  await expectRefusal(
    pending.payload,
    pending.requirements,
    "invalid_split_evm_simulation_failed",
    "an authorization the chain considers expired is refused",
  );
  await testClient.revert({ id: snapshot });

  // ============================================================================================
  console.log("\nCase 7: parties without split support");
  const challenge = await request(vrsServer.http);
  const exactOnly = new x402HTTPClient(
    new x402Client().register("eip155:*", new ExactEvmClient(payer)),
  );
  let refusal = "";
  try {
    await exactOnly.createPaymentPayload(
      exactOnly.getPaymentRequiredResponse(
        (name: string) => challenge.response.headers[name],
        challenge.response.body,
      ),
    );
  } catch (error) {
    refusal = (error as Error).message;
  }
  check(refusal !== "", "a client with only the exact scheme signs nothing for the server's 402");

  const exactOnlyFacilitator = new x402Facilitator().register(
    NETWORK,
    new ExactEvmFacilitator(chain.facilitatorSigner),
  );
  const unpaired = new x402ResourceServer({
    verify: (p: Loose, r: Loose) => exactOnlyFacilitator.verify(p, r),
    settle: (p: Loose, r: Loose) => exactOnlyFacilitator.settle(p, r),
    getSupported: () => Promise.resolve(exactOnlyFacilitator.getSupported()),
  } as never);
  unpaired.register(NETWORK, new SplitServer() as never);
  await unpaired.initialize();
  let issued = true;
  try {
    await unpaired.buildPaymentRequirements({
      scheme: "split",
      payTo: MERCHANT,
      price: "$0.10",
      network: NETWORK,
    } as never);
  } catch {
    issued = false;
  }
  check(!issued, "a server issues no split requirement when its facilitator does not advertise it");

  // ============================================================================================
  console.log("\nCase 8: the fee is paid to whoever submits the settlement");
  const [submitterAddress] = chain.facilitatorSigner.getAddresses() as Address[];
  // This facilitator names no fee recipient, so it advertises the zero address.
  const submitterScheme = await SplitFacilitator.create(chain.facilitatorSigner, { assets: ASSETS });
  const submitterFacilitator = new x402Facilitator().register(NETWORK, submitterScheme);
  const submitterServer = await makeServer("eip3009", {
    verify: (p: Loose, r: Loose) => submitterFacilitator.verify(p, r),
    settle: (p: Loose, r: Loose) => submitterFacilitator.settle(p, r),
    getSupported: () => Promise.resolve(submitterFacilitator.getSupported()),
  });
  const before8 = {
    merchant: await balance(MERCHANT),
    named: await balance(FEE_RECIPIENT),
    submitter: await balance(submitterAddress),
  };
  const paid8 = await pay(submitterServer.http, new x402HTTPClient(eoaClient));
  check(
    paid8.requirements.extra.feeRecipient === ZERO_ADDRESS,
    "the requirement names the zero address as fee recipient",
  );
  check((await balance(MERCHANT)) === before8.merchant + PRICE, "merchant received the price");
  check(
    (await balance(submitterAddress)) === before8.submitter + FEE,
    "the facilitator's signer, which submitted the settlement, received the fee",
  );
  check((await balance(FEE_RECIPIENT)) === before8.named, "the named fee recipient received nothing");
  const events8 = await settledEvents();
  const last8 = events8[events8.length - 1];
  check(
    last8.args.feeReceiver === submitterAddress &&
      last8.args.nonce === paid8.payload.payload.authorization.nonce,
    "Settled names the address that was paid, not the zero address",
  );
  const tx8 = await publicClient.getTransaction({ hash: last8.transactionHash });
  check(
    tx8.input.includes(ZERO_ADDRESS.slice(2)) && !tx8.input.includes(submitterAddress.slice(2).toLowerCase()),
    "the settlement call carries the zero address the payer committed to",
  );
  await expectRefusal(
    paid8.payload,
    paid8.requirements,
    "invalid_split_evm_fee_not_accepted",
    "a facilitator that names an address refuses a payment that pays whoever submits",
  );

  const openFee = await signFor(eoaClient, r => ({
    ...r,
    extra: { ...r.extra, feeRecipient: ZERO_ADDRESS },
  }));
  const openAuth = openFee.payload.payload.authorization;
  const before8b = {
    merchant: await balance(MERCHANT),
    bystander: await balance(bystander.account.address),
    submitter: await balance(submitterAddress),
  };
  await mined(
    await bystander.sendTransaction({
      to: forwarder,
      data: encodeSplitSettlement(
        {
          token: USDC,
          from: openAuth.from,
          merchant: MERCHANT,
          merchantValue: PRICE,
          feeReceiver: ZERO_ADDRESS,
          feeValue: FEE,
          validAfter: BigInt(openAuth.validAfter),
          validBefore: BigInt(openAuth.validBefore),
          intentSalt: openAuth.intentSalt,
          chainId: 1n,
          forwarder,
        },
        openFee.payload.payload.signature,
        "eip3009",
      ),
    }),
  );
  check(
    (await balance(MERCHANT)) === before8b.merchant + PRICE &&
      (await balance(bystander.account.address)) === before8b.bystander + FEE &&
      (await balance(submitterAddress)) === before8b.submitter,
    "a third party that settles first is paid the fee, and the merchant is paid as committed",
  );
  await expectRefusal(
    openFee.payload,
    openFee.requirements,
    "invalid_split_evm_authorization_used",
    "the facilitator then finds the authorization used",
    submitterFacilitator,
  );

  check((await balance(forwarder)) === 0n, "the forwarder holds nothing at the end");
  console.log("\nAll end-to-end checks passed.");
}

main().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
