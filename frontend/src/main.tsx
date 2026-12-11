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
import { appChain, config, isTestWalletMode, walletAddresses, walletNames } from "./walletConfig";
import { assetDiscoveryRegistryAbi } from "./assetDiscoveryRegistryAbi";
import { mockPriceFeedAbi, mockUsdcAbi, stonkLendAbi } from "./abi";
import { mockFaucetAbi } from "./mockFaucetAbi";
import logoUrl from "../resources/logo.png";
import "./style.css";

type Market = { asset: Address; market: Address; oracle: Address; symbol: string; name: string; status: number };
type MarketQuote = {
  price: bigint;
  updatedAt: bigint;
  oracleDecimals: number;
  maxPriceAge: bigint;
  annualInterestBps: bigint;
  currentBorrowRateBps: bigint;
  utilizationBps: bigint;
  state: number;
  reason: number;
  oracleHealthy: boolean;
  transfersLive: boolean;
};
type ViewMode = "borrower" | "lender";
type MarketSummary = {
  walletCollateral: bigint;
  depositedCollateral: bigint;
  fundedDebt: bigint;
  pendingBorrowPosition: bigint;
  borrowCapacity: bigint;
  unlentLiquidity: bigint;
  lenderClaim: bigint;
  lenderAvailable: bigint;
  assetDecimals: number;
  pendingBorrow: bigint;
  unfundedCollateral: bigint;
};
type LiquidatablePosition = {
  borrower: Address;
  collateral: bigint;
  debt: bigint;
};

function ceilDiv(numerator: bigint, denominator: bigint) {
  return (numerator + denominator - 1n) / denominator;
}

function minimumCollateralForDebt(
  debt: bigint,
  price: bigint,
  liquidationThresholdBps: bigint,
  assetDecimals: number,
  oracleDecimals: number,
) {
  if (debt === 0n || price === 0n || liquidationThresholdBps === 0n) return 0n;
  const requiredValueUsd8 = ceilDiv(debt * 100n * 10_000n, liquidationThresholdBps);
  const requiredValueAtOracleDecimals = oracleDecimals > 8
    ? requiredValueUsd8 * (10n ** BigInt(oracleDecimals - 8))
    : ceilDiv(requiredValueUsd8, 10n ** BigInt(8 - oracleDecimals));
  return ceilDiv(requiredValueAtOracleDecimals * (10n ** BigInt(assetDecimals)), price);
}

function collateralForPendingBorrow(
  pendingBorrow: bigint,
  price: bigint,
  effectiveBorrowLtvBps: bigint,
  assetDecimals: number,
  oracleDecimals: number,
) {
  if (pendingBorrow === 0n || price === 0n || effectiveBorrowLtvBps === 0n) return 0n;
  let numerator = pendingBorrow * 100n * 10_000n * (10n ** BigInt(assetDecimals));
  let denominator = price * effectiveBorrowLtvBps;
  if (oracleDecimals > 8) {
    denominator *= 10n ** BigInt(oracleDecimals - 8);
  } else {
    numerator *= 10n ** BigInt(8 - oracleDecimals);
  }
  return (numerator + denominator - 1n) / denominator;
}
type BorrowPreview = {
  capacity: bigint;
  fundedNow: bigint;
  pendingAfter: bigint;
};
type TransactionNotice = {
  kind: "success" | "error";
  message: string;
};
const registryAddress = import.meta.env.VITE_ASSET_DISCOVERY_REGISTRY_ADDRESS as Address | undefined;
const faucetAddress = import.meta.env.VITE_MOCK_FAUCET_ADDRESS as Address | undefined;
const queryClient = new QueryClient();
const ZERO_ADDRESS = "0x0000000000000000000000000000000000000000" as Address;
const MAX_UINT256 = (1n << 256n) - 1n;
const DEFAULT_LIQUIDATION_THRESHOLD_BPS = 6_500n;
const DEFAULT_MAX_PRICE_AGE = 72n * 60n * 60n;
const DEFAULT_ANNUAL_INTEREST_BPS = 500n;

function short(address?: Address) {
  return address ? `${address.slice(0, 6)}…${address.slice(-4)}` : "Not connected";
}

function formatDisplayAmount(value: bigint, decimals: number) {
  const scale = 10n ** BigInt(decimals);
  const rounded = (value * 100n + scale / 2n) / scale;
  const whole = rounded / 100n;
  const fraction = (rounded % 100n).toString().padStart(2, "0");
  return `${whole.toString().replace(/\B(?=(\d{3})+(?!\d))/g, ",")}.${fraction}`;
}

function DisplayAmount({ value, decimals }: { value: bigint; decimals: number }) {
  const exact = formatUnits(value, decimals);
  const [whole, fraction = ""] = exact.split(".");
  const precise = decimals === 0 ? whole : `${whole}.${fraction.padEnd(decimals, "0")}`;
  return <span title={precise}>{formatDisplayAmount(value, decimals)}</span>;
}

function App() {
  const { address, chainId, isConnected, connector } = useAccount();
  const { connectAsync, connectors, isPending: connecting } = useConnect();
  const { disconnect } = useDisconnect();
  const { switchChain, isPending: switching } = useSwitchChain();
  const publicClient = usePublicClient();
  const { writeContractAsync } = useWriteContract();
  const [markets, setMarkets] = useState<Market[]>([]);
  const [marketQuotes, setMarketQuotes] = useState<Record<string, MarketQuote>>({});
  const [liquidatablePositions, setLiquidatablePositions] = useState<LiquidatablePosition[]>();
  const [pendingLiquidations, setPendingLiquidations] = useState<Record<string, boolean>>({});
  const [now, setNow] = useState(() => Date.now());
  const [marketSummaries, setMarketSummaries] = useState<Record<string, MarketSummary>>({});
  const [selectedMarket, setSelectedMarket] = useState<Market>();
  const [assetDecimals, setAssetDecimals] = useState(8);
  const [stablecoinDecimals, setStablecoinDecimals] = useState(6);
  const [usdcBalance, setUsdcBalance] = useState(0n);
  const [walletCollateralBalance, setWalletCollateralBalance] = useState(0n);
  const [position, setPosition] = useState<readonly bigint[]>();
  const [maxWithdrawableCollateral, setMaxWithdrawableCollateral] = useState<bigint>();
  const [estimatedIdleCollateralPct, setEstimatedIdleCollateralPct] = useState<bigint>();
  const [pendingBorrowPosition, setPendingBorrowPosition] = useState(0n);
  const [borrowPreview, setBorrowPreview] = useState<BorrowPreview>();
  const [liquidity, setLiquidity] = useState<bigint>();
  const [liquidityClaim, setLiquidityClaim] = useState<bigint>();
  const [availableLiquidityWithdrawal, setAvailableLiquidityWithdrawal] = useState<bigint>();
  const [effectiveBorrowLtvBps, setEffectiveBorrowLtvBps] = useState<bigint>();
  const [liquidationThresholdBps, setLiquidationThresholdBps] = useState<bigint>();
  const [safetyMarginInput, setSafetyMarginInput] = useState("15.00");
  const [collateralAmount, setCollateralAmount] = useState("");
  const [supplyAmount, setSupplyAmount] = useState("");
  const [repayAmount, setRepayAmount] = useState("");
  const [withdrawCollateralAmount, setWithdrawCollateralAmount] = useState("");
  const [withdrawMaxSafeSelected, setWithdrawMaxSafeSelected] = useState(false);
  const [withdrawLiquidityAmount, setWithdrawLiquidityAmount] = useState("");
  const [notice, setNotice] = useState("Select a wallet and market.");
  const [transactionNotice, setTransactionNotice] = useState<TransactionNotice>();
  const [transactionNoticePaused, setTransactionNoticePaused] = useState(false);
  const [busy, setBusy] = useState(false);
  const [viewMode, setViewMode] = useState<ViewMode>("borrower");
  const [summaryRefreshKey, setSummaryRefreshKey] = useState(0);
  const [marketMenuOpen, setMarketMenuOpen] = useState(false);
  const marketMenuRef = useRef<HTMLDivElement>(null);
  const reloadVersion = useRef(0);
  const visibleConnectors = connectors.slice(0, walletNames.length);
  const connectedTestWalletIndex = isTestWalletMode && address
    ? walletAddresses.findIndex((walletAddress) => walletAddress.toLowerCase() === address.toLowerCase())
    : -1;
  const resetTransactionInputs = () => {
    setCollateralAmount("0");
    setSupplyAmount("0");
    setRepayAmount("0");
    setWithdrawCollateralAmount("0");
    setWithdrawMaxSafeSelected(false);
    setWithdrawLiquidityAmount("0");
  };
  const showTransactionNotice = (kind: TransactionNotice["kind"], message: string) => {
    setTransactionNoticePaused(false);
    setTransactionNotice({ kind, message });
  };
  const closeTransactionNotice = () => {
    setTransactionNotice(undefined);
    setTransactionNoticePaused(false);
  };

  useEffect(() => {
    if (!transactionNotice || transactionNoticePaused) return;
    const timeout = window.setTimeout(closeTransactionNotice, 1_000);
    return () => window.clearTimeout(timeout);
  }, [transactionNotice, transactionNoticePaused]);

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
    const version = ++reloadVersion.current;
    if (!publicClient || !selectedMarket) return;
    const stablecoinAddress = (stablecoin.data || registryStablecoin.data) as Address | undefined;
    if (!stablecoinAddress) return;
    const [assetDigits, stableDigits, balance, collateralBalance] = await Promise.all([
      publicClient.readContract({ address: selectedMarket.asset, abi: mockUsdcAbi, functionName: "decimals" }),
      publicClient.readContract({ address: stablecoinAddress, abi: mockUsdcAbi, functionName: "decimals" }),
      address ? publicClient.readContract({ address: stablecoinAddress, abi: mockUsdcAbi, functionName: "balanceOf", args: [address] }) : 0n,
      address ? publicClient.readContract({ address: selectedMarket.asset, abi: mockUsdcAbi, functionName: "balanceOf", args: [address] }) : 0n,
    ]);
    if (version !== reloadVersion.current) return;
    setAssetDecimals(Number(assetDigits));
    setStablecoinDecimals(Number(stableDigits));
    setUsdcBalance(balance as bigint);
    setWalletCollateralBalance(collateralBalance as bigint);
    if (selectedMarket.market === ZERO_ADDRESS) {
      setPosition(undefined);
      setMaxWithdrawableCollateral(undefined);
      setEstimatedIdleCollateralPct(undefined);
      setPendingBorrowPosition(0n);
      setLiquidity(undefined);
      setLiquidityClaim(undefined);
      setAvailableLiquidityWithdrawal(undefined);
      setEffectiveBorrowLtvBps(undefined);
      setLiquidationThresholdBps(DEFAULT_LIQUIDATION_THRESHOLD_BPS);
      setSafetyMarginInput("15.00");
      return;
    }
    const [currentPosition, currentPendingBorrow, currentLiquidity, currentClaim, currentAvailableWithdrawal, rawMarketPrice, rawLiquidationThresholdBps, rawEffectiveBorrowLtvBps, rawSafetyMarginBps, rawOracleDecimals] = await Promise.all([
      address ? publicClient.readContract({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "getMarketPosition", args: [address] }) : undefined,
      address ? publicClient.readContract({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "pendingBorrow", args: [address] }) : 0n,
      publicClient.readContract({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "cashLiquidity" }),
      address ? publicClient.readContract({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "liquidityClaim", args: [address] }) : undefined,
      address ? publicClient.readContract({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "availableWithdrawal", args: [address] }) : undefined,
      publicClient.readContract({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "price" }),
      publicClient.readContract({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "liquidationThresholdBps" }),
      address ? publicClient.readContract({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "effectiveBorrowLtvBps", args: [address] }).catch(() => undefined) : undefined,
      address ? publicClient.readContract({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "safetyMarginBps", args: [address] }).catch(() => 1_500n) : 1_500n,
      publicClient.readContract({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "oracleDecimals" }),
    ]);
    if (version !== reloadVersion.current) return;
    const typedPosition = currentPosition as readonly bigint[] | undefined;
    const pending = currentPendingBorrow as bigint;
    setPosition(typedPosition);
    setPendingBorrowPosition(pending);
    setLiquidity(currentLiquidity as bigint);
    setLiquidityClaim(currentClaim as bigint | undefined);
    setAvailableLiquidityWithdrawal(currentAvailableWithdrawal as bigint | undefined);
    const currentPrice = rawMarketPrice as bigint;
    const currentLiquidationThresholdBps = rawLiquidationThresholdBps as bigint;
    const currentSafetyMarginBps = rawSafetyMarginBps as bigint;
    const currentEffectiveBorrowLtvBps = (rawEffectiveBorrowLtvBps as bigint | undefined)
      ?? (currentLiquidationThresholdBps > currentSafetyMarginBps
        ? currentLiquidationThresholdBps - currentSafetyMarginBps
        : 0n);
    setEffectiveBorrowLtvBps(currentEffectiveBorrowLtvBps);
    setLiquidationThresholdBps(currentLiquidationThresholdBps);
    setSafetyMarginInput(formatDisplayAmount(currentSafetyMarginBps, 2));
    const collateral = typedPosition?.[0] ?? 0n;
    const debt = typedPosition?.[4] ?? 0n;
    const requiredCollateral = minimumCollateralForDebt(
      debt,
      currentPrice,
      currentEffectiveBorrowLtvBps,
      Number(assetDigits),
      Number(rawOracleDecimals),
    );
    setMaxWithdrawableCollateral(requiredCollateral >= collateral ? 0n : collateral - requiredCollateral);
    if (!typedPosition) {
      setEstimatedIdleCollateralPct(undefined);
    } else if (collateral === 0n) {
      setEstimatedIdleCollateralPct(0n);
    } else {
      const idleCollateral = collateralForPendingBorrow(
        pending,
        currentPrice,
        currentEffectiveBorrowLtvBps,
        Number(assetDigits),
        Number(rawOracleDecimals),
      );
      const clampedIdle = idleCollateral > collateral ? collateral : idleCollateral;
      setEstimatedIdleCollateralPct((clampedIdle * 10_000n + collateral / 2n) / collateral);
    }
  };

  useEffect(() => {
    const interval = window.setInterval(() => setNow(Date.now()), 10_000);
    return () => window.clearInterval(interval);
  }, []);

  useEffect(() => {
    if (!catalog.data) return;
    const [assets, symbols, names, oracles, marketAddresses, statuses] = catalog.data as [
      Address[], string[], string[], Address[], Address[], number[],
    ];
    const catalogMarkets = assets.map((asset, index) => ({
      asset,
      market: marketAddresses[index],
      oracle: oracles[index],
      symbol: symbols[index],
      name: names[index],
      status: statuses[index],
    }));
    setMarkets(catalogMarkets);
    setSelectedMarket((current) => catalogMarkets.find((market) => market.asset === current?.asset) || catalogMarkets[0]);
  }, [catalog.data]);

  useEffect(() => {
    if (!publicClient || markets.length === 0) {
      setMarketQuotes({});
      return;
    }
    let cancelled = false;
    void Promise.all(markets.map(async (market) => {
      const [roundData, oracleDecimals] = await Promise.all([
        publicClient.readContract({ address: market.oracle, abi: mockPriceFeedAbi, functionName: "latestRoundData" }),
        publicClient.readContract({ address: market.oracle, abi: mockPriceFeedAbi, functionName: "decimals" }),
      ]);
      const [, answer, , updatedAt] = roundData as readonly [bigint, bigint, bigint, bigint, bigint];
      let maxPriceAge = DEFAULT_MAX_PRICE_AGE;
      let annualInterestBps = DEFAULT_ANNUAL_INTEREST_BPS;
      let currentBorrowRateBps = DEFAULT_ANNUAL_INTEREST_BPS;
      let utilizationBps = 0n;
      let state = 0;
      let reason = 0;
      let oracleHealthy = true;
      let transfersLive = true;
      if (market.market !== ZERO_ADDRESS) {
        [
          maxPriceAge,
          [state, reason, oracleHealthy, transfersLive],
          annualInterestBps,
          currentBorrowRateBps,
          utilizationBps,
        ] = await Promise.all([
          publicClient.readContract({ address: market.market, abi: stonkLendAbi, functionName: "maxPriceAge" }) as Promise<bigint>,
          publicClient.readContract({ address: market.market, abi: stonkLendAbi, functionName: "getMarketStatus" }) as Promise<readonly [number, number, boolean, boolean]>,
          publicClient.readContract({ address: market.market, abi: stonkLendAbi, functionName: "annualInterestBps" }) as Promise<bigint>,
          publicClient.readContract({ address: market.market, abi: stonkLendAbi, functionName: "currentBorrowRateBps" }) as Promise<bigint>,
          publicClient.readContract({ address: market.market, abi: stonkLendAbi, functionName: "utilizationBps" }) as Promise<bigint>,
        ]);
      }
      return [market.asset.toLowerCase(), {
        price: answer,
        updatedAt,
        oracleDecimals: Number(oracleDecimals),
        maxPriceAge,
        annualInterestBps,
        currentBorrowRateBps,
        utilizationBps,
        state,
        reason,
        oracleHealthy,
        transfersLive,
      }] as const;
    })).then((entries) => {
      if (!cancelled) setMarketQuotes(Object.fromEntries(entries));
    }).catch((error) => {
      if (!cancelled) setNotice(error instanceof Error ? error.message : String(error));
    });
    return () => {
      cancelled = true;
    };
  }, [markets, publicClient, summaryRefreshKey]);

  useEffect(() => {
    if (!publicClient || !selectedMarket || selectedMarket.market === ZERO_ADDRESS) {
      setLiquidatablePositions([]);
      return;
    }
    let cancelled = false;
    setLiquidatablePositions(undefined);
    void publicClient.readContract({
      address: selectedMarket.market,
      abi: stonkLendAbi,
      functionName: "getBorrowers",
    }).then(async (borrowers) => {
      const positions = await Promise.all((borrowers as readonly Address[]).map(async (borrower) => ({
        borrower,
        position: await publicClient.readContract({
          address: selectedMarket.market,
          abi: stonkLendAbi,
          functionName: "getMarketPosition",
          args: [borrower],
        }) as readonly bigint[],
      })));
      if (cancelled) return;
      setLiquidatablePositions(positions
        .filter(({ position }) => position[4] > 0n && position[0] > 0n && position[5] < 1_000_000_000_000_000_000n)
        .map(({ borrower, position }) => ({
          borrower,
          collateral: position[0],
          debt: position[4],
        })));
    }).catch((error) => {
      if (!cancelled) {
        setLiquidatablePositions([]);
        setNotice(error instanceof Error ? error.message : String(error));
      }
    });
    return () => {
      cancelled = true;
    };
  }, [publicClient, selectedMarket, summaryRefreshKey]);

  useEffect(() => {
    void reload().catch((error) => setNotice(error instanceof Error ? error.message : String(error)));
  }, [address, publicClient, selectedMarket, stablecoin.data, registryStablecoin.data]);

  useEffect(() => {
    if (!publicClient || !address || !selectedMarket || selectedMarket.market === ZERO_ADDRESS || !collateralAmount.trim()) {
      setBorrowPreview(undefined);
      return;
    }
    let amount: bigint;
    try {
      amount = parseUnits(collateralAmount, assetDecimals);
    } catch {
      setBorrowPreview(undefined);
      return;
    }
    let cancelled = false;
    void publicClient.readContract({
      address: selectedMarket.market,
      abi: stonkLendAbi,
      functionName: "previewDepositBorrow",
      args: [address, amount],
    }).then((preview) => {
      if (cancelled) return;
      const [capacity, fundedNow, pendingAfter] = preview as readonly bigint[];
      setBorrowPreview({ capacity, fundedNow, pendingAfter });
    }).catch(() => {
      if (!cancelled) setBorrowPreview(undefined);
    });
    return () => {
      cancelled = true;
    };
  }, [address, assetDecimals, collateralAmount, publicClient, selectedMarket]);

  useEffect(() => {
    if (!publicClient || !address) {
      setMarketSummaries({});
      return;
    }
    let cancelled = false;
    void Promise.all(markets.map(async (market) => {
      const [assetDigits, walletCollateral] = await Promise.all([
        publicClient.readContract({ address: market.asset, abi: mockUsdcAbi, functionName: "decimals" }),
        publicClient.readContract({ address: market.asset, abi: mockUsdcAbi, functionName: "balanceOf", args: [address] }),
      ]);
      if (market.market === ZERO_ADDRESS) {
        return [market.asset.toLowerCase(), {
          walletCollateral: walletCollateral as bigint,
          depositedCollateral: 0n,
          fundedDebt: 0n,
          pendingBorrowPosition: 0n,
          borrowCapacity: 0n,
          unlentLiquidity: 0n,
          lenderClaim: 0n,
          lenderAvailable: 0n,
          assetDecimals: Number(assetDigits),
          pendingBorrow: 0n,
          unfundedCollateral: 0n,
        }] as const;
      }
      const [marketPosition, unlentLiquidity, pendingBorrow, lenderClaim, lenderAvailable, marketPrice, effectiveBorrowLtvBps, oracleDigits] = await Promise.all([
        publicClient.readContract({ address: market.market, abi: stonkLendAbi, functionName: "getMarketPosition", args: [address] }),
        publicClient.readContract({ address: market.market, abi: stonkLendAbi, functionName: "cashLiquidity" }),
        publicClient.readContract({ address: market.market, abi: stonkLendAbi, functionName: "totalPendingBorrow" }),
        publicClient.readContract({ address: market.market, abi: stonkLendAbi, functionName: "liquidityClaim", args: [address] }),
        publicClient.readContract({ address: market.market, abi: stonkLendAbi, functionName: "availableWithdrawal", args: [address] }),
        publicClient.readContract({ address: market.market, abi: stonkLendAbi, functionName: "price" }),
        publicClient.readContract({ address: market.market, abi: stonkLendAbi, functionName: "effectiveBorrowLtvBps", args: [address] }).catch(() => 5_000n),
        publicClient.readContract({ address: market.market, abi: stonkLendAbi, functionName: "oracleDecimals" }),
      ]);
      const position = marketPosition as readonly bigint[];
      const pendingBorrowAmount = pendingBorrow as bigint;
      return [market.asset.toLowerCase(), {
        walletCollateral: walletCollateral as bigint,
        depositedCollateral: position[0],
        fundedDebt: position[4],
        pendingBorrowPosition: await publicClient.readContract({ address: market.market, abi: stonkLendAbi, functionName: "pendingBorrow", args: [address] }) as bigint,
        borrowCapacity: position[6],
        unlentLiquidity: unlentLiquidity as bigint,
        lenderClaim: lenderClaim as bigint,
        lenderAvailable: lenderAvailable as bigint,
        assetDecimals: Number(assetDigits),
        pendingBorrow: pendingBorrowAmount,
        unfundedCollateral: collateralForPendingBorrow(
          pendingBorrowAmount,
          marketPrice as bigint,
          effectiveBorrowLtvBps as bigint,
          Number(assetDigits),
          Number(oracleDigits),
        ),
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

  const refreshCatalog = async () => {
    const refreshedCatalog = await catalog.refetch();
    if (!refreshedCatalog.data) return;
    const [assets, symbols, names, oracles, marketAddresses, statuses] = refreshedCatalog.data as [
      Address[], string[], string[], Address[], Address[], number[],
    ];
    const refreshedMarkets = assets.map((asset, index) => ({
      asset,
      market: marketAddresses[index],
      oracle: oracles[index],
      symbol: symbols[index],
      name: names[index],
      status: statuses[index],
    }));
    setMarkets(refreshedMarkets);
    setSelectedMarket((current) => refreshedMarkets.find((market) => market.asset === current?.asset) || refreshedMarkets[0]);
  };

  const execute = async (label: string, operation: () => Promise<`0x${string}`>) => {
    setBusy(true);
    setNotice(`${label}…`);
    try {
      const hash = await operation();
      const receipt = await publicClient?.waitForTransactionReceipt({ hash });
      if (receipt?.status !== "success") throw new Error("Transaction reverted.");
      resetTransactionInputs();
      setNotice(`${label} confirmed.`);
      showTransactionNotice("success", `${label} confirmed.`);
      await refreshCatalog();
      setSummaryRefreshKey((key) => key + 1);
      await reload();
    } catch (error) {
      const message = `${label} failed: ${error instanceof Error ? error.message : String(error)}`;
      setNotice(message);
      showTransactionNotice("error", message);
    } finally {
      setBusy(false);
    }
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
        });
        const approvalReceipt = await publicClient.waitForTransactionReceipt({ hash: approval });
        if (approvalReceipt.status !== "success") throw new Error("Approval transaction reverted.");
      }
      setNotice(`${label}…`);
      const hash = await operation();
      const receipt = await publicClient.waitForTransactionReceipt({ hash });
      if (receipt.status !== "success") throw new Error("Transaction reverted.");
      resetTransactionInputs();
      setNotice(`${label} confirmed.`);
      showTransactionNotice("success", `${label} confirmed.`);
      await refreshCatalog();
      setSummaryRefreshKey((key) => key + 1);
      await reload();
    } catch (error) {
      const message = `${label} failed: ${error instanceof Error ? error.message : String(error)}`;
      setNotice(message);
      showTransactionNotice("error", message);
    } finally {
      setBusy(false);
    }
  };

  const claimMockTokens = async () => {
    if (!faucetAddress || !address || !publicClient) {
      setNotice("Connect a wallet before claiming test tokens.");
      return;
    }
    if (chainId !== appChain.id) {
      setNotice(`Switch to ${appChain.name} before claiming test tokens.`);
      return;
    }
    setBusy(true);
    try {
      setNotice("Claiming test tokens…");
      const hash = await writeContractAsync({
        address: faucetAddress,
        abi: mockFaucetAbi,
        functionName: "claim",
      });
      const receipt = await publicClient.waitForTransactionReceipt({ hash });
      if (receipt.status !== "success") throw new Error("Faucet transaction reverted.");
      setNotice("Test tokens claimed.");
      showTransactionNotice("success", "Test tokens claimed.");
      await refreshCatalog();
      setSummaryRefreshKey((key) => key + 1);
      await reload();
    } catch (error) {
      const message = `Test token claim failed: ${error instanceof Error ? error.message : String(error)}`;
      setNotice(message);
      showTransactionNotice("error", message);
    } finally {
      setBusy(false);
    }
  };

  const firstBorrowWithSafetyMargin = async (marginBps: bigint) => {
    if (!selectedMarket || !registryAddress || !depositValue || !publicClient || !address) return;
    setBusy(true);
    try {
      let marketAddress = selectedMarket.market;
      if (marketAddress === ZERO_ADDRESS) {
        setNotice("Activating market…");
        const activationHash = await writeContractAsync({
          address: registryAddress,
          abi: assetDiscoveryRegistryAbi,
          functionName: "activateMarket",
          args: [selectedMarket.asset],
        });
        const activationReceipt = await publicClient.waitForTransactionReceipt({ hash: activationHash });
        if (activationReceipt.status !== "success") throw new Error("Market activation reverted.");
        marketAddress = await publicClient.readContract({
          address: registryAddress,
          abi: assetDiscoveryRegistryAbi,
          functionName: "marketOf",
          args: [selectedMarket.asset],
        }) as Address;
      }

      setNotice("Setting safety margin…");
      const marginHash = await writeContractAsync({
        address: marketAddress,
        abi: stonkLendAbi,
        functionName: "setSafetyMarginBps",
        args: [marginBps],
        gas: 1_000_000n,
      });
      const marginReceipt = await publicClient.waitForTransactionReceipt({ hash: marginHash });
      if (marginReceipt.status !== "success") throw new Error("Safety margin update reverted.");

      const allowance = await publicClient.readContract({
        address: selectedMarket.asset,
        abi: mockUsdcAbi,
        functionName: "allowance",
        args: [address!, marketAddress],
      }) as bigint;
      if (allowance < depositValue) {
        setNotice("Approving collateral…");
        const approvalHash = await writeContractAsync({
          address: selectedMarket.asset,
          abi: mockUsdcAbi,
          functionName: "approve",
          args: [marketAddress, (1n << 256n) - 1n],
        });
        const approvalReceipt = await publicClient.waitForTransactionReceipt({ hash: approvalHash });
        if (approvalReceipt.status !== "success") throw new Error("Collateral approval reverted.");
      }

      setNotice("Deposit Collateral…");
      const borrowHash = await writeContractAsync({
        address: marketAddress,
        abi: stonkLendAbi,
        functionName: "depositAndBorrow",
        args: [depositValue, MAX_UINT256],
        gas: 1_000_000n,
      });
      const borrowReceipt = await publicClient.waitForTransactionReceipt({ hash: borrowHash });
      if (borrowReceipt.status !== "success") throw new Error("Borrow transaction reverted.");
      resetTransactionInputs();
      setNotice("Deposit Collateral confirmed.");
      showTransactionNotice("success", "Deposit Collateral confirmed.");
      await refreshCatalog();
      setSummaryRefreshKey((key) => key + 1);
      await reload();
    } catch (error) {
      const message = `Deposit Collateral failed: ${error instanceof Error ? error.message : String(error)}`;
      setNotice(message);
      showTransactionNotice("error", message);
    } finally {
      setBusy(false);
    }
  };

  const depositAndBorrow = () => {
    if (!selectedMarket || !registryAddress || !depositValue) return;
    const requestedBorrow = MAX_UINT256;
    let marginBps: bigint | undefined;
    if (isFirstBorrow) {
      try {
        marginBps = parseUnits(safetyMarginInput || "0", 2);
      } catch {
        setNotice("Deposit Collateral failed: enter a valid safety margin.");
        return;
      }
      if (liquidationThresholdBps !== undefined && marginBps + 1_000n >= liquidationThresholdBps) {
        setNotice("Deposit Collateral failed: effective borrow LTV must be greater than 10%.");
        return;
      }
    }
    if (isFirstBorrow) {
      void firstBorrowWithSafetyMargin(marginBps!);
      return;
    }
    const spender = hasAttachedMarket ? selectedMarket.market : registryAddress;
    void approveAndWrite(
      "Deposit Collateral",
      selectedMarket.asset,
      spender,
      depositValue,
      async () => hasAttachedMarket
        ? writeContractAsync({
          address: selectedMarket.market,
          abi: stonkLendAbi,
          functionName: "depositAndBorrow",
          args: [depositValue, requestedBorrow],
        })
        : writeContractAsync({
          address: registryAddress,
          abi: assetDiscoveryRegistryAbi,
          functionName: "activateAndDepositBorrow",
          args: [selectedMarket.asset, depositValue, requestedBorrow],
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
        })
        : writeContractAsync({
          address: registryAddress,
          abi: assetDiscoveryRegistryAbi,
          functionName: "activateAndSupply",
          args: [selectedMarket.asset, supplyValue],
        }),
    );
  };

  const updateSafetyMargin = () => {
    if (!selectedMarket || !address) return;
    let marginBps: bigint;
    try {
      marginBps = parseUnits(safetyMarginInput || "0", 2);
    } catch {
      setNotice("Update safety margin failed: enter a valid percentage.");
      return;
    }
    if (liquidationThresholdBps === undefined || marginBps + 1_000n >= liquidationThresholdBps) {
      setNotice("Update safety margin failed: effective borrow LTV must be greater than 10%.");
      return;
    }
    void execute("Update safety margin", async () => writeContractAsync({
      address: selectedMarket.market,
      abi: stonkLendAbi,
      functionName: "setSafetyMarginBps",
      args: [marginBps],
      gas: 1_000_000n,
    }));
  };

  const liquidatePosition = (borrower: Address) => {
    if (!selectedMarket || !selectedStablecoin || !hasAttachedMarket) return;
    const key = borrower.toLowerCase();
    if (pendingLiquidations[key]) return;
    setPendingLiquidations((current) => ({ ...current, [key]: true }));
    void approveAndWrite(
      "Liquidate position",
      selectedStablecoin,
      selectedMarket.market,
      MAX_UINT256,
      async () => writeContractAsync({
          address: selectedMarket.market,
          abi: stonkLendAbi,
          functionName: "liquidate",
          args: [borrower],
          gas: 1_000_000n,
        }),
    ).finally(() => {
      setPendingLiquidations((current) => {
        const next = { ...current };
        delete next[key];
        return next;
      });
    });
  };

  const wrongNetwork = isConnected && chainId !== appChain.id;
  const hasAttachedMarket = Boolean(selectedMarket && selectedMarket.market !== ZERO_ADDRESS);
  const isFirstBorrow = !hasAttachedMarket
    || (position !== undefined && position[4] === 0n && pendingBorrowPosition === 0n);
  const selectedStablecoin = (stablecoin.data || registryStablecoin.data) as Address | undefined;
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
  const selectedQuote = selectedMarket ? marketQuotes[selectedMarket.asset.toLowerCase()] : undefined;
  const hasLiquidatablePositions = (liquidatablePositions?.length ?? 0) > 0;
  const quoteAgeSeconds = (quote: MarketQuote) => Math.max(0, Math.floor(now / 1000) - Number(quote.updatedAt));
  const isQuoteStale = (quote: MarketQuote) => BigInt(quoteAgeSeconds(quote)) > quote.maxPriceAge;
  const isMarketImpaired = (quote: MarketQuote) => quote.state !== 0 || quote.reason !== 0 || !quote.oracleHealthy || !quote.transfersLive || isQuoteStale(quote);
  const formatAge = (seconds: number) => {
    if (seconds < 60) return `${seconds}s`;
    if (seconds < 3_600) return `${Math.floor(seconds / 60)}m`;
    if (seconds < 86_400) return `${Math.floor(seconds / 3_600)}h`;
    return `${Math.floor(seconds / 86_400)}d`;
  };
  const pendingBorrowDemand = selectedSummary?.pendingBorrow ?? 0n;
  const depositLimit = selectedSummary?.walletCollateral ?? walletCollateralBalance;
  const hasDepositedCollateral = position !== undefined && position[0] > 0n;
  const depositValue = (() => {
    try {
      return parseUnits(collateralAmount || "0", assetDecimals);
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
  const depositEmpty = collateralAmount.trim() === "" || depositValue === 0n;
  const repayEmpty = repayAmount.trim() === "" || repayValue === 0n;
  const supplyEmpty = supplyAmount.trim() === "" || supplyValue === 0n;
  const withdrawCollateralValue = (() => {
    try {
      return parseUnits(withdrawCollateralAmount || "0", assetDecimals);
    } catch {
      return undefined;
    }
  })();
  const withdrawCollateralLimit = position?.[0];
  const safeWithdrawCollateralLimit = maxWithdrawableCollateral ?? 0n;
  const withdrawCollateralEmpty = withdrawCollateralAmount.trim() === "" || withdrawCollateralValue === 0n;
  const withdrawLiquidityEmpty = withdrawLiquidityAmount.trim() === "" || withdrawLiquidityValue === 0n;
  const depositInvalid = !depositEmpty && (depositValue === undefined || (depositLimit !== undefined && depositValue > depositLimit));
  const depositAmountValid = !depositEmpty && !depositInvalid && depositValue !== undefined && depositValue > 0n;
  const repayInvalid = !repayEmpty && (repayValue === undefined || (repayLimit !== undefined && repayValue > repayLimit));
  const expectedCollateralRefund = !repayEmpty && !repayInvalid && position && repayValue !== undefined && position[4] > 0n
    ? repayValue >= position[4] ? position[0] : (position[0] * repayValue) / position[4]
    : undefined;
  const withdrawCollateralInvalid = !withdrawCollateralEmpty && (withdrawCollateralValue === undefined || withdrawCollateralLimit === undefined || withdrawCollateralValue > safeWithdrawCollateralLimit);
  const supplyInvalid = !supplyEmpty && (supplyValue === undefined || supplyValue > supplyLimit);
  const withdrawLiquidityInvalid = !withdrawLiquidityEmpty && (withdrawLiquidityValue === undefined || (withdrawLiquidityLimit !== undefined && withdrawLiquidityValue > withdrawLiquidityLimit));
  const depositRemaining = depositLimit === undefined
    ? "Loading available collateral…"
    : <><DisplayAmount value={depositLimit > (depositValue ?? 0n) ? depositLimit - (depositValue ?? 0n) : 0n} decimals={assetDecimals} /> remaining</>;
  const repayRemaining = repayLimit === undefined
    ? "Loading outstanding debt…"
    : <><DisplayAmount value={repayLimit > (repayValue ?? 0n) ? repayLimit - (repayValue ?? 0n) : 0n} decimals={stablecoinDecimals} /> USDC debt remaining</>;
  const withdrawCollateralRemaining = withdrawCollateralLimit === undefined
    ? "Loading deposited collateral…"
    : <><DisplayAmount value={safeWithdrawCollateralLimit > (withdrawCollateralValue ?? 0n) ? safeWithdrawCollateralLimit - (withdrawCollateralValue ?? 0n) : 0n} decimals={assetDecimals} /> safely withdrawable</>;
  const supplyRemaining = <><DisplayAmount value={supplyLimit > (supplyValue ?? 0n) ? supplyLimit - (supplyValue ?? 0n) : 0n} decimals={stablecoinDecimals} /> USDC remaining in wallet</>;
  const withdrawLiquidityRemaining = withdrawLiquidityLimit === undefined
    ? "Loading available withdrawal…"
    : <><DisplayAmount value={withdrawLiquidityLimit > (withdrawLiquidityValue ?? 0n) ? withdrawLiquidityLimit - (withdrawLiquidityValue ?? 0n) : 0n} decimals={stablecoinDecimals} /> USDC claim remaining</>;
  const lenderClaim = liquidityClaim ?? 0n;
  const lenderAvailable = availableLiquidityWithdrawal ?? 0n;
  const lenderLoanedOut = lenderClaim > lenderAvailable ? lenderClaim - lenderAvailable : 0n;
  const currentLtvBps = position && position[1] > 0n ? (position[4] * 10_000n) / position[1] : 0n;
  const safetyMarginValue = (() => {
    try {
      return parseUnits(safetyMarginInput || "0", 2);
    } catch {
      return undefined;
    }
  })();
  const safetyMarginInvalid = safetyMarginValue === undefined
    || (liquidationThresholdBps !== undefined && safetyMarginValue + 1_000n >= liquidationThresholdBps);
  const safetyMarginHint = liquidationThresholdBps === undefined
    ? "Loading max LTV…"
    : safetyMarginValue === undefined
      ? "Enter a valid safety margin."
      : <>Effective borrow LTV of {formatDisplayAmount(
        liquidationThresholdBps > safetyMarginValue ? liquidationThresholdBps - safetyMarginValue : 0n,
        2,
      )}%, max LTV is {formatDisplayAmount(liquidationThresholdBps, 2)}%.</>;
  const maxImmediatelyLoanable = pendingBorrowDemand < supplyLimit ? pendingBorrowDemand : supplyLimit;
  const borrowerMarkets = markets.filter((market) => {
    const summary = summaryFor(market);
    return summary && (summary.depositedCollateral > 0n || summary.fundedDebt > 0n || summary.pendingBorrowPosition > 0n);
  });
  const lenderMarkets = markets.filter((market) => {
    const summary = summaryFor(market);
    return summary && summary.lenderClaim > 0n;
  });
  const hasBorrowerPosition = borrowerMarkets.length > 0;
  const hasLenderPosition = lenderMarkets.length > 0;
  const hasSinglePositionView = hasBorrowerPosition !== hasLenderPosition;

  useEffect(() => {
    if (hasBorrowerPosition && !hasLenderPosition) {
      setViewMode("borrower");
    } else if (hasLenderPosition && !hasBorrowerPosition) {
      setViewMode("lender");
    }
  }, [hasBorrowerPosition, hasLenderPosition]);

  const connectWallet = async (walletConnector: (typeof connectors)[number]) => {
    try {
      await connectAsync({ connector: walletConnector });
    } catch (error) {
      setNotice(`Wallet connection failed: ${error instanceof Error ? error.message : String(error)}`);
    }
  };
  const handleWalletClick = (walletConnector: (typeof connectors)[number], index: number) => {
    if (isTestWalletMode && index === connectedTestWalletIndex) {
      disconnect();
      return;
    }
    void connectWallet(walletConnector);
  };

  return (
    <main className="app-shell">
      {transactionNotice && <div
        className="transaction-modal-backdrop"
      >
        <div
          className={`transaction-modal transaction-modal-${transactionNotice.kind}`}
          role="dialog"
          aria-modal="true"
          aria-live="polite"
          onMouseEnter={() => setTransactionNoticePaused(true)}
          onMouseLeave={() => setTransactionNoticePaused(false)}
        >
          <p>{transactionNotice.message}</p>
          <button className="notice-dismiss" type="button" aria-label="Close transaction message" onClick={closeTransactionNotice}>×</button>
        </div>
      </div>}
      <header className="topbar">
        <div className="brand">
          <span className="eyebrow">{appChain.name.toUpperCase()}</span>
          <div className="brand-title-row">
            <h1><img className="brand-logo" src={logoUrl} alt="Stonk Lending" /></h1>
          </div>
        </div>
        <div className="topbar-status">
          <div className="wallet-status-details">
            <div className="wallet-actions"><strong data-testid="wallet-status">{short(address)}</strong>{wrongNetwork && <button className="button" onClick={() => switchChain({ chainId: appChain.id })} disabled={switching}>Switch network</button>}{isConnected && <button className="button button-quiet" onClick={() => disconnect()}>Disconnect</button>}</div>
            <span className="wallet-balance">USDC balance <strong>{isConnected ? <DisplayAmount value={usdcBalance} decimals={stablecoinDecimals} /> : "—"}</strong></span>
          </div>
        </div>
      </header>
      {(isTestWalletMode || !isConnected) && <section className={`panel wallet-panel ${isTestWalletMode ? "wallet-panel-test" : ""}`} aria-label={isTestWalletMode ? "Test-only wallet selector" : "Wallet connection"}>
        <div className="section-heading"><div><span className="eyebrow">{isTestWalletMode ? "TEST-ONLY" : "WALLET"}</span><h2>{isTestWalletMode ? "Test wallets (local only)" : "Connect a wallet"}</h2></div></div>
        {isTestWalletMode && <p className="test-wallet-notice"><strong>Test environment only.</strong> These wallets are for local Anvil testing and must never be used with production funds.</p>}
        <div className="row">
          {visibleConnectors.map((walletConnector, index) => {
            const connected = index === connectedTestWalletIndex;
            return <button
              className={`button ${connected ? "button-wallet-connected" : ""}`}
              key={`${walletConnector.uid}-${index}`}
              aria-pressed={connected}
              disabled={connecting}
              onClick={() => handleWalletClick(walletConnector, index)}
            >
              {isTestWalletMode ? walletNames[index] : "MetaMask"}
            </button>;
          })}
        </div>
      </section>}
      {faucetAddress && <section className="panel faucet-panel" aria-label="Base Sepolia testnet faucet">
        <div className="section-heading"><div><span className="eyebrow">BASE SEPOLIA FAUCET</span><h2>Get test tokens</h2></div></div>
        <p>Claim 25,000 mock USDC, 100 mAAPL, and 100 mTSLA once per hour. These tokens have no real-world value.</p>
        <button className="button button-primary" type="button" onClick={() => void claimMockTokens()} disabled={busy || !isConnected || wrongNetwork}>
          {!isConnected ? "Connect wallet to claim" : wrongNetwork ? "Switch to Base Sepolia" : "Claim test tokens"}
        </button>
      </section>}
      {(borrowerMarkets.length > 0 || lenderMarkets.length > 0) && <section className="panel position-summary" aria-label="Overall position summary">
        <div className="section-heading"><div><span className="eyebrow">YOUR POSITION</span><h2>Across all markets</h2></div></div>
        <div className="position-summary-grid">
          {lenderMarkets.length > 0 && <div>
            <h3>Lending</h3>
            {lenderMarkets.map((market) => {
              const summary = summaryFor(market)!;
              return <button className="position-summary-link" type="button" key={`lender-${market.asset}`} onClick={() => {
                setViewMode("lender");
                setSelectedMarket(market);
              }}>
                <strong>{market.symbol}</strong>
                <span><DisplayAmount value={summary.lenderClaim} decimals={stablecoinDecimals} /> USDC claim · <DisplayAmount value={summary.lenderAvailable} decimals={stablecoinDecimals} /> available</span>
              </button>;
            })}
          </div>}
          {borrowerMarkets.length > 0 && <div>
            <h3>Borrowing</h3>
            {borrowerMarkets.map((market) => {
              const summary = summaryFor(market)!;
              return <button className="position-summary-link" type="button" key={`borrower-${market.asset}`} onClick={() => {
                setViewMode("borrower");
                setSelectedMarket(market);
              }}>
                <strong>{market.symbol}</strong>
                <span><DisplayAmount value={summary.depositedCollateral} decimals={summary.assetDecimals} /> collateral · <DisplayAmount value={summary.fundedDebt} decimals={stablecoinDecimals} /> USDC debt</span>
              </button>;
            })}
          </div>}
        </div>
      </section>}
      {!hasSinglePositionView && <section className="panel role-selector" aria-label="View mode">
        <span className="eyebrow">VIEW AS</span>
        <div className="row" role="group" aria-label="Borrower or lender view">
          <button className={`button ${viewMode === "borrower" ? "button-primary" : "button-quiet"}`} type="button" aria-pressed={viewMode === "borrower"} onClick={() => setViewMode("borrower")}>Borrower</button>
          <button className={`button ${viewMode === "lender" ? "button-primary" : "button-quiet"}`} type="button" aria-pressed={viewMode === "lender"} onClick={() => setViewMode("lender")}>Lender</button>
        </div>
      </section>}
      <section className="panel">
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
            {markets.map((market) => {
              const summary = summaryFor(market);
              const quote = marketQuotes[market.asset.toLowerCase()];
              const hasSpareCollateral = viewMode === "lender" && summary !== undefined && summary.pendingBorrow > 0n;
              const hasUnlentUsdc = viewMode === "borrower" && summary !== undefined && summary.unlentLiquidity > 0n;
              return <button
                className={`market-menu-option ${hasSpareCollateral || hasUnlentUsdc ? "market-menu-option-opportunity" : ""}`}
                type="button"
                role="option"
                aria-selected={selectedMarket?.asset === market.asset}
                key={market.asset}
                onClick={() => {
                  setSelectedMarket(market);
                  setMarketMenuOpen(false);
                }}
              >
                <span><strong>{market.symbol}</strong> ({market.name})</span>
                <span className={quote && isMarketImpaired(quote) ? "market-option-status market-option-status-impaired" : "market-option-status"}>
                  {quote ? (isMarketImpaired(quote) ? "Market impaired" : "Market active") : "Loading market status…"}
                </span>
                {summary && <span>
                  {summary.unfundedCollateral > 0n || (summary.unlentLiquidity === 0n && viewMode === "lender")
                    ? <>Market idle collateral: <DisplayAmount value={summary.unfundedCollateral} decimals={summary.assetDecimals} /> {market.symbol}</>
                    : <>Market unlent liquidity: <DisplayAmount value={summary.unlentLiquidity} decimals={stablecoinDecimals} /> USDC</>}
                </span>}
                {summary && viewMode === "borrower" && <>
                  <span>Your wallet: <DisplayAmount value={summary.walletCollateral} decimals={summary.assetDecimals} /></span>
                  <span>Your position: deposited <DisplayAmount value={summary.depositedCollateral} decimals={summary.assetDecimals} />, funded debt <DisplayAmount value={summary.fundedDebt} decimals={stablecoinDecimals} />, pending borrow <DisplayAmount value={summary.pendingBorrowPosition} decimals={stablecoinDecimals} /></span>
                </>}
                {summary && viewMode === "lender" && <span>
                  Your position: deposited <DisplayAmount value={summary.lenderClaim} decimals={stablecoinDecimals} />, loaned out <DisplayAmount value={summary.lenderClaim > summary.lenderAvailable ? summary.lenderClaim - summary.lenderAvailable : 0n} decimals={stablecoinDecimals} />, available to withdraw <DisplayAmount value={summary.lenderAvailable} decimals={stablecoinDecimals} />
                </span>}
                {hasSpareCollateral && <span className="market-menu-opportunity">
                  <strong>Collateral awaiting liquidity: <DisplayAmount value={summary.unfundedCollateral} decimals={summary.assetDecimals} /> {market.symbol}</strong>
                </span>}
                {hasUnlentUsdc && <span className="market-menu-opportunity">
                  <strong>USDC available to borrow: <DisplayAmount value={summary.unlentLiquidity} decimals={stablecoinDecimals} /></strong>
                </span>}
              </button>;
            })}
          </div>}
        </div>
        {selectedMarket && <div
          className={`market-data-card market-data-selected ${selectedQuote && isQuoteStale(selectedQuote) ? "market-data-stale" : ""}`}
          aria-label={`${selectedMarket.symbol} market price`}
          data-testid={`market-data-${selectedMarket.symbol}`}
        >
          <div><strong>{selectedMarket.symbol}</strong><span>{selectedMarket.name}</span></div>
          {selectedQuote
            ? <>
              <strong className="market-price"><DisplayAmount value={selectedQuote.price} decimals={selectedQuote.oracleDecimals} /> USD</strong>
              <span className={isQuoteStale(selectedQuote) ? "market-age-stale" : ""}>Price age {formatAge(quoteAgeSeconds(selectedQuote))} · threshold {formatAge(Number(selectedQuote.maxPriceAge))}</span>
              <span>Base annual interest {formatDisplayAmount(selectedQuote.annualInterestBps, 2)}% · current borrow rate {formatDisplayAmount(selectedQuote.currentBorrowRateBps, 2)}%</span>
              <span>Utilization {formatDisplayAmount(selectedQuote.utilizationBps, 2)}%</span>
              <span className={isMarketImpaired(selectedQuote) ? "market-status-impaired" : "market-status-healthy"}>{isMarketImpaired(selectedQuote) ? "Market impaired" : "Market active"}</span>
            </>
            : <span>Loading price and market status…</span>}
          {hasLiquidatablePositions && <p className="market-liquidation-alert" role="alert"><strong>Liquidateable positions are available in this market.</strong></p>}
        </div>}
      </section>
      {selectedMarket ? <div className="dashboard-grid">
        {viewMode === "borrower" && <section className="panel">
          <div className="section-heading"><div><span className="eyebrow">BORROWER</span><h2>Deposit Collateral</h2></div></div>
          <label>Collateral amount<input aria-label="Collateral amount" type="number" min="0" step="any" className={depositInvalid ? "input-invalid" : ""} aria-invalid={depositInvalid} value={collateralAmount} onChange={(event) => setCollateralAmount(event.target.value)} /><button className="button button-max" type="button" aria-label="Max collateral" disabled={depositLimit === undefined || depositLimit === 0n} onClick={() => setCollateralAmount(formatUnits(depositLimit ?? 0n, assetDecimals))}>Max</button><span className={`input-hint ${depositInvalid ? "capacity-limited" : ""}`}>({depositRemaining}{depositInvalid && depositLimit !== undefined ? " — exceeds wallet collateral" : ""})</span></label>
          <div className="sub" aria-live="polite">
            {!collateralAmount.trim()
              ? "Enter collateral to preview borrowing."
              : !hasAttachedMarket
                ? "No USDC is available to borrow yet. Deposit collateral now and your loan will be funded automatically when a lender supplies USDC."
                : borrowPreview
                  ? <>Expected initial borrowing capacity: <DisplayAmount value={borrowPreview.capacity} decimals={stablecoinDecimals} /> USDC. This is below the liquidation threshold by your safety margin. Borrowed now: <DisplayAmount value={borrowPreview.fundedNow} decimals={stablecoinDecimals} /> USDC. Will be borrowed when liquidity arrives: <DisplayAmount value={borrowPreview.pendingAfter} decimals={stablecoinDecimals} /> USDC.</>
                  : "Loading borrowing preview…"}
          </div>
          {isFirstBorrow && <label>Safety margin for first borrow (%)
            <input aria-label="Safety margin for first borrow" type="number" min="0" step="0.01" value={safetyMarginInput} className={safetyMarginInvalid ? "input-invalid" : ""} aria-invalid={safetyMarginInvalid} onChange={(event) => setSafetyMarginInput(event.target.value)} />
            <span className={`input-hint ${safetyMarginInvalid ? "capacity-limited" : ""}`}>{safetyMarginHint}</span>
          </label>}
          <button className="button button-primary" disabled={!isConnected || wrongNetwork || busy || !depositAmountValid || depositLimit === undefined || (isFirstBorrow && safetyMarginInvalid)} onClick={depositAndBorrow}>Deposit Collateral</button>
          {hasDepositedCollateral && <div className="panel panel-soft unwind-panel">
            <div className="section-heading"><div><span className="eyebrow">POSITION MANAGEMENT</span><h3>Unwind position</h3></div></div>
            <label>USDC to repay<input aria-label="USDC to repay" type="number" min="0" step="any" className={repayInvalid ? "input-invalid" : ""} aria-invalid={repayInvalid} value={repayAmount} onChange={(event) => setRepayAmount(event.target.value)} /><span className={`input-hint ${repayInvalid ? "capacity-limited" : ""}`}>({repayRemaining}{repayInvalid && repayLimit !== undefined ? " — exceeds repayable balance" : ""})</span></label>
            <p className="sub">Expected collateral refund: {expectedCollateralRefund === undefined ? "—" : <><DisplayAmount value={expectedCollateralRefund} decimals={assetDecimals} /> {selectedMarket.symbol}</>}</p>
            <div className="row">
              <button className="button button-primary" disabled={!isConnected || wrongNetwork || busy || !hasAttachedMarket || !selectedStablecoin || repayEmpty || repayInvalid || repayLimit === undefined} onClick={() => approveAndWrite("Repay USDC and withdraw collateral", selectedStablecoin!, selectedMarket.market, repayValue!, async () => writeContractAsync({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "repay", args: [repayValue!], gas: 1_000_000n }))}>Repay USDC and withdraw collateral</button>
              <button className="button button-primary" disabled={!isConnected || wrongNetwork || busy || !hasAttachedMarket || !selectedStablecoin || repayEmpty || repayInvalid || repayLimit === undefined} onClick={() => approveAndWrite("Repay USDC only", selectedStablecoin!, selectedMarket.market, repayValue!, async () => writeContractAsync({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "repayOnly", args: [repayValue!], gas: 1_000_000n }))}>Repay USDC only</button>
              <button className="button button-primary" disabled={!isConnected || wrongNetwork || busy || !hasAttachedMarket || !selectedStablecoin || !position || position[4] === 0n || repayLimit === undefined || repayLimit !== position[4]} onClick={() => approveAndWrite("Repay all USDC and withdraw collateral", selectedStablecoin!, selectedMarket.market, MAX_UINT256, async () => writeContractAsync({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "repay", args: [MAX_UINT256], gas: 1_000_000n }))}>Repay all and withdraw collateral</button>
            </div>
            <label>Collateral to withdraw<input aria-label="Collateral to withdraw" type="number" min="0" step="any" className={withdrawCollateralInvalid ? "input-invalid" : ""} aria-invalid={withdrawCollateralInvalid} value={withdrawCollateralAmount} onChange={(event) => {
              setWithdrawMaxSafeSelected(false);
              setWithdrawCollateralAmount(event.target.value);
            }} /><button className="button button-max" type="button" aria-label="Max withdrawable collateral" disabled={maxWithdrawableCollateral === undefined || maxWithdrawableCollateral === 0n} onClick={() => {
              setWithdrawMaxSafeSelected(true);
              setWithdrawCollateralAmount(formatUnits(maxWithdrawableCollateral ?? 0n, assetDecimals));
            }}>Max safe</button><span className={`input-hint ${withdrawCollateralInvalid ? "capacity-limited" : ""}`}>({withdrawCollateralRemaining}{withdrawCollateralInvalid && withdrawCollateralLimit !== undefined ? " — exceeds safely withdrawable collateral" : ""})</span></label>
            <button className="button button-primary" disabled={!isConnected || wrongNetwork || busy || !hasAttachedMarket || withdrawCollateralEmpty || withdrawCollateralInvalid || withdrawCollateralValue === undefined} onClick={() => execute("Withdraw collateral", async () => writeContractAsync({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "withdraw", args: [withdrawMaxSafeSelected ? MAX_UINT256 : withdrawCollateralValue!], gas: 1_000_000n }))}>Withdraw collateral</button>
          </div>}
        </section>}
        {viewMode === "lender" && <section className="panel">
          <div className="section-heading"><div><span className="eyebrow">LIQUIDITY</span><h2>Fund this market</h2></div></div>
          <label>USDC to supply<input aria-label="USDC to supply" type="number" min="0" step="any" className={supplyInvalid ? "input-invalid" : ""} value={supplyAmount} onChange={(event) => setSupplyAmount(event.target.value)} /><button className="button button-max" type="button" aria-label="Max" disabled={supplyLimit === 0n} onClick={() => setSupplyAmount(formatUnits(supplyLimit, stablecoinDecimals))}>Max</button><button className="button button-max" type="button" aria-label="Max immediately loanable" disabled={supplyLimit === 0n || pendingBorrowDemand === 0n} onClick={() => setSupplyAmount(formatUnits(maxImmediatelyLoanable, stablecoinDecimals))}>Max immediately loanable</button><span className={`input-hint ${supplyInvalid ? "capacity-limited" : ""}`}>({supplyRemaining}{supplyInvalid ? " — exceeds wallet USDC" : ""})</span></label>
          <button className="button button-primary" disabled={!isConnected || wrongNetwork || busy || !selectedStablecoin || supplyEmpty || supplyInvalid} onClick={supplyAndMatch}>Deposit USDC and match loans</button>
          <p className="sub">Estimated matched immediately: {supplyValue === undefined ? "—" : <DisplayAmount value={immediatelyMatched} decimals={stablecoinDecimals} />} USDC. Awaiting collateral: {supplyValue === undefined ? "—" : <DisplayAmount value={waitingSupply} decimals={stablecoinDecimals} />} USDC.</p>
          <p className="sub">Wallet USDC: <DisplayAmount value={usdcBalance} decimals={stablecoinDecimals} /> · Market liquidity: {liquidity === undefined ? "—" : <DisplayAmount value={liquidity} decimals={stablecoinDecimals} />}.</p>
          <p>Market claim: {liquidityClaim === undefined ? "—" : <DisplayAmount value={liquidityClaim} decimals={stablecoinDecimals} />} USDC · Available to withdraw: {availableLiquidityWithdrawal === undefined ? "—" : <DisplayAmount value={availableLiquidityWithdrawal} decimals={stablecoinDecimals} />} USDC</p>
          <label>USDC liquidity to withdraw<input aria-label="USDC liquidity to withdraw" type="number" min="0" step="any" className={withdrawLiquidityInvalid ? "input-invalid" : ""} aria-invalid={withdrawLiquidityInvalid} value={withdrawLiquidityAmount} onChange={(event) => setWithdrawLiquidityAmount(event.target.value)} /><button className="button button-max" type="button" aria-label="Max withdrawable USDC" disabled={withdrawLiquidityLimit === undefined || withdrawLiquidityLimit === 0n} onClick={() => setWithdrawLiquidityAmount(formatUnits(withdrawLiquidityLimit ?? 0n, stablecoinDecimals))}>Max</button><span className={`input-hint ${withdrawLiquidityInvalid ? "capacity-limited" : ""}`}>({withdrawLiquidityRemaining}{withdrawLiquidityInvalid && withdrawLiquidityLimit !== undefined ? " — exceeds available withdrawal" : ""})</span></label>
          <button className="button button-primary" disabled={!isConnected || wrongNetwork || busy || !hasAttachedMarket || withdrawLiquidityEmpty || withdrawLiquidityInvalid || withdrawLiquidityLimit === undefined} onClick={() => execute("Withdraw liquidity", async () => writeContractAsync({ address: selectedMarket.market, abi: stonkLendAbi, functionName: "withdrawLiquidity", args: [withdrawLiquidityValue!], gas: 1_000_000n }))}>Withdraw liquidity</button>
          <p data-testid="transaction-status" role="status">{notice}</p>
        </section>}
        {viewMode === "lender" && <section className="panel" data-testid="lender-position">
          <div className="section-heading"><div><span className="eyebrow">POSITION</span><h2>Lender position</h2></div></div>
          <p>Deposited: {liquidityClaim === undefined ? "—" : <DisplayAmount value={lenderClaim} decimals={stablecoinDecimals} />} USDC</p>
          <p>Loaned out: {liquidityClaim === undefined ? "—" : <DisplayAmount value={lenderLoanedOut} decimals={stablecoinDecimals} />} USDC</p>
          <p>Available to withdraw: {availableLiquidityWithdrawal === undefined ? "—" : <DisplayAmount value={lenderAvailable} decimals={stablecoinDecimals} />} USDC</p>
          <p>Unfunded collateral: {selectedSummary === undefined ? "—" : <DisplayAmount value={selectedSummary.unfundedCollateral} decimals={assetDecimals} />} {selectedMarket?.symbol ?? ""}</p>
        </section>}
        {viewMode === "lender" && hasLiquidatablePositions && <section className="panel">
          <div className="section-heading"><div><span className="eyebrow">LIQUIDATOR</span><h2>Liquidate unsafe position</h2></div></div>
          <p className="sub">Repay the borrower’s full debt in USDC and receive all of their collateral. The position must be below the liquidation threshold.</p>
          <div className="liquidatable-list">
            {liquidatablePositions?.map(({ borrower, collateral, debt }) => {
              const borrowerKey = borrower.toLowerCase();
              const pending = Boolean(pendingLiquidations[borrowerKey]);
              return <div className="liquidatable-row" key={borrower}>
                <div className="liquidatable-borrower">
                  <strong>Borrower</strong>
                  <code title={borrower}>{`${borrower.slice(0, 6)}…${borrower.slice(-4)}`}</code>
                </div>
                <div><span>Collateral</span><strong><DisplayAmount value={collateral} decimals={assetDecimals} /> {selectedMarket.symbol}</strong></div>
                <div><span>Accrued debt</span><strong><DisplayAmount value={debt} decimals={stablecoinDecimals} /> USDC</strong></div>
                <button
                  className="button button-primary"
                  disabled={!isConnected || wrongNetwork || busy || pending || !hasAttachedMarket || !selectedStablecoin}
                  onClick={() => liquidatePosition(borrower)}
                >
                  {pending ? "Liquidating…" : "Liquidate"}
                </button>
              </div>;
            })}
          </div>
        </section>}
        {viewMode === "borrower" && <section className="panel">
          <div className="section-heading"><div><span className="eyebrow">POSITION</span><h2>Current account</h2></div></div>
          <p>Wallet collateral: <DisplayAmount value={walletCollateralBalance} decimals={assetDecimals} /></p>
          <p>Deposited collateral: {position ? <DisplayAmount value={position[0]} decimals={assetDecimals} /> : "—"}</p>
          <p>Current LTV: {position ? `${formatDisplayAmount(currentLtvBps, 2)}%` : "—"} <span className="position-reference">(effective borrow LTV: {effectiveBorrowLtvBps === undefined ? "—" : `${formatDisplayAmount(effectiveBorrowLtvBps, 2)}%`})</span></p>
          {position && effectiveBorrowLtvBps !== undefined && liquidationThresholdBps !== undefined && currentLtvBps > effectiveBorrowLtvBps && <p className="capacity-limited" role="alert">
            {currentLtvBps > liquidationThresholdBps
              ? "Warning: current LTV exceeds the maximum LTV. This position is open to liquidation."
              : "Warning: current LTV exceeds your effective borrow LTV. Repay debt or reduce your safety margin before borrowing more."}
          </p>}
          {!isFirstBorrow && <label>Safety margin (%)
            <input aria-label="Safety margin" type="number" min="0" step="0.01" value={safetyMarginInput} className={safetyMarginInvalid ? "input-invalid" : ""} aria-invalid={safetyMarginInvalid} onChange={(event) => setSafetyMarginInput(event.target.value)} />
            <span className={`input-hint ${safetyMarginInvalid ? "capacity-limited" : ""}`}>{safetyMarginHint}</span>
          </label>}
          {!isFirstBorrow && <button className="button button-primary" disabled={!isConnected || wrongNetwork || busy || !hasAttachedMarket || safetyMarginInvalid} onClick={updateSafetyMargin}>Update safety margin</button>}
          <p>Estimated idle collateral: {estimatedIdleCollateralPct === undefined ? "—" : `${formatDisplayAmount(estimatedIdleCollateralPct, 2)}%`}</p>
          <p>Funded debt: {position ? <DisplayAmount value={position[4]} decimals={stablecoinDecimals} /> : "—"} USDC</p>
          <p>Pending borrow request: {position ? <DisplayAmount value={pendingBorrowPosition} decimals={stablecoinDecimals} /> : "—"} USDC</p>
          {pendingBorrowPosition > 0n && <p className="sub">Awaiting liquidity; this amount is not debt or accruing interest.</p>}
          <p data-testid="transaction-status" role="status">{positionMessage}</p>
        </section>}
      </div> : null}
      <footer className="app-footer">
        <span>© WiddIndustries Ltd 2026</span>
        <a href="https://github.com/henryw374/stonk-lend" target="_blank" rel="noreferrer">View source on GitHub</a>
      </footer>
    </main>
  );
}

createRoot(document.getElementById("root")!).render(<React.StrictMode><WagmiProvider config={config}><QueryClientProvider client={queryClient}><App /></QueryClientProvider></WagmiProvider></React.StrictMode>);
