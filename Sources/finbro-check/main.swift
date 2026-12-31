import FinbroCore
import Foundation

// Run with: swift run finbro-check
// Uses made-up responses and a temporary folder. Never touches the network, Keychain or your data.

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "  ok    \(what)" : "  FAIL  \(what)")
    if !ok { failures += 1 }
}

/// Replies to each path with its queued responses in order; the last one repeats.
final class FakePlaid: @unchecked Sendable {
    var replies: [String: [String]]
    var requests: [(path: String, body: [String: Any])] = []
    init(_ replies: [String: [String]]) { self.replies = replies }
    func client() -> PlaidClient {
        PlaidClient(Credentials(clientID: "id", secret: "s", environment: .sandbox)) { req in
            let path = req.url!.path
            let body = try JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
            self.requests.append((path, body))
            guard var queue = self.replies[path], let first = queue.first else {
                return Data(#"{"error_code":"UNEXPECTED","error_message":"\#(path)"}"#.utf8)
            }
            if queue.count > 1 { queue.removeFirst(); self.replies[path] = queue }
            return Data(first.utf8)
        }
    }
    func bodies(_ path: String) -> [[String: Any]] { requests.filter { $0.path == path }.map(\.body) }
}

func item(_ products: String) -> String {
    #"{"item":{"institution_id":"ins_1","institution_name":"Bank","products":[\#(products)],"error":null}}"#
}
let accountsJSON = #"{"accounts":[{"account_id":"card","name":"Card","mask":"1","type":"credit","subtype":"credit card","balances":{"current":100,"available":null,"limit":500}},{"account_id":"ira","name":"IRA","mask":"2","type":"investment","subtype":"roth","balances":{"current":900,"available":null,"limit":null}}]}"#
func txn(_ id: String, _ amount: Double, pending: Bool = false) -> String {
    #"{"transaction_id":"\#(id)","account_id":"card","date":"2026-03-05","authorized_date":"2026-03-04","name":"RAW","merchant_name":"Shop","amount":\#(amount),"pending":\#(pending),"personal_finance_category":{"primary":"FOOD_AND_DRINK","detailed":"FOOD_AND_DRINK_COFFEE"}}"#
}
func page(added: String = "", removed: String = "", cursor: String, more: Bool = false, status: String = "HISTORICAL_UPDATE_COMPLETE") -> String {
    #"{"added":[\#(added)],"modified":[],"removed":[\#(removed)],"next_cursor":"\#(cursor)","has_more":\#(more),"transactions_update_status":"\#(status)"}"#
}
func error(_ code: String) -> String { #"{"error_code":"\#(code)","error_message":"\#(code)","display_message":null}"# }

print("Summary")
do {
    var l = Ledger()
    l.accounts = [Account(id: "card", itemID: "i", name: "Card", type: "credit", current: 300),
                  Account(id: "cash", itemID: "i", name: "Checking", type: "depository", current: 1000),
                  Account(id: "inv", itemID: "i", name: "IRA", type: "investment", subtype: "roth", current: 5000),
                  Account(id: "loan", itemID: "i", name: "Loan", type: "loan", current: 200)]
    l.transactions = [
        Txn(id: "1", accountID: "card", date: "2026-03-02", name: "Food", amount: 50, category: "FOOD_AND_DRINK"),
        Txn(id: "2", accountID: "card", date: "2026-03-03", name: "Refund", amount: -10, category: "GENERAL_MERCHANDISE"),
        Txn(id: "3", accountID: "card", date: "2026-03-04", name: "Autopay", amount: -400, category: "LOAN_PAYMENTS"),
        Txn(id: "4", accountID: "card", date: "2026-03-04", name: "PAYMENT THANK YOU", amount: -20),
        Txn(id: "5", accountID: "cash", date: "2026-03-04", name: "Rent", amount: 900, category: "RENT_AND_UTILITIES"),
        Txn(id: "6", accountID: "card", date: "2026-02-10", name: "Food", amount: 30, category: "FOOD_AND_DRINK"),
        Txn(id: "7", accountID: "card", date: "2026-02-20", name: "Later", amount: 70, category: "FOOD_AND_DRINK"),
    ]
    let now = Day.date("2026-03-15")!
    var s = Summary(l, now: now)
    check(s.netWorth == 5500, "net worth subtracts cards and loans")
    check(s.spent == 40, "spending counts refunds, skips card payments and non-card accounts")
    check(s.categories == [Amount(label: "Food & drink", value: 50)], "categories are named and only positive")
    check(s.spentLastMonthToDate == nil, "no month comparison without a full prior month")
    check(s.months.map(\.label) == ["Mar"], "partial months are left out of the trend")
    l.transactions.append(Txn(id: "8", accountID: "card", date: "2026-01-20", name: "Old", amount: 5))
    s = Summary(l, now: now)
    check(s.spentLastMonthToDate == 30, "comparison stops at the same day last month")
    check(s.months == [Amount(label: "Feb", value: 100), Amount(label: "Mar", value: 40)], "monthly totals")

    l.snapshots = [Snapshot(date: "2026-03-01", netWorth: 1, accountIDs: ["card"])]
    l.recordSnapshot(on: "2026-03-14"); l.recordSnapshot(on: "2026-03-15"); l.recordSnapshot(on: "2026-03-15")
    check(Summary(l, now: now).history.map(\.date) == ["2026-03-14", "2026-03-15"], "history ignores days with different accounts")
}

print("Sync")
do {
    let fake = FakePlaid([
        "/item/get": [item(#""transactions","investments""#)], "/accounts/get": [accountsJSON],
        "/transactions/sync": [page(added: txn("a", 5, pending: true), cursor: "c1", more: true),
                               error("TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION"),
                               page(added: txn("a", 5, pending: true), cursor: "c1", more: true),
                               page(added: txn("b", 5), removed: #"{"transaction_id":"a"}"#, cursor: "c2")],
        "/investments/holdings/get": [#"{"accounts":[],"holdings":[{"account_id":"ira","security_id":"x","quantity":1,"institution_value":10,"cost_basis":8},{"account_id":"ira","security_id":"x","quantity":2,"institution_value":20,"cost_basis":15}],"securities":[{"security_id":"x","name":"Fund","ticker_symbol":"FND","type":"etf","is_cash_equivalent":false}]}"#],
    ])
    let u = try await fake.client().sync(itemID: "i", token: "t", cursor: "c0")
    check(fake.bodies("/transactions/sync").map { $0["cursor"] as? String } == ["c0", "c1", "c0", "c1"], "restarts from the original cursor if data shifts")
    check(u.upserts.map(\.id) == ["b"] && u.removedIDs == ["a"] && u.cursor == "c2", "posted transaction replaces its pending version")
    check(u.upserts.first?.name == "Shop" && u.upserts.first?.date == "2026-03-04", "uses merchant name and purchase date")
    check(u.holdings?.count == 1 && u.holdings?.first?.value == 30 && u.holdings?.first?.costBasis == 23, "lots of one holding are combined")

    var l = Ledger()
    l.items = [Item(id: "i", institution: "?")]
    l.transactions = [Txn(id: "a", accountID: "card", date: "2026-03-04", name: "Shop", amount: 5, pending: true)]
    l.apply(u, to: "i"); l.apply(u, to: "i")
    check(l.transactions.map(\.id) == ["b"] && l.accounts.count == 2 && l.holdings.count == 1, "applying twice doesn't duplicate")
    var other = l
    other.apply(u, to: "missing")
    check(other == l, "a disconnected item's late sync is ignored")
    l.remove(itemID: "i")
    check(l.items.isEmpty && l.accounts.isEmpty && l.transactions.isEmpty && l.holdings.isEmpty, "disconnecting removes its data")
}
do {
    let fake = FakePlaid(["/item/get": [item(#""investments""#)], "/accounts/get": [accountsJSON],
                          "/investments/holdings/get": [error("INTERNAL_SERVER_ERROR")]])
    let u = try await fake.client().sync(itemID: "i", token: "t", cursor: nil)
    check(fake.bodies("/transactions/sync").isEmpty, "only calls products on the item")
    check(u.accounts.count == 2 && u.partialError?.code == "INTERNAL_SERVER_ERROR" && u.holdings == nil, "a holdings failure keeps balances and is reported")
}
do {
    let fake = FakePlaid(["/item/get": [item(#""transactions""#)], "/accounts/get": [accountsJSON],
                          "/transactions/sync": [page(cursor: "", status: "NOT_READY")]])
    let u = try await fake.client().sync(itemID: "i", token: "t", cursor: nil)
    check(u.stillLoading && u.cursor == nil, "history that isn't ready is retried")
}
do {
    let fake = FakePlaid(["/item/get": [#"{"item":{"institution_id":null,"error":{"error_code":"ITEM_LOGIN_REQUIRED","error_message":"x"}}}"#]])
    do { _ = try await fake.client().sync(itemID: "i", token: "t", cursor: nil); check(false, "expired login is reported") }
    catch let e as PlaidError {
        var i = Item(id: "i", institution: "Bank"); i.errorCode = e.code
        check(i.needsReconnect, "expired login is reported")
    }
}

print("Linking")
do {
    let fake = FakePlaid([
        "/link/token/create": [#"{"link_token":"lt","hosted_link_url":"https://secure.plaid.com/hl/x"}"#],
        "/link/token/get": [#"{"link_token":"lt"}"#, #"{"link_sessions":[{"started_at":"x"}]}"#,
                            #"{"link_sessions":[{"finished_at":"x","results":null}]}"#,
                            #"{"link_sessions":[{"finished_at":"x","results":{"item_add_results":[{"public_token":"pt"}]}}]}"#]])
    let c = fake.client()
    _ = try await c.startLink(.bank, userID: "u")
    _ = try await c.startLink(.brokerage, userID: "u")
    _ = try await c.startReconnect(token: "t", userID: "u")
    let b = fake.bodies("/link/token/create")
    check(b[0]["products"] as? [String] == ["transactions"] && b[0]["required_if_supported_products"] as? [String] == ["investments"], "bank link also asks for investments")
    check(b[1]["products"] as? [String] == ["investments"] && b[1]["transactions"] == nil, "brokerage link asks only for investments")
    check(b[2]["products"] == nil && b[2]["access_token"] as? String == "t", "reconnect sends no products")
    var seen: [LinkSession.Status] = []
    for _ in 0..<4 { seen.append(try await c.linkStatus("lt")) }
    check(seen == [.waiting, .waiting, .finished, .linked(["pt"])], "tracks sign-in progress")
}
do {
    var l = Ledger()
    l.items = [Item(id: "old", institutionID: "s", institution: "S"), Item(id: "new", institutionID: "s", institution: "S"), Item(id: "spouse", institutionID: "s", institution: "S")]
    l.accounts = [Account(id: "1", itemID: "old", name: "IRA", mask: "9", type: "investment"),
                  Account(id: "2", itemID: "new", name: "IRA", mask: "9", type: "investment"),
                  Account(id: "3", itemID: "spouse", name: "IRA", mask: "7", type: "investment")]
    check(l.duplicates(of: "new") == ["old"], "relinking replaces the old connection but not a different login")
}

print("Weekly change")
do {
    let now = Day.date("2026-03-15")!
    var l = Ledger()
    l.items = [Item(id: "i", institution: "S")]
    func sync(_ day: String, _ quantity: Double, _ value: Double) {
        var u = ItemUpdate()
        u.accounts = [Account(id: "ira", itemID: "i", name: "IRA", type: "investment")]
        u.holdings = [Holding(accountID: "ira", securityID: "x", ticker: "X", name: "X", quantity: quantity, value: value),
                      Holding(accountID: "ira", securityID: "cash", name: "Cash", quantity: 50, value: 50, isCash: true)]
        l.apply(u, to: "i", now: Day.date(day)!)
    }
    func change() -> Change? { l.weekChange(of: l.holdings[0], now: now) }
    sync("2026-03-15", 10, 1000)
    check(change() == nil, "nothing to compare on the first day")
    l.prices = []
    sync("2026-01-01", 10, 500); sync("2026-03-06", 10, 700); sync("2026-03-08", 10, 1000); sync("2026-03-13", 10, 1050); sync("2026-03-15", 20, 2200)
    check(change() == Change(amount: 200, base: 2000, since: "2026-03-08"), "buying more shares isn't counted as a gain")
    check(l.weekChange(accountIDs: ["ira"], now: now)?.percent == 0.1, "account change leaves out cash")
    check(!l.prices.contains { $0.date == "2026-01-01" }, "old prices are dropped")
    sync("2026-03-15", 100, 1010)
    check(change() == nil, "a stock split isn't shown as a loss")
    sync("2026-03-15", 10, 600)
    check(change()?.amount == -400, "a real drop is still shown")
    l.remove(itemID: "i")
    check(l.prices.isEmpty, "disconnecting removes price history")
}

print("Goals")
do {
    let now = Day.date("2026-03-15")!
    var l = Ledger()
    l.accounts = [Account(id: "cash", itemID: "i", name: "Checking", type: "depository", current: 5000),
                  Account(id: "card", itemID: "i", name: "Card", type: "credit", current: 1000),
                  Account(id: "inv", itemID: "i", name: "IRA", type: "investment", current: 90000)]
    l.reserve = 2000
    l.goals = [Goal(id: "a", name: "A", cost: 1500), Goal(id: "b", name: "B", cost: 1500)]
    var p = Plan(l, now: now)
    check(p.available == 2000 && p.monthly == nil, "available is cash minus cards and reserve, without investments")
    check(p.forecasts.map(\.when) == [.now, .notAtThisPace] && p.forecasts[1].saved == 500, "goals share one pot in order")
    l.transactions = [
        Txn(id: "0", accountID: "cash", date: "2026-01-01", name: "Pay", amount: -3000),
        Txn(id: "1", accountID: "cash", date: "2026-02-01", name: "Pay", amount: -3000),
        Txn(id: "2", accountID: "card", date: "2026-02-05", name: "Shop", amount: 1000),
        Txn(id: "3", accountID: "cash", date: "2026-02-20", name: "Card payment", amount: 800),
        Txn(id: "4", accountID: "card", date: "2026-02-20", name: "Payment", amount: -800),
        Txn(id: "5", accountID: "cash", date: "2026-03-02", name: "This month", amount: 9999)]
    p = Plan(l, now: now)
    check(p.estimate == 2500, "savings estimate uses full months and card payments cancel out")
    l.monthlySaving = 1000
    p = Plan(l, now: now)
    check(p.forecasts[1].when == .on(Day.date("2026-04-15")!), "forecast uses your own savings figure")
    l.monthlySaving = 0
    check(Plan(l, now: now).forecasts[1].when == .notAtThisPace, "no date when nothing is being saved")
    check(["$1,200.50", "15k", " 900 "].map(parseDollars) == [1200.5, 15000, 900], "reads typed amounts")
    check(["", "k", "-5", "abc", "1.2.3"].allSatisfy { parseDollars($0) == nil }, "rejects amounts that aren't valid")
}

print("Budget")
do {
    var l = Ledger()
    l.accounts = [Account(id: "card", itemID: "i", name: "Card", type: "credit"),
                  Account(id: "cash", itemID: "i", name: "Checking", type: "depository")]
    func t(_ id: String, _ account: String, _ date: String, _ amount: Double, _ category: String?) -> Txn {
        Txn(id: id, accountID: account, date: date, name: "X", amount: amount, category: category)
    }
    l.transactions = [
        t("1", "card", "2026-03-09", 60, "FOOD_AND_DRINK"), t("2", "cash", "2026-03-10", 50, "GENERAL_MERCHANDISE"),
        t("3", "card", "2026-03-10", -10, "GENERAL_MERCHANDISE"), t("4", "cash", "2026-03-10", 500, "LOAN_PAYMENTS"),
        t("5", "card", "2026-03-10", -500, "LOAN_PAYMENTS"), t("6", "cash", "2026-03-10", -900, "INCOME"),
        t("7", "cash", "2026-03-10", 300, "TRANSFER_OUT"), t("8", "cash", "2026-03-10", -75, nil),
        t("9", "card", "2026-03-08", 40, "TRAVEL"), t("10", "card", "2026-02-23", 200, "TRAVEL"), t("11", "card", "2026-02-18", 1, "TRAVEL")]
    let now = Day.date("2026-03-11")!.addingTimeInterval(15 * 3600) // Wednesday afternoon, after clocks change on the 8th.
    check(BudgetStatus(l, now: now) == nil, "no status without a budget")
    l.budget = Budget(amount: 150, period: .weekly, anchor: "2026-01-05")
    var s = BudgetStatus(l, now: now)!
    check(s.start == "2026-03-09" && s.end == "2026-03-15" && s.daysLeft == 5, "weeks follow the chosen start day")
    check(s.spent == 100, "counts card and debit purchases less refunds, not payments, transfers or income")
    check(!s.isOver && s.left == 50 && s.perDay == 10, "within budget, with a daily allowance")
    check(s.history.periods.map(\.start) == ["2026-02-23", "2026-03-02"] && s.history.periods.map(\.spent) == [200, 40], "earlier weeks need full history")
    l.budget?.amount = 100
    check(!BudgetStatus(l, now: now)!.isOver, "spending exactly the budget isn't over")
    l.budget?.amount = 99
    check(BudgetStatus(l, now: now)!.isOver && BudgetStatus(l, now: now)!.perDay == 0, "over budget")
    l.budget = Budget(amount: 150, period: .biweekly, anchor: "2026-03-02")
    s = BudgetStatus(l, now: now)!
    check(s.start == "2026-03-02" && s.end == "2026-03-15" && s.spent == 140, "biweekly periods")
    l.budget?.anchor = "2026-03-09"
    check(BudgetStatus(l, now: Day.date("2026-03-08")!)!.start == "2026-02-23", "periods work before the anchor day")
    l.budget = Budget(amount: 150, period: .monthly, anchor: "2026-01-05")
    s = BudgetStatus(l, now: now)!
    check(s.start == "2026-03-01" && s.end == "2026-03-31" && s.daysLeft == 21, "months start on the 1st")
    check(BudgetStatus(l, now: Day.date("2026-03-31")!)!.elapsed == 1, "the last day is fully elapsed")
}

print("Categories and saving")
do {
    var l = Ledger()
    l.items = [Item(id: "i", institution: "B")]
    l.accounts = [Account(id: "card", itemID: "i", name: "Card", type: "credit"),
                  Account(id: "chk", itemID: "i", name: "Checking", type: "depository"),
                  Account(id: "sav", itemID: "i", name: "Savings", type: "depository")]
    func t(_ id: String, _ a: String, _ day: String, _ amount: Double, _ c: String?, _ d: String? = nil, name: String = "X") -> Txn {
        Txn(id: id, accountID: a, date: day, name: name, amount: amount, category: c, detail: d)
    }
    l.transactions = [
        t("own", "chk", "2026-03-10", 100, "TRANSFER_OUT"), t("own-in", "sav", "2026-03-12", -100, "TRANSFER_IN"),
        t("venmo", "chk", "2026-03-10", 40, "TRANSFER_OUT", name: "Pay App"),
        t("invest", "chk", "2026-03-10", 70, "TRANSFER_OUT", "TRANSFER_OUT_INVESTMENT_AND_RETIREMENT_FUNDS"),
        t("atm", "chk", "2026-03-10", 20, "TRANSFER_OUT", "TRANSFER_OUT_WITHDRAWAL"),
        t("pay", "chk", "2026-03-10", 300, "LOAN_PAYMENTS", "LOAN_PAYMENTS_CREDIT_CARD_PAYMENT"), t("pay-in", "card", "2026-03-11", -300, "LOAN_PAYMENTS"),
        t("other-card", "chk", "2026-03-01", 55, "LOAN_PAYMENTS", "LOAN_PAYMENTS_CREDIT_CARD_PAYMENT"),
        t("new-card", "chk", "2026-03-10", 56, "LOAN_PAYMENTS", "LOAN_PAYMENTS_CREDIT_CARD_PAYMENT"),
        t("car", "chk", "2026-03-10", 80, "LOAN_PAYMENTS", "LOAN_PAYMENTS_CAR_PAYMENT"),
        t("food", "card", "2026-03-10", 30, "FOOD_AND_DRINK"), t("gas", "card", "2026-03-10", 25, "TRANSPORTATION"),
        t("pay1", "chk", "2026-02-25", -900, "INCOME"), t("pay2", "chk", "2026-03-04", -500, "INCOME"),
        t("pay3", "sav", "2026-03-04", -600, "INCOME"), t("feb", "card", "2026-02-26", 100, "FOOD_AND_DRINK"),
        t("start", "card", "2026-02-23", 0, "TRAVEL")]
    let now = Day.date("2026-03-12")!
    var flows: [String: Flow] { Dictionary(uniqueKeysWithValues: l.movements(now: now).map { ($0.id, $0.flow) }) }
    check(flows["own"] == .ignored && flows["pay"] == .ignored && flows["pay-in"] == .ignored, "transfers between your accounts and card payments aren't spending")
    check(flows["venmo"] == .unsorted && flows["other-card"] == .unsorted && flows["new-card"] == .ignored, "unknown destinations are flagged, recent card payments get time to arrive")
    check(flows["invest"] == .ignored && flows["atm"] == .spending(Category.cash) && flows["car"] == .spending("LOAN_PAYMENTS"), "investing is kept, cash and loans are spent")

    l.budget = Budget(amount: 0, period: .weekly, anchor: "2026-03-09", savePercent: 0.45, limits: ["FOOD_AND_DRINK": 25, "TRANSPORTATION": 50])
    var s = BudgetStatus(l, now: now)!
    check(s.pay == 1000 && abs(s.limit - 550) < 0.001, "saving 45% leaves 55% of average pay, split deposits included")
    check(s.lines.map(\.label) == ["Transportation", "Food & drink", "Everything else"] && s.lines.map(\.isOver) == [false, true, false], "flags the category that's over")
    check(s.lines[2].spent == 100 && abs(s.lines[2].limit - 475) < 0.001 && s.spent == 155, "everything else shares what's left")
    check(s.unsorted.map(\.id).sorted() == ["other-card", "venmo"], "lists what needs sorting")
    check(s.history.keptShare == 0.95, "share of pay kept in earlier periods")
    l.sortedNames["Pay App"] = "FOOD_AND_DRINK"
    s = BudgetStatus(l, now: now)!
    check(s.spent == 195 && !s.unsorted.contains { $0.id == "venmo" }, "sorting by merchant counts it")
    l.sortedTxns["venmo"] = Category.notSpending
    check(BudgetStatus(l, now: now)!.spent == 155, "a single choice beats the merchant's")
    l.budget?.pay = 800
    check(abs(BudgetStatus(l, now: now)!.limit - 440) < 0.001, "your own pay figure is used")
    l.budget?.pay = nil
    l.transactions.removeAll { $0.category == "INCOME" }
    check(BudgetStatus(l, now: now)!.needsPay, "says when it can't find your pay")
    let fit = s.history.suggestedLimits(total: 30)
    check(!fit.isEmpty && fit.values.reduce(0, +) <= 30, "suggested limits fit the budget")

    var u = ItemUpdate()
    u.accounts = l.accounts; u.upserts = [t("only", "card", "2026-03-10", 1, "TRAVEL")]; u.isFullHistory = true
    l.apply(u, to: "i")
    check(l.transactions.map(\.id) == ["only"], "a full download replaces old copies")
}

print("Monthly bills")
do {
    var l = Ledger()
    l.items = [Item(id: "i", institution: "B")]
    l.items[0].lastSync = Day.date("2026-06-20")!
    l.accounts = [Account(id: "card", itemID: "i", name: "Card", type: "credit"), Account(id: "chk", itemID: "i", name: "Checking", type: "depository")]
    var n = 0
    func add(_ name: String, _ category: String, _ charges: [(String, Double)], account: String = "card", detail: String? = nil) {
        for (day, amount) in charges {
            n += 1
            l.transactions.append(Txn(id: "\(n)", accountID: account, date: "2026-" + day, name: name, amount: amount, category: category, detail: detail))
        }
    }
    add("Stream", "ENTERTAINMENT", [("03-31", 15.49), ("04-30", 15.49), ("05-31", 17.99)])
    add("Power Co 8841", "RENT_AND_UTILITIES", [("04-12", 80), ("05-13", 61)])
    add("Power Co 9920", "RENT_AND_UTILITIES", [("06-11", 85)])
    add("Gym", "PERSONAL_CARE", [("02-10", 35), ("03-10", 35), ("04-10", 35), ("05-10", 35)])
    add("New App", "GENERAL_SERVICES", [("05-15", 9.99), ("06-15", 9.99)])
    add("Grocer", "FOOD_AND_DRINK", [("06-01", 50), ("06-08", 52), ("06-15", 49)])
    add("Insurer", "GENERAL_SERVICES", [("04-14", 168), ("05-14", 96), ("06-14", 100)], detail: "GENERAL_SERVICES_INSURANCE")
    add("Transit", "TRANSPORTATION", [("04-09", 26), ("04-25", 29), ("05-09", 26), ("05-25", 31), ("06-09", 26)])
    add("Books", "GENERAL_MERCHANDISE", [("04-01", 34), ("04-12", 20), ("04-27", 34), ("05-07", 11), ("05-23", 34)])
    add("Cafe", "FOOD_AND_DRINK", [("05-02", 6), ("06-02", 6)])
    add("Store", "GENERAL_MERCHANDISE", [("04-05", 14.99), ("04-20", 80), ("05-05", 14.99), ("05-09", 23), ("06-05", 14.99)])
    add("Cloud", "GENERAL_SERVICES", [("04-03", 2.99), ("04-18", 10.99), ("05-03", 2.99), ("05-18", 10.99), ("06-03", 2.99), ("06-18", 10.99)])
    add("Card Payment", "LOAN_PAYMENTS", [("04-01", 300), ("05-01", 310), ("06-01", 305)], account: "chk", detail: "LOAN_PAYMENTS_CREDIT_CARD_PAYMENT")
    add("Landlord", "TRANSFER_OUT", [("04-01", 900), ("05-01", 900), ("06-01", 900)], account: "chk")
    let now = Day.date("2026-06-20")!
    func names(_ d: Date) -> [String] { l.bills(now: d).map(\.name).sorted() }
    check(names(now) == ["Cloud", "Cloud", "Insurer", "Landlord", "New App", "Power Co 9920", "Store", "Stream"], "finds bills, not groceries, repeat visits or card payments")
    check(l.bills(now: now).first { $0.name == "Stream" }?.amount == 17.99, "a price rise keeps the bill and shows the new price")
    check(!names(now).contains("Gym"), "a bill that wasn't charged again drops off")
    check(l.bills(now: Day.date("2026-07-20")!).count == 8, "nothing drops off just because finbro hasn't synced")
    l.items[0].lastSync = Day.date("2026-07-08")!
    check(names(Day.date("2026-07-08")!).contains("Landlord"), "a week's grace for a late charge")
    l.items[0].lastSync = Day.date("2026-07-09")!
    check(!names(Day.date("2026-07-09")!).contains("Landlord"), "dropped after the grace week")
    l.accounts.append(Account(id: "car", itemID: "i", name: "Auto Loan", type: "loan"))
    add("Disbursement", "TRANSFER_OUT", [("04-11", 17000)], account: "car")
    add("Xfer To 1679", "TRANSFER_OUT", [("04-30", 328.89)], account: "chk")
    add("Transfer to 15281679", "TRANSFER_OUT", [("06-01", 328.89)], account: "chk")
    add("Xfer From 6326", "LOAN_PAYMENTS", [("04-30", -328.89)], account: "car")
    add("Extra", "LOAN_PAYMENTS", [("05-20", -50)], account: "car")
    add("Transfer from 14836334", "LOAN_PAYMENTS", [("06-01", -328.89)], account: "car")
    let car = l.bills(now: now).filter { abs($0.amount - 328.89) < 0.001 }
    check(car.map(\.name) == ["Auto Loan"] && car[0].nextDate == "2026-07-01", "a loan paid by differently named transfers is one bill, despite an extra payment")
    check(l.movements(now: now).filter { $0.category == "LOAN_PAYMENTS" }.map(\.txn.amount) == [328.89, 328.89], "those transfers count once as spending")
    let cloud = l.bills(now: now).filter { $0.name == "Cloud" }
    l.hiddenBills = [cloud[0].id]
    check(names(now).filter { $0 == "Cloud" }.count == 1, "hiding one subscription keeps the company's other one")
}

print("Storage")
do {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("finbro-check-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = LedgerFile(directory: dir)
    let demo = Ledger.demo()
    try file.save(demo)
    check(file.load().transactions == demo.transactions && file.load().accounts == demo.accounts, "saves and reloads")
    let mode = try FileManager.default.attributesOfItem(atPath: file.url.path)[.posixPermissions] as? Int
    check(mode == 0o600, "only you can read the file")
    var old = try JSONSerialization.jsonObject(with: Data(contentsOf: file.url)) as! [String: Any]
    for key in ["prices", "goals", "reserve", "monthlySaving", "budget", "sortedTxns", "sortedNames", "hiddenBills", "format"] { old[key] = nil }
    try JSONSerialization.data(withJSONObject: old).write(to: file.url)
    check(file.load().accounts == demo.accounts && file.load().goals.isEmpty, "loads data saved by the first version")
    var recent = demo
    recent.items[0].cursor = "c"
    try file.save(recent)
    check(file.load().items[0].cursor == "c", "keeps its place in the transaction history")
    old = try JSONSerialization.jsonObject(with: Data(contentsOf: file.url)) as! [String: Any]
    old["format"] = nil
    old["budget"] = ["amount": 200, "period": "weekly", "anchor": "2026-01-05"]
    try JSONSerialization.data(withJSONObject: old).write(to: file.url)
    check(file.load().budget?.amount == 200 && file.load().items[0].cursor == nil, "keeps an older budget and downloads detailed categories")
    try Data("junk".utf8).write(to: file.url)
    check(file.load().items.isEmpty, "an unreadable file doesn't crash")
    check(try FileManager.default.contentsOfDirectory(atPath: dir.path).contains { $0.hasPrefix("ledger-unreadable") }, "an unreadable file is kept")
}

print(failures == 0 ? "All checks passed." : "\(failures) failed.")
exit(failures == 0 ? 0 : 1)
