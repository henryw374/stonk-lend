#!/usr/bin/env node
/**
 * Seeds a wallet on a local Base Mainnet Anvil fork with ETH, real Base USDC,
 * and selected Base B20 tokenized stocks by impersonating Base whales / pools.
 *
 * Usage:
 *   node scripts/seed-fork-wallet.mjs [walletAddress] [TSLAc,AAPLc,NVDAc]
 */
import fs from "node:fs/promises";
import path from "node:path";

const RPC_URL = process.env.RPC_URL || "http://127.0.0.1:8545";
const CATALOG_PATH = path.resolve(process.cwd(), process.env.CATALOG_PATH || "config/base-b20-catalog.json");
const TARGET_WALLET = process.argv[2] || process.env.SEED_WALLET || "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266";
const SYMBOLS_ARG = process.argv[3] || process.env.SEED_SYMBOLS || "TSLAc,AAPLc,NVDAc";
const USDC_AMOUNT = BigInt(process.env.SEED_USDC_UNITS || "50000") * 10n ** 6n;
const STOCK_WHOLE_AMOUNT = BigInt(process.env.SEED_STOCK_UNITS || "25");
const DISCOVER_WHALES = process.env.DISCOVER_WHALES !== "0";
const TRANSFER_TOPIC = "0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef";

async function rpc(method, params = []) {
  const res = await fetch(RPC_URL, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
  });
  const json = await res.json();
  if (json.error) throw new Error(`${method}: ${json.error.message}`);
  return json.result;
}

async function balanceOf(token, holder) {
  const data = "0x70a08231" + holder.toLowerCase().replace(/^0x/, "").padStart(64, "0");
  const hex = await rpc("eth_call", [{ to: token, data }, "latest"]);
  return BigInt(hex);
}

function encodeTransfer(to, amount) {
  return (
    "0xa9059cbb" +
    to.toLowerCase().replace(/^0x/, "").padStart(64, "0") +
    amount.toString(16).padStart(64, "0")
  );
}

async function findWhale(token, preferredWhale, minAmount) {
  if (preferredWhale) {
    try {
      if ((await balanceOf(token, preferredWhale)) >= minAmount) return preferredWhale;
    } catch {
      // fall through to log search
    }
  }
  if (!DISCOVER_WHALES) return null;
  const latest = parseInt(await rpc("eth_blockNumber"), 16);
  const step = 2000;
  for (let end = latest; end > latest - 20000 && end > 0; end -= step) {
    const start = Math.max(0, end - step);
    let logs = [];
    try {
      logs = await rpc("eth_getLogs", [
        {
          fromBlock: "0x" + start.toString(16),
          toBlock: "0x" + end.toString(16),
          address: token,
          topics: [TRANSFER_TOPIC],
        },
      ]);
    } catch {
      continue;
    }
    const candidates = new Set();
    for (let i = logs.length - 1; i >= 0 && candidates.size < 12; i--) {
      for (const topic of logs[i].topics.slice(1, 3)) {
        const addr = "0x" + topic.slice(-40);
        if (addr !== "0x0000000000000000000000000000000000000000") candidates.add(addr);
      }
    }
    for (const candidate of candidates) {
      try {
        if ((await balanceOf(token, candidate)) >= minAmount) return candidate;
      } catch {
        // ignore
      }
    }
  }
  return null;
}

async function sendFromWhale(token, whale, to, amount) {
  await rpc("anvil_impersonateAccount", [whale]);
  await rpc("anvil_setBalance", [whale, "0xde0b6b3a7640000"]); // 1 ETH gas
  try {
    const txHash = await rpc("eth_sendTransaction", [
      {
        from: whale,
        to: token,
        data: encodeTransfer(to, amount),
      },
    ]);
    for (let i = 0; i < 30; i++) {
      const receipt = await rpc("eth_getTransactionReceipt", [txHash]);
      if (receipt) {
        if (receipt.status !== "0x1") throw new Error(`Transfer reverted (${txHash})`);
        return txHash;
      }
      await new Promise((r) => setTimeout(r, 100));
    }
    throw new Error(`Timed out waiting for ${txHash}`);
  } finally {
    await rpc("anvil_stopImpersonatingAccount", [whale]).catch(() => {});
  }
}

async function main() {
  const catalog = JSON.parse(await fs.readFile(CATALOG_PATH, "utf8"));
  await rpc("anvil_setBalance", [TARGET_WALLET, "0x8ac7230489e80000"]); // 10 ETH
  console.log(`Funded ${TARGET_WALLET} with 10 ETH for gas`);

  const usdcWhale = await findWhale(catalog.canonicalStablecoin, catalog.usdcWhale, USDC_AMOUNT);
  if (!usdcWhale) throw new Error("No Base USDC whale found with sufficient balance");
  await sendFromWhale(catalog.canonicalStablecoin, usdcWhale, TARGET_WALLET, USDC_AMOUNT);
  console.log(`Transferred ${USDC_AMOUNT / 10n ** 6n} USDC from ${usdcWhale}`);

  const wanted =
    SYMBOLS_ARG.toUpperCase() === "ALL"
      ? catalog.entries
      : catalog.entries.filter((e) =>
          SYMBOLS_ARG.split(",").map((s) => s.trim().toLowerCase()).includes(e.symbol.toLowerCase()),
        );

  for (const entry of wanted) {
    const amount = STOCK_WHOLE_AMOUNT * 10n ** BigInt(entry.decimals ?? 8);
    const whale = await findWhale(entry.asset, entry.whale, amount);
    if (!whale) {
      console.warn(`Skipped ${entry.symbol}: no holder with >= ${STOCK_WHOLE_AMOUNT} units found in recent blocks`);
      continue;
    }
    await sendFromWhale(entry.asset, whale, TARGET_WALLET, amount);
    console.log(`Transferred ${STOCK_WHOLE_AMOUNT} ${entry.symbol} from ${whale}`);
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
