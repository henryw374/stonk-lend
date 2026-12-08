import { createConfig, http } from "wagmi";
import { base, baseSepolia } from "wagmi/chains";
import { injected, mock } from "wagmi/connectors";
import type { Address } from "viem";

const chainId = Number(import.meta.env.VITE_CHAIN_ID || "8453");
const rpcUrl = (import.meta.env.VITE_RPC_URL || import.meta.env.VITE_BASE_SEPOLIA_RPC_URL ||
  (chainId === 84532 ? "https://sepolia.base.org" : "https://mainnet.base.org")) as string;

export const appChain = chainId === 84532 ? baseSepolia : chainId === 8453 ? base : {
  id: chainId,
  name: "Anvil Base Fork",
  nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
  rpcUrls: { default: { http: [rpcUrl] } },
} as const;

const testWalletB = (import.meta.env.VITE_TEST_WALLET_B ||
  "0x70997970C51812dc3A010C7d01b50e0d17dc79C8") as Address;
const testWalletC = (import.meta.env.VITE_TEST_WALLET_C ||
  "0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC") as Address;
const testWalletD = (import.meta.env.VITE_TEST_WALLET_D ||
  "0x90F79bf6EB2c4f870365E785982E1f101E93b906") as Address;
const testWalletE = (import.meta.env.VITE_TEST_WALLET_E ||
  "0x15d34AAf54267DB7D7c367839AAf71A00a2C6A65") as Address;

export const walletAddresses = [testWalletB, testWalletC, testWalletD, testWalletE];
export const isTestWalletMode = import.meta.env.VITE_E2E === "1" || import.meta.env.VITE_TEST_DRIVE === "1";
export const walletConnectors = isTestWalletMode
  ? [
      mock({ accounts: [testWalletB], features: { reconnect: true } }),
      mock({ accounts: [testWalletC], features: { reconnect: true } }),
      mock({ accounts: [testWalletD], features: { reconnect: true } }),
      mock({ accounts: [testWalletE], features: { reconnect: true } }),
    ]
  : [injected({ target: "metaMask", shimDisconnect: true })];
export const walletNames = isTestWalletMode
  ? ["Wallet B", "Wallet C", "Wallet D", "Wallet E"]
  : ["MetaMask"];

export const config = createConfig({
  chains: [appChain],
  connectors: walletConnectors,
  transports: { [appChain.id]: http(rpcUrl) },
});
