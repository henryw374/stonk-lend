#!/usr/bin/env node
/**
 * Fetches Coinbase Base B20 tokenized stocks and their Chainlink NAV feeds,
 * writing `config/base-b20-catalog.json` (used both by Foundry deploy scripts
 * and as the offline snapshot fallback).
 */
import fs from "node:fs/promises";
import path from "node:path";

const STOCKS_URL = "https://api.coinbase.com/v1/tokenized-stocks";
const FEEDS_URL = "https://api.coinbase.com/v1/tokenized-stocks/nav-feeds";
const BASE_RPC_URL = process.env.BASE_MAINNET_RPC_URL || "https://mainnet.base.org";
const OUT_PATH = path.resolve(process.cwd(), process.env.CATALOG_PATH || "config/base-b20-catalog.json");

const KNOWN_WHALES = {
  "0x833589fcd6edb6e08f4c7c32d4f71b54bda02913": "0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb", // USDC (Morpho Blue)
  "0xb2000000000000000000001e800a7f5189430cd0": "0x51C72848c68a965f66FA7a88855F9f7784502a7F", // TSLAc
  "0xb200000000000000000000c2e324d24d7eecd1fb": "0xF5FCB9CDAFcE67d50AfEf298F88E709d2B946BA6", // AAPLc
  "0xb20000000000000000000078ee7ce2fe4908108c": "0xF668e21993f0ACd7ab00BB1cFbAeD0df28A3C8EC", // NVDAc
  "0xb2000000000000000000002d0ba3164cc74f58b7": "0x16c70f04c3080a127486cdf5a4c33c066bbf47c3", // GOOGLc
};

async function fetchJson(url) {
  const res = await fetch(url, { headers: { accept: "application/json" } });
  if (!res.ok) throw new Error(`${url} failed: HTTP ${res.status}`);
  return res.json();
}

function decodeAbiString(hex) {
  if (!hex || hex === "0x" || hex.length < 130) return "";
  const clean = hex.slice(2);
  const offset = parseInt(clean.slice(0, 64), 16) * 2;
  const len = parseInt(clean.slice(offset, offset + 64), 16) * 2;
  const strHex = clean.slice(offset + 64, offset + 64 + len);
  return Buffer.from(strHex, "hex").toString("utf8");
}

async function rpcCall(to, data) {
  const res = await fetch(BASE_RPC_URL, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "eth_call", params: [{ to, data }, "latest"] }),
  });
  const json = await res.json();
  if (json.error) throw new Error(json.error.message);
  return json.result;
}

async function fetchAllStocks() {
  const tokens = [];
  let pageToken = "";
  for (let i = 0; i < 20; i++) {
    const url = pageToken ? `${STOCKS_URL}?page_token=${encodeURIComponent(pageToken)}` : STOCKS_URL;
    const data = await fetchJson(url);
    tokens.push(...(data.tokens || []));
    if (!data.next_page_token) break;
    pageToken = data.next_page_token;
  }
  return tokens;
}

async function main() {
  try {
    let existingCatalog = {};
    try {
      existingCatalog = JSON.parse(await fs.readFile(OUT_PATH, "utf8"));
    } catch {
      // The live response can create the first catalog snapshot.
    }
    const [stocks, feedsResp] = await Promise.all([fetchAllStocks(), fetchJson(FEEDS_URL)]);
    const stockByAddr = new Map(stocks.map((t) => [t.contract_address.toLowerCase(), t]));
    const navFeeds = feedsResp.nav_feeds || [];

    const entries = [];
    for (const feed of navFeeds) {
      const lower = feed.contract_address.toLowerCase();
      const stock = stockByAddr.get(lower);
      let symbol = stock?.symbol || "";
      let name = stock?.name || "";
      let decimals = stock?.decimals ?? 8;
      if (!symbol) {
        try {
          // symbol() = 0x95d89b41, name() = 0x06fdde03, decimals() = 0x313ce567
          const [symHex, nameHex, decHex] = await Promise.all([
            rpcCall(feed.contract_address, "0x95d89b41"),
            rpcCall(feed.contract_address, "0x06fdde03"),
            rpcCall(feed.contract_address, "0x313ce567"),
          ]);
          symbol = decodeAbiString(symHex);
          name = decodeAbiString(nameHex) || symbol;
          decimals = parseInt(decHex, 16) || 8;
        } catch {
          continue;
        }
      }
      if (!symbol) continue;
      entries.push({
        symbol,
        name: name || symbol,
        asset: feed.contract_address,
        oracle: feed.nav_feed_address,
        decimals,
        whale:
          KNOWN_WHALES[lower] ||
          existingCatalog.entries?.find((entry) => entry.asset.toLowerCase() === lower)?.whale ||
          "",
      });
    }

    entries.sort((a, b) => a.symbol.localeCompare(b.symbol));
    const catalog = {
      chainId: 8453,
      canonicalStablecoin: "0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913",
      usdcWhale: "0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb",
      source: STOCKS_URL,
      fetchedAt: new Date().toISOString(),
      entryCount: entries.length,
      ...(existingCatalog.forkBlock ? { forkBlock: existingCatalog.forkBlock } : {}),
      ...(existingCatalog.whaleMinUnits ? { whaleMinUnits: existingCatalog.whaleMinUnits } : {}),
      ...(existingCatalog.whaleLookbackBlocks ? { whaleLookbackBlocks: existingCatalog.whaleLookbackBlocks } : {}),
      entries,
    };

    await fs.mkdir(path.dirname(OUT_PATH), { recursive: true });
    await fs.writeFile(OUT_PATH, JSON.stringify(catalog, null, 2) + "\n");
    console.log(`Wrote ${entries.length} NAV-backed Base B20 assets to ${OUT_PATH}`);
  } catch (err) {
    try {
      const existing = JSON.parse(await fs.readFile(OUT_PATH, "utf8"));
      console.warn(`Live Coinbase API fetch failed (${err.message}); keeping existing snapshot (${existing.entries?.length || 0} entries) at ${OUT_PATH}`);
    } catch {
      throw err;
    }
  }
}

main();
