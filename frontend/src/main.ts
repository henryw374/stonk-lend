import {
  createPublicClient,
  createWalletClient,
  custom,
  formatEther,
  formatUnits,
  http,
  parseEther,
  parseUnits,
  type Address,
} from "viem";
import { baseSepolia } from "viem/chains";
import { mockPriceFeedAbi, mockStockAbi, mockUsdcAbi, stonkLendAbi } from "./abi";

const rpcUrl = import.meta.env.VITE_BASE_SEPOLIA_RPC_URL as string | undefined;
const lendAddress = import.meta.env.VITE_STONK_LEND_ADDRESS as Address | undefined;
const stockAddress = import.meta.env.VITE_STOCK_ADDRESS as Address | undefined;
const usdcAddress = import.meta.env.VITE_USDC_ADDRESS as Address | undefined;
const feedAddress = import.meta.env.VITE_FEED_ADDRESS as Address | undefined;

const status = document.getElementById("status")!;
const txEl = document.getElementById("tx")!;
const stressEl = document.getElementById("stress")!;
const connectBtn = document.getElementById("connect") as HTMLButtonElement;

const MAX_UINT = (1n << 256n) - 1n;
let account: Address | undefined;

const set = (id: string, value: string) => {
  document.getElementById(id)!.textContent = value;
};

function usd6(v: bigint): string {
  return `$${Number(formatUnits(v, 6)).toLocaleString(undefined, { maximumFractionDigits: 2 })}`;
}

function hfText(hf: bigint): string {
  if (hf === MAX_UINT) return "∞ (no debt)";
  return (Number(hf) / 1e18).toFixed(2);
}

async function load() {
  if (!rpcUrl || !lendAddress || !stockAddress || !usdcAddress || !feedAddress) {
    status.textContent =
      "Set VITE_BASE_SEPOLIA_RPC_URL and the four contract addresses in frontend/.env, then restart `npm run dev`.";
    return;
  }
  const client = createPublicClient({ chain: baseSepolia, transport: http(rpcUrl) });
  const read = <T>(address: Address, abi: readonly unknown[], functionName: string, args?: unknown[]) =>
    client.readContract({ address, abi: abi as never, functionName: functionName as never, args: args as never }) as Promise<T>;

  const [price, paused] = await Promise.all([
    read<bigint>(lendAddress, stonkLendAbi, "price"),
    read<boolean>(stockAddress, mockStockAbi, "paused"),
  ]);
  set("m-stock", "mAAPL — Mock Tokenized AAPL");
  set("m-price", `$${formatUnits(price, 8)}`);
  document.getElementById("paused")!.hidden = !paused;

  if (!account) {
    status.textContent = `Connected to ${lendAddress} on Base Sepolia. Connect a wallet to see your position.`;
    return;
  }

  const [collateral, principal, interest, hf] = await read<[bigint, bigint, bigint, bigint]>(
    lendAddress, stonkLendAbi, "getPosition", [account],
  );
  const [value, maxBorrow, liqPrice, debt] = await Promise.all([
    read<bigint>(lendAddress, stonkLendAbi, "collateralValue", [account]),
    read<bigint>(lendAddress, stonkLendAbi, "maxBorrowable", [account]),
    read<bigint>(lendAddress, stonkLendAbi, "liquidationPrice", [account]),
    read<bigint>(lendAddress, stonkLendAbi, "debtWithInterest", [account]),
  ]);

  set("p-collateral", `${formatEther(collateral)} mAAPL`);
  set("p-value", usd6(value));
  set("p-principal", usd6(principal));
  set("p-interest", usd6(interest));
  set("p-debt", usd6(debt));
  set("p-maxborrow", usd6(maxBorrow));
  set("p-liqprice", debt === 0n ? "— (no debt)" : `$${formatUnits(liqPrice, 8)}`);
  set("p-hf", hfText(hf));
  document.getElementById("position")!.hidden = false;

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
  return decimals === 18 ? parseEther(raw) : parseUnits(raw, decimals);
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
  const amt = amount("in-deposit", 18);
  await ensureAllowance(stockAddress!, amt);
  await writeLend("deposit", [amt]);
});
bind("btn-borrow", async () => {
  await writeLend("borrow", [amount("in-borrow", 6)]);
});
bind("btn-repay", async () => {
  const amt = amount("in-repay", 6);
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
bind("btn-withdraw", async () => {
  await writeLend("withdraw", [amount("in-withdraw", 18)]);
});
bind("btn-liquidate", async () => {
  const target = (document.getElementById("in-liq-user") as HTMLInputElement).value as Address;
  const amt = amount("in-liq-amount", 6);
  if (!/^0x[0-9a-fA-F]{40}$/.test(target)) throw new Error("Enter a valid address to liquidate.");
  await ensureAllowance(usdcAddress!, amt);
  await writeLend("liquidate", [target, amt]);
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

declare global {
  interface Window {
    // Injected wallet provider (MetaMask etc.); typed loosely on purpose.
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    ethereum?: any;
  }
}

void load();
