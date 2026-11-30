import {
  createPublicClient,
  createWalletClient,
  custom,
  formatUnits,
  http,
  parseUnits,
  type Address,
} from "viem";
import { baseSepolia } from "viem/chains";
import { mockPriceFeedAbi, mockStockAbi, mockUsdcAbi, stonkLendAbi } from "./abi";
import { assetDiscoveryRegistryAbi } from "./assetDiscoveryRegistryAbi";

const rpcUrl = import.meta.env.VITE_BASE_SEPOLIA_RPC_URL as string | undefined;
const legacyLendAddress = import.meta.env.VITE_STONK_LEND_ADDRESS as Address | undefined;
const legacyStockAddress = import.meta.env.VITE_STOCK_ADDRESS as Address | undefined;
const legacyUsdcAddress = import.meta.env.VITE_USDC_ADDRESS as Address | undefined;
const legacyFeedAddress = import.meta.env.VITE_FEED_ADDRESS as Address | undefined;
const registryAddress = import.meta.env.VITE_ASSET_DISCOVERY_REGISTRY_ADDRESS as Address | undefined;

type MarketConfig = { lend: Address; asset: Address; stablecoin: Address; feed: Address };
let marketConfigs: MarketConfig[] = [];
let selectedMarketIndex = 0;
let lendAddress: Address | undefined;
let stockAddress: Address | undefined;
let usdcAddress: Address | undefined;
let feedAddress: Address | undefined;
let assetDecimals = 18;
let stablecoinDecimals = 6;

const status = document.getElementById("status")!;
const txEl = document.getElementById("tx")!;
const stressEl = document.getElementById("stress")!;
const connectBtn = document.getElementById("connect") as HTMLButtonElement;
const disconnectBtn = document.getElementById("disconnect") as HTMLButtonElement;
const faucetSection = document.getElementById("faucet")!;
const faucetStatus = document.getElementById("faucet-status")!;
const faucetStockBalance = document.getElementById("faucet-stock-balance")!;
const faucetUsdcBalance = document.getElementById("faucet-usdc-balance")!;
const faucetStockAmount = document.getElementById("faucet-stock-amount") as HTMLInputElement;
const faucetUsdcAmount = document.getElementById("faucet-usdc-amount") as HTMLInputElement;
const faucetStockBtn = document.getElementById("faucet-stock") as HTMLButtonElement;
const faucetUsdcBtn = document.getElementById("faucet-usdc") as HTMLButtonElement;

const MAX_UINT = (1n << 256n) - 1n;
let account: Address | undefined;

const set = (id: string, value: string) => {
  document.getElementById(id)!.textContent = value;
};

function usd6(v: bigint): string {
  return `$${Number(formatUnits(v, stablecoinDecimals)).toLocaleString(undefined, { maximumFractionDigits: 2 })}`;
}

function hfText(hf: bigint): string {
  if (hf === MAX_UINT) return "∞ (no debt)";
  return (Number(hf) / 1e18).toFixed(2);
}

function governanceState(state: bigint): string {
  return ["Active", "Impaired", "Recovery"][Number(state)] ?? "Unknown";
}

function impairmentText(reason: bigint): string {
  return [
    "No impairment",
    "Stale oracle",
    "Invalid oracle",
    "Oracle unavailable",
    "Collateral transfers paused",
    "Governance impairment",
  ][Number(reason)] ?? "Unknown impairment";
}

function assetStatusText(status: bigint, impaired: boolean): string {
  if (impaired) return "Impaired";
  return ["Unknown", "Discovered", "Pending review", "Approved", "Active", "Revoked", "Impaired"][Number(status)] ?? "Unknown";
}

async function load() {
  if (!import.meta.env.DEV) faucetSection.remove();
  if (!rpcUrl || (!legacyLendAddress && !registryAddress)) {
    status.textContent =
      "Set VITE_BASE_SEPOLIA_RPC_URL and either the registry address or a market address in frontend/.env, then restart `npm run dev`.";
    return;
  }
  const client = createPublicClient({ chain: baseSepolia, transport: http(rpcUrl) });
  const read = <T>(address: Address, abi: readonly unknown[], functionName: string, args?: unknown[]) =>
    client.readContract({ address, abi: abi as never, functionName: functionName as never, args: args as never }) as Promise<T>;

  if (marketConfigs.length === 0 && registryAddress) {
    const [assets, markets] = await read<[Address[], Address[]]>(registryAddress, assetDiscoveryRegistryAbi, "getActiveMarkets");
    marketConfigs = await Promise.all(markets.map(async (market, index) => ({
      lend: market,
      asset: assets[index],
      stablecoin: await read<Address>(market, stonkLendAbi, "canonicalStablecoin"),
      feed: await read<Address>(market, stonkLendAbi, "oracle"),
    })));
  }
  if (marketConfigs.length === 0 && legacyLendAddress && legacyStockAddress && legacyUsdcAddress && legacyFeedAddress) {
    marketConfigs = [{ lend: legacyLendAddress, asset: legacyStockAddress, stablecoin: legacyUsdcAddress, feed: legacyFeedAddress }];
  }
  const savedMarket = localStorage.getItem("selectedMarket");
  const savedIndex = savedMarket
    ? marketConfigs.findIndex((market) => market.lend.toLowerCase() === savedMarket.toLowerCase())
    : -1;
  const selected = marketConfigs[savedIndex >= 0 ? savedIndex : selectedMarketIndex] ?? marketConfigs[0];
  if (!selected) {
    status.textContent = "No active Isolated Markets are available.";
    return;
  }
  selectedMarketIndex = marketConfigs.indexOf(selected);
  ({ lend: lendAddress, asset: stockAddress, stablecoin: usdcAddress, feed: feedAddress } = selected);
  [assetDecimals, stablecoinDecimals] = await Promise.all([
    read<number>(stockAddress, mockUsdcAbi, "decimals"),
    read<number>(usdcAddress, mockUsdcAbi, "decimals"),
  ]);
  const marketSelect = document.getElementById("market-select") as HTMLSelectElement;
  marketSelect.replaceChildren(...marketConfigs.map((market, index) => {
    const option = document.createElement("option");
    option.value = String(index);
    option.textContent = `Market ${index + 1} — ${market.asset.slice(0, 6)}…${market.asset.slice(-4)}`;
    option.selected = index === selectedMarketIndex;
    return option;
  }));
  marketSelect.hidden = marketConfigs.length < 2;

  faucetSection.hidden = false;
  const [marketStatus, paused, governance, delay, pendingLtv, maxLtv, threshold, annualRate, governanceReason, badDebt, recoveryStatus] = await Promise.all([
    read<[bigint, bigint, boolean, boolean]>(lendAddress, stonkLendAbi, "getMarketStatus"),
    read<boolean>(stockAddress, mockStockAbi, "paused"),
    read<Address>(lendAddress, stonkLendAbi, "riskGovernance"),
    read<bigint>(lendAddress, stonkLendAbi, "governanceDelay"),
    read<[bigint, Address, bigint, boolean]>(lendAddress, stonkLendAbi, "pendingRiskChanges", [0]),
    read<bigint>(lendAddress, stonkLendAbi, "maxLtvBps"),
    read<bigint>(lendAddress, stonkLendAbi, "liquidationThresholdBps"),
    read<bigint>(lendAddress, stonkLendAbi, "annualInterestBps"),
    read<`0x${string}`>(lendAddress, stonkLendAbi, "governanceImpairmentReason"),
    read<bigint>(lendAddress, stonkLendAbi, "badDebt"),
    read<[bigint, bigint, bigint]>(lendAddress, stonkLendAbi, "badDebtRecoveryStatus"),
  ]);
  const [state, reason, oracleHealthy, transfersLive] = marketStatus;
  const marketStateEl = document.getElementById("market-state")!;
  const impaired = state !== 0n || !oracleHealthy || !transfersLive;
  if (registryAddress) {
    const [assetStatus, discoveryId, approvedOracle, registeredMarket] = await Promise.all([
      read<bigint>(registryAddress, assetDiscoveryRegistryAbi, "assetStatus", [stockAddress]),
      read<`0x${string}`>(registryAddress, assetDiscoveryRegistryAbi, "discoveryIdOf", [stockAddress]),
      read<Address>(registryAddress, assetDiscoveryRegistryAbi, "oracleOf", [stockAddress]),
      read<Address>(registryAddress, assetDiscoveryRegistryAbi, "marketOf", [stockAddress]),
    ]);
    set("a-status", assetStatusText(assetStatus, impaired));
    set("a-discovery", discoveryId === `0x${"0".repeat(64)}` ? "Not discovered" : discoveryId);
    set("a-oracle", approvedOracle === `0x${"0".repeat(40)}` ? "Not approved" : approvedOracle);
    set("a-market", registeredMarket === `0x${"0".repeat(40)}` ? "Not activated" : registeredMarket);
  } else {
    set("a-discovery", "Registry not configured");
    set("a-status", impaired ? "Impaired" : "Active (legacy deployment)");
    set("a-oracle", feedAddress ?? "—");
    set("a-market", lendAddress);
  }
  marketStateEl.classList.toggle("warn", impaired);
  set("m-state", governanceState(state));
  set("m-reason", impairmentText(reason));
  set("m-bad-debt", usd6(badDebt));
  set("m-recovery", usd6(recoveryStatus[0]));
  set(
    "m-actions",
    state === 2n
      ? "This market is in Bad Debt recovery. New exposure is blocked; Liquidity Providers may withdraw available cash and anyone may contribute bounded USDC recovery."
      : impaired
        ? "Borrowing, deposits, and withdrawals are blocked while this market is impaired. Repay remains available; governance can recover after safety conditions are restored."
      : "Deposits, borrowing, repayment, and safe withdrawals are available.",
  );
  (document.getElementById("btn-recover") as HTMLButtonElement).hidden = state !== 1n;
  (document.getElementById("btn-recover-bad-debt") as HTMLButtonElement).hidden = badDebt === 0n;
  const price = await read<bigint>(lendAddress, stonkLendAbi, "price").catch(() => 0n);
  set("m-stock", `${stockAddress} — selected Eligible Asset`);
  set("m-price", price === 0n ? "Unavailable while impaired" : `$${formatUnits(price, 8)}`);
  const [liquidity, utilization, rate] = await Promise.all([
    read<bigint>(lendAddress, stonkLendAbi, "cashLiquidity"),
    read<bigint>(lendAddress, stonkLendAbi, "utilizationBps"),
    read<bigint>(lendAddress, stonkLendAbi, "currentBorrowRateBps"),
  ]);
  set("m-liquidity", usd6(liquidity));
  set("m-utilization", `${(Number(utilization) / 100).toFixed(2)}%`);
  set("m-rate", `${(Number(rate) / 100).toFixed(2)}% APR`);
  const depositTokenInput = document.getElementById("in-deposit-token") as HTMLInputElement;
  const withdrawTokenInput = document.getElementById("in-withdraw-token") as HTMLInputElement;
  depositTokenInput.value = stockAddress;
  withdrawTokenInput.value = stockAddress;
  document.getElementById("paused")!.hidden = !paused;
  set("g-authority", governance);
  set("g-state", governanceState(state));
  set(
    "g-reason",
    reason === 0n
      ? "—"
      : reason === 5n && governanceReason !== `0x${"0".repeat(64)}`
        ? `${impairmentText(reason)} (${governanceReason})`
        : impairmentText(reason),
  );
  set("g-delay", `${Number(delay) / 86400} days`);
  set("g-pending-ltv", pendingLtv[3] ? `${Number(pendingLtv[0]) / 100}% (activates ${new Date(Number(pendingLtv[2]) * 1000).toLocaleString()})` : "None");
  set("m-ltv", `${Number(maxLtv) / 100}%`);
  set("m-threshold", `${Number(threshold) / 100}%`);
  set("m-interest", `${Number(annualRate) / 100}% APR (simple)`);
  if (!account) {
    connectBtn.hidden = false;
    disconnectBtn.hidden = true;
    document.getElementById("position")!.hidden = true;
    document.getElementById("liquidity")!.hidden = true;
    faucetStockBalance.textContent = "Connect wallet";
    faucetUsdcBalance.textContent = "Connect wallet";
    status.textContent = `Connected to ${lendAddress} on Base Sepolia. Connect a wallet to see your position.`;
    return;
  }

  connectBtn.hidden = true;
  disconnectBtn.hidden = false;
  const [stockBalance, usdcBalance] = await Promise.all([
    read<bigint>(stockAddress, mockStockAbi, "balanceOf", [account]),
    read<bigint>(usdcAddress, mockUsdcAbi, "balanceOf", [account]),
  ]);
  const [claim, available] = await Promise.all([
    read<bigint>(lendAddress, stonkLendAbi, "liquidityClaim", [account]),
    read<bigint>(lendAddress, stonkLendAbi, "availableWithdrawal", [account]),
  ]);
  faucetStockBalance.textContent = `${formatUnits(stockBalance, assetDecimals)} selected asset`;
  faucetUsdcBalance.textContent = `${formatUnits(usdcBalance, stablecoinDecimals)} canonical stablecoin`;
  const [stockCollateral, value, principal, interest, debt, hf, maxBorrow] = await read<[bigint, bigint, bigint, bigint, bigint, bigint, bigint]>(
    lendAddress, stonkLendAbi, "getMarketPosition", [account],
  );
  const liqPrice = await read<bigint>(lendAddress, stonkLendAbi, "liquidationPrice", [account]);

  set("p-collateral", `${formatUnits(stockCollateral, assetDecimals)} selected asset`);
  set("p-value", usd6(value));
  set("p-principal", usd6(principal));
  set("p-interest", usd6(interest));
  set("p-debt", usd6(debt));
  set("p-maxborrow", usd6(maxBorrow));
  set("p-liqprice", debt === 0n ? "— (no debt)" : `$${formatUnits(liqPrice, 8)}`);
  set("p-hf", hfText(hf));
  set("lp-claim", usd6(claim));
  set("lp-available", usd6(available));
  document.getElementById("liquidity")!.hidden = false;
  document.getElementById("position")!.hidden = false;

  const activeAuctionId = await read<bigint>(lendAddress, stonkLendAbi, "activeAuctionId", [account]);
  if (activeAuctionId === 0n) {
    set("a-status", "No active auction");
    set("a-borrower", "—");
    set("a-collateral", "—");
    set("a-debt", "—");
    set("a-price", "—");
    set("a-expiry", "—");
  } else {
    const auction = await read<[Address, bigint, bigint, bigint, bigint, bigint, bigint, bigint, bigint, boolean]>(
      lendAddress, stonkLendAbi, "getAuction", [activeAuctionId],
    );
    set("a-status", auction[9] ? `Active (#${activeAuctionId})` : "Closed");
    set("a-borrower", auction[0]);
    set("a-collateral", `${formatUnits(auction[2], assetDecimals)} selected asset`);
    set("a-debt", usd6(auction[3]));
    set("a-price", `$${formatUnits(auction[8], 8)}`);
    set("a-expiry", new Date(Number(auction[6]) * 1000).toLocaleString());
  }

  const bar = document.getElementById("hfbar")!;
  if (hf === MAX_UINT) {
    bar.style.width = "100%";
    bar.style.background = "#2e7d32";
  } else {
    const ratio = Number(hf) / 1e18;
    bar.style.width = `${Math.max(0, Math.min(100, ((ratio - 1) / 1) * 100))}%`;
    bar.style.background = ratio < 1 ? "#c62828" : ratio < 1.2 ? "#ef6c00" : "#2e7d32";
    document.getElementById("hf-note")!.textContent =
      ratio < 1
        ? "Health factor below 1.00 — this position can be liquidated right now."
        : ratio < 1.2
          ? "Health factor close to 1.00 — a small price fall makes this liquidatable."
          : "Health factor 1.00 = liquidatable. Below 1.00 anyone may liquidate you.";
  }
  status.textContent = `Connected to ${lendAddress} on Base Sepolia as ${account}.`;
}

async function ensureAllowance(token: Address, amount: bigint) {
  if (!account) throw new Error("Connect a wallet first.");
  const wallet = createWalletClient({ chain: baseSepolia, transport: custom(window.ethereum) });
  const client = createPublicClient({ chain: baseSepolia, transport: http(rpcUrl!) });
  const allowance = (await client.readContract({
    address: token, abi: mockUsdcAbi, functionName: "allowance", args: [account, lendAddress!],
  })) as bigint;
  if (allowance < amount) {
    txEl.textContent = "Approving token spend…";
    await wallet.writeContract({
      address: token, abi: mockUsdcAbi, functionName: "approve", args: [lendAddress!, MAX_UINT], account,
    });
  }
  return wallet;
}

async function writeLend(functionName: string, args: unknown[]) {
  if (!account || !lendAddress) throw new Error("Connect a wallet first.");
  const wallet = createWalletClient({ chain: baseSepolia, transport: custom(window.ethereum) });
  txEl.textContent = `Sending ${functionName}()…`;
  const hash = await wallet.writeContract({
    address: lendAddress, abi: stonkLendAbi, functionName: functionName as never, args: args as never, account,
  });
  txEl.textContent = `${functionName} sent — tx ${hash} (see Basescan Sepolia). Refreshing…`;
  await load();
}

function amount(id: string, decimals: number): bigint {
  const raw = (document.getElementById(id) as HTMLInputElement).value;
  if (!raw || Number(raw) <= 0) throw new Error("Enter an amount greater than zero.");
  return parseUnits(raw, decimals);
}

async function tokenAmount(id: string, token: Address): Promise<bigint> {
  const raw = (document.getElementById(id) as HTMLInputElement).value;
  if (!raw || Number(raw) <= 0) throw new Error("Enter a token amount greater than zero.");
  const client = createPublicClient({ chain: baseSepolia, transport: http(rpcUrl!) });
  const decimals = (await client.readContract({
    address: token,
    abi: mockUsdcAbi,
    functionName: "decimals",
  })) as number;
  return parseUnits(raw, decimals);
}

async function mintFromFaucet(token: Address, abi: readonly unknown[], input: HTMLInputElement, label: string, decimals: number) {
  if (!account) throw new Error("Connect a wallet first.");
  const raw = input.value;
  if (!raw || Number(raw) <= 0) throw new Error(`Enter a ${label} amount greater than zero.`);
  const value = parseUnits(raw, decimals);
  const wallet = createWalletClient({ chain: baseSepolia, transport: custom(window.ethereum) });
  const publicClient = createPublicClient({ chain: baseSepolia, transport: http(rpcUrl!) });
  faucetStatus.textContent = `Minting ${raw} ${label}…`;
  const hash = await wallet.writeContract({
    address: token,
    abi: abi as never,
    functionName: "mint",
    args: [account, value],
    account,
  });
  await publicClient.waitForTransactionReceipt({ hash });
  faucetStatus.textContent = `Minted ${raw} ${label}.`;
  await load();
}

function bind(id: string, fn: () => Promise<void>) {
  (document.getElementById(id) as HTMLButtonElement).addEventListener("click", async () => {
    try {
      await fn();
    } catch (err) {
      txEl.textContent = `Error: ${err instanceof Error ? err.message : String(err)}`;
    }
  });
}

bind("btn-deposit", async () => {
  const token = (document.getElementById("in-deposit-token") as HTMLInputElement).value as Address;
  if (!/^0x[0-9a-fA-F]{40}$/.test(token)) throw new Error("Enter a valid registered token address.");
  const amt = await tokenAmount("in-deposit", token);
  await ensureAllowance(token, amt);
  await writeLend("deposit", [token, amt]);
});
bind("btn-borrow", async () => {
  await writeLend("borrow", [amount("in-borrow", stablecoinDecimals)]);
});
bind("btn-repay", async () => {
  const amt = amount("in-repay", stablecoinDecimals);
  await ensureAllowance(usdcAddress!, amt);
  await writeLend("repay", [amt]);
});
bind("btn-repay-all", async () => {
  if (!account || !lendAddress || !rpcUrl) throw new Error("Connect a wallet first.");
  const client = createPublicClient({ chain: baseSepolia, transport: http(rpcUrl) });
  const debt = (await client.readContract({
    address: lendAddress, abi: stonkLendAbi, functionName: "debtWithInterest", args: [account],
  })) as bigint;
  if (debt === 0n) throw new Error("No debt to repay.");
  await ensureAllowance(usdcAddress!, debt);
  await writeLend("repay", [debt]);
});
bind("btn-supply", async () => {
  const amt = amount("in-supply", stablecoinDecimals);
  await ensureAllowance(usdcAddress!, amt);
  await writeLend("supply", [amt]);
});
bind("btn-withdraw-liquidity", async () => {
  await writeLend("withdrawLiquidity", [amount("in-withdraw-liquidity", stablecoinDecimals)]);
});
bind("btn-withdraw", async () => {
  const token = (document.getElementById("in-withdraw-token") as HTMLInputElement).value as Address;
  if (!/^0x[0-9a-fA-F]{40}$/.test(token)) throw new Error("Enter a valid registered token address.");
  await writeLend("withdraw", [token, await tokenAmount("in-withdraw", token)]);
});
bind("btn-recover", async () => {
  await writeLend("recoverMarket", []);
});
bind("btn-recover-bad-debt", async () => {
  const amt = amount("in-recovery", stablecoinDecimals);
  await ensureAllowance(usdcAddress!, amt);
  await writeLend("recoverBadDebt", [amt]);
});
bind("btn-start-auction", async () => {
  const borrowerInput = (document.getElementById("in-auction-borrower") as HTMLInputElement).value;
  const borrowerAddress = (borrowerInput || account) as Address;
  if (!/^0x[0-9a-fA-F]{40}$/.test(borrowerAddress)) throw new Error("Enter a valid borrower address.");
  const collateral = await tokenAmount("in-auction-collateral", stockAddress!);
  await writeLend("startAuction", [borrowerAddress, collateral]);
});
bind("btn-buy-auction", async () => {
  const borrowerAddress = (document.getElementById("in-auction-borrower") as HTMLInputElement).value as Address;
  if (!/^0x[0-9a-fA-F]{40}$/.test(borrowerAddress)) throw new Error("Enter a valid borrower address.");
  const client = createPublicClient({ chain: baseSepolia, transport: http(rpcUrl!) });
  const auctionId = (await client.readContract({
    address: lendAddress!, abi: stonkLendAbi, functionName: "activeAuctionId", args: [borrowerAddress],
  })) as bigint;
  if (auctionId === 0n) throw new Error("Enter a borrower with an active auction first.");
  const collateral = await tokenAmount("in-auction-buy", stockAddress!);
  const auction = (await client.readContract({
    address: lendAddress!, abi: stonkLendAbi, functionName: "getAuction", args: [auctionId],
  })) as readonly [Address, bigint, bigint, bigint, bigint, bigint, bigint, bigint, bigint, boolean];
  const price = auction[8];
  const payment = (collateral * price) / 10n ** 18n / 100n;
  await ensureAllowance(usdcAddress!, payment);
  await writeLend("buyAuction", [auctionId, collateral]);
});
bind("btn-expire-auction", async () => {
  const borrowerAddress = (document.getElementById("in-auction-borrower") as HTMLInputElement).value as Address;
  if (!/^0x[0-9a-fA-F]{40}$/.test(borrowerAddress)) throw new Error("Enter a valid borrower address.");
  const client = createPublicClient({ chain: baseSepolia, transport: http(rpcUrl!) });
  const auctionId = (await client.readContract({
    address: lendAddress!, abi: stonkLendAbi, functionName: "activeAuctionId", args: [borrowerAddress],
  })) as bigint;
  if (auctionId === 0n) throw new Error("No active auction for that borrower.");
  await writeLend("expireAuction", [auctionId]);
});
// Stress scenario: move the mock feed and pause the mock token.
// Only the mock owner's wallet can call these — anyone else gets a revert.
bind("btn-gap", async () => {
  if (!account || !feedAddress || !rpcUrl) throw new Error("Connect a wallet first.");
  const client = createPublicClient({ chain: baseSepolia, transport: http(rpcUrl) });
  const price = (await client.readContract({
    address: feedAddress, abi: mockPriceFeedAbi, functionName: "price",
  })) as bigint;
  const gap = (price * 70n) / 100n;
  const wallet = createWalletClient({ chain: baseSepolia, transport: custom(window.ethereum) });
  stressEl.textContent = "Simulating overnight gap −30%…";
  const hash = await wallet.writeContract({
    address: feedAddress, abi: mockPriceFeedAbi, functionName: "setPrice", args: [gap], account,
  });
  stressEl.textContent = `Price dropped to $${formatUnits(gap, 8)} — tx ${hash}. Positions borrowed at max LTV are now liquidatable.`;
  await load();
});
bind("btn-restore", async () => {
  if (!account || !feedAddress) throw new Error("Connect a wallet first.");
  const wallet = createWalletClient({ chain: baseSepolia, transport: custom(window.ethereum) });
  const hash = await wallet.writeContract({
    address: feedAddress, abi: mockPriceFeedAbi, functionName: "setPrice", args: [250n * 10n ** 8n], account,
  });
  stressEl.textContent = `Price restored to $250 — tx ${hash}.`;
  await load();
});
bind("btn-pause", async () => {
  if (!account || !stockAddress) throw new Error("Connect a wallet first.");
  const wallet = createWalletClient({ chain: baseSepolia, transport: custom(window.ethereum) });
  const hash = await wallet.writeContract({
    address: stockAddress, abi: mockStockAbi, functionName: "pause", account,
  });
  stressEl.textContent = `Transfers paused — tx ${hash}. Deposit, borrow, withdraw and liquidation are now blocked.`;
  await load();
});
bind("btn-unpause", async () => {
  if (!account || !stockAddress) throw new Error("Connect a wallet first.");
  const wallet = createWalletClient({ chain: baseSepolia, transport: custom(window.ethereum) });
  const hash = await wallet.writeContract({
    address: stockAddress, abi: mockStockAbi, functionName: "unpause", account,
  });
  stressEl.textContent = `Transfers live again — tx ${hash}.`;
  await load();
});

connectBtn.addEventListener("click", async () => {
  if (typeof window.ethereum === "undefined") {
    txEl.textContent = "No wallet found — install MetaMask (or another injected wallet).";
    return;
  }
  try {
    const wallet = createWalletClient({ chain: baseSepolia, transport: custom(window.ethereum) });
    [account] = await wallet.requestAddresses();
    txEl.textContent = `Connected as ${account}.`;
    await load();
  } catch (err) {
    txEl.textContent = `Wallet error: ${err instanceof Error ? err.message : String(err)}`;
  }
});

disconnectBtn.addEventListener("click", async () => {
  account = undefined;
  txEl.textContent = "Wallet disconnected from this app.";
  await load();
});

(document.getElementById("market-select") as HTMLSelectElement).addEventListener("change", async (event) => {
  selectedMarketIndex = Number((event.target as HTMLSelectElement).value);
  localStorage.setItem("selectedMarket", marketConfigs[selectedMarketIndex].lend);
  txEl.textContent = "Switched market. Refreshing market-local state…";
  await load();
});

faucetStockBtn.addEventListener("click", async () => {
  try {
    await mintFromFaucet(stockAddress!, mockStockAbi, faucetStockAmount, "selected asset", assetDecimals);
  } catch (err) {
    faucetStatus.textContent = `Faucet error: ${err instanceof Error ? err.message : String(err)}`;
  }
});

faucetUsdcBtn.addEventListener("click", async () => {
  try {
    await mintFromFaucet(usdcAddress!, mockUsdcAbi, faucetUsdcAmount, "canonical stablecoin", stablecoinDecimals);
  } catch (err) {
    faucetStatus.textContent = `Faucet error: ${err instanceof Error ? err.message : String(err)}`;
  }
});

declare global {
  interface Window {
    // Injected wallet provider (MetaMask etc.); typed loosely on purpose.
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    ethereum?: any;
  }
}

void load();
