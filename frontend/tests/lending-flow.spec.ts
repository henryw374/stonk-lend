import { expect, test, type Page } from "@playwright/test";

test.describe.configure({ mode: "serial" });

async function openMarket(page: Page, symbol: string) {
  const marketButton = page.getByRole("button", { name: /Choose a market|—/ }).first();
  await marketButton.click();
  await page.getByRole("option", { name: new RegExp(symbol) }).click();
}

test("a borrower can discover many cataloged markets", async ({ page }) => {
  await page.goto("/");
  await expect(page.getByRole("heading", { name: "Stonk Lending" })).toBeVisible();

  await page.getByRole("button", { name: "Wallet B" }).click();
  await expect(page.getByText(/USDC balance [1-9]/)).toBeVisible();
  await expect(page.locator(".brand-title-row [title]").first()).toHaveAttribute("title", /\./);
  await page.getByRole("button", { name: /Choose a market|—/ }).first().click();

  const marketOptions = page.getByRole("option");
  expect(await marketOptions.count()).toBeGreaterThanOrEqual(10);
  await expect(marketOptions.first()).toContainText(/AAPL|TSLA|GOOG/);
  await expect(marketOptions.first()).toContainText("Wallet:");
  await expect(marketOptions.first()).toContainText("Position:");
  await expect(marketOptions.first()).toContainText("Unlent liquidity:");
});

test("a borrower action activates an eligible market without a separate activation step", async ({ page }) => {
  await page.goto("/");

  await page.getByRole("button", { name: "Wallet B" }).click();
  await openMarket(page, "AAPL");
  await page.getByLabel("Collateral amount").fill("1");
  await page.getByRole("button", { name: "Deposit collateral and borrow" }).click();
  await expect(page.getByTestId("transaction-status")).toContainText("confirmed");
  await expect(page.getByLabel("Collateral amount")).toHaveValue("0");
  await expect(page.getByText(/Wallet collateral:/)).toBeVisible();
  await expect(page.getByText(/Expected borrowing capacity:/)).toBeVisible();
  await expect(page.getByText(/Borrowed now:/)).toBeVisible();
  await expect(page.getByText(/Will be borrowed when liquidity arrives:/)).toBeVisible();
});

test("a borrower waits for another wallet to supply this isolated market", async ({ page, browser }) => {
  await page.goto("/");

  await test.step("Wallet B chooses AAPL, activates it if necessary, and deposits collateral", async () => {
    await page.getByRole("button", { name: "Wallet B" }).click();
    await openMarket(page, "AAPL");
    await page.getByLabel("Collateral amount").fill("999999");
    await expect(page.getByText(/exceeds wallet collateral/)).toBeVisible();
    await expect(page.getByRole("button", { name: "Deposit collateral and borrow" })).toBeDisabled();
    await page.getByLabel("Collateral amount").fill("1");
    await page.getByRole("button", { name: "Deposit collateral and borrow" }).click();
    await expect(page.getByTestId("transaction-status")).toContainText("confirmed");
  });

  await test.step("The UI explains that the borrower is awaiting liquidity", async () => {
    await expect(page.getByText(/Awaiting liquidity; this amount is not debt/)).toBeVisible();
  });

  await test.step("Wallet C supplies USDC to the same market", async () => {
    const lenderPage = await browser.newPage();
    try {
      await lenderPage.goto("/");
      await lenderPage.getByRole("button", { name: "Wallet C" }).click();
      await expect(lenderPage.getByTestId("wallet-status")).toContainText("0x3C44");
      await lenderPage.getByRole("button", { name: "Lender" }).click();
      await expect(lenderPage.getByRole("button", { name: "Deposit USDC and match loans" })).toBeVisible();
      await lenderPage.getByLabel("USDC to supply").fill("100");
      await lenderPage.getByRole("button", { name: "Deposit USDC and match loans" }).click();
      await expect(lenderPage.getByTestId("transaction-status")).toContainText("confirmed");
      await expect(lenderPage.getByLabel("USDC to supply")).toHaveValue("0");
      await expect(lenderPage.getByText(/Market liquidity:/)).toBeVisible();
    } finally {
      await lenderPage.close();
    }
  });

  await test.step("Wallet B reconnects and sees that they have a loan in usdc against its own deposited collateral", async () => {
    await page.reload();
    await page.getByRole("button", { name: "Wallet B" }).click();
    await expect(page.getByTestId("wallet-status")).toContainText("0x7099");
    await expect(page.getByText(/Funded debt: [1-9]/)).toBeVisible();
  });
});

test("a borrower can repay debt and trigger pending demand matching", async ({ page }) => {
  await page.goto("/");

  await page.getByRole("button", { name: "Wallet B" }).click();
  await openMarket(page, "AAPL");

  await test.step("The borrower repays part of the outstanding USDC debt", async () => {
    await page.getByLabel("USDC to repay").fill("999999");
    await expect(page.getByText(/exceeds repayable balance/)).toBeVisible();
    await expect(page.getByRole("button", { name: "Repay USDC" })).toBeDisabled();
    await page.getByLabel("USDC to repay").fill("50");
    await page.getByRole("button", { name: "Repay USDC" }).click();
    await expect(page.getByTestId("transaction-status")).toContainText("confirmed");
    await expect(page.getByLabel("USDC to repay")).toHaveValue("0");
  });

  await test.step("The borrower repays and returned liquidity matches pending demand", async () => {
    await page.getByRole("button", { name: "Repay all" }).click();
    await expect(page.getByTestId("transaction-status")).toContainText("confirmed");
    await expect(page.getByText(/Funded debt: [1-9]/)).toBeVisible();
  });

  await test.step("The borrower withdraws collateral after repayment", async () => {
    await page.getByLabel("Collateral to withdraw").fill("0.1");
    await page.getByRole("button", { name: "Withdraw collateral" }).click();
    await expect(page.getByTestId("transaction-status")).toContainText("confirmed");
    await expect(page.getByLabel("Collateral to withdraw")).toHaveValue("0");
  });
});

test("a liquidity provider sees a market-local claim and can withdraw available liquidity", async ({ page }) => {
  await page.goto("/");

  await page.getByRole("button", { name: "Wallet C" }).click();
  await openMarket(page, "TSLA");
  await page.getByRole("button", { name: "Lender" }).click();
  await page.getByRole("button", { name: /TSLA/ }).click();
  await expect(page.getByRole("option", { name: /TSLA/ })).toContainText("Unlent liquidity:");
  await expect(page.getByRole("option", { name: /TSLA/ })).toContainText("Position:");
  await page.getByRole("option", { name: /TSLA/ }).click();

  await test.step("The provider supplies USDC to one isolated market", async () => {
    await page.getByLabel("USDC to supply").fill("999999");
    await expect(page.getByText(/exceeds wallet USDC/)).toBeVisible();
    await expect(page.getByRole("button", { name: "Deposit USDC and match loans" })).toBeDisabled();
    await page.getByLabel("USDC to supply").fill("1000");
    await page.getByRole("button", { name: "Deposit USDC and match loans" }).click();
    await expect(page.getByTestId("transaction-status")).toContainText("confirmed");
    await expect(page.getByLabel("USDC to supply")).toHaveValue("0");
    await expect(page.getByText(/Market claim: [1-9]/)).toBeVisible();
    await expect(page.getByTestId("lender-position")).toContainText("Deposited:");
    await expect(page.getByTestId("lender-position")).toContainText("Loaned out:");
    await expect(page.getByTestId("lender-position")).toContainText("Available to withdraw:");
  });

  await test.step("The provider withdraws an amount within the market's available cash", async () => {
    await page.getByLabel("USDC liquidity to withdraw").fill("999999");
    await expect(page.getByText(/exceeds available withdrawal/)).toBeVisible();
    await expect(page.getByRole("button", { name: "Withdraw liquidity" })).toBeDisabled();
    await page.getByLabel("USDC liquidity to withdraw").fill("100");
    await page.getByRole("button", { name: "Withdraw liquidity" }).click();
    await expect(page.getByTestId("transaction-status")).toContainText("confirmed");
    await expect(page.getByLabel("USDC liquidity to withdraw")).toHaveValue("0");
  });
});

test("positions remain isolated when the borrower changes markets", async ({ page }) => {
  await page.goto("/");

  await page.getByRole("button", { name: "Wallet B" }).click();
  await openMarket(page, "AAPL");
  await expect(page.getByRole("button", { name: "Deposit USDC and match loans" })).toBeHidden();
  await page.getByLabel("Collateral amount").fill("1");
  await page.getByRole("button", { name: "Deposit collateral and borrow" }).click();
  await expect(page.getByTestId("transaction-status")).toContainText("confirmed");
  await expect(page.getByText(/Deposited collateral: [1-9]/)).toBeVisible();

  await openMarket(page, "TSLA");
  await expect(page.getByText("Deposited collateral: 0.00")).toBeVisible();
  await expect(page.getByText("Funded debt: 0.00 USDC")).toBeVisible();
});
