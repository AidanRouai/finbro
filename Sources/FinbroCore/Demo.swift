import Foundation

extension Ledger {
    /// Invented data for previewing the widget.
    public static func demo(now: Date = Date()) -> Ledger {
        var l = Ledger()
        l.items = [Item(id: "i1", institutionID: "a", institution: "Chase"),
                   Item(id: "i2", institutionID: "b", institution: "Charles Schwab")]
        for i in l.items.indices { l.items[i].lastSync = now }
        l.accounts = [
            Account(id: "c1", itemID: "i1", name: "Sample Travel Card", mask: "1111", type: "credit", subtype: "credit card", current: 1284.52, limit: 12000),
            Account(id: "c2", itemID: "i1", name: "Sample Cash Back Card", mask: "2222", type: "credit", subtype: "credit card", current: 342.18, limit: 6000),
            Account(id: "d1", itemID: "i1", name: "Sample Checking", mask: "3333", type: "depository", subtype: "checking", current: 4210.77),
            Account(id: "d2", itemID: "i1", name: "Sample Savings", mask: "4444", type: "depository", subtype: "savings", current: 11500),
            Account(id: "b1", itemID: "i1", name: "Sample Brokerage", mask: "5555", type: "investment", subtype: "brokerage", current: 18240.6),
            Account(id: "r1", itemID: "i2", name: "Sample Roth IRA", mask: "6666", type: "investment", subtype: "roth", current: 23915.3),
        ]
        l.holdings = [
            Holding(accountID: "b1", securityID: "s1", ticker: "VTI", name: "Total Stock Market ETF", quantity: 42, value: 13240.6, costBasis: 10900),
            Holding(accountID: "b1", securityID: "s2", ticker: "AAPL", name: "Apple Inc.", quantity: 18, value: 4400, costBasis: 4620),
            Holding(accountID: "b1", securityID: "s3", name: "Cash", quantity: 600, value: 600, isCash: true),
            Holding(accountID: "r1", securityID: "s4", ticker: "SWTSX", name: "Total Stock Market Index", quantity: 1410, value: 19400, costBasis: 15800),
            Holding(accountID: "r1", securityID: "s5", ticker: "SWISX", name: "International Index", quantity: 160, value: 4515.3, costBasis: 4100),
        ]
        let due = Day.calendar.date(byAdding: .day, value: 9, to: now)!
        l.bills = [CardBill(accountID: "c1", dueDate: Day.string(due), minimum: 40, statementBalance: 1102.4, isOverdue: false)]

        let shops: [(String, Double, String)] = [
            ("Corner Grocery", 64.2, "FOOD_AND_DRINK"), ("Ramen House", 28.5, "FOOD_AND_DRINK"),
            ("Metro Transit", 20, "TRANSPORTATION"), ("Streaming Plus", 15.99, "ENTERTAINMENT"),
            ("Bookshop", 34.1, "GENERAL_MERCHANDISE"), ("Coffee Bar", 6.75, "FOOD_AND_DRINK"),
            ("Pharmacy", 22.4, "MEDICAL"), ("Weekend Flight", 210, "TRAVEL"),
        ]
        for back in 0..<190 {
            let day = Day.calendar.date(byAdding: .day, value: -back, to: now)!
            let s = shops[(back * 5 + back / 7) % shops.count]
            l.transactions.append(Txn(id: "t\(back)", accountID: back % 3 == 0 ? "c2" : "c1", date: Day.string(day),
                                      name: s.0, amount: s.1 * (1 + Double(back % 4) / 10), category: s.2, pending: back == 0))
        }
        l.transactions.append(Txn(id: "p", accountID: "c1", date: Day.string(now), name: "Card payment", amount: -900, category: "LOAN_PAYMENTS"))

        for back in 0...6 {
            let start = Day.monthStart(now, offset: -back)
            for (n, day, name, amount, category) in [(1, 0, "Payroll", -1950.0, "INCOME"), (2, 1, "Rent", 1400, "RENT_AND_UTILITIES"),
                                                     (3, 14, "Payroll", -1950, "INCOME"), (4, 11, "Sample Phone Plan", 45, "RENT_AND_UTILITIES"),
                                                     (5, 19, "Sample Music", 11.99, "ENTERTAINMENT"), (6, 7, "Sample Gym", 35, "PERSONAL_CARE")] {
                let date = Day.string(Day.calendar.date(byAdding: .day, value: day, to: start)!)
                if name == "Sample Gym", back < 3 { continue } // Cancelled, so it drops off.
                if date <= Day.string(now) {
                    l.transactions.append(Txn(id: "m\(back)-\(n)", accountID: "d1", date: date, name: name, amount: amount, category: category))
                }
            }
        }
        let weekAgo = Day.string(Day.calendar.date(byAdding: .day, value: -7, to: now)!)
        for (h, move) in zip(l.holdings.filter { !$0.isCash }, [0.018, -0.032, 0.016, -0.004]) {
            l.prices.append(PricePoint(date: weekAgo, holdingID: h.id, accountID: h.accountID,
                                       price: h.value / h.quantity / (1 + move), quantity: h.quantity))
        }
        l.reserve = 10000
        l.budget = Budget(amount: 0, period: .weekly, anchor: "2024-01-01", savePercent: 0.45,
                          limits: ["FOOD_AND_DRINK": 60, "TRANSPORTATION": 45, "GENERAL_MERCHANDISE": 80])
        l.transactions.append(Txn(id: "v", accountID: "d1", date: Day.string(now), name: "Sample Pay App", amount: 35, category: "TRANSFER_OUT"))
        l.goals = [Goal(id: "g1", name: "New laptop", cost: 1600), Goal(id: "g2", name: "Japan trip", cost: 4500),
                   Goal(id: "g3", name: "Car down payment", cost: 8000)]

        let ids = l.accounts.map(\.id).sorted(), net = Summary.netWorth(l.accounts)
        for back in stride(from: 60, through: 0, by: -1) {
            let day = Day.calendar.date(byAdding: .day, value: -back, to: now)!
            let wobble = back == 0 ? 0 : sin(Double(back) / 5) * 420
            l.snapshots.append(Snapshot(date: Day.string(day), netWorth: net - Double(back) * 38 + wobble, accountIDs: ids))
        }
        return l
    }
}
