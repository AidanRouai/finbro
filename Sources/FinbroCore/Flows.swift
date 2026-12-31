import Foundation

/// What a transaction means for the budget.
public enum Flow: Equatable, Sendable {
    case income
    /// Money spent, or refunded when the amount is negative. Holds a category key.
    case spending(String)
    /// Money that left a bank account for somewhere finbro can't identify, such as Venmo.
    case unsorted
    /// Moves between your own accounts, card payments and savings.
    case ignored
}

public struct Movement: Identifiable, Equatable, Sendable {
    public var txn: Txn
    public var flow: Flow
    public var id: String { txn.id }
    public var category: String? { if case .spending(let c) = flow { return c } else { return nil } }
}

public enum Category {
    public static let notSpending = "NOT_SPENDING"
    public static let uncategorized = "UNCATEGORIZED"
    public static let cash = "CASH_WITHDRAWAL"
    /// Choices when sorting a transaction, and for category limits.
    public static let all = ["FOOD_AND_DRINK", "TRANSPORTATION", "GENERAL_MERCHANDISE", "ENTERTAINMENT", "PERSONAL_CARE",
                             "MEDICAL", "TRAVEL", "RENT_AND_UTILITIES", "HOME_IMPROVEMENT", "GENERAL_SERVICES",
                             "GOVERNMENT_AND_NON_PROFIT", "LOAN_PAYMENTS", "BANK_FEES", cash, uncategorized]
}

extension Ledger {
    public func sortedCategory(_ t: Txn) -> String? { sortedTxns[t.id] ?? sortedNames[t.name] }

    public func movements(now: Date = Date()) -> [Movement] {
        let groups = Dictionary(accounts.map { ($0.id, $0.group) }, uniquingKeysWith: { a, _ in a })
        let cash = transactions.filter { groups[$0.accountID] == .cash }
        let cardCredits = transactions.filter { groups[$0.accountID] == .card && $0.amount < 0 }
        let toLoan = loanTransfers()
        let own = Self.matched(cash.filter { $0.amount > 0 && $0.category == "TRANSFER_OUT" && !toLoan.contains($0.id) }, with: cash.filter { $0.amount < 0 })
            .union(Self.matched(cash.filter { $0.amount > 0 && $0.category == "LOAN_PAYMENTS" }, with: cardCredits))
        // A card payment can take a few days to show up on the card.
        let settled = Day.string(Day.calendar.date(byAdding: .day, value: -7, to: now)!)

        return transactions.map { t in
            Movement(txn: t, flow: flow(t, groups[t.accountID], isOwn: own.contains(t.id), isToLoan: toLoan.contains(t.id), settled: settled))
        }
    }

    private func flow(_ t: Txn, _ group: Account.Group?, isOwn: Bool, isToLoan: Bool, settled: String) -> Flow {
        guard group == .card || group == .cash else { return .ignored }
        if let chosen = sortedCategory(t) { return chosen == Category.notSpending ? .ignored : .spending(chosen) }
        if isToLoan { return .spending("LOAN_PAYMENTS") }
        let detail = t.detail ?? ""

        if group == .card {
            if ["LOAN_PAYMENTS", "TRANSFER_IN", "TRANSFER_OUT", "INCOME"].contains(t.category) { return .ignored }
            if t.amount < 0, t.name.lowercased().contains("payment") { return .ignored }
            return .spending(t.category ?? Category.uncategorized)
        }

        switch t.category {
        case "INCOME": return .income
        case "TRANSFER_IN": return .ignored
        case "TRANSFER_OUT":
            if isOwn || t.amount < 0 || detail.contains("INVESTMENT") || detail.contains("SAVINGS") { return .ignored }
            return detail.contains("WITHDRAWAL") ? .spending(Category.cash) : .unsorted
        case "LOAN_PAYMENTS":
            if isOwn || t.amount < 0 { return .ignored }
            if detail.contains("CREDIT_CARD") { return t.date > settled ? .ignored : .unsorted }
            return detail.isEmpty ? .unsorted : .spending("LOAN_PAYMENTS")
        case nil:
            // An uncategorized deposit is more likely money coming in than a refund.
            return t.amount > 0 ? .spending(Category.uncategorized) : .ignored
        case let category?: return .spending(category)
        }
    }

    /// IDs of bank transactions that paid a linked loan. Banks often label these as plain transfers.
    func loanTransfers() -> Set<String> {
        let groups = Dictionary(accounts.map { ($0.id, $0.group) }, uniquingKeysWith: { a, _ in a })
        return Self.matched(
            transactions.filter { groups[$0.accountID] == .cash && $0.amount > 0 && ["TRANSFER_OUT", "LOAN_PAYMENTS"].contains($0.category) },
            with: transactions.filter { groups[$0.accountID] == .loan && $0.amount < 0 })
    }

    /// IDs of payments that show up as an equal deposit in a different account within five days.
    static func matched(_ payments: [Txn], with deposits: [Txn]) -> Set<String> {
        func cents(_ t: Txn) -> Int { Int((abs(t.amount) * 100).rounded()) }
        var waiting = Dictionary(grouping: deposits, by: cents)
        var found = Set<String>()
        for p in payments.sorted(by: { ($0.date, $0.id) < ($1.date, $1.id) }) {
            guard let day = Day.date(p.date), let options = waiting[cents(p)] else { continue }
            let best = options.indices
                .filter { options[$0].accountID != p.accountID }
                .compactMap { i in Day.date(options[i].date).map { (i, abs($0.timeIntervalSince(day))) } }
                .filter { $0.1 <= 5.5 * 86400 }
                .min { $0.1 < $1.1 }
            if let best {
                waiting[cents(p)]!.remove(at: best.0)
                found.insert(p.id)
            }
        }
        return found
    }

    /// First day that every connected bank has cash or card history for.
    var historyStart: String? {
        let itemOf = Dictionary(accounts.filter { $0.group == .cash || $0.group == .card }.map { ($0.id, $0.itemID) },
                                uniquingKeysWith: { a, _ in a })
        var first: [String: String] = [:]
        for t in transactions {
            guard let item = itemOf[t.accountID] else { continue }
            first[item] = min(first[item] ?? t.date, t.date)
        }
        return first.values.max()
    }
}
