# finbro

A macOS desktop widget showing net worth, credit card spending, account balances, and brokerage and IRA holdings, and when you can afford your goals.

## Build and run

Needs macOS 14 or later and Apple's Command Line Tools. Full Xcode isn't required.

    scripts/build-app.sh
    open dist/finbro.app

To try it with sample data, choose "Preview with sample data" on first launch.

## Connect accounts

1. Create a [Plaid](https://dashboard.plaid.com) account and apply for the free Trial plan (10 connections).
2. In finbro's Settings, enter your client ID and **production** secret.
3. **Chase:** choose "Add bank or card" and select every account, including the brokerage.
4. **Schwab IRA:** choose "Add brokerage or IRA". Plaid says Schwab access can take up to 5 business days to be enabled.

Disconnecting doesn't give back a Trial connection, so avoid repeated linking. Use Reconnect when a login expires.

## Where data lives

- Plaid keys and access tokens: macOS Keychain, entry `local.finbro`.
- Balances and transactions: `~/Library/Application Support/finbro/ledger.json`, readable only by your macOS user but not separately encrypted.
- finbro talks only to Plaid. You enter bank passwords in the browser, never in finbro.

macOS may ask for Keychain access again after a rebuild, because the app isn't signed with a developer certificate.

## How numbers are calculated

- Net worth is cash, investments and other accounts, minus cards and loans. All amounts are treated as US dollars.
- Card spending includes pending purchases and subtracts refunds. Card payments and transfers don't count.
- The net worth trend starts when you connect, and restarts when you add or remove an account.
- Weekly investment change compares each holding's price with the recorded day nearest to a week ago, for the shares you hold now. Deposits and trades don't count as gains. Plaid only gives current prices, so finbro records its own from the day you connect.
- The budget counts card and debit purchases (including pending ones), cash withdrawals and loan payments, less refunds. Card payments, transfers between your accounts, and transfers to savings or investments don't count.
- Transfers finbro can't identify, such as Venmo, appear under "Needs sorting" and don't count until you choose a category.
- With a savings target, the spending limit is the rest of your take-home pay. Pay is the average per period over recent finished periods, unless you enter your own. "Kept" means pay you didn't spend, whether you invested it or left it as cash.
- Monthly bills are charges of a similar amount that repeat about once a month. It usually takes three, or two for utilities, loans, insurance and identical charges that aren't everyday shopping. A bill drops off when its next charge is more than a week late. Weekly and yearly charges aren't included. Payments on linked loans are read from the loan account, because banks often label them as plain transfers.
- Goals are paid for in order from cash minus card balances minus your reserve. Investments aren't included. Monthly saving is the average net change across cash and card accounts over up to three full months, unless you enter your own.
- finbro checks Plaid hourly, but Plaid itself typically gets new bank data only a few times a day at most.

## Development

    swift run finbro-check               # checks, using made-up data only
    swift run finbro --demo              # run with sample data
    swift run finbro --render <folder>   # save each tab as a PNG

<img width="1309" height="833" alt="Screenshot 2026-12-28 at 6 10 59 PM" src="https://github.com/user-attachments/assets/db4b4fd9-c90b-46ac-ab18-6adfa637a7ad" />





