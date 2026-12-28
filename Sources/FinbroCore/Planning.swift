import Foundation

// MARK: Weekly change

/// What a holding was worth on a day. Plaid only reports current prices, so finbro keeps its own record.
public struct PricePoint: Codable, Equatable, Sendable {
    public var date: String
    public var holdingID: String
    public var accountID: String
    public var price: Double
    public var quantity: Double

    public init(date: String, holdingID: String, accountID: String, price: Double, quantity: Double) {
        self.date = date; self.holdingID = holdingID; self.accountID = accountID
        self.price = price; self.quantity = quantity
    }
}

/// Price movement only: deposits, withdrawals and trades don't count as gains or losses.
public struct Change: Equatable, Sendable {
    public var amount: Double
    public var base: Double
    public var since: String
    public var percent: Double { base > 0 ? amount / base : 0 }

    public init(amount: Double, base: Double, since: String) {
        self.amount = amount; self.base = base; self.since = since
    }
}

extension Ledger {
    static let priceDaysKept = 35

    mutating func recordPrices(_ list: [Holding], on day: String) {
        let ids = Set(list.map(\.id))
        prices.removeAll { $0.date == day && ids.contains($0.holdingID) }
        prices += list.filter { !$0.isCash && $0.quantity > 0 && $0.value > 0 }.map {
            PricePoint(date: day, holdingID: $0.id, accountID: $0.accountID, price: $0.value / $0.quantity, quantity: $0.quantity)
        }
        if let d = Day.date(day), let cutoff = Day.calendar.date(byAdding: .day, value: -Self.priceDaysKept, to: d) {
            let oldest = Day.string(cutoff)
            prices.removeAll { $0.date < oldest }
        }
    }

    /// The recorded day nearest to a week ago, or nil until there's an earlier day to compare with.
    func baselineDay(accountID: String, now: Date) -> String? {
        let today = Day.string(now)
        let target = Day.calendar.date(byAdding: .day, value: -7, to: now)!
        return Set(prices.filter { $0.accountID == accountID && $0.date < today }.map(\.date))
            .compactMap { s in Day.date(s).map { (s, abs($0.timeIntervalSince(target))) } }
            .min { ($0.1, $0.0) < ($1.1, $1.0) }?.0
    }

    public func weekChange(of h: Holding, now: Date = Date()) -> Change? {
        guard !h.isCash, h.quantity > 0, let day = baselineDay(accountID: h.accountID, now: now),
              let old = prices.first(where: { $0.holdingID == h.id && $0.date == day }) else { return nil }
        let price = h.value / h.quantity
        // A stock split moves the price sharply but leaves the total about the same. It isn't a gain or loss.
        let total = old.price * old.quantity
        if abs(price / old.price - 1) > 0.3, abs(h.value / total - 1) < 0.15 { return nil }
        return Change(amount: (price - old.price) * h.quantity, base: old.price * h.quantity, since: day)
    }

    /// Combined change across accounts. `since` is the earliest day used.
    public func weekChange(accountIDs: Set<String>, now: Date = Date()) -> Change? {
        let all = holdings.filter { accountIDs.contains($0.accountID) }.compactMap { weekChange(of: $0, now: now) }
        guard let since = all.map(\.since).min() else { return nil }
        return Change(amount: all.reduce(0) { $0 + $1.amount }, base: all.reduce(0) { $0 + $1.base }, since: since)
    }
}

// MARK: Goals

public struct Goal: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var cost: Double
    public init(id: String = UUID().uuidString, name: String, cost: Double) {
        self.id = id; self.name = name; self.cost = cost
    }
}

public struct Forecast: Identifiable, Equatable, Sendable {
    public enum When: Equatable, Sendable { case now, on(Date), notAtThisPace }
    public var goal: Goal
    public var saved: Double
    public var when: When
    public var id: String { goal.id }
    public var progress: Double { goal.cost > 0 ? saved / goal.cost : 1 }
}

/// Goals are paid for in order from one pot, so the same dollar is never promised twice.
public struct Plan: Equatable, Sendable {
    /// Cash minus card balances minus the reserve. Can be negative. Leaves out investments.
    public var available: Double
    /// Average monthly growth of cash after card spending, or nil without a full month of history.
    public var estimate: Double?
    public var monthly: Double?
    public var forecasts: [Forecast] = []

    public init(_ l: Ledger, now: Date = Date()) {
        let s = Summary(l, now: now)
        available = s.cash - s.cardDebt - l.reserve
        estimate = Self.estimateMonthly(l, now: now)
        monthly = l.monthlySaving ?? estimate

        var before = 0.0
        for g in l.goals {
            let saved = min(max(available - before, 0), g.cost)
            before += g.cost
            let short = before - available
            let when: Forecast.When
            if short <= 0 {
                when = .now
            } else if let monthly, monthly > 0, short / monthly <= 600 {
                when = .on(Day.calendar.date(byAdding: .day, value: Int((short / monthly * 30.44).rounded(.up)), to: now)!)
            } else {
                when = .notAtThisPace
            }
            forecasts.append(Forecast(goal: g, saved: saved, when: when))
        }
    }

    /// Adds up everything in and out of cash and card accounts over the last three full months.
    /// Card payments and transfers between your own accounts cancel out.
    static func estimateMonthly(_ l: Ledger, now: Date) -> Double? {
        let accounts = l.accounts.filter { $0.group == .cash || $0.group == .card }
        guard accounts.contains(where: { $0.group == .cash }) else { return nil }
        let itemOf = Dictionary(accounts.map { ($0.id, $0.itemID) }, uniquingKeysWith: { a, _ in a })
        let txns = l.transactions.filter { itemOf[$0.accountID] != nil }
        // Only use months that every connected bank has history for.
        var firstDay: [String: String] = [:]
        for t in txns {
            let item = itemOf[t.accountID]!
            firstDay[item] = min(firstDay[item] ?? t.date, t.date)
        }
        guard let covered = firstDay.values.max() else { return nil }
        let end = Day.string(Day.monthStart(now))
        guard let months = (1...3).last(where: { Day.string(Day.monthStart(now, offset: -$0)) >= covered }) else { return nil }
        let start = Day.string(Day.monthStart(now, offset: -months))
        return -txns.filter { $0.date >= start && $0.date < end }.reduce(0) { $0 + $1.amount } / Double(months)
    }
}

/// Reads amounts such as "1200", "$1,200.50" or "15k". Returns nil for anything else or for negatives.
public func parseDollars(_ text: String) -> Double? {
    var s = text.lowercased().filter { !" $,".contains($0) }
    let thousands = s.hasSuffix("k")
    if thousands { s.removeLast() }
    guard !s.isEmpty, s.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }), let v = Double(s) else { return nil }
    let total = thousands ? v * 1000 : v
    return total <= 1_000_000_000 ? total : nil
}
