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
    #"{"transaction_id":"\#(id)","account_id":"card","date":"2026-03-05","authorized_date":"2026-03-04","name":"RAW","merchant_name":"Shop","amount":\#(amount),"pending":\#(pending),"personal_finance_category":{"primary":"FOOD_AND_DRINK"}}"#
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
    for key in ["prices", "goals", "reserve", "monthlySaving"] { old[key] = nil }
    try JSONSerialization.data(withJSONObject: old).write(to: file.url)
    check(file.load().accounts == demo.accounts && file.load().goals.isEmpty, "loads data saved by the previous version")
    try Data("junk".utf8).write(to: file.url)
    check(file.load().items.isEmpty, "an unreadable file doesn't crash")
    check(try FileManager.default.contentsOfDirectory(atPath: dir.path).contains { $0.hasPrefix("ledger-unreadable") }, "an unreadable file is kept")
}

print(failures == 0 ? "All checks passed." : "\(failures) failed.")
exit(failures == 0 ? 0 : 1)
