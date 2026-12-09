#!/usr/bin/env node
/**
 * Finds Base B20 holders with enough stock to seed the local fork.
 *
 * The selected block and whale addresses are written to the catalog snapshot.
 * Run this script when refreshing the local fork point:
 *
 *   node scripts/find-fork-whales.mjs
 */
import fs from "node:fs/promises";
import path from "node:path";

const RPC_URL = process.env.BASE_MAINNET_RPC_URL || "https://base.publicnode.com";
const CATALOG_PATH = path.resolve(process.cwd(), process.env.CATALOG_PATH || "config/base-b20-catalog.json");
const MIN_UNITS = BigInt(process.env.SEED_STOCK_UNITS || "10");
const LOOKBACK_BLOCKS = Number(process.env.WHALE_LOOKBACK_BLOCKS || "20000");
const LOG_RANGE = Number(process.env.WHALE_LOG_RANGE || "2000");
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

async function balanceOf(token, holder, blockTag) {
  const data = "0x70a08231" + holder.slice(2).padStart(64, "0");
  return BigInt(await rpc("eth_call", [{ to: token, data }, blockTag]));
}

function blockTag(blockNumber) {
  return "0x" + blockNumber.toString(16);
}

function addressFromTopic(topic) {
  return "0x" + topic.slice(-40);
}

async function findWhale(token, preferredWhale, minAmount, latest) {
  const tag = blockTag(latest);
  if (preferredWhale) {
    try {
      if ((await balanceOf(token, preferredWhale, tag)) >= minAmount) {
        return preferredWhale;
      }
    } catch {
      // Continue with transfer-log discovery.
    }
  }

  const firstBlock = Math.max(0, latest - LOOKBACK_BLOCKS);
  for (let end = latest; end >= firstBlock; end -= LOG_RANGE) {
    const start = Math.max(firstBlock, end - LOG_RANGE + 1);
    let logs;
    try {
      logs = await rpc("eth_getLogs", [
        {
          fromBlock: blockTag(start),
          toBlock: blockTag(end),
          address: token,
          topics: [TRANSFER_TOPIC],
        },
      ]);
    } catch (error) {
      console.warn(`Log search failed for ${token} at ${start}-${end}: ${error.message}`);
      continue;
    }

    const candidates = new Set();
    for (let i = logs.length - 1; i >= 0; i--) {
      for (const topic of logs[i].topics.slice(1, 3)) {
        const address = addressFromTopic(topic);
        if (address !== "0x0000000000000000000000000000000000000000") candidates.add(address);
      }
    }

    for (const candidate of candidates) {
      try {
        if ((await balanceOf(token, candidate, tag)) >= minAmount) return candidate;
      } catch {
        // Ignore malformed or non-contract candidates.
      }
    }
  }
  return "";
}

async function main() {
  const catalog = JSON.parse(await fs.readFile(CATALOG_PATH, "utf8"));
  const latest = parseInt(await rpc("eth_blockNumber"), 16);
  const minAmountByDecimals = (entry) => MIN_UNITS * 10n ** BigInt(entry.decimals ?? 8);

  console.log(`Scanning ${catalog.entries.length} assets at Base block ${latest}...`);
  let found = 0;
  for (const entry of catalog.entries) {
    const whale = await findWhale(entry.asset, entry.whale, minAmountByDecimals(entry), latest);
    entry.whale = whale;
    if (whale) {
      found++;
      console.log(`Found ${entry.symbol}: ${whale}`);
    } else {
      console.warn(`No holder found for ${entry.symbol}`);
    }
  }

  catalog.forkBlock = latest;
  catalog.whaleMinUnits = MIN_UNITS.toString();
  catalog.whaleLookbackBlocks = LOOKBACK_BLOCKS;
  await fs.writeFile(CATALOG_PATH, JSON.stringify(catalog, null, 2) + "\n");
  console.log(`Updated ${CATALOG_PATH}: ${found}/${catalog.entries.length} assets have seed whales`);
  if (found === 0) process.exitCode = 1;
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
