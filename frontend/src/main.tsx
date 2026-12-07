import React, { useEffect, useRef, useState } from "react";
import { createRoot } from "react-dom/client";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import {
  useAccount,
  useConnect,
  useDisconnect,
  usePublicClient,
  useReadContract,
  useSwitchChain,
  useWriteContract,
  WagmiProvider,
} from "wagmi";
import { formatUnits, parseUnits, type Address } from "viem";
import { appChain, config, isTestWalletMode, walletNames } from "./walletConfig";
import { assetDiscoveryRegistryAbi } from "./assetDiscoveryRegistryAbi";
import { mockUsdcAbi, stonkLendAbi } from "./abi";
import "./style.css";

type Market = { asset: Address; market: Address; symbol: string; name: string; status: number };
type ViewMode = "borrower" | "lender";
type MarketSummary = {
  walletCollateral: bigint;
  depositedCollateralValue: bigint;
  borrowCapacity: bigint;
  marketAssets: bigint;
  assetDecimals: number;
  pendingBorrow: bigint;
};
const registryAddress = import.meta.env.VITE_ASSET_DISCOVERY_REGISTRY_ADDRESS as Address | undefined;
const queryClient = new QueryClient();
const ZERO_ADDRESS = "0x0000000000000000000000000000000000000000" as Address;

function short(address?: Address) {
  return address ? `${address.slice(0, 6)}…${address.slice(-4)}` : "Not connected";
}

function App() {
  const { address, chainId, isConnected, connector } = useAccount();
  const { connectAsync, connectors, isPending: connecting } = useConnect();
  const { disconnect } = useDisconnect();
  const { switchChain, isPending: switching } = useSwitchChain();
  const publicClient = usePublicClient();
  const { writeContractAsync } = useWriteContract();
  const [markets, setMarkets] = useState<Market[]>([]);
  const [marketSummaries, setMarketSummaries] = useState<Record<string, MarketSummary>>({});
  const [selectedMarket, setSelectedMarket] = useState<Market>();
  const [assetDecimals, setAssetDecimals] = useState(8);
  const [stablecoinDecimals, setStablecoinDecimals] = useState(6);
  const [usdcBalance, setUsdcBalance] = useState(0n);
  const [walletCollateralBalance, setWalletCollateralBalance] = useState(0n);
  const [position, setPosition] = useState<readonly bigint[]>();
  const [pendingBorrowPosition, setPendingBorrowPosition] = useState(0n);
  const [liquidity, setLiquidity] = useState<bigint>();
  const [liquidityClaim, setLiquidityClaim] = useState<bigint>();
  const [availableLiquidityWithdrawal, setAvailableLiquidityWithdrawal] = useState<bigint>();
  const [collateralAmount, setCollateralAmount] = useState("");
  const [supplyAmount, setSupplyAmount] = useState("");
  const [borrowAmount, setBorrowAmount] = useState("");
  const [repayAmount, setRepayAmount] = useState("");
  const [withdrawCollateralAmount, setWithdrawCollateralAmount] = useState("");
  const [withdrawLiquidityAmount, setWithdrawLiquidityAmount] = useState("");
  const [notice, setNotice] = useState("Select a wallet and market.");
  const [busy, setBusy] = useState(false);
  const [viewMode, setViewMode] = useState<ViewMode>("borrower");
  const [summaryRefreshKey, setSummaryRefreshKey] = useState(0);
  const [marketMenuOpen, setMarketMenuOpen] = useState(false);
  const marketMenuRef = useRef<HTMLDivElement>(null);
  const visibleConnectors = isTestWalletMode ? connectors.slice(0, 2) : connectors.slice(0, 1);

  const catalog = useReadContract({
    address: registryAddress,
    abi: assetDiscoveryRegistryAbi,
    functionName: "getCatalog",
    query: { enabled: Boolean(registryAddress) },
  });
  const registryStablecoin = useReadContract({
    address: registryAddress,
    abi: assetDiscoveryRegistryAbi,
    functionName: "canonicalStablecoin",
    query: { enabled: Boolean(registryAddress) },
  });
  const stablecoin = useReadContract({
    address: selectedMarket?.market !== ZERO_ADDRESS ? selectedMarket?.market : undefined,
    abi: stonkLendAbi,
    functionName: "canonicalStablecoin",
    query: { enabled: Boolean(selectedMarket?.market && selectedMarket.market !== ZERO_ADDRESS) },
  });

  const reload = async () => {
    if (!publicClient || !selectedMarket) return;
    const stablecoinAddress = (stablecoin.data || registryStablecoin.data) as Address | undefined;
    if (!stablecoinAddress) return;
    const [assetDigits, stableDigits, balance, collateralBalance] = await Promise.all([
      publicClient.readContract({ address: selectedMarket.asset, abi: mockUsdcAbi, functionName: "decimals" }),
      publicClient.readContract({ address: stablecoinAddress, abi: mockUsdcAbi, functionName: "decimals" }),
      address ? publicClient.readContract({ address: stablecoinAddress, abi: mockUsdcAbi, functionName: "balanceOf", args: [address] }) : 0n,
      address ? publicClient.readContract({ address: selectedMarket.asset, abi: mockUsdcAbi, functionName: "balanceOf", args: [address] }) : 0n,
    ]);
    setAssetDecimals(Number(assetDigits));
    setStablecoinDecimals(Number(stableDigits));
    setUsdcBalance(balance as bigint);
    setWalletCollateralBalance(collateralBalance as bigint);
    if (selectedMarket.market === ZERO_ADDRESS) {
      setPosition(undefined);
      setPendingBorrowPosition(0n);
      setLiquidity(undefined);
      setLiquidityClaim(undefined);
      setAvailableLiquidityWithdrawal(undefined);
      return;
    }
    const [currentPosition, currentPendingBorrow, currentLiquidity, currentClaim, currentAvailableWithdrawal] = await Promise.all([
      address ? publicClient.readContract({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "getMarketPosition", args: [address] }) : undefined,
      address ? publicClient.readContract({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "pendingBorrow", args: [address] }) : 0n,
      publicClient.readContract({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "cashLiquidity" }),
      address ? publicClient.readContract({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "liquidityClaim", args: [address] }) : undefined,
      address ? publicClient.readContract({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "availableWithdrawal", args: [address] }) : undefined,
    ]);
    setPosition(currentPosition as readonly bigint[] | undefined);
    setPendingBorrowPosition(currentPendingBorrow as bigint);
    setLiquidity(currentLiquidity as bigint);
    setLiquidityClaim(currentClaim as bigint | undefined);
    setAvailableLiquidityWithdrawal(currentAvailableWithdrawal as bigint | undefined);
  };

  useEffect(() => {
    if (!catalog.data) return;
    const [assets, symbols, names, , marketAddresses, statuses] = catalog.data as [
      Address[], string[], string[], Address[], Address[], number[],
    ];
    const catalogMarkets = assets.map((asset, index) => ({
      asset,
      market: marketAddresses[index],
      symbol: symbols[index],
      name: names[index],
      status: statuses[index],
    }));
    setMarkets(catalogMarkets);
    setSelectedMarket((current) => catalogMarkets.find((market) => market.asset === current?.asset) || catalogMarkets[0]);
  }, [catalog.data]);

  useEffect(() => {
    void reload().catch((error) => setNotice(error instanceof Error ? error.message : String(error)));
  }, [address, publicClient, selectedMarket, stablecoin.data, registryStablecoin.data]);

  useEffect(() => {
    if (!publicClient || !address) {
      setMarketSummaries({});
      return;
    }
    let cancelled = false;
    void Promise.all(markets.filter((market) => market.market !== ZERO_ADDRESS).map(async (market) => {
      const [assetDigits, walletCollateral, marketPosition, marketAssets, pendingBorrow] = await Promise.all([
        publicClient.readContract({ address: market.asset, abi: mockUsdcAbi, functionName: "decimals" }),
        publicClient.readContract({ address: market.asset, abi: mockUsdcAbi, functionName: "balanceOf", args: [address] }),
        publicClient.readContract({ address: market.market, abi: stonkLendAbi, functionName: "getMarketPosition", args: [address] }),
        publicClient.readContract({ address: market.market, abi: stonkLendAbi, functionName: "totalAssets" }),
        publicClient.readContract({ address: market.market, abi: stonkLendAbi, functionName: "totalPendingBorrow" }),
      ]);
      return [market.asset.toLowerCase(), {
        walletCollateral: walletCollateral as bigint,
        depositedCollateralValue: (marketPosition as readonly bigint[])[1],
        borrowCapacity: (marketPosition as readonly bigint[])[6],
        marketAssets: marketAssets as bigint,
        assetDecimals: Number(assetDigits),
        pendingBorrow: pendingBorrow as bigint,
      }] as const;
    })).then((entries) => {
      if (!cancelled) setMarketSummaries(Object.fromEntries(entries));
    }).catch((error) => {
      if (!cancelled) setNotice(error instanceof Error ? error.message : String(error));
    });
    return () => {
      cancelled = true;
    };
  }, [address, markets, publicClient, summaryRefreshKey]);

  useEffect(() => {
    const closeOnOutsideClick = (event: MouseEvent) => {
      if (!marketMenuRef.current?.contains(event.target as Node)) setMarketMenuOpen(false);
    };
    const closeOnEscape = (event: KeyboardEvent) => {
      if (event.key === "Escape") setMarketMenuOpen(false);
    };
    document.addEventListener("mousedown", closeOnOutsideClick);
    document.addEventListener("keydown", closeOnEscape);
    return () => {
      document.removeEventListener("mousedown", closeOnOutsideClick);
      document.removeEventListener("keydown", closeOnEscape);
    };
  }, []);

  const execute = async (label: string, operation: () => Promise<`0x${string}`>) => {
    setBusy(true);
    setNotice(`${label}…`);
    try {
      const hash = await operation();
      await publicClient?.waitForTransactionReceipt({ hash });
      setNotice(`${label} confirmed.`);
      const refreshedCatalog = await catalog.refetch();
      if (refreshedCatalog.data) {
        const [assets, symbols, names, , marketAddresses, statuses] = refreshedCatalog.data as [
          Address[], string[], string[], Address[], Address[], number[],
        ];
        const refreshedMarkets = assets.map((asset, index) => ({
          asset,
          market: marketAddresses[index],
          symbol: symbols[index],
          name: names[index],
          status: statuses[index],
        }));
        setMarkets(refreshedMarkets);
        setSelectedMarket((current) => refreshedMarkets.find((market) => market.asset === current?.asset) || refreshedMarkets[0]);
      }
      setSummaryRefreshKey((key) => key + 1);
      await reload();
    } catch (error) {
      setNotice(`${label} failed: ${error instanceof Error ? error.message : String(error)}`);
    } finally {
      setBusy(false);
    }
  };

  const localTransactionNonce = async () => {
    if (!publicClient || !address || appChain.id !== 31337) return undefined;
    return publicClient.getTransactionCount({ address, blockTag: "pending" });
  };

  const approveAndWrite = async (label: string, token: Address, spender: Address, amount: bigint, operation: () => Promise<`0x${string}`>) => {
    if (!address || !selectedMarket || !publicClient) throw new Error("Connect a wallet and select a market first.");
    setBusy(true);
    try {
      const allowance = await publicClient.readContract({ address: token, abi: mockUsdcAbi, functionName: "allowance", args: [address, spender] }) as bigint;
      if (allowance < amount) {
        setNotice(`Approving ${label.toLowerCase()}…`);
        const approval = await writeContractAsync({
          address: token,
          abi: mockUsdcAbi,
          functionName: "approve",
          args: [spender, (1n << 256n) - 1n],
          nonce: await localTransactionNonce(),
        });
        await publicClient.waitForTransactionReceipt({ hash: approval });
      }
      setNotice(`${label}…`);
      const hash = await operation();
      await publicClient.waitForTransactionReceipt({ hash });
      setNotice(`${label} confirmed.`);
      setSummaryRefreshKey((key) => key + 1);
      await reload();
    } catch (error) {
      setNotice(`${label} failed: ${error instanceof Error ? error.message : String(error)}`);
    } finally {
      setBusy(false);
    }
  };

  const depositAndBorrow = () => {
    if (!selectedMarket || !registryAddress || !depositValue) return;
    const requestedBorrow = borrowAmount.trim() === "" ? (1n << 256n) - 1n : borrowValue!;
    const spender = hasAttachedMarket ? selectedMarket.market : registryAddress;
    void approveAndWrite(
      "Deposit collateral and borrow",
      selectedMarket.asset,
      spender,
      depositValue,
      async () => hasAttachedMarket
        ? writeContractAsync({
          address: selectedMarket.market,
          abi: stonkLendAbi,
          functionName: "depositAndBorrow",
          args: [depositValue, requestedBorrow],
          nonce: await localTransactionNonce(),
        })
        : writeContractAsync({
          address: registryAddress,
          abi: assetDiscoveryRegistryAbi,
          functionName: "activateAndDepositBorrow",
          args: [selectedMarket.asset, depositValue, requestedBorrow],
          nonce: await localTransactionNonce(),
        }),
    );
  };

  const supplyAndMatch = () => {
    if (!selectedMarket || !registryAddress || !selectedStablecoin || !supplyValue) return;
    const spender = hasAttachedMarket ? selectedMarket.market : registryAddress;
    void approveAndWrite(
      "Deposit USDC and match loans",
      selectedStablecoin,
      spender,
      supplyValue,
      async () => hasAttachedMarket
        ? writeContractAsync({
          address: selectedMarket.market,
          abi: stonkLendAbi,
          functionName: "supply",
          args: [supplyValue],
          nonce: await localTransactionNonce(),
        })
        : writeContractAsync({
          address: registryAddress,
          abi: assetDiscoveryRegistryAbi,
          functionName: "activateAndSupply",
          args: [selectedMarket.asset, supplyValue],
          nonce: await localTransactionNonce(),
        }),
    );
  };

  const maxBorrow = position?.[6] ?? 0n;
  const wrongNetwork = isConnected && chainId !== appChain.id;
  const hasAttachedMarket = Boolean(selectedMarket && selectedMarket.market !== ZERO_ADDRESS);
  const selectedStablecoin = (stablecoin.data || registryStablecoin.data) as Address | undefined;
  const formatUsdc = (value: bigint) => formatUnits(value, stablecoinDecimals);
  const summaryFor = (market: Market) => marketSummaries[market.asset.toLowerCase()];
  const positionStatus = !isConnected
    ? "Connect a wallet to view your position."
    : !selectedMarket
      ? "Select a market to view your position."
      : !hasAttachedMarket
        ? "Choose an amount to start this market action."
        : position
          ? "Position loaded."
          : "Loading position…";
  const positionMessage = notice === "Select a wallet and market." ? positionStatus : notice;
  const selectedSummary = selectedMarket ? summaryFor(selectedMarket) : undefined;
  const pendingBorrowDemand = selectedSummary?.pendingBorrow ?? 0n;
  const depositLimit = selectedSummary?.walletCollateral ?? walletCollateralBalance;
  const depositValue = (() => {
    try {
      return parseUnits(collateralAmount || "0", assetDecimals);
    } catch {
      return undefined;
    }
  })();
  const borrowLimit = position ? maxBorrow : undefined;
  const borrowValue = (() => {
    try {
      return parseUnits(borrowAmount || "0", stablecoinDecimals);
    } catch {
      return undefined;
    }
  })();
  const repayLimit = position ? (position[4] < usdcBalance ? position[4] : usdcBalance) : undefined;
  const repayValue = (() => {
    try {
      return parseUnits(repayAmount || "0", stablecoinDecimals);
    } catch {
      return undefined;
    }
  })();
  const supplyLimit = usdcBalance;
  const supplyValue = (() => {
    try {
      return parseUnits(supplyAmount || "0", stablecoinDecimals);
    } catch {
      return undefined;
    }
  })();
  const immediatelyMatched = supplyValue === undefined || supplyValue === 0n
    ? 0n
    : supplyValue < pendingBorrowDemand ? supplyValue : pendingBorrowDemand;
  const waitingSupply = supplyValue === undefined || supplyValue < immediatelyMatched ? 0n : supplyValue - immediatelyMatched;
  const withdrawLiquidityLimit = availableLiquidityWithdrawal;
  const withdrawLiquidityValue = (() => {
    try {
      return parseUnits(withdrawLiquidityAmount || "0", stablecoinDecimals);
    } catch {
      return undefined;
    }
  })();
  const depositEmpty = collateralAmount.trim() === "";
  const repayEmpty = repayAmount.trim() === "";
  const supplyEmpty = supplyAmount.trim() === "";
  const withdrawLiquidityEmpty = withdrawLiquidityAmount.trim() === "";
  const depositInvalid = !depositEmpty && (depositValue === undefined || (depositLimit !== undefined && depositValue > depositLimit));
  const borrowInvalid = borrowAmount.trim() !== "" && (borrowValue === undefined || (borrowLimit !== undefined && borrowValue > borrowLimit));
  const repayInvalid = !repayEmpty && (repayValue === undefined || (repayLimit !== undefined && repayValue > repayLimit));
  const supplyInvalid = !supplyEmpty && (supplyValue === undefined || supplyValue > supplyLimit);
  const withdrawLiquidityInvalid = !withdrawLiquidityEmpty && (withdrawLiquidityValue === undefined || (withdrawLiquidityLimit !== undefined && withdrawLiquidityValue > withdrawLiquidityLimit));
  const depositRemaining = depositLimit === undefined
    ? "Loading available collateral…"
    : `${formatUnits(depositLimit > (depositValue ?? 0n) ? depositLimit - (depositValue ?? 0n) : 0n, assetDecimals)} remaining`;
  const borrowRemaining = borrowLimit === undefined
    ? "Loading borrowing capacity…"
    : `${formatUsdc(borrowLimit > (borrowValue ?? 0n) ? borrowLimit - (borrowValue ?? 0n) : 0n)} USDC remaining`;
  const repayRemaining = repayLimit === undefined
    ? "Loading outstanding debt…"
    : `${formatUsdc(repayLimit > (repayValue ?? 0n) ? repayLimit - (repayValue ?? 0n) : 0n)} USDC debt remaining`;
  const supplyRemaining = `${formatUsdc(supplyLimit > (supplyValue ?? 0n) ? supplyLimit - (supplyValue ?? 0n) : 0n)} USDC remaining in wallet`;
  const withdrawLiquidityRemaining = withdrawLiquidityLimit === undefined
    ? "Loading available withdrawal…"
    : `${formatUsdc(withdrawLiquidityLimit > (withdrawLiquidityValue ?? 0n) ? withdrawLiquidityLimit - (withdrawLiquidityValue ?? 0n) : 0n)} USDC claim remaining`;
  const connectWallet = async (walletConnector: (typeof connectors)[number]) => {
    try {
      await connectAsync({ connector: walletConnector });
    } catch (error) {
      setNotice(`Wallet connection failed: ${error instanceof Error ? error.message : String(error)}`);
    }
  };

  return (
    <main className="app-shell">
      <header className="topbar">
        <div className="brand"><span className="eyebrow">{appChain.name.toUpperCase()}</span><h1>stonk-lend</h1></div>
        <div className="topbar-status"><strong data-testid="wallet-status">{short(address)}</strong>{wrongNetwork && <button className="button" onClick={() => switchChain({ chainId: appChain.id })} disabled={switching}>Switch network</button>}{isConnected && <button className="button button-quiet" onClick={() => disconnect()}>Disconnect</button>}</div>
      </header>
      {!isConnected && <section className="panel">
        <div className="section-heading"><div><span className="eyebrow">WALLET</span><h2>Connect a wallet</h2></div></div>
        <div className="row">
          {visibleConnectors.map((walletConnector, index) => <button className="button button-primary" key={`${walletConnector.uid}-${index}`} disabled={connecting} onClick={() => void connectWallet(walletConnector)}>{isTestWalletMode ? walletNames[index] : "MetaMask"}</button>)}
        </div>
        {isConnected && <p className="sub">{`Connected with ${connector?.name || "wallet"} as ${address}.`}</p>}
      </section>}
      <section className="panel role-selector" aria-label="View mode">
        <span className="eyebrow">VIEW AS</span>
        <div className="row" role="group" aria-label="Borrower or lender view">
          <button className={`button ${viewMode === "borrower" ? "button-primary" : "button-quiet"}`} type="button" aria-pressed={viewMode === "borrower"} onClick={() => setViewMode("borrower")}>Borrower</button>
          <button className={`button ${viewMode === "lender" ? "button-primary" : "button-quiet"}`} type="button" aria-pressed={viewMode === "lender"} onClick={() => setViewMode("lender")}>Lender</button>
        </div>
      </section>
      <section className="panel">
        <div className="section-heading"><div><span className="eyebrow">MARKET</span><h2>Select a market</h2></div>        <span className="badge badge-neutral">{markets.length} markets</span></div>
        <div className="market-menu" ref={marketMenuRef}>
          <span className="eyebrow">MARKET</span>
          <button
            className="market-menu-trigger"
            type="button"
            aria-haspopup="listbox"
            aria-expanded={marketMenuOpen}
            onClick={() => setMarketMenuOpen((open) => !open)}
          >
            {selectedMarket ? `${selectedMarket.symbol} — ${selectedMarket.name}` : "Choose a market"}
            <span aria-hidden="true">⌄</span>
          </button>
          {marketMenuOpen && <div className="market-menu-list" role="listbox" aria-label="Select market">
            {markets.map((market) => (
              <button
                className="market-menu-option"
                type="button"
                role="option"
                aria-selected={selectedMarket?.asset === market.asset}
                key={market.asset}
                onClick={() => {
                  setSelectedMarket(market);
                  setMarketMenuOpen(false);
                }}
              >
                <strong>{market.symbol}</strong>
                <span>{market.name}</span>
                {summaryFor(market) && viewMode === "borrower" && <span>
                  Wallet: {formatUnits(summaryFor(market)!.walletCollateral, summaryFor(market)!.assetDecimals)} ·
                  Deposited: {formatUsdc(summaryFor(market)!.depositedCollateralValue)} ·
                  Available to borrow: {formatUsdc(summaryFor(market)!.borrowCapacity)}
                </span>}
                {summaryFor(market) && viewMode === "lender" && <span>
                  Available market assets: {formatUsdc(summaryFor(market)!.marketAssets)}
                </span>}
              </button>
            ))}
          </div>}
        </div>
        <p className="sub">{selectedMarket ? `${selectedMarket.symbol} · USDC balance ${formatUsdc(usdcBalance)}` : notice}</p>
      </section>
      {selectedMarket ? <div className="dashboard-grid">
        {viewMode === "borrower" && <section className="panel">
          <div className="section-heading"><div><span className="eyebrow">BORROWER</span><h2>Deposit collateral and borrow</h2></div></div>
          <label>Collateral amount<input aria-label="Collateral amount" type="number" min="0" step="any" className={depositInvalid ? "input-invalid" : ""} aria-invalid={depositInvalid} value={collateralAmount} onChange={(event) => setCollateralAmount(event.target.value)} /></label>
          <p className={`sub ${depositInvalid ? "capacity-limited" : ""}`}>{depositRemaining}{depositInvalid && depositLimit !== undefined ? " — exceeds wallet collateral" : ""}</p>
          <button className="button button-primary" disabled={!isConnected || wrongNetwork || busy || depositEmpty || depositInvalid || depositLimit === undefined} onClick={depositAndBorrow}>Deposit collateral and borrow</button>
          <label>Optional lower USDC amount<input aria-label="USDC to borrow" type="number" min="0" step="any" className={borrowInvalid ? "input-invalid" : ""} aria-invalid={borrowInvalid} value={borrowAmount} onChange={(event) => setBorrowAmount(event.target.value)} /></label>
          <p className={`sub ${borrowInvalid ? "capacity-limited" : ""}`}>{borrowAmount.trim() === "" ? "Leave empty to request the maximum available amount." : borrowRemaining}</p>
          <label>USDC to repay<input aria-label="USDC to repay" type="number" min="0" step="any" className={repayInvalid ? "input-invalid" : ""} aria-invalid={repayInvalid} value={repayAmount} onChange={(event) => setRepayAmount(event.target.value)} /></label>
          <p className={`sub ${repayInvalid ? "capacity-limited" : ""}`}>{repayRemaining}{repayInvalid && repayLimit !== undefined ? " — exceeds repayable balance" : ""}</p>
          <div className="row">
            <button className="button" disabled={!isConnected || wrongNetwork || busy || !hasAttachedMarket || !selectedStablecoin || repayEmpty || repayInvalid || repayLimit === undefined} onClick={() => approveAndWrite("Repay USDC", selectedStablecoin!, selectedMarket.market, repayValue!, async () => writeContractAsync({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "repay", args: [repayValue!], nonce: await localTransactionNonce() }))}>Repay USDC</button>
            <button className="button button-quiet" disabled={!isConnected || wrongNetwork || busy || !hasAttachedMarket || !selectedStablecoin || !position || position[4] === 0n} onClick={() => approveAndWrite("Repay all USDC", selectedStablecoin!, selectedMarket.market, position?.[4] ?? 0n, async () => writeContractAsync({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "repay", args: [position?.[4] ?? 0n], nonce: await localTransactionNonce() }))}>Repay all</button>
          </div>
          <label>Collateral to withdraw<input aria-label="Collateral to withdraw" value={withdrawCollateralAmount} onChange={(event) => setWithdrawCollateralAmount(event.target.value)} /></label>
          <button className="button" disabled={!isConnected || wrongNetwork || busy || !hasAttachedMarket} onClick={() => execute("Withdraw collateral", async () => writeContractAsync({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "withdraw", args: [parseUnits(withdrawCollateralAmount, assetDecimals)], nonce: await localTransactionNonce() }))}>Withdraw collateral</button>
        </section>}
        {viewMode === "lender" && <section className="panel">
          <div className="section-heading"><div><span className="eyebrow">LIQUIDITY</span><h2>Fund this market</h2></div></div>
          <label>USDC to supply<input aria-label="USDC to supply" type="number" min="0" step="any" className={supplyInvalid ? "input-invalid" : ""} aria-invalid={supplyInvalid} value={supplyAmount} onChange={(event) => setSupplyAmount(event.target.value)} /></label>
          <p className={`sub ${supplyInvalid ? "capacity-limited" : ""}`}>{supplyRemaining}{supplyInvalid ? " — exceeds wallet USDC" : ""}</p>
          <button className="button button-primary" disabled={!isConnected || wrongNetwork || busy || !selectedStablecoin || supplyEmpty || supplyInvalid} onClick={supplyAndMatch}>Deposit USDC and match loans</button>
          <p className="sub">Estimated matched immediately: {supplyValue === undefined ? "—" : formatUsdc(immediatelyMatched)} USDC. Awaiting collateral: {supplyValue === undefined ? "—" : formatUsdc(waitingSupply)} USDC.</p>
          <p className="sub">Wallet USDC: {formatUsdc(usdcBalance)} · Market liquidity: {liquidity === undefined ? "—" : formatUsdc(liquidity)}.</p>
          <p>Market claim: {liquidityClaim === undefined ? "—" : formatUsdc(liquidityClaim)} USDC · Available to withdraw: {availableLiquidityWithdrawal === undefined ? "—" : formatUsdc(availableLiquidityWithdrawal)} USDC</p>
          <label>USDC liquidity to withdraw<input aria-label="USDC liquidity to withdraw" type="number" min="0" step="any" className={withdrawLiquidityInvalid ? "input-invalid" : ""} aria-invalid={withdrawLiquidityInvalid} value={withdrawLiquidityAmount} onChange={(event) => setWithdrawLiquidityAmount(event.target.value)} /></label>
          <p className={`sub ${withdrawLiquidityInvalid ? "capacity-limited" : ""}`}>{withdrawLiquidityRemaining}{withdrawLiquidityInvalid && withdrawLiquidityLimit !== undefined ? " — exceeds available withdrawal" : ""}</p>
          <button className="button" disabled={!isConnected || wrongNetwork || busy || !hasAttachedMarket || withdrawLiquidityEmpty || withdrawLiquidityInvalid || withdrawLiquidityLimit === undefined} onClick={() => execute("Withdraw liquidity", async () => writeContractAsync({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "withdrawLiquidity", args: [withdrawLiquidityValue!], nonce: await localTransactionNonce() }))}>Withdraw liquidity</button>
          <p data-testid="transaction-status" role="status">{notice}</p>
        </section>}
        {viewMode === "borrower" && <section className="panel">
          <div className="section-heading"><div><span className="eyebrow">POSITION</span><h2>Current account</h2></div></div>
          <p>Deposited collateral: {position ? formatUnits(position[0], assetDecimals) : "—"}</p>
          <p>Funded debt: {position ? formatUsdc(position[4]) : "—"} USDC</p>
          <p>Pending borrow request: {position ? formatUsdc(pendingBorrowPosition) : "—"} USDC</p>
          {pendingBorrowPosition > 0n && <p className="sub">Awaiting liquidity; this amount is not debt or accruing interest.</p>}
          <p data-testid="transaction-status" role="status">{positionMessage}</p>
        </section>}
      </div> : null}
    </main>
  );
}

createRoot(document.getElementById("root")!).render(<React.StrictMode><WagmiProvider config={config}><QueryClientProvider client={queryClient}><App /></QueryClientProvider></WagmiProvider></React.StrictMode>);
