import Foundation

public enum Day {
    public static let calendar = Calendar(identifier: .gregorian)

    public static func string(_ d: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    public static func date(_ s: String) -> Date? {
        let p = s.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }

    /// First day of the month `offset` months from the one containing `d`.
    public static func monthStart(_ d: Date, offset: Int = 0) -> Date {
        let start = calendar.date(from: calendar.dateComponents([.year, .month], from: d))!
        return calendar.date(byAdding: .month, value: offset, to: start)!
    }
}

public struct Amount: Identifiable, Equatable, Sendable {
    public var label: String
    public var value: Double
    public var id: String { label }
    public init(label: String, value: Double) { self.label = label; self.value = value }
}

public struct Summary: Equatable, Sendable {
    public var netWorth = 0.0
    public var cash = 0.0
    public var cardDebt = 0.0
    public var investments = 0.0
    /// Card spending so far this month.
    public var spent = 0.0
    /// Card spending last month up to the same day, or nil if history doesn't reach back that far.
    public var spentLastMonthToDate: Double?
    public var categories: [Amount] = []
    public var spentByCard: [String: Double] = [:]
    /// Complete months of history plus the current month, oldest first.
    public var months: [Amount] = []
    /// Trailing snapshots that cover today's set of accounts.
    public var history: [Snapshot] = []

    public static func netWorth(_ accounts: [Account]) -> Double {
        accounts.reduce(0) { $0 + ($1.group.isDebt ? -$1.balance : $1.balance) }
    }

    public init(_ l: Ledger, now: Date = Date()) {
        func total(_ g: Account.Group) -> Double { l.accounts.filter { $0.group == g }.reduce(0) { $0 + $1.balance } }
        netWorth = Self.netWorth(l.accounts)
        cash = total(.cash)
        cardDebt = total(.card)
        investments = total(.investment)

        let cards = Set(l.accounts.filter { $0.group == .card }.map(\.id))
        let cardTxns = l.transactions.filter { cards.contains($0.accountID) }
        let spending = l.movements(now: now).filter { cards.contains($0.txn.accountID) }
            .compactMap { m in m.category.map { (date: m.txn.date, accountID: m.txn.accountID, amount: m.txn.amount, category: $0) } }
        let earliest = cardTxns.map(\.date).min()

        let today = Day.string(now)
        let thisMonth = Day.string(Day.monthStart(now))
        let current = spending.filter { $0.date >= thisMonth && $0.date <= today }
        spent = current.reduce(0) { $0 + $1.amount }
        for t in current { spentByCard[t.accountID, default: 0] += t.amount }

        var totals: [String: Double] = [:]
        for t in current { totals[Self.categoryName(t.category), default: 0] += t.amount }
        categories = totals.filter { $0.value > 0 }.map { Amount(label: $0.key, value: $0.value) }
            .sorted { ($0.value, $1.label) > ($1.value, $0.label) }

        let lastStart = Day.string(Day.monthStart(now, offset: -1))
        if let earliest, earliest <= lastStart {
            // On the 31st, compare against all of a shorter month.
            let sameDay = min(lastStart.prefix(8) + today.suffix(2), lastStart.prefix(8) + "31")
            spentLastMonthToDate = spending.filter { $0.date >= lastStart && $0.date <= sameDay }
                .reduce(0) { $0 + $1.amount }
        }

        for offset in -5...0 {
            let start = Day.monthStart(now, offset: offset)
            let from = Day.string(start), to = Day.string(Day.monthStart(now, offset: offset + 1))
            guard offset == 0 || (earliest.map { $0 <= from } ?? false) else { continue }
            let sum = spending.filter { $0.date >= from && $0.date < to }.reduce(0) { $0 + $1.amount }
            months.append(Amount(label: Self.monthName(start), value: sum))
        }

        let ids = l.accounts.map(\.id).sorted()
        history = Array(l.snapshots.reversed().prefix { $0.accountIDs == ids }.reversed())
    }

    static func monthName(_ d: Date) -> String {
        let f = DateFormatter()
        f.calendar = Day.calendar
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "MMM"
        return f.string(from: d)
    }

    public static func categoryName(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "Uncategorized" }
        if raw == Category.notSpending { return "Not spending" }
        let words = raw.lowercased().replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: " and ", with: " & ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}
