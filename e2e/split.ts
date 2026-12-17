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
import {
  SplitEvmScheme as SplitFacilitator,
  splitSettledLogReader,
} from "../forks/x402/typescript/packages/mechanisms/evm/src/split/facilitator/index.ts";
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
  encodeAbiParameters,
  hashTypedData,
  keccak256,
  parseAbi,
  parseSignature,
  setUpLocalChain,
  toFunctionSelector,
  toHex,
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

const BYTES32 = /^0x[0-9a-f]{64}$/;

/** Runs every end-to-end case and exits non-zero when a check fails. */
async function main(): Promise<void> {
  const chain = await setUpLocalChain();
  const { publicClient, testClient, deployer, bystander, payer, forwarder, usdc, balance, mined } =
    chain;

  // --- Facilitator: paid at FEE_RECIPIENT, lists USDC for both methods with a flat fee of FEE.
  // It has no fee policy of its own, so it accepts a fee that meets its published schedule.
  // Finds the forwarder's Settled log for a nonce, to report a payment someone else settled. Anvil
  // mines each block at least a second after the last.
  const settledLogs = splitSettledLogReader(publicClient as never, { blockTime: 1 });
  const splitFacilitator = await SplitFacilitator.create(chain.facilitatorSigner, {
    feeRecipient: FEE_RECIPIENT,
    assets: ASSETS,
    settledLogs,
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
  const makeServer = async (
    assetTransferMethod: "eip3009" | "eip3009-bytes",
    through: Loose = facilitatorClient,
    options: { routes?: Loose; intentSalt?: Loose } = {},
  ) => {
    const resourceServer = new x402ResourceServer(through as never);
    resourceServer.register(
      NETWORK,
      new SplitServer({ assetTransferMethod, intentSalt: options.intentSalt }) as never,
    );
    await resourceServer.initialize();
    return {
      resourceServer,
      http: new x402HTTPResourceServer(resourceServer, (options.routes ?? route) as never),
    };
  };
  const vrsServer = await makeServer("eip3009");
  const bytesServer = await makeServer("eip3009-bytes");

  /**
   * Makes one HTTP request against a server, optionally carrying a payment header.
   *
   * @param server - The HTTP resource server
   * @param paymentSignature - Value of the PAYMENT-SIGNATURE header, if any
   * @param options - Method, path and Idempotency-Key header
   * @param options.method - The HTTP method
   * @param options.path - The request path
   * @param options.idempotencyKey - Value of the Idempotency-Key header, if any
   * @returns The server's decision
   */
  const request = (
    server: x402HTTPResourceServer,
    paymentSignature?: string,
    options: { method?: string; path?: string; idempotencyKey?: string } = {},
  ) => {
    const method = options.method ?? "GET";
    const path = options.path ?? "/api/protected";
    return server.processHTTPRequest({
      adapter: {
        getHeader: (name: string) => {
          const header = name.toUpperCase();
          if (header === "PAYMENT-SIGNATURE") return paymentSignature;
          if (header === "IDEMPOTENCY-KEY") return options.idempotencyKey;
          return undefined;
        },
        getMethod: () => method,
        getPath: () => path,
        getUrl: () => `https://merchant.example${path}`,
        getAcceptHeader: () => "application/json",
        getUserAgent: () => "split-e2e/1.0",
      },
      path,
      method,
    } as never) as Promise<Loose>;
  };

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
    const built = (await vrsServer.resourceServer.buildPaymentRequirements({
      scheme: "split",
      payTo: MERCHANT,
      price: "$0.10",
      network: NETWORK,
    } as never)) as Loose[];
    // The 402 issues the intent salt.
    const issued = await vrsServer.resourceServer.createPaymentRequiredResponse(built, {
      url: "https://merchant.example/api/protected",
    } as never);
    const requirements = overrides(issued.accepts[0]);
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
  check(BYTES32.test(paid1.requirements.extra.intentSalt), "the 402 issued an intent salt");
  check(
    !("intentSalt" in paid1.payload.payload.authorization),
    "the authorization has exactly exact's fields: the salt travels in the requirement",
  );
  check(paid1.payload.payload.authorization.to === forwarder, "client signed to that forwarder");
  check((await balance(payer.address)) === before1.payer - TOTAL, "payer paid the total");
  check((await balance(MERCHANT)) === before1.merchant + PRICE, "merchant received the price");
  check((await balance(FEE_RECIPIENT)) === FEE, "fee recipient received the fee");
  check((await balance(forwarder)) === 0n, "forwarder kept nothing");
  const events1 = await settledEvents();
  check(
    events1.length === 1 &&
      events1[0].args.asset === USDC &&
      events1[0].args.payTo === MERCHANT &&
      events1[0].args.feeRecipient === FEE_RECIPIENT &&
      events1[0].args.from === payer.address &&
      events1[0].args.nonce === paid1.payload.payload.authorization.nonce &&
      events1[0].args.amount === PRICE + FEE &&
      events1[0].args.feeAmount === FEE,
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
    "facilitator refused the replay at /verify",
  );
  const settledAgain = await facilitator.settle(paid1.payload, paid1.requirements);
  check(
    settledAgain.success === true && settledAgain.transaction === events1[0].transactionHash,
    "settling it again, as after a lost response, reports the same settlement",
  );
  check((await settledEvents()).length === 1, "and nothing was settled a second time");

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
          asset: USDC,
          from: auth.from,
          payTo: MERCHANT,
          amount: PRICE + FEE,
          feeRecipient: FEE_RECIPIENT,
          feeAmount: FEE,
          validAfter: BigInt(auth.validAfter),
          validBefore: BigInt(auth.validBefore),
          intentSalt: open.requirements.extra.intentSalt,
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
      settledLogs,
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
  const cancelledSettle = await facilitator.settle(cancelled.payload, cancelled.requirements);
  check(
    cancelledSettle.success === false &&
      cancelledSettle.errorReason === "invalid_split_evm_authorization_used",
    "settling it reports the authorization used: the nonce is used and no Settled log exists",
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
      settledLogs,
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
  const submitterScheme = await SplitFacilitator.create(chain.facilitatorSigner, {
    assets: ASSETS,
    settledLogs,
  });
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
    last8.args.feeRecipient === submitterAddress &&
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
  const bystanderSettlement = await mined(
    await bystander.sendTransaction({
      to: forwarder,
      data: encodeSplitSettlement(
        {
          asset: USDC,
          from: openAuth.from,
          payTo: MERCHANT,
          amount: PRICE + FEE,
          feeRecipient: ZERO_ADDRESS,
          feeAmount: FEE,
          validAfter: BigInt(openAuth.validAfter),
          validBefore: BigInt(openAuth.validBefore),
          intentSalt: openFee.requirements.extra.intentSalt,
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
  const reported = await submitterFacilitator.settle(openFee.payload, openFee.requirements);
  check(
    reported.success === true && reported.transaction === bystanderSettlement.transactionHash,
    "the facilitator then reports the payment as settled, by the third party's transaction",
  );
  const reportedAgain = await submitterFacilitator.settle(openFee.payload, openFee.requirements);
  check(
    JSON.stringify(reportedAgain) === JSON.stringify(reported),
    "and gives the same answer when asked again",
  );
  snapshot = await testClient.snapshot();
  await testClient.increaseTime({ seconds: 86_400 });
  await testClient.mine({ blocks: 1 });
  check(
    JSON.stringify(await submitterFacilitator.settle(openFee.payload, openFee.requirements)) ===
      JSON.stringify(reported),
    "and the same answer once the chain has passed the payment's validity window",
  );
  await testClient.revert({ id: snapshot });
  await expectRefusal(
    openFee.payload,
    openFee.requirements,
    "invalid_split_evm_authorization_used",
    "verification stays strict: a settled payment is not verified again",
    submitterFacilitator,
  );

  // ============================================================================================
  console.log("\nCase 9: a resource server that binds each payment to its request");
  // The reference resource server: the salt commits to the client's payment identifier, sent as
  // Idempotency-Key on the first request and as payment-identifier with the payment, and to the
  // method and the resource. Its check and its claims are its own, not the SDK's.
  const saltFor = (id: string, method: string, url: string) =>
    keccak256(
      encodeAbiParameters([{ type: "string" }, { type: "string" }, { type: "string" }], [id, method, url]),
    );
  const paymentIdOf = (payment: Loose): string | undefined =>
    payment?.extensions?.["payment-identifier"]?.info?.id;
  const report = { scheme: "split", payTo: MERCHANT, price: "$0.10", network: NETWORK };
  const bound = await makeServer("eip3009", facilitatorClient, {
    routes: {
      "GET /reports/q3": { accepts: report, description: "A report", mimeType: "application/json" },
      "GET /reports/q4": { accepts: report, description: "Another report", mimeType: "application/json" },
      "POST /reports/generate": { accepts: report, description: "A generated report", mimeType: "application/json" },
    },
    intentSalt: ({ resource, paymentPayload, transportContext }: Loose) => {
      const { method, adapter } = transportContext.request;
      const id = paymentPayload ? paymentIdOf(paymentPayload) : adapter.getHeader("Idempotency-Key");
      return id ? saltFor(id, method, resource.url) : toHex(crypto.getRandomValues(new Uint8Array(32)));
    },
  });
  // One claim per salt, with the payment identifier and, once served, the stored result.
  const claims = new Map<string, { id?: string; result?: Loose }>();
  // A retry of a payment already served skips verification, which would refuse the used nonce.
  bound.resourceServer.onBeforeVerify(async ({ paymentPayload, requirements }: Loose) => {
    const claim = claims.get(requirements.extra.intentSalt);
    if (claim?.result && claim.id === paymentIdOf(paymentPayload)) {
      return { skip: true, result: { isValid: true, payer: paymentPayload.payload.authorization.from } };
    }
  });
  const boundClient = new x402HTTPClient(eoaClient);
  /** Gets the 402 for a request and signs a payment carrying the client's identifier. */
  const signBound = async (method: string, path: string, id: string) => {
    const challenge = await request(bound.http, undefined, { method, path, idempotencyKey: id });
    check(challenge.type === "payment-error" && challenge.response.status === 402, `${method} ${path} answered 402`);
    const paymentRequired = boundClient.getPaymentRequiredResponse(
      (name: string) => challenge.response.headers[name],
      challenge.response.body,
    );
    const payment = (await boundClient.createPaymentPayload(paymentRequired)) as Loose;
    payment.extensions = { ...payment.extensions, "payment-identifier": { info: { required: true, id } } };
    return { requirements: paymentRequired.accepts[0] as Loose, payment };
  };
  /** Presents a payment with a request, as the merchant's framework would. */
  const presentBound = async (method: string, path: string, id: string | undefined, payment: Loose) =>
    request(bound.http, (await boundClient.encodePaymentSignatureHeader(payment))["PAYMENT-SIGNATURE"], {
      method,
      path,
      idempotencyKey: id,
    });
  /** Claims a verified payment's salt: one purchase, one claim. */
  const claimBound = (decision: Loose): "claimed" | "stored" | "in progress" | "refused" => {
    const salt = decision.paymentRequirements.extra.intentSalt;
    const id = paymentIdOf(decision.paymentPayload);
    const existing = claims.get(salt);
    if (!existing) {
      claims.set(salt, { id });
      return "claimed";
    }
    if (existing.id !== id) return "refused";
    return existing.result ? "stored" : "in progress";
  };
  /** Runs the resource for a claimed payment, settles it and stores the result. */
  const serveBound = async (decision: Loose, body: unknown) => {
    const settlement = (await bound.http.processSettlement(
      decision.paymentPayload,
      decision.paymentRequirements,
      200,
    )) as Loose;
    check(settlement.success === true, "the merchant settled the payment");
    claims.get(decision.paymentRequirements.extra.intentSalt)!.result = { body, settlement };
  };

  const idQ3 = "pay_3f2a9c41b7e04d55a1c8e6f09b2d7a13";
  const q3 = await signBound("GET", "/reports/q3", idQ3);
  check(
    q3.requirements.extra.intentSalt === saltFor(idQ3, "GET", "https://merchant.example/reports/q3"),
    "the salt is keccak256(abi.encode(id, method, resource URL))",
  );
  const asked = await signBound("GET", "/reports/q3", idQ3);
  check(
    asked.requirements.extra.intentSalt === q3.requirements.extra.intentSalt,
    "asking again with the same Idempotency-Key gives the same salt: the same purchase",
  );
  const events9 = (await settledEvents()).length;
  const payer9 = await balance(payer.address);
  const first9 = await presentBound("GET", "/reports/q3", idQ3, q3.payment);
  check(first9.type === "payment-verified", "the paid request is verified");
  check(claimBound(first9) === "claimed", "the merchant claims the salt before running the resource");
  await serveBound(first9, { report: "q3" });
  check((await balance(payer.address)) === payer9 - TOTAL, "the payer paid once");

  const retry9 = await presentBound("GET", "/reports/q3", idQ3, q3.payment);
  check(
    retry9.type === "payment-verified" && claimBound(retry9) === "stored",
    "a retry after a lost response, with the same payment and id, gets the stored result",
  );
  check(
    (await settledEvents()).length === events9 + 1 && (await balance(payer.address)) === payer9 - TOTAL,
    "and is neither settled nor charged again",
  );

  const resigned = await boundClient.createPaymentPayload({
    x402Version: 2,
    resource: { url: "https://merchant.example/reports/q3" },
    accepts: [q3.requirements],
  } as never) as Loose;
  resigned.extensions = { "payment-identifier": { info: { required: true, id: idQ3 } } };
  const second9 = await presentBound("GET", "/reports/q3", idQ3, resigned);
  check(
    second9.type === "payment-verified" && claimBound(second9) === "stored",
    "a second payment signed for the same purchase meets the claimed salt and is never settled",
  );
  check((await balance(payer.address)) === payer9 - TOTAL, "so the payer is charged once");

  const rebuilt = { ...q3.payment, extensions: { "payment-identifier": { info: { required: true, id: "pay_0000000000000000" } } } };
  const lifted = await presentBound("GET", "/reports/q3", undefined, rebuilt);
  check(
    lifted.type === "payment-error",
    "the same payment rebuilt from the chain, without its id, does not match the salt and is refused",
  );

  const idQ4 = "pay_9b1e0c7d5a3f48e6b2c4d6e8f0a1b3c5";
  const forQ3 = await signBound("GET", "/reports/q3", idQ4);
  const elsewhere = await presentBound("GET", "/reports/q4", idQ4, forQ3.payment);
  check(
    elsewhere.type === "payment-error",
    "a payment made for /reports/q3, presented for /reports/q4 before it settles, is refused",
  );

  const idA = "pay_a11c3e5f7a9b4d6e8f0a2c4e6a8b0d2f";
  const idB = "pay_b22d4f6a8c0e4f1a3b5d7f9a1c3e5a7b";
  const postA = await signBound("POST", "/reports/generate", idA);
  const postB = await signBound("POST", "/reports/generate", idB);
  check(
    postA.requirements.extra.intentSalt !== postB.requirements.extra.intentSalt,
    "two purchases through one POST endpoint get different salts",
  );
  const sentA = await presentBound("POST", "/reports/generate", idA, postA.payment);
  const sentAgain = await presentBound("POST", "/reports/generate", idA, postA.payment);
  check(
    sentA.type === "payment-verified" && sentAgain.type === "payment-verified",
    "the same payment presented twice at once passes verification both times",
  );
  check(claimBound(sentA) === "claimed", "the first claims the purchase");
  check(claimBound(sentAgain) === "in progress", "the second is refused while the first is running (409)");
  await serveBound(sentA, { generated: "A" });
  check(claimBound(sentAgain) === "stored", "and once it is served, the same id gets the stored result");

  // ============================================================================================
  console.log("\nCase 10: the upfront flow settles before the resource runs");
  // The same facilitator, counted, so the case can show that upfront never calls /verify.
  const calls = { verify: 0, settle: 0 };
  const counted = {
    verify: (payload: Loose, requirements: Loose) => {
      calls.verify++;
      return facilitator.verify(payload, requirements);
    },
    settle: (payload: Loose, requirements: Loose) => {
      calls.settle++;
      return facilitator.settle(payload, requirements);
    },
    getSupported: () => Promise.resolve(facilitator.getSupported()),
  };
  const upfront = await makeServer("eip3009", counted, {
    routes: {
      "/api/upfront": {
        accepts: {
          scheme: "split",
          payTo: MERCHANT,
          price: "$0.10",
          network: NETWORK,
          extra: { paymentFlow: "upfront" },
        },
        description: "Settled before it runs",
        mimeType: "application/json",
      },
    },
  });
  const upfrontHttpClient = new x402HTTPClient(eoaClient);
  const signUpfront = async () => {
    const challenge = await request(upfront.http, undefined, { path: "/api/upfront" });
    const paymentRequired = upfrontHttpClient.getPaymentRequiredResponse(
      (name: string) => challenge.response.headers[name],
      challenge.response.body,
    );
    const payload = (await upfrontHttpClient.createPaymentPayload(paymentRequired)) as Loose;
    const header = (await upfrontHttpClient.encodePaymentSignatureHeader(payload))["PAYMENT-SIGNATURE"];
    return { requirements: paymentRequired.accepts[0] as Loose, payload, header };
  };
  const presentUpfront = (header: string) => request(upfront.http, header, { path: "/api/upfront" });
  const decodeReceipt = (headers: Loose) =>
    JSON.parse(Buffer.from(headers["PAYMENT-RESPONSE"], "base64").toString("utf8"));

  const payer10 = await balance(payer.address);
  const events10 = (await settledEvents()).length;
  const paid10 = await signUpfront();
  check(paid10.requirements.extra.paymentFlow === "upfront", "the 402 offers the upfront flow");
  const first10 = await presentUpfront(paid10.header);
  const settled10 = first10.beforeHandlerSettlement?.result;
  check(
    first10.type === "payment-verified" && settled10?.success === true && BYTES32.test(settled10.transaction),
    "the payment is settled before the resource runs",
  );
  check(calls.verify === 0 && calls.settle === 1, "the facilitator is asked to settle, never to verify");
  check((await balance(payer.address)) === payer10 - TOTAL, "the payer paid the total");
  const after10 = await upfront.http.processSettlement(
    first10.paymentPayload,
    first10.paymentRequirements,
    undefined,
    undefined,
    undefined,
    first10.beforeHandlerSettlement,
  );
  check(
    after10.success === true && calls.settle === 1 && decodeReceipt(after10.headers).transaction === settled10.transaction,
    "after the resource runs, the response carries that settlement and nothing is settled again",
  );
  const failed10 = upfront.http.createFailurePathSettlementHeaders(undefined, first10.beforeHandlerSettlement);
  check(
    decodeReceipt(failed10 ?? {}).transaction === settled10.transaction,
    "if the resource fails after payment, the error still carries the settlement",
  );

  const again10 = await presentUpfront(paid10.header);
  check(
    again10.type === "payment-verified" &&
      again10.beforeHandlerSettlement?.result.transaction === settled10.transaction &&
      calls.verify === 0,
    "the same payment presented again is reported as settled, by the same transaction",
  );
  check(
    (await settledEvents()).length === events10 + 1 && (await balance(payer.address)) === payer10 - TOTAL,
    "and nothing is settled or charged a second time: serving it again is the merchant's decision",
  );

  const early10 = await signUpfront();
  const earlyAuth = early10.payload.payload.authorization;
  const bystander10 = await mined(
    await bystander.sendTransaction({
      to: forwarder,
      data: encodeSplitSettlement(
        {
          asset: USDC,
          from: earlyAuth.from,
          payTo: MERCHANT,
          amount: PRICE + FEE,
          feeRecipient: FEE_RECIPIENT,
          feeAmount: FEE,
          validAfter: BigInt(earlyAuth.validAfter),
          validBefore: BigInt(earlyAuth.validBefore),
          intentSalt: early10.requirements.extra.intentSalt,
          chainId: 1n,
          forwarder,
        },
        early10.payload.payload.signature,
        "eip3009",
      ),
    }),
  );
  const early10Result = await presentUpfront(early10.header);
  check(
    early10Result.type === "payment-verified" &&
      early10Result.beforeHandlerSettlement?.result.transaction === bystander10.transactionHash,
    "a payment someone else settled first is reported as settled, by their transaction",
  );

  const cancelled10 = await signUpfront();
  const cancel10 = parseSignature(
    await payer.signTypedData({
      domain: { name: "USD Coin", version: "2", chainId: 1, verifyingContract: USDC },
      types: {
        CancelAuthorization: [
          { name: "authorizer", type: "address" },
          { name: "nonce", type: "bytes32" },
        ],
      },
      primaryType: "CancelAuthorization",
      message: { authorizer: payer.address, nonce: cancelled10.payload.payload.authorization.nonce },
    }),
  );
  await mined(
    await bystander.writeContract({
      ...usdc,
      functionName: "cancelAuthorization",
      args: [
        payer.address,
        cancelled10.payload.payload.authorization.nonce,
        Number(cancel10.v ?? BigInt(cancel10.yParity + 27)),
        cancel10.r,
        cancel10.s,
      ],
    }),
  );
  const payerBeforeCancelled = await balance(payer.address);
  const cancelled10Result = await presentUpfront(cancelled10.header);
  check(
    cancelled10Result.type === "payment-error" && (await balance(payer.address)) === payerBeforeCancelled,
    "a cancelled authorization is refused before the resource runs, and nothing is charged",
  );

  check((await balance(forwarder)) === 0n, "the forwarder holds nothing at the end");
  console.log("\nAll end-to-end checks passed.");
}

main().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
