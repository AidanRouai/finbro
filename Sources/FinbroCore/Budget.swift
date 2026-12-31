import Foundation

public struct Budget: Codable, Equatable, Sendable {
    public enum Period: String, Codable, CaseIterable, Sendable {
        case weekly, biweekly, monthly
        /// Nil for months, which vary in length and always start on the 1st.
        public var days: Int? { self == .weekly ? 7 : self == .biweekly ? 14 : nil }
        /// Finished periods to average over: roughly two to three months.
        var lookback: Int { self == .weekly ? 8 : self == .biweekly ? 4 : 3 }
    }

    /// Spending limit per period. Ignored when `savePercent` is set.
    public var amount: Double
    public var period: Period
    /// Any day a period started on (YYYY-MM-DD). Not used for monthly budgets.
    public var anchor: String
    /// Share of pay to keep, from 0 to 1. The rest is the spending limit.
    public var savePercent: Double?
    /// Take-home pay per period. Nil means use the recent average.
    public var pay: Double?
    /// Limits by category key. Everything without one shares what's left.
    public var limits: [String: Double]

    public init(amount: Double, period: Period, anchor: String, savePercent: Double? = nil, pay: Double? = nil,
                limits: [String: Double] = [:]) {
        self.amount = amount; self.period = period; self.anchor = anchor
        self.savePercent = savePercent; self.pay = pay; self.limits = limits
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        amount = try c.decode(Double.self, forKey: .amount)
        period = try c.decode(Period.self, forKey: .period)
        anchor = try c.decode(String.self, forKey: .anchor)
        savePercent = try c.decodeIfPresent(Double.self, forKey: .savePercent)
        pay = try c.decodeIfPresent(Double.self, forKey: .pay)
        limits = try c.decodeIfPresent([String: Double].self, forKey: .limits) ?? [:]
    }

    public func currentStart(now: Date = Date()) -> String { Day.string(start(containing: now)) }

    /// First day of the period containing `date`, moved by `offset` periods.
    func start(containing date: Date, offset: Int = 0) -> Date {
        let cal = Day.calendar, today = cal.startOfDay(for: date)
        guard let length = period.days, let anchor = Day.date(anchor) else { return Day.monthStart(date, offset: offset) }
        let since = cal.dateComponents([.day], from: anchor, to: today).day!
        let intoPeriod = ((since % length) + length) % length
        return cal.date(byAdding: .day, value: offset * length - intoPeriod, to: today)!
    }
}

/// Finished periods with full history, oldest first.
public struct BudgetHistory: Equatable, Sendable {
    public struct Period: Identifiable, Equatable, Sendable {
        public var start: String
        public var income: Double
        public var byCategory: [String: Double]
        public var spent: Double { byCategory.values.reduce(0, +) }
        public var id: String { start }
    }
    public var periods: [Period] = []

    public init(_ l: Ledger, _ b: Budget, now: Date = Date()) {
        self.init(l.movements(now: now), covered: l.historyStart, b, now: now)
    }

    init(_ all: [Movement], covered: String?, _ b: Budget, now: Date) {
        guard let covered else { return }
        for offset in -b.period.lookback ... -1 {
            let a = Day.string(b.start(containing: now, offset: offset)), z = Day.string(b.start(containing: now, offset: offset + 1))
            guard a >= covered else { continue }
            periods.append(Self.total(all.filter { $0.txn.date >= a && $0.txn.date < z }, start: a))
        }
    }

    static func total(_ list: [Movement], start: String) -> Period {
        var p = Period(start: start, income: 0, byCategory: [:])
        for m in list {
            if m.flow == .income { p.income -= m.txn.amount }
            if let c = m.category { p.byCategory[c, default: 0] += m.txn.amount }
        }
        return p
    }

    /// Average pay per period, or nil if none has been seen. An average copes with
    /// months that have five paydays and with pay that arrives less often than the period.
    public var averagePay: Double? {
        let total = periods.reduce(0) { $0 + $1.income }
        return total > 0 ? total / Double(periods.count) : nil
    }

    public var averageSpending: [String: Double] {
        var totals: [String: Double] = [:]
        for p in periods { for (k, v) in p.byCategory { totals[k, default: 0] += v / Double(periods.count) } }
        return totals.filter { $0.value > 0 }
    }

    /// Share of pay not spent across all periods. Nil without pay.
    public var keptShare: Double? {
        let income = periods.reduce(0) { $0 + $1.income }
        return income > 0 ? (income - periods.reduce(0) { $0 + $1.spent }) / income : nil
    }

    /// Limits based on usual spending in whole dollars, scaled down if they'd exceed `total`.
    public func suggestedLimits(total: Double) -> [String: Double] {
        let usual = averageSpending.filter { $0.value >= 5 }
        let scale = min(1, max(total, 0) / max(usual.values.reduce(0, +), 1))
        return usual.mapValues { ($0 * scale).rounded(.down) }.filter { $0.value > 0 }
    }
}

public struct BudgetStatus: Equatable, Sendable {
    public struct Line: Identifiable, Equatable, Sendable {
        /// Nil for the shared "Everything else" line.
        public var key: String?
        public var label: String
        public var limit: Double
        public var spent: Double
        public var id: String { key ?? "" }
        public var left: Double { limit - spent }
        public var isOver: Bool { left < -0.005 }
    }

    public var budget: Budget
    public var start: String
    /// Last day of the period, inclusive.
    public var end: String
    /// Total that can be spent this period.
    public var limit: Double
    /// Pay the plan is based on. Nil for fixed budgets, or when no pay has been found.
    public var pay: Double?
    /// Pay that has arrived so far this period.
    public var received: Double
    public var spent: Double
    /// Includes today.
    public var daysLeft: Int
    /// How far through the period today is, from 0 to 1.
    public var elapsed: Double
    public var purchases: [Movement]
    /// Categories with a limit, then everything else.
    public var lines: [Line] = []
    public var history: BudgetHistory
    /// Money out that needs sorting, from this period and those in `history`.
    public var unsorted: [Txn]

    public var left: Double { limit - spent }
    public var isOver: Bool { left < -0.005 }
    public var perDay: Double { max(left, 0) / Double(daysLeft) }
    /// A share-of-pay budget can't work until there's a pay figure.
    public var needsPay: Bool { budget.savePercent != nil && pay == nil }
    /// Most of this period's pay that can still be kept.
    public var keepable: Double? { pay.map { max(0, ($0 - spent) / $0) } }

    public init?(_ l: Ledger, now: Date = Date()) {
        guard let b = l.budget, b.amount > 0 || b.savePercent != nil else { return nil }
        budget = b
        let cal = Day.calendar
        let from = b.start(containing: now), next = b.start(containing: now, offset: 1)
        start = Day.string(from)
        end = Day.string(cal.date(byAdding: .day, value: -1, to: next)!)
        let length = cal.dateComponents([.day], from: from, to: next).day!
        daysLeft = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: next).day!
        elapsed = Double(length - daysLeft + 1) / Double(length)

        let all = l.movements(now: now)
        let first = start, last = end
        let current = all.filter { $0.txn.date >= first && $0.txn.date <= last }
        let totals = BudgetHistory.total(current, start: start)
        purchases = current.filter { $0.category != nil }
        spent = totals.spent
        received = totals.income
        history = BudgetHistory(all, covered: l.historyStart, b, now: now)

        if let save = b.savePercent {
            pay = b.pay ?? history.averagePay
            limit = (pay ?? 0) * (1 - save)
        } else {
            limit = b.amount
        }

        if !b.limits.isEmpty {
            lines = b.limits.map { Line(key: $0.key, label: Summary.categoryName($0.key), limit: $0.value, spent: totals.byCategory[$0.key] ?? 0) }
                .sorted { ($0.limit, $1.label) > ($1.limit, $0.label) }
            let rest = totals.byCategory.filter { b.limits[$0.key] == nil }.values.reduce(0, +)
            lines.append(Line(key: nil, label: "Everything else", limit: max(0, limit - b.limits.values.reduce(0, +)), spent: rest))
        }

        let since = history.periods.first?.start ?? start
        unsorted = all.filter { $0.flow == .unsorted && $0.txn.date >= since }.map(\.txn)
    }
}
