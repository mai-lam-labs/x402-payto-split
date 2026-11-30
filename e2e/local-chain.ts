/**
 * Local chain fixture shared by the end-to-end run and the stranding reproduction.
 *
 * It expects an Anvil node with chain ID 1 and installs:
 *   - the vendored Ethereum mainnet USDC runtime (proxy, implementation and SignatureChecker) at
 *     its mainnet addresses, initialized through the token's own initializer sequence;
 *   - Arachnid's deterministic deployment proxy, through which the split forwarder is deployed
 *     with the checked-in calldata, so it lands at the address in the manifest.
 *
 * Third-party packages are imported by file path from the x402 workspace so that this file can
 * live outside it.
 */
import { readFileSync } from "node:fs";
import {
  createPublicClient,
  createTestClient,
  createWalletClient,
  getAddress,
  http,
  keccak256,
  pad,
  parseAbi,
  type Hex,
} from "../forks/x402/typescript/packages/mechanisms/evm/node_modules/viem/_esm/index.js";
import { privateKeyToAccount } from "../forks/x402/typescript/packages/mechanisms/evm/node_modules/viem/_esm/accounts/index.js";
import { toFacilitatorEvmSigner } from "../forks/x402/typescript/packages/mechanisms/evm/src/signer.ts";

export * from "../forks/x402/typescript/packages/mechanisms/evm/node_modules/viem/_esm/index.js";
export { privateKeyToAccount };

export type Address = `0x${string}`;

export const ROOT = new URL("..", import.meta.url).pathname;
export const RPC_URL = process.env.RPC_URL ?? "http://127.0.0.1:8545";
export const NETWORK = "eip155:1";

// Ethereum mainnet addresses of the vendored runtime code (vendor/onchain/ethereum/manifest.json).
export const USDC: Address = "0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48";
const USDC_IMPLEMENTATION: Address = "0x43506849D7C04F9138D1A2050bbF3A0c054402dd";
const USDC_SIGNATURE_CHECKER: Address = "0x800C32EaA2a6c93cF4CB51794450ED77fBfbB172";
const USDC_PROXY_ADMIN: Address = "0x807a96288A1A408dBC13DE2b1d087d10356395d2";
const IMPLEMENTATION_SLOT = "0x7050c9e0f4ca769c69bd3a8ef740bc37934f8e2c036e5a723fd8ee048ed3f8c3";
const ADMIN_SLOT = "0x10d6a54a4754c8869d6886b5f5d7fbfa5b4522237ea5c60d11bc4e7a1ff9390b";

const ARACHNID_RUNTIME =
  "0x7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe03601600081602082378035828234f58015156039578182fd5b8082525050506014600cf3";

// Anvil's well-known development keys, plus the payer key used by this repository's vectors.
export const DEPLOYER_KEY = "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80";
export const FACILITATOR_KEY = "0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d";
export const BYSTANDER_KEY = "0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a";
export const PAYER_KEY = "0x00000000000000000000000000000000000000000000000000000000000a11ce";

export const chain = {
  id: 1,
  name: "Local chain with Ethereum chain ID",
  nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
  rpcUrls: { default: { http: [RPC_URL] } },
} as const;

export const usdcAbi = parseAbi([
  "function initialize(string,string,string,uint8,address,address,address,address)",
  "function initializeV2(string)",
  "function initializeV2_1(address)",
  "function initializeV2_2(address[],string)",
  "function configureMinter(address,uint256) returns (bool)",
  "function mint(address,uint256) returns (bool)",
  "function blacklist(address)",
  "function unBlacklist(address)",
  "function balanceOf(address) view returns (uint256)",
  "function authorizationState(address,bytes32) view returns (bool)",
  "function cancelAuthorization(address,bytes32,uint8,bytes32,bytes32)",
  "function transferWithAuthorization(address,address,uint256,uint256,uint256,bytes32,uint8,bytes32,bytes32)",
]);

/**
 * Reads a checked-in hex file.
 *
 * @param path - Path relative to the repository root
 * @returns The hex string it contains
 */
export function hexFile(path: string): Hex {
  return readFileSync(`${ROOT}${path}`, "utf8").trim() as Hex;
}

/**
 * Prints a passed check, or throws when the condition does not hold.
 *
 * @param condition - What must be true
 * @param message - What the check establishes
 */
export function check(condition: boolean, message: string): void {
  if (!condition) throw new Error(`Check failed: ${message}`);
  console.log(`  ok  ${message}`);
}

/**
 * Installs USDC and the split forwarder on the local chain.
 *
 * @returns Clients, well-known accounts, the forwarder address and helpers
 */
export async function setUpLocalChain() {
  const transport = http(RPC_URL);
  const publicClient = createPublicClient({ chain, transport });
  const testClient = createTestClient({ chain, transport, mode: "anvil" });
  const wallet = (key: Hex) =>
    createWalletClient({ account: privateKeyToAccount(key), chain, transport });
  const deployer = wallet(DEPLOYER_KEY);
  const facilitatorWallet = wallet(FACILITATOR_KEY);
  const bystander = wallet(BYSTANDER_KEY);
  const payer = privateKeyToAccount(PAYER_KEY);

  // The node is started just before the script; wait until it answers.
  for (let attempt = 0; ; attempt++) {
    try {
      await publicClient.getChainId();
      break;
    } catch (error) {
      if (attempt === 100) throw error;
      await new Promise(resolve => setTimeout(resolve, 100));
    }
  }

  const mined = async (hash: Hex) => {
    const receipt = await publicClient.waitForTransactionReceipt({ hash });
    if (receipt.status !== "success") throw new Error(`transaction ${hash} reverted`);
    return receipt;
  };
  const balance = (owner: Address) =>
    publicClient.readContract({
      address: USDC,
      abi: usdcAbi,
      functionName: "balanceOf",
      args: [owner],
    });
  const usdc = { address: USDC, abi: usdcAbi } as const;

  // --- USDC: real runtime code at its mainnet addresses, fresh proxy storage -------------------
  await testClient.setCode({ address: USDC, bytecode: hexFile("vendor/onchain/ethereum/usdc.hex") });
  await testClient.setCode({
    address: USDC_IMPLEMENTATION,
    bytecode: hexFile("vendor/onchain/ethereum/usdc_fiat_token_v2_2.hex"),
  });
  await testClient.setCode({
    address: USDC_SIGNATURE_CHECKER,
    bytecode: hexFile("vendor/onchain/ethereum/usdc_signature_checker.hex"),
  });
  await testClient.setStorageAt({
    address: USDC,
    index: IMPLEMENTATION_SLOT,
    value: pad(USDC_IMPLEMENTATION, { size: 32 }),
  });
  await testClient.setStorageAt({
    address: USDC,
    index: ADMIN_SLOT,
    value: pad(USDC_PROXY_ADMIN, { size: 32 }),
  });
  const owner = deployer.account.address;
  await mined(
    await deployer.writeContract({
      ...usdc,
      functionName: "initialize",
      args: ["USD Coin", "USDC", "USD", 6, owner, owner, owner, owner],
    }),
  );
  await mined(await deployer.writeContract({ ...usdc, functionName: "initializeV2", args: ["USD Coin"] }));
  await mined(await deployer.writeContract({ ...usdc, functionName: "initializeV2_1", args: [owner] }));
  await mined(
    await deployer.writeContract({ ...usdc, functionName: "initializeV2_2", args: [[], "USDC"] }),
  );
  await mined(
    await deployer.writeContract({ ...usdc, functionName: "configureMinter", args: [owner, 10n ** 12n] }),
  );
  const mint = async (to: Address, amount: bigint) =>
    mined(await deployer.writeContract({ ...usdc, functionName: "mint", args: [to, amount] }));
  await mint(payer.address, 1_000_000n);

  // --- Forwarder: deployed through Arachnid's factory with the checked-in calldata -------------
  const manifest = JSON.parse(
    readFileSync(`${ROOT}deployments/erc3009-forwarder-split.json`, "utf8"),
  ) as {
    factory: { address: Address; runtimeCodeHash: Hex };
    runtimeCode: { keccak256: Hex };
    deployment: { address: Address };
    interfaceId: Hex;
  };
  if (keccak256(ARACHNID_RUNTIME) !== manifest.factory.runtimeCodeHash) {
    throw new Error("the Arachnid factory runtime does not match the deployment manifest");
  }
  await testClient.setCode({ address: manifest.factory.address, bytecode: ARACHNID_RUNTIME });
  await mined(
    await deployer.sendTransaction({
      to: manifest.factory.address,
      data: hexFile("deployments/erc3009-forwarder-split.calldata.hex"),
    }),
  );
  const forwarder = getAddress(manifest.deployment.address);
  const forwarderCode = await publicClient.getCode({ address: forwarder });
  if (!forwarderCode || keccak256(forwarderCode) !== manifest.runtimeCode.keccak256) {
    throw new Error("the forwarder was not deployed at the address in the manifest");
  }
  const reportsInterface = await publicClient.readContract({
    address: forwarder,
    abi: parseAbi(["function supportsInterface(bytes4) view returns (bool)"]),
    functionName: "supportsInterface",
    args: [manifest.interfaceId],
  });
  if (!reportsInterface) {
    throw new Error("the forwarder does not report the split interface through ERC-165");
  }

  const facilitatorSigner = toFacilitatorEvmSigner({
    address: facilitatorWallet.account.address,
    readContract: args => publicClient.readContract({ ...args, args: args.args || [] } as never),
    verifyTypedData: args => publicClient.verifyTypedData(args as never),
    writeContract: args => facilitatorWallet.writeContract({ ...args, args: args.args || [] } as never),
    sendTransaction: args => facilitatorWallet.sendTransaction(args),
    waitForTransactionReceipt: args => publicClient.waitForTransactionReceipt(args),
    getCode: args => publicClient.getCode(args),
  });

  return {
    publicClient,
    testClient,
    deployer,
    facilitatorWallet,
    facilitatorSigner,
    bystander,
    payer,
    forwarder,
    forwarderCode,
    usdc,
    balance,
    mint,
    mined,
  };
}
