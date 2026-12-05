import {
  createPublicClient,
  createWalletClient,
  custom,
  formatUnits,
  http,
  parseUnits,
  defineChain,
  type Address,
} from "viem";
import { mockUsdcAbi, stonkLendAbi } from "./abi";
import { assetDiscoveryRegistryAbi } from "./assetDiscoveryRegistryAbi";

const chainId = Number(import.meta.env.VITE_CHAIN_ID || "8453");
const rpcUrl = (import.meta.env.VITE_RPC_URL || import.meta.env.VITE_BASE_SEPOLIA_RPC_URL ||
  (chainId === 84532 ? "https://sepolia.base.org" : "https://mainnet.base.org")) as string;
const appChain = defineChain({
  id: chainId,
  name: chainId === 31337 ? "Anvil Base Fork" : chainId === 84532 ? "Base Sepolia" : "Base",
  nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
  rpcUrls: { default: { http: [rpcUrl] } },
});
const registryAddress = import.meta.env.VITE_ASSET_DISCOVERY_REGISTRY_ADDRESS as Address | undefined;

type MarketConfig = { lend: Address; asset: Address; stablecoin: Address; symbol: string; name: string };
type CatalogEntry = {
  asset: Address;
  symbol: string;
  name: string;
  oracle: Address;
  market: Address;
  status: number;
  decimals: number;
};
let marketConfigs: MarketConfig[] = [];
let catalogEntries: CatalogEntry[] = [];
let selectedMarketIndex = 0;
let lendAddress: Address | undefined;
let stockAddress: Address | undefined;
let usdcAddress: Address | undefined;
let assetDecimals = 18;
let stablecoinDecimals = 6;
let walletUsdcBalance = 0n;
let manageLimits = { deposit: 0n, borrow: 0n, repay: 0n, withdraw: 0n };

const status = document.getElementById("status")!;
const txEl = document.getElementById("tx")!;
const connectBtn = document.getElementById("connect") as HTMLButtonElement;
const chooseWalletBtn = document.getElementById("choose-wallet") as HTMLButtonElement;
const disconnectBtn = document.getElementById("disconnect") as HTMLButtonElement;
const switchNetworkBtn = document.getElementById("switch-network") as HTMLButtonElement;
const registryStatus = document.getElementById("registry-status")!;
const walletStatus = document.getElementById("wallet-status")!;
const networkBadge = document.getElementById("network-badge")!;
const statusNotice = document.getElementById("status-notice")!;
const txNotice = document.getElementById("tx-notice")!;

const MAX_UINT = (1n << 256n) - 1n;
let account: Address | undefined;
let selectedRole = localStorage.getItem("selectedRole") === "liquidity" ? "liquidity" : "borrower";

const noticeTimers = new WeakMap<HTMLElement, number>();

function refreshNotice(element: HTMLElement, toast: HTMLElement, duration: number) {
  if (!element.textContent?.trim()) {
    toast.hidden = true;
    return;
  }
  toast.hidden = false;
  toast.dataset.dismissed = "false";
  const existingTimer = noticeTimers.get(toast);
  if (existingTimer) window.clearTimeout(existingTimer);
  noticeTimers.set(toast, window.setTimeout(() => {
    toast.hidden = true;
  }, duration));
}

for (const [element, toast, duration] of [
  [status, statusNotice, 8000],
  [txEl, txNotice, 6500],
] as const) {
  new MutationObserver(() => refreshNotice(element, toast, duration)).observe(element, {
    attributes: true,
    childList: true,
    subtree: true,
  });
  refreshNotice(element, toast, duration);
}

document.querySelectorAll<HTMLButtonElement>(".notice-dismiss").forEach((button) => {
  button.addEventListener("click", () => {
    const toast = button.closest<HTMLElement>(".notice-toast");
    if (!toast) return;
    toast.hidden = true;
    toast.dataset.dismissed = "true";
    const timer = noticeTimers.get(toast);
    if (timer) window.clearTimeout(timer);
  });
});

const set = (id: string, value: string) => {
  document.getElementById(id)!.textContent = value;
};

function updateWalletControls() {
  const connected = Boolean(account);
  connectBtn.hidden = connected;
  chooseWalletBtn.hidden = !connected;
  disconnectBtn.hidden = !connected;
  if (!connected) switchNetworkBtn.hidden = true;
}

function usd6(v: bigint): string {
  return `$${Number(formatUnits(v, stablecoinDecimals)).toLocaleString(undefined, { maximumFractionDigits: 2 })}`;
}

function valueInStablecoin(amount: bigint, price: bigint, oracleDecimals: number): bigint {
  if (amount === 0n || price === 0n) return 0n;
  let valueAtOracleDecimals = (amount * price) / (10n ** BigInt(assetDecimals));
  if (oracleDecimals > 8) {
    valueAtOracleDecimals /= 10n ** BigInt(oracleDecimals - 8);
  } else {
    valueAtOracleDecimals *= 10n ** BigInt(8 - oracleDecimals);
  }
  return (valueAtOracleDecimals * (10n ** BigInt(stablecoinDecimals))) / 10n ** 8n;
}

function collateralRequiredForDebt(
  debt: bigint,
  maxLtvBps: bigint,
  price: bigint,
  assetDecimalsForMarket: number,
  stablecoinDecimalsForMarket: number,
  oracleDecimals: number,
): bigint {
  if (debt === 0n || maxLtvBps === 0n || price === 0n) return 0n;
  const requiredStablecoinValue = (debt * 10_000n) / maxLtvBps;
  let valueAtOracleDecimals = (requiredStablecoinValue * 10n ** 8n) / 10n ** BigInt(stablecoinDecimalsForMarket);
  if (oracleDecimals > 8) {
    valueAtOracleDecimals *= 10n ** BigInt(oracleDecimals - 8);
  } else {
    valueAtOracleDecimals /= 10n ** BigInt(8 - oracleDecimals);
  }
  return (valueAtOracleDecimals * 10n ** BigInt(assetDecimalsForMarket)) / price;
}

function hfText(hf: bigint): string {
  if (hf === MAX_UINT) return "∞ (no debt)";
  return (Number(hf) / 1e18).toFixed(2);
}

function updateSupplyCapacity() {
  const note = document.getElementById("supply-capacity")!;
  const input = document.getElementById("in-supply") as HTMLInputElement;
  note.classList.remove("capacity-limited");
  if (!account) {
    note.textContent = "Connect a wallet to see how much USDC you can supply.";
    return;
  }
  const raw = input.value.trim();
  if (!raw) {
    note.textContent = `Maximum available to supply: ${usd6(walletUsdcBalance)}.`;
    return;
  }
  try {
    const entered = parseUnits(raw, stablecoinDecimals);
    if (entered > walletUsdcBalance) {
      note.textContent = `Maximum available to supply: ${usd6(walletUsdcBalance)}. Insufficient USDC by ${usd6(entered - walletUsdcBalance)}.`;
      note.classList.add("capacity-limited");
    } else {
      note.textContent = `Maximum available to supply: ${usd6(walletUsdcBalance)}. Remaining after supply: ${usd6(walletUsdcBalance - entered)}.`;
    }
  } catch {
    note.textContent = `Maximum available to supply: ${usd6(walletUsdcBalance)}.`;
  }
}

function valueInUsd8(amount: bigint, price: bigint, oracleDecimals: number): bigint {
  if (amount === 0n || price === 0n) return 0n;
  const valueAtOracleDecimals = (amount * price) / (10n ** BigInt(assetDecimals));
  if (oracleDecimals > 8) {
    return valueAtOracleDecimals / (10n ** BigInt(oracleDecimals - 8));
  }
  return valueAtOracleDecimals * (10n ** BigInt(8 - oracleDecimals));
}

function maxSafeWithdrawal(collateral: bigint, debt: bigint, threshold: bigint, price: bigint, oracleDecimals: number): bigint {
  if (collateral === 0n || debt === 0n || price === 0n) return collateral;
  let low = 0n;
  let high = collateral;
  const requiredValue = debt * 100n * 10_000n;
  while (low < high) {
    const candidate = (low + high + 1n) / 2n;
    const remaining = collateral - candidate;
    if (valueInUsd8(remaining, price, oracleDecimals) * threshold >= requiredValue) {
      low = candidate;
    } else {
      high = candidate - 1n;
    }
  }
  return low;
}

function updateActionCapacity(
  inputId: string,
  noteId: string,
  decimals: number,
  maximum: bigint,
  label: string,
) {
  const note = document.getElementById(noteId)!;
  const input = document.getElementById(inputId) as HTMLInputElement;
  note.classList.remove("capacity-limited");
  input.classList.remove("input-invalid");
  if (!account) {
    note.textContent = `Connect a wallet to see the maximum ${label}.`;
    return;
  }
  const maximumText = formatUnits(maximum, decimals);
  const raw = input.value.trim();
  if (!raw) {
    note.textContent = `Maximum ${label}: ${maximumText}.`;
    return;
  }
  try {
    const entered = parseUnits(raw, decimals);
    if (entered > maximum) {
      note.textContent = `Maximum ${label}: ${maximumText}. Entered amount exceeds the limit.`;
      note.classList.add("capacity-limited");
      input.classList.add("input-invalid");
    } else {
      note.textContent = `Maximum ${label}: ${maximumText}.`;
    }
  } catch {
    note.textContent = `Maximum ${label}: ${maximumText}.`;
  }
}

function updateBorrowInputState() {
  const note = document.getElementById("borrow-capacity")!;
  const input = document.getElementById("in-borrow") as HTMLInputElement;
  note.classList.remove("capacity-limited");
  input.classList.remove("input-invalid");
  if (!account || !input.value.trim()) return;
  try {
    if (parseUnits(input.value.trim(), stablecoinDecimals) > manageLimits.borrow) {
      note.classList.add("capacity-limited");
      input.classList.add("input-invalid");
    }
  } catch {
    // The amount validator reports malformed input when the action is submitted.
  }
}

function updateManageBorrowingCapacity() {
  updateActionCapacity("in-deposit", "deposit-capacity", assetDecimals, manageLimits.deposit, "deposit");
  updateActionCapacity("in-repay", "repay-capacity", stablecoinDecimals, manageLimits.repay, "repay");
  updateActionCapacity("in-withdraw", "withdraw-capacity", assetDecimals, manageLimits.withdraw, "withdraw");
  updateBorrowInputState();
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

function assetStatusText(status: bigint | number, impaired: boolean): string {
  if (impaired) return "Impaired";
  return ["Unknown", "Eligible", "Active", "Revoked", "Impaired"][Number(status)] ?? "Unknown";
}

function networkName(): string {
  return chainId === 31337
    ? "Local Base fork"
    : chainId === 84532
      ? "Base Sepolia"
      : chainId === 8453
        ? "Base Mainnet"
        : `Chain ${chainId}`;
}

function chainIdHex(value: number): string {
  return `0x${value.toString(16)}`;
}

function zeroAddress(address: Address): boolean {
  return address === `0x${"0".repeat(40)}`;
}

async function renderCatalog(
  read: <T>(address: Address, abi: readonly unknown[], functionName: string, args?: unknown[]) => Promise<T>,
) {
  const list = document.getElementById("catalog-list")!;
  const empty = document.getElementById("catalog-empty")!;
  const count = document.getElementById("catalog-count")!;
  //count.textContent = `${catalogEntries.length} cataloged`;
  if (catalogEntries.length === 0) {
    empty.textContent = "No cataloged assets are available from this registry.";
    return;
  }
  const balances = account
    ? await Promise.all(catalogEntries.map((entry) => read<bigint>(entry.asset, mockUsdcAbi, "balanceOf", [account])))
    : catalogEntries.map(() => 0n);
  const stablecoin = await read<Address>(registryAddress!, assetDiscoveryRegistryAbi, "canonicalStablecoin");
  const stablecoinBalance = account
    ? await read<bigint>(stablecoin, mockUsdcAbi, "balanceOf", [account])
    : 0n;
  const stablecoinDecimals = await read<number>(stablecoin, mockUsdcAbi, "decimals");
  const availability = await Promise.all(catalogEntries.map(async (entry) => {
    if (entry.status !== 2 || zeroAddress(entry.market)) return undefined;
    const [totalCollateral, cashLiquidity, totalPrincipal, maxLtv, price, oracleDecimals] = await Promise.all([
      read<bigint>(entry.asset, mockUsdcAbi, "balanceOf", [entry.market]),
      read<bigint>(entry.market, stonkLendAbi, "cashLiquidity"),
      read<bigint>(entry.market, stonkLendAbi, "totalPrincipal"),
      read<bigint>(entry.market, stonkLendAbi, "maxLtvBps"),
      read<bigint>(entry.market, stonkLendAbi, "price").catch(() => 0n),
      read<number>(entry.market, stonkLendAbi, "oracleDecimals"),
    ]);
    const encumberedCollateral = collateralRequiredForDebt(
      totalPrincipal,
      maxLtv,
      price,
      entry.decimals,
      stablecoinDecimals,
      oracleDecimals,
    );
    return {
      collateral: totalCollateral > encumberedCollateral ? totalCollateral - encumberedCollateral : 0n,
      liquidity: cashLiquidity,
    };
  }));
  //document.getElementById("usdc-balance")!.textContent = account ? formatUnits(stablecoinBalance, stablecoinDecimals) : "connect wallet";
  list.replaceChildren();
  const savedMarket = localStorage.getItem("selectedMarket");
  for (const [index, entry] of catalogEntries.entries()) {
    const balance = balances[index];
    const row = document.createElement("div");
    row.className = "catalog-row";
    const details = document.createElement("div");
    const marketAvailability = availability[index];
    const availabilityText = marketAvailability
      ? `<span class="market-availability">Available: ${formatUnits(marketAvailability.collateral, entry.decimals)} ${entry.symbol} collateral · ${formatUnits(marketAvailability.liquidity, stablecoinDecimals)} USDC liquidity</span>`
      : `<span class="market-availability">Available once this market is activated</span>`;
    details.innerHTML = `<strong>${entry.symbol}</strong><span>${entry.name} · ${assetStatusText(entry.status, false)}</span>${availabilityText}`;
    const balanceEl = document.createElement("span");
    balanceEl.className = "catalog-balance";
    balanceEl.textContent = account ? `${formatUnits(balance, entry.decimals)} ${entry.symbol}` : "Connect wallet";
    const action = document.createElement("button");
    const active = entry.status === 2 && !zeroAddress(entry.market);
    const canActivate = entry.status === 1 && zeroAddress(entry.market);
    const isSelected = active && savedMarket?.toLowerCase() === entry.market.toLowerCase();
    if (isSelected) row.classList.add("market-selected");
    action.className = "button " + (canActivate ? "button-primary" : "");
    action.type = "button";
    action.textContent = canActivate ? "Activate market" : isSelected ? "Selected" : active ? "Switch to market" : assetStatusText(entry.status, false);
    action.disabled = (!canActivate && !active) || isSelected;
    action.addEventListener("click", async () => {
      try {
        if (canActivate) {
          await activateMarket(entry.asset);
          closeMarketPicker();
        } else {
          const index = marketConfigs.findIndex((market) => market.lend.toLowerCase() === entry.market.toLowerCase());
          if (index >= 0) {
            selectedMarketIndex = index;
            localStorage.setItem("selectedMarket", entry.market);
            txEl.textContent = `Selected ${entry.symbol} market.`;
            closeMarketPicker();
            await load();
          }
        }
      } catch (err) {
        txEl.textContent = `Error: ${err instanceof Error ? err.message : String(err)}`;
      }
    });
    row.append(details, balanceEl, action);
    list.append(row);
  }
  empty.hidden = true;
}

const marketPicker = document.getElementById("market-picker") as HTMLDialogElement;
const openMarketPicker = () => {
  if (typeof marketPicker.showModal === "function") {
    marketPicker.showModal();
  } else {
    marketPicker.setAttribute("open", "");
  }
};
const closeMarketPicker = () => {
  if (marketPicker.open) marketPicker.close();
};

document.getElementById("open-market-picker")!.addEventListener("click", openMarketPicker);
document.getElementById("empty-market-action")!.addEventListener("click", openMarketPicker);
document.getElementById("close-market-picker")!.addEventListener("click", closeMarketPicker);
marketPicker.addEventListener("click", (event) => {
  if (event.target === marketPicker) closeMarketPicker();
});

const marketDetails = document.getElementById("market-details")!;
const marketDetailsToggle = document.getElementById("toggle-market-details") as HTMLButtonElement;
marketDetailsToggle.addEventListener("click", () => {
  const expanded = marketDetails.hidden;
  marketDetails.hidden = !expanded;
  marketDetailsToggle.setAttribute("aria-expanded", String(expanded));
  marketDetailsToggle.textContent = expanded ? "Hide market details" : "Show market details";
});

async function load() {
  networkBadge.textContent = networkName().toUpperCase();
  registryStatus.textContent = registryAddress ? "Connecting…" : "Not configured";
  walletStatus.textContent = account ? `${account.slice(0, 6)}…${account.slice(-4)}` : "Not connected";
  updateWalletControls();
  if (!rpcUrl || !registryAddress) {
    status.textContent =
      "Set VITE_RPC_URL, VITE_CHAIN_ID, and VITE_ASSET_DISCOVERY_REGISTRY_ADDRESS in frontend/.env, then restart `npm run dev`.";
    return;
  }
  const client = createPublicClient({ chain: appChain, transport: http(rpcUrl) });
  const read = <T>(address: Address, abi: readonly unknown[], functionName: string, args?: unknown[]) =>
    client.readContract({ address, abi: abi as never, functionName: functionName as never, args: args as never }) as Promise<T>;

  if (catalogEntries.length === 0 && registryAddress) {
    try {
      const [assets, symbols, names, oracles, markets, statuses] =
        await read<[Address[], string[], string[], Address[], Address[], number[]]>(
          registryAddress, assetDiscoveryRegistryAbi, "getCatalog",
        );
      catalogEntries = await Promise.all(assets.map(async (asset, index) => ({
        asset,
        symbol: symbols[index],
        name: names[index],
        oracle: oracles[index],
        market: markets[index],
        status: statuses[index],
        decimals: await read<number>(asset, mockUsdcAbi, "decimals"),
      })));
      marketConfigs = await Promise.all(
        catalogEntries.filter((entry) => entry.status === 2 && !zeroAddress(entry.market)).map(async (entry) => ({
          lend: entry.market,
          asset: entry.asset,
          stablecoin: await read<Address>(entry.market, stonkLendAbi, "canonicalStablecoin"),
          symbol: entry.symbol,
          name: entry.name,
        })),
      );
      registryStatus.textContent = "Connected";
      registryStatus.className = "status-value status-good";
    } catch (err) {
      registryStatus.textContent = "Unavailable";
      registryStatus.className = "status-value status-bad";
      throw new Error(`Asset Discovery unavailable: ${err instanceof Error ? err.message : String(err)}`);
    }
  }
  registryStatus.textContent = "Connected";
  registryStatus.className = "status-value status-good";
  try {
    await renderCatalog(read);
  } catch (err) {
    txEl.textContent = `Wallet balance scan unavailable: ${err instanceof Error ? err.message : String(err)}`;
  }
  const savedMarket = localStorage.getItem("selectedMarket");
  const savedIndex = savedMarket
    ? marketConfigs.findIndex((market) => market.lend.toLowerCase() === savedMarket.toLowerCase())
    : -1;
  const selected = savedIndex >= 0 ? marketConfigs[savedIndex] : undefined;
  const marketContent = document.getElementById("market-content")!;
  const noMarketState = document.getElementById("no-market-state")!;
  const marketRoleSwitcher = document.getElementById("market-role-switcher")!;
  if (!selected) {
    localStorage.removeItem("selectedMarket");
    marketContent.hidden = true;
    noMarketState.hidden = false;
    marketRoleSwitcher.hidden = true;
    set("market-context-action", "Choose market →");
    set("selected-market-name", "No market selected");
    document.getElementById("selected-market-name")!.classList.remove("is-selected");
    set("selected-market-detail", "Choose a market to see its risk, liquidity, and borrowing context.");
    set("dialog-selected-market", "No market selected yet");
    document.getElementById("position")!.hidden = true;
    document.getElementById("liquidity")!.hidden = true;
    status.textContent = marketConfigs.length === 0
      ? `No active markets yet on ${networkName()}. Activate a cataloged asset to create one.`
      : "Choose a market to load its isolated lending dashboard.";
    return;
  }
  selectedMarketIndex = marketConfigs.indexOf(selected);
  ({ lend: lendAddress, asset: stockAddress, stablecoin: usdcAddress } = selected);
  marketContent.hidden = false;
  noMarketState.hidden = true;
  marketRoleSwitcher.hidden = false;
  set("market-context-action", "Change market →");
  set("selected-market-name", `${selected.symbol} market`);
  document.getElementById("selected-market-name")!.classList.add("is-selected");
  set("selected-market-detail", `${selected.name} · isolated market · ${networkName()}`);
  set("dialog-selected-market", `Currently selected: ${selected.symbol} market`);
  [assetDecimals, stablecoinDecimals] = await Promise.all([
    read<number>(stockAddress, mockUsdcAbi, "decimals"),
    read<number>(usdcAddress, mockUsdcAbi, "decimals"),
  ]);
  const [marketStatus, governance, delay, pendingLtv, maxLtv, threshold, annualRate, governanceReason, badDebt, recoveryStatus, oracleDecimals] = await Promise.all([
    read<[bigint, bigint, boolean, boolean]>(lendAddress, stonkLendAbi, "getMarketStatus"),
    read<Address>(lendAddress, stonkLendAbi, "riskGovernance"),
    read<bigint>(lendAddress, stonkLendAbi, "governanceDelay"),
    read<[bigint, Address, bigint, boolean]>(lendAddress, stonkLendAbi, "pendingRiskChanges", [0]),
    read<bigint>(lendAddress, stonkLendAbi, "maxLtvBps"),
    read<bigint>(lendAddress, stonkLendAbi, "liquidationThresholdBps"),
    read<bigint>(lendAddress, stonkLendAbi, "annualInterestBps"),
    read<`0x${string}`>(lendAddress, stonkLendAbi, "governanceImpairmentReason"),
    read<bigint>(lendAddress, stonkLendAbi, "badDebt"),
    read<[bigint, bigint, bigint]>(lendAddress, stonkLendAbi, "badDebtRecoveryStatus"),
    read<number>(lendAddress, stonkLendAbi, "oracleDecimals"),
  ]);
  const [state, reason, oracleHealthy, transfersLive] = marketStatus;
  const marketStateEl = document.getElementById("market-state")!;
  const impaired = Number(state) != 0 || !oracleHealthy || !transfersLive;
  marketStateEl.hidden = !impaired;
  marketStateEl.style.display = impaired ? "" : "none";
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
    updateWalletControls();
    document.getElementById("position")!.hidden = true;
    document.getElementById("liquidity")!.hidden = true;
    walletUsdcBalance = 0n;
    manageLimits = { deposit: 0n, borrow: 0n, repay: 0n, withdraw: 0n };
    updateManageBorrowingCapacity();
    updateSupplyCapacity();
    const borrowCapacity = document.getElementById("borrow-capacity")!;
    borrowCapacity.textContent = "Connect a wallet to see how much you can borrow.";
    borrowCapacity.classList.remove("capacity-limited");
    status.textContent = `Connected to ${lendAddress} on ${networkName()}. Connect a wallet to see your position.`;
    applyRoleView();
    return;
  }

  const walletChainId = typeof window.ethereum?.request === "function"
    ? await window.ethereum.request({ method: "eth_chainId" }) as string
    : `0x${chainId.toString(16)}`;
  if (chainIdHex(chainId) !== walletChainId.toLowerCase()) {
    walletStatus.textContent = `Wrong network · ${walletChainId}`;
    walletStatus.className = "status-value status-bad";
    switchNetworkBtn.hidden = false;
  } else {
    walletStatus.textContent = `${account.slice(0, 6)}…${account.slice(-4)} · ${networkName()}`;
    walletStatus.className = "status-value status-good";
    switchNetworkBtn.hidden = true;
  }

  updateWalletControls();
  const [stockBalance, usdcBalance] = await Promise.all([
    read<bigint>(stockAddress, mockUsdcAbi, "balanceOf", [account]),
    read<bigint>(usdcAddress, mockUsdcAbi, "balanceOf", [account]),
  ]);
  walletUsdcBalance = usdcBalance;
  const [claim, available] = await Promise.all([
    read<bigint>(lendAddress, stonkLendAbi, "liquidityClaim", [account]),
    read<bigint>(lendAddress, stonkLendAbi, "availableWithdrawal", [account]),
  ]);
  const [stockCollateral, value, principal, interest, debt, hf, maxBorrow] = await read<[bigint, bigint, bigint, bigint, bigint, bigint, bigint]>(
    lendAddress, stonkLendAbi, "getMarketPosition", [account],
  );
  const liqPrice = await read<bigint>(lendAddress, stonkLendAbi, "liquidationPrice", [account]);
  const walletCollateralValue = valueInStablecoin(stockBalance, price, oracleDecimals);
  const walletTheoreticalBorrow = (walletCollateralValue * maxLtv) / 10_000n;
  const theoreticalAfterDeposit = maxBorrow + walletTheoreticalBorrow;
  const borrowableNow = maxBorrow < liquidity ? maxBorrow : liquidity;
  manageLimits = {
    deposit: stockBalance,
    borrow: borrowableNow,
    repay: debt,
    withdraw: maxSafeWithdrawal(stockCollateral, debt, threshold, price, oracleDecimals),
  };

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
  updateManageBorrowingCapacity();
  updateSupplyCapacity();
  const borrowCapacity = document.getElementById("borrow-capacity")!;
  if (stockCollateral === 0n) {
    borrowCapacity.textContent =
      `Available to borrow now: ${usd6(borrowableNow)}. Deposit the selected B20 asset first. ` +
      `Your wallet balance could support up to ${usd6(walletTheoreticalBorrow)} after deposit.`;
    borrowCapacity.classList.remove("capacity-limited");
  } else {
    const liquidityLimited = liquidity < maxBorrow;
    borrowCapacity.textContent =
      `Available to borrow: ${usd6(borrowableNow)}. ` +
      `Deposited collateral supports ${usd6(maxBorrow)} more; wallet-held B20 could add up to ` +
      `${usd6(walletTheoreticalBorrow)} after deposit (theoretical total ${usd6(theoreticalAfterDeposit)}).` +
      (liquidityLimited ? ` Market liquidity currently limits borrowing to ${usd6(liquidity)}.` : "");
    borrowCapacity.classList.toggle("capacity-limited", liquidityLimited);
  }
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
  status.textContent = `Connected to ${lendAddress} on ${networkName()} as ${account}.`;
  applyRoleView();
}

function applyRoleView() {
  document.querySelectorAll<HTMLElement>("[data-view]").forEach((element) => {
    const view = element.dataset.view;
    element.hidden = view !== "common" && view !== selectedRole;
  });
  document.querySelectorAll<HTMLButtonElement>(".role-button").forEach((button) => {
    const active = button.dataset.role === selectedRole;
    button.classList.toggle("active", active);
    button.setAttribute("aria-pressed", String(active));
  });
}

async function ensureAllowance(token: Address, amount: bigint) {
  if (!account) throw new Error("Connect a wallet first.");
  const wallet = createWalletClient({ chain: appChain, transport: custom(window.ethereum) });
  const client = createPublicClient({ chain: appChain, transport: http(rpcUrl) });
  const allowance = (await client.readContract({
    address: token, abi: mockUsdcAbi, functionName: "allowance", args: [account, lendAddress!],
  })) as bigint;
  if (allowance < amount) {
    txEl.textContent = "Approving token spend…";
    const approvalHash = await wallet.writeContract({
      address: token, abi: mockUsdcAbi, functionName: "approve", args: [lendAddress!, MAX_UINT], account,
    });
    await client.waitForTransactionReceipt({ hash: approvalHash });
  }
  return wallet;
}

async function writeLend(functionName: string, args: unknown[]) {
  if (!account || !lendAddress) throw new Error("Connect a wallet first.");
  const wallet = createWalletClient({ chain: appChain, transport: custom(window.ethereum) });
  const client = createPublicClient({ chain: appChain, transport: http(rpcUrl) });
  const { request } = await client.simulateContract({
    address: lendAddress,
    abi: stonkLendAbi,
    functionName: functionName as never,
    args: args as never,
    account,
  });
  txEl.textContent = `Sending ${functionName}()…`;
  const hash = await wallet.writeContract(request);
  txEl.textContent = `${functionName} sent — tx ${hash}. Refreshing…`;
  await client.waitForTransactionReceipt({ hash });
  await load();
}

async function activateMarket(asset: Address) {
  if (!account || !registryAddress) throw new Error("Connect a wallet first.");
  const wallet = createWalletClient({ chain: appChain, transport: custom(window.ethereum) });
  const client = createPublicClient({ chain: appChain, transport: http(rpcUrl) });
  txEl.textContent = "Activating isolated market…";
  const hash = await wallet.writeContract({
    address: registryAddress,
    abi: assetDiscoveryRegistryAbi,
    functionName: "activateMarket",
    args: [asset],
    account,
  });
  await client.waitForTransactionReceipt({ hash });
  const market = await client.readContract({
    address: registryAddress,
    abi: assetDiscoveryRegistryAbi,
    functionName: "marketOf",
    args: [asset],
  }) as Address;
  localStorage.setItem("selectedMarket", market);
  txEl.textContent = `Market activated for ${asset}. Refreshing…`;
  catalogEntries = [];
  marketConfigs = [];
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
  const client = createPublicClient({ chain: appChain, transport: http(rpcUrl) });
  const decimals = (await client.readContract({
    address: token,
    abi: mockUsdcAbi,
    functionName: "decimals",
  })) as number;
  return parseUnits(raw, decimals);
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
  const client = createPublicClient({ chain: appChain, transport: http(rpcUrl) });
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
(document.getElementById("in-supply") as HTMLInputElement).addEventListener("input", updateSupplyCapacity);
for (const id of ["in-deposit", "in-borrow", "in-repay", "in-withdraw"]) {
  (document.getElementById(id) as HTMLInputElement).addEventListener("input", updateManageBorrowingCapacity);
}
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
  const client = createPublicClient({ chain: appChain, transport: http(rpcUrl) });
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
  const client = createPublicClient({ chain: appChain, transport: http(rpcUrl) });
  const auctionId = (await client.readContract({
    address: lendAddress!, abi: stonkLendAbi, functionName: "activeAuctionId", args: [borrowerAddress],
  })) as bigint;
  if (auctionId === 0n) throw new Error("No active auction for that borrower.");
  await writeLend("expireAuction", [auctionId]);
});
connectBtn.addEventListener("click", async () => {
  if (typeof window.ethereum === "undefined") {
    txEl.textContent = "No wallet found — install MetaMask (or another injected wallet).";
    return;
  }
  try {
    await selectWalletAccount();
    if (!account) throw new Error("No wallet account was selected.");
    walletStatus.textContent = `${account.slice(0, 6)}…${account.slice(-4)}`;
    txEl.textContent = `Connected as ${account}.`;
    await load();
  } catch (err) {
    txEl.textContent = `Wallet error: ${err instanceof Error ? err.message : String(err)}`;
  }
});

async function selectWalletAccount() {
  if (typeof window.ethereum === "undefined") throw new Error("No wallet found.");
  try {
    await window.ethereum.request({
      method: "wallet_requestPermissions",
      params: [{ eth_accounts: {} }],
    });
  } catch {
    // Wallets without wallet_requestPermissions still support eth_requestAccounts.
  }
  const accounts = await window.ethereum.request({ method: "eth_requestAccounts" }) as string[];
  account = accounts[0] as Address | undefined;
  if (!account) throw new Error("No wallet account was selected.");
}

chooseWalletBtn.addEventListener("click", async () => {
  if (typeof window.ethereum === "undefined") {
    txEl.textContent = "No wallet found — install MetaMask (or another injected wallet).";
    return;
  }
  try {
    walletStatus.textContent = "Choosing wallet…";
    await selectWalletAccount();
    txEl.textContent = `Switched to ${account}. Refreshing account data…`;
    await load();
  } catch (err) {
    walletStatus.textContent = "Not connected";
    txEl.textContent = `Wallet error: ${err instanceof Error ? err.message : String(err)}`;
  }
});

switchNetworkBtn.addEventListener("click", async () => {
  if (typeof window.ethereum === "undefined") return;
  try {
    await window.ethereum.request({
      method: "wallet_switchEthereumChain",
      params: [{ chainId: chainIdHex(chainId) }],
    });
    await load();
  } catch (err) {
    txEl.textContent = `Network switch error: ${err instanceof Error ? err.message : String(err)}`;
  }
});

disconnectBtn.addEventListener("click", async () => {
  account = undefined;
  updateWalletControls();
  txEl.textContent = "Wallet disconnected from this app.";
  await load();
});

document.querySelectorAll<HTMLButtonElement>(".role-button").forEach((button) => {
  button.addEventListener("click", () => {
    selectedRole = button.dataset.role === "liquidity" ? "liquidity" : "borrower";
    localStorage.setItem("selectedRole", selectedRole);
    applyRoleView();
  });
});

declare global {
  interface Window {
    // Injected wallet provider (MetaMask etc.); typed loosely on purpose.
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    ethereum?: any;
  }
}

if (typeof window.ethereum?.on === "function") {
  window.ethereum.on("accountsChanged", (accounts: string[]) => {
    account = accounts[0] as Address | undefined;
    void load().catch((err) => {
      txEl.textContent = `Wallet error: ${err instanceof Error ? err.message : String(err)}`;
    });
  });
}

applyRoleView();
void load().catch((err) => {
  status.textContent = err instanceof Error ? err.message : String(err);
  status.className = "notice notice-error";
  registryStatus.className = "status-value status-bad";
});
