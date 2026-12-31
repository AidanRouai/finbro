import Foundation

/// A charge that repeats about once a month, worked out from past transactions.
public struct Bill: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    /// The most recent charge.
    public var amount: Double
    public var lastDate: String
    /// When the next charge is expected.
    public var nextDate: String
    public var category: String?
}

extension Ledger {
    /// Days allowed past the expected date before a bill counts as cancelled.
    static let billGrace = 7

    /// Current monthly bills, soonest first. One drops off when its next charge doesn't arrive.
    public func bills(now: Date = Date()) -> [Bill] {
        let synced = Dictionary(items.map { ($0.id, $0.lastSync ?? .distantPast) }, uniquingKeysWith: { a, _ in a })
        let itemOf = Dictionary(accounts.map { ($0.id, $0.itemID) }, uniquingKeysWith: { a, _ in a })

        var byName: [String: [Charge]] = [:]
        // A linked loan shows its own payments, whatever the bank called the transfer that made them.
        let loans = Dictionary(accounts.filter { $0.group == .loan }.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        for t in transactions where t.amount < 0 {
            guard let name = loans[t.accountID] else { continue }
            var paid = t
            paid.amount = -t.amount
            paid.name = name
            byName["loan|" + t.accountID, default: []].append(Charge(txn: paid, category: "LOAN_PAYMENTS", isUnsorted: false))
        }
        let counted = loanTransfers()
        for m in movements(now: now) where m.txn.amount > 0 && m.flow != .ignored && m.flow != .income {
            if (m.txn.detail ?? "").contains("CREDIT_CARD") || counted.contains(m.id) { continue }
            byName[Self.billName(m.txn.name), default: []]
                .append(Charge(txn: m.txn, category: m.category, isUnsorted: m.flow == .unsorted))
        }

        var found: [Bill] = []
        for (key, list) in byName {
            let list = list.sorted { ($0.txn.date, $0.txn.id) < ($1.txn.date, $1.txn.id) }
            var streams: [(id: String, run: [Charge])] = []
            if let run = Self.monthlyRun(list, alone: true) {
                streams = [(key, run)]
            } else {
                // The same company may have several subscriptions, or one among ordinary purchases.
                var groups: [[Charge]] = []
                for m in list {
                    if let i = groups.firstIndex(where: { abs($0.last!.txn.amount - m.txn.amount) <= $0.last!.txn.amount * 0.02 }) {
                        groups[i].append(m)
                    } else {
                        groups.append([m])
                    }
                }
                streams = groups.compactMap { g in
                    Self.monthlyRun(g, alone: key.hasPrefix("loan|")).map { ("\(key)|\(Int($0.last!.txn.amount.rounded()))", $0) }
                }
            }
            for s in streams where !hiddenBills.contains(s.id) {
                let last = s.run.last!.txn
                guard let paid = Day.date(last.date), let next = Day.calendar.date(byAdding: .month, value: 1, to: paid),
                      let end = Day.calendar.date(byAdding: .day, value: Self.billGrace, to: next) else { continue }
                // Judge by the last sync: a charge isn't missing just because finbro hasn't looked for it.
                let seen = min(now, itemOf[last.accountID].flatMap { synced[$0] } ?? now)
                guard Day.string(seen) <= Day.string(end) else { continue }
                found.append(Bill(id: s.id, name: last.name, amount: last.amount, lastDate: last.date,
                                  nextDate: Day.string(next), category: s.run.last!.category))
            }
        }
        return found.sorted { ($0.nextDate, $0.id) < ($1.nextDate, $1.id) }
    }

    private struct Charge {
        var txn: Txn
        var category: String?
        var isUnsorted: Bool
    }

    /// The latest unbroken run of roughly monthly, similar charges, if it's long enough to be a bill.
    private static func monthlyRun(_ list: [Charge], alone: Bool) -> [Charge]? {
        guard let last = list.last else { return nil }
        // Repeat visits can look regular by chance, so a match among other purchases doesn't count for these.
        if !alone, ["FOOD_AND_DRINK", "TRANSPORTATION", "TRAVEL", Category.cash].contains(last.category ?? "") { return nil }
        // Utilities, loans and insurance are bills by nature, but vary from month to month.
        let isBillType = ["RENT_AND_UTILITIES", "LOAN_PAYMENTS"].contains(last.category ?? "")
            || (last.txn.detail ?? "").contains("INSURANCE")
        let tolerance = isBillType ? 0.5 : 0.25
        var run = [last]
        for m in list.dropLast().reversed() {
            guard let a = Day.date(m.txn.date), let b = Day.date(run[0].txn.date) else { break }
            let gap = Day.calendar.dateComponents([.day], from: a, to: b).day!
            if gap < 24 { return nil } // Too frequent to be a monthly bill.
            guard gap <= 38, abs(m.txn.amount - run[0].txn.amount) <= tolerance * run[0].txn.amount else { break }
            // Real subscriptions renew on about the same date.
            if !alone, let due = Day.calendar.date(byAdding: .month, value: 1, to: a),
               abs(Day.calendar.dateComponents([.day], from: due, to: b).day!) > 3 { break }
            run.insert(m, at: 0)
        }
        if run.count >= 3 { return run }
        if alone, run.count == 2, isBillType { return run }
        // Otherwise two charges are enough only if they match and don't look like ordinary shopping.
        let everyday = ["FOOD_AND_DRINK", "TRANSPORTATION", "GENERAL_MERCHANDISE", "TRAVEL", Category.cash]
        let same = run.count == 2 && abs(run[0].txn.amount - run[1].txn.amount) < 0.005
        return alone && same && !everyday.contains(last.category ?? "") && !last.isUnsorted ? run : nil
    }

    /// Ignores reference numbers, which change from one charge to the next.
    static func billName(_ s: String) -> String {
        s.lowercased().split { !$0.isLetter && $0 != "&" && $0 != "'" }.joined(separator: " ")
    }
}
