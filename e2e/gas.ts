/**
 * Gas of one settlement through the reference forwarder, against a plain `exact` settlement, on a
 * local chain running the vendored USDC code. `make gas` runs it once for each hardfork in
 * `GAS_HARDFORKS`, against Anvil started with that hardfork and step tracing.
 *
 * Every recipient already holds USDC, so no figure includes a first-time balance write, and one
 * settlement of each kind is made before any is measured. Prints Markdown: the whole-transaction
 * gas of each kind of settlement, then where the difference between a plain `exact` settlement
 * and a `split` one with a named fee recipient goes, by opcode.
 *
 * Usage: tsx e2e/gas.ts <hardfork label>
 */
import { setUpLocalChain, USDC, parseAbi, parseSignature, toHex } from "./local-chain.ts";
import {
  computeSplitNonce,
  encodeSplitSettlement,
  receiveWithAuthorizationTypes,
  type SplitAssetTransferMethod,
} from "../forks/x402/typescript/packages/mechanisms/evm/src/split/index.ts";

const MERCHANT = "0x2222222222222222222222222222222222222222";
const FEE_RECIPIENT = "0x3333333333333333333333333333333333333333";
const ZERO_ADDRESS = "0x0000000000000000000000000000000000000000";
const PRICE = 50_000n;
const FEE = 100n;
const VALID_BEFORE = 2n ** 40n;
const domain = { name: "USD Coin", version: "2", chainId: 1, verifyingContract: USDC } as const;
const CALLS = new Set(["CALL", "DELEGATECALL", "STATICCALL", "CALLCODE"]);
const CATEGORIES = [
  "Intrinsic (21,000 and calldata)",
  "SSTORE",
  "SLOAD",
  "LOG",
  "Calls",
  "Account access",
  "KECCAK256",
  "Other opcodes",
  "Refunds and credits",
] as const;

type Step = { op: string; gas: number; gasCost: number; depth: number };

/**
 * The category a step's gas is counted under.
 *
 * @param op - The opcode
 * @returns The category
 */
function category(op: string): (typeof CATEGORIES)[number] {
  if (CALLS.has(op)) return "Calls";
  if (op === "SSTORE") return "SSTORE";
  if (op === "SLOAD") return "SLOAD";
  if (op.startsWith("LOG")) return "LOG";
  if (op === "KECCAK256" || op === "SHA3") return "KECCAK256";
  if (["EXTCODESIZE", "EXTCODEHASH", "EXTCODECOPY", "BALANCE"].includes(op)) {
    return "Account access";
  }
  return "Other opcodes";
}

/**
 * Formats a gas figure with thousands separators.
 *
 * @param value - The figure
 * @returns The formatted figure
 */
const gas = (value: number) => value.toLocaleString("en-US");

async function main() {
  const label = process.argv[2] ?? "default";
  const c = await setUpLocalChain();
  for (const holder of [MERCHANT, FEE_RECIPIENT, c.facilitatorWallet.account.address]) {
    await c.mint(holder, 1n);
  }
  await c.mint(c.payer.address, 100_000_000n);
  let salt = 1n;

  /**
   * Settles one `split` payment through the forwarder.
   *
   * @param feeRecipient - The fee recipient the payer commits to
   * @param feeAmount - The fee
   * @param method - The asset transfer method
   * @returns The transaction hash
   */
  const split = async (
    feeRecipient: `0x${string}`,
    feeAmount: bigint,
    method: SplitAssetTransferMethod,
  ) => {
    const fields = {
      asset: USDC,
      from: c.payer.address,
      payTo: MERCHANT,
      amount: PRICE + feeAmount,
      feeRecipient,
      feeAmount,
      validAfter: 0n,
      validBefore: VALID_BEFORE,
      intentSalt: toHex(salt++, { size: 32 }),
      chainId: 1n,
      forwarder: c.forwarder,
    } as const;
    const signature = await c.payer.signTypedData({
      domain,
      types: receiveWithAuthorizationTypes,
      primaryType: "ReceiveWithAuthorization",
      message: {
        from: fields.from,
        to: c.forwarder,
        value: fields.amount,
        validAfter: 0n,
        validBefore: VALID_BEFORE,
        nonce: computeSplitNonce(fields),
      },
    });
    const hash = await c.facilitatorWallet.sendTransaction({
      to: c.forwarder,
      data: encodeSplitSettlement(fields, signature, method),
      gas: 3_000_000n,
    });
    const receipt = await c.publicClient.waitForTransactionReceipt({ hash });
    if (receipt.status !== "success") throw new Error("split settlement reverted");
    return hash;
  };

  /**
   * Settles one plain `exact` payment: `transferWithAuthorization` of the same total to the
   * merchant.
   *
   * @returns The transaction hash
   */
  const exact = async () => {
    const nonce = toHex(salt++, { size: 32 });
    const signature = parseSignature(
      await c.payer.signTypedData({
        domain,
        types: { TransferWithAuthorization: receiveWithAuthorizationTypes.ReceiveWithAuthorization },
        primaryType: "TransferWithAuthorization",
        message: {
          from: c.payer.address,
          to: MERCHANT,
          value: PRICE + FEE,
          validAfter: 0n,
          validBefore: VALID_BEFORE,
          nonce,
        },
      }),
    );
    const hash = await c.facilitatorWallet.writeContract({
      address: USDC,
      abi: parseAbi([
        "function transferWithAuthorization(address,address,uint256,uint256,uint256,bytes32,uint8,bytes32,bytes32)",
      ]),
      functionName: "transferWithAuthorization",
      args: [
        c.payer.address,
        MERCHANT,
        PRICE + FEE,
        0n,
        VALID_BEFORE,
        nonce,
        Number(signature.v ?? BigInt(signature.yParity + 27)),
        signature.r,
        signature.s,
      ],
      gas: 3_000_000n,
    });
    const receipt = await c.publicClient.waitForTransactionReceipt({ hash });
    if (receipt.status !== "success") throw new Error("exact settlement reverted");
    return hash;
  };

  const gasUsed = async (hash: `0x${string}`) =>
    Number((await c.publicClient.getTransactionReceipt({ hash })).gasUsed);

  /**
   * Attributes a transaction's gas to categories of opcode. Each step is charged its own gas: a
   * call is charged what it cost beyond what its callee used. Whatever the receipt shows beyond
   * the intrinsic gas and the steps is the refund at the end of the transaction.
   *
   * Under Amsterdam, gas charged for creating a slot is credited back when the slot is cleared in
   * the same transaction, and the credit reaches the caller when the call returns. Such a call's
   * own cost comes out negative; it is counted with the refunds, including the call's own warm
   * access cost of about 100.
   *
   * @param hash - The transaction
   * @returns Gas by category
   */
  const breakdown = async (hash: `0x${string}`) => {
    const tx = await c.publicClient.getTransaction({ hash });
    const trace = (await c.publicClient.request({
      method: "debug_traceTransaction" as never,
      params: [hash, { disableStorage: true, disableMemory: true, disableStack: true }] as never,
    })) as { structLogs: Step[] };
    const steps = trace.structLogs;
    if (steps.length === 0) throw new Error("no steps traced; start Anvil with --steps-tracing");
    const self = steps.map((step, i) =>
      steps[i + 1]?.depth === step.depth ? step.gas - steps[i + 1].gas : step.gasCost,
    );
    // Innermost calls first, so an outer call subtracts its callees' own costs.
    for (let i = steps.length - 1; i >= 0; i--) {
      if (!CALLS.has(steps[i].op)) continue;
      let j = i + 1;
      while (j < steps.length && steps[j].depth !== steps[i].depth) j++;
      if (j === steps.length) continue;
      let callee = 0;
      for (let k = i + 1; k < j; k++) callee += self[k];
      self[i] = steps[i].gas - steps[j].gas - callee;
    }
    const out = Object.fromEntries(CATEGORIES.map(key => [key, 0])) as Record<string, number>;
    steps.forEach((step, i) => {
      const key = CALLS.has(step.op) && self[i] < 0 ? "Refunds and credits" : category(step.op);
      out[key] += self[i];
    });
    const intrinsic = Number(tx.gas) - steps[0].gas;
    out["Intrinsic (21,000 and calldata)"] = intrinsic;
    out["Refunds and credits"] += (await gasUsed(hash)) - intrinsic - self.reduce((a, b) => a + b, 0);
    return { total: await gasUsed(hash), categories: out };
  };

  // One settlement of each kind first, so that every measured one is a repeat.
  await exact();
  await split(FEE_RECIPIENT, FEE, "eip3009");

  const rows: [string, () => Promise<`0x${string}`>][] = [
    ["Plain `exact`: `transferWithAuthorization` to the merchant", exact],
    ["`split`, `eip3009`, named fee recipient", () => split(FEE_RECIPIENT, FEE, "eip3009")],
    ["`split`, `eip3009`, fee paid to the submitter", () => split(ZERO_ADDRESS, FEE, "eip3009")],
    ["`split`, `eip3009`, zero fee", () => split(FEE_RECIPIENT, 0n, "eip3009")],
    [
      "`split`, `eip3009-bytes`, named fee recipient (EOA payer)",
      () => split(FEE_RECIPIENT, FEE, "eip3009-bytes"),
    ],
  ];
  console.log(`### ${label}\n`);
  console.log("| Settlement | Gas |\n|---|---|");
  const hashes: `0x${string}`[] = [];
  for (const [name, run] of rows) {
    const hash = await run();
    hashes.push(hash);
    console.log(`| ${name} | ${gas(await gasUsed(hash))} |`);
  }

  // The first two rows, broken down: the same transactions the table reports.
  const plain = await breakdown(hashes[0]);
  const named = await breakdown(hashes[1]);
  console.log("\n| Category | `exact` | `split` | Difference |\n|---|---|---|---|");
  for (const key of CATEGORIES) {
    const [a, b] = [plain.categories[key], named.categories[key]];
    console.log(`| ${key} | ${gas(a)} | ${gas(b)} | ${gas(b - a)} |`);
  }
  const [a, b] = [plain.total, named.total];
  console.log(`| **Total** | **${gas(a)}** | **${gas(b)}** | **${gas(b - a)}** |\n`);
}

main().catch(error => {
  console.error(error);
  process.exit(1);
});
