import { expect, test, type Page } from "@playwright/test";

test.describe.configure({ mode: "serial" });

async function openMarket(page: Page, symbol: string) {
  const marketButton = page.getByRole("button", { name: /Choose a market|—/ }).first();
  await marketButton.click();
  await page.getByRole("option", { name: new RegExp(symbol) }).click();
}

async function activateSelectedMarketIfNeeded(page: Page) {
  const activateButton = page.getByRole("button", { name: "Activate market" });
  if (await activateButton.isVisible()) {
    await activateButton.click();
    await expect(page.getByTestId("transaction-status")).toContainText("confirmed");
    await expect(page.getByRole("button", { name: "Deposit collateral" })).toBeVisible();
  }
}

test("a borrower can discover many cataloged markets and see which ones are active", async ({ page }) => {
  await page.goto("/");

  await page.getByRole("button", { name: "Wallet B" }).click();
  await page.getByRole("button", { name: "Choose a market" }).click();

  const marketOptions = page.getByRole("option");
  expect(await marketOptions.count()).toBeGreaterThanOrEqual(10);
  await expect(marketOptions.first()).toContainText(/Eligible|Active|Revoked|Impaired/);
});

test("a borrower can activate an eligible asset and continue without refreshing the page", async ({ page }) => {
  await page.goto("/");

  await page.getByRole("button", { name: "Wallet B" }).click();
  await openMarket(page, "AAPL");
  await activateSelectedMarketIfNeeded(page);
});

test("a borrower cannot borrow until another wallet supplies this isolated market", async ({ page }) => {
  await page.goto("/");

  await test.step("Wallet B chooses AAPL, activates it if necessary, and deposits collateral", async () => {
    await page.getByRole("button", { name: "Wallet B" }).click();
    await openMarket(page, "AAPL");
    await activateSelectedMarketIfNeeded(page);
    await page.getByRole("button", { name: /AAPL/ }).click();
    await expect(page.getByRole("option", { name: /AAPL/ })).toContainText(/Wallet:|Deposited:|Available to borrow:/);
    await page.getByRole("option", { name: /AAPL/ }).click();
    await page.getByLabel("Collateral amount").fill("999999");
    await expect(page.getByText(/exceeds wallet collateral/)).toBeVisible();
    await expect(page.getByRole("button", { name: "Deposit collateral" })).toBeDisabled();
    await page.getByLabel("Collateral amount").fill("1");
    await page.getByRole("button", { name: "Deposit collateral" }).click();
    await expect(page.getByTestId("transaction-status")).toContainText("confirmed");
  });

  await test.step("The UI explains that no USDC is available to borrow from an unfunded market", async () => {
    await expect(page.getByRole("button", { name: "Borrow USDC" })).toBeDisabled();
    await expect(page.getByText(/Available to borrow: 0/)).toBeVisible();
  });

  await test.step("Wallet C supplies USDC to the same market", async () => {
    await page.getByRole("button", { name: "Disconnect" }).click();
    await page.getByRole("button", { name: "Wallet C" }).click();
    await page.getByRole("button", { name: "Lender" }).click();
    await expect(page.getByRole("button", { name: "Borrow USDC" })).toBeHidden();
    await page.getByRole("button", { name: "Supply USDC" }).click();
    await expect(page.getByTestId("transaction-status")).toContainText("confirmed");
    await expect(page.getByText(/Market liquidity: [1-9]/)).toBeVisible();
  });

  await test.step("Wallet B reconnects and borrows against its own deposited collateral", async () => {
    await page.getByRole("button", { name: "Disconnect" }).click();
    await page.getByRole("button", { name: "Wallet B" }).click();
    await expect(page.getByRole("button", { name: "Borrow USDC" })).toBeDisabled();
    await page.getByLabel("USDC to borrow").fill("999999");
    await expect(page.getByText(/exceeds available capacity/)).toBeVisible();
    await expect(page.getByRole("button", { name: "Borrow USDC" })).toBeDisabled();
    await page.getByLabel("USDC to borrow").fill("100");
    await expect(page.getByRole("button", { name: "Borrow USDC" })).toBeEnabled();
    await page.getByRole("button", { name: "Borrow USDC" }).click();
    await expect(page.getByTestId("transaction-status")).toContainText("confirmed");
    await expect(page.getByText(/Total debt: [1-9]/)).toBeVisible();
  });
});

test("a borrower can repay debt and withdraw collateral only after becoming safe", async ({ page }) => {
  await page.goto("/");

  await page.getByRole("button", { name: "Wallet B" }).click();
  await openMarket(page, "AAPL");
  await activateSelectedMarketIfNeeded(page);

  await test.step("The borrower repays part of the outstanding USDC debt", async () => {
    await page.getByLabel("USDC to repay").fill("999999");
    await expect(page.getByText(/exceeds repayable balance/)).toBeVisible();
    await expect(page.getByRole("button", { name: "Repay USDC" })).toBeDisabled();
    await page.getByLabel("USDC to repay").fill("50");
    await page.getByRole("button", { name: "Repay USDC" }).click();
    await expect(page.getByTestId("transaction-status")).toContainText("confirmed");
  });

  await test.step("The borrower repays the remaining debt and sees zero debt", async () => {
    await page.getByRole("button", { name: "Repay all" }).click();
    await expect(page.getByTestId("transaction-status")).toContainText("confirmed");
    await expect(page.getByText(/Total debt: 0/)).toBeVisible();
  });

  await test.step("The borrower withdraws collateral after repayment", async () => {
    await page.getByLabel("Collateral to withdraw").fill("0.1");
    await page.getByRole("button", { name: "Withdraw collateral" }).click();
    await expect(page.getByTestId("transaction-status")).toContainText("confirmed");
    await page.getByLabel("Collateral to withdraw").fill("999999");
    await page.getByRole("button", { name: "Withdraw collateral" }).click();
    await expect(page.getByTestId("transaction-status")).toContainText("failed");
  });
});

test("a liquidity provider sees a market-local claim and can withdraw available liquidity", async ({ page }) => {
  await page.goto("/");

  await page.getByRole("button", { name: "Wallet C" }).click();
  await openMarket(page, "AAPL");
  await activateSelectedMarketIfNeeded(page);
  await page.getByRole("button", { name: "Lender" }).click();
  await page.getByRole("button", { name: /AAPL/ }).click();
  await expect(page.getByRole("option", { name: /AAPL/ })).toContainText(/Market assets available to lend against:/);
  await page.getByRole("option", { name: /AAPL/ }).click();

  await test.step("The provider supplies USDC to one isolated market", async () => {
    await page.getByLabel("USDC to supply").fill("999999");
    await expect(page.getByText(/exceeds wallet USDC/)).toBeVisible();
    await expect(page.getByRole("button", { name: "Supply USDC" })).toBeDisabled();
    await page.getByLabel("USDC to supply").fill("1000");
    await page.getByRole("button", { name: "Supply USDC" }).click();
    await expect(page.getByTestId("transaction-status")).toContainText("confirmed");
    await expect(page.getByText(/Market claim: [1-9]/)).toBeVisible();
  });

  await test.step("The provider withdraws an amount within the market's available cash", async () => {
    await page.getByLabel("USDC liquidity to withdraw").fill("999999");
    await expect(page.getByText(/exceeds available withdrawal/)).toBeVisible();
    await expect(page.getByRole("button", { name: "Withdraw liquidity" })).toBeDisabled();
    await page.getByLabel("USDC liquidity to withdraw").fill("100");
    await page.getByRole("button", { name: "Withdraw liquidity" }).click();
    await expect(page.getByTestId("transaction-status")).toContainText("confirmed");
  });
});

test("positions remain isolated when the borrower changes markets", async ({ page }) => {
  await page.goto("/");

  await page.getByRole("button", { name: "Wallet B" }).click();
  await openMarket(page, "AAPL");
  await activateSelectedMarketIfNeeded(page);
  await expect(page.getByRole("button", { name: "Supply USDC" })).toBeHidden();
  await page.getByLabel("Collateral amount").fill("1");
  await page.getByRole("button", { name: "Deposit collateral" }).click();
  await expect(page.getByTestId("transaction-status")).toContainText("confirmed");
  await expect(page.getByText(/Deposited collateral: [1-9]/)).toBeVisible();

  await openMarket(page, "GOOG");
  await expect(page.getByText("Deposited collateral: 0")).toBeVisible();
  await expect(page.getByText("Total debt: 0 USDC")).toBeVisible();
});
