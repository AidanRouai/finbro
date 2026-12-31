import Foundation

public struct Item: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var institutionID: String?
    public var institution: String
    public var cursor: String?
    public var lastSync: Date?
    /// Plaid error code from the last sync, or nil if it succeeded.
    public var errorCode: String?
    public var errorMessage: String?

    public init(id: String, institutionID: String? = nil, institution: String) {
        self.id = id
        self.institutionID = institutionID
        self.institution = institution
    }

    public var needsReconnect: Bool {
        ["ITEM_LOGIN_REQUIRED", "PENDING_EXPIRATION", "PENDING_DISCONNECT", "ACCESS_NOT_GRANTED"]
            .contains(errorCode ?? "")
    }
}

public struct Account: Codable, Identifiable, Equatable, Sendable {
    public enum Group: String, Codable, CaseIterable, Sendable {
        case card = "Credit cards", cash = "Cash", investment = "Investments", loan = "Loans", other = "Other"
        public var isDebt: Bool { self == .card || self == .loan }
    }

    public var id: String
    public var itemID: String
    public var name: String
    public var mask: String?
    public var type: String
    public var subtype: String?
    public var current: Double?
    public var available: Double?
    public var limit: Double?

    public init(id: String, itemID: String, name: String, mask: String? = nil, type: String,
                subtype: String? = nil, current: Double? = nil, available: Double? = nil, limit: Double? = nil) {
        self.id = id; self.itemID = itemID; self.name = name; self.mask = mask; self.type = type
        self.subtype = subtype; self.current = current; self.available = available; self.limit = limit
    }

    public var group: Group {
        switch type {
        case "credit": return .card
        case "depository": return .cash
        case "investment", "brokerage": return .investment
        case "loan": return .loan
        default: return .other
        }
    }

    public var isRetirement: Bool {
        let s = (subtype ?? "").lowercased()
        return s.contains("ira") || s.contains("roth") || s.contains("401") || s.contains("403")
            || s.contains("retirement") || s.contains("pension")
    }

    public var balance: Double { current ?? available ?? 0 }
}

public struct Txn: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var accountID: String
    /// YYYY-MM-DD, compared as text.
    public var date: String
    public var name: String
    /// Plaid's convention: positive is money out, negative is money in.
    public var amount: Double
    public var category: String?
    /// Plaid's finer label, such as LOAN_PAYMENTS_CREDIT_CARD_PAYMENT.
    public var detail: String?
    public var pending: Bool

    public init(id: String, accountID: String, date: String, name: String, amount: Double,
                category: String? = nil, detail: String? = nil, pending: Bool = false) {
        self.id = id; self.accountID = accountID; self.date = date; self.name = name
        self.amount = amount; self.category = category; self.detail = detail; self.pending = pending
    }
}

public struct Holding: Codable, Identifiable, Equatable, Sendable {
    public var accountID: String
    public var securityID: String
    public var ticker: String?
    public var name: String
    public var quantity: Double
    public var value: Double
    public var costBasis: Double?
    public var isCash: Bool
    public var id: String { accountID + "/" + securityID }

    public init(accountID: String, securityID: String, ticker: String? = nil, name: String,
                quantity: Double, value: Double, costBasis: Double? = nil, isCash: Bool = false) {
        self.accountID = accountID; self.securityID = securityID; self.ticker = ticker; self.name = name
        self.quantity = quantity; self.value = value; self.costBasis = costBasis; self.isCash = isCash
    }
}

public struct CardBill: Codable, Equatable, Sendable {
    public var accountID: String
    public var dueDate: String?
    public var minimum: Double?
    public var statementBalance: Double?
    public var isOverdue: Bool

    public init(accountID: String, dueDate: String?, minimum: Double?, statementBalance: Double?, isOverdue: Bool) {
        self.accountID = accountID; self.dueDate = dueDate; self.minimum = minimum
        self.statementBalance = statementBalance; self.isOverdue = isOverdue
    }
}

public struct Snapshot: Codable, Equatable, Sendable {
    public var date: String
    public var netWorth: Double
    /// Linking an account changes net worth without you gaining anything, so
    /// snapshots are only compared when they cover the same accounts.
    public var accountIDs: [String]

    public init(date: String, netWorth: Double, accountIDs: [String]) {
        self.date = date; self.netWorth = netWorth; self.accountIDs = accountIDs
    }
}

/// Everything one sync learned about an item. Applied in a single step so a
/// failure part-way through never leaves the cursor and transactions out of step.
public struct ItemUpdate: Sendable {
    public var institution: String?
    public var institutionID: String?
    public var accounts: [Account] = []
    public var upserts: [Txn] = []
    /// `upserts` is the item's complete history, so anything not in it is out of date.
    public var isFullHistory = false
    public var removedIDs: [String] = []
    public var cursor: String?
    public var holdings: [Holding]?
    public var bills: [CardBill]?
    /// Plaid is still collecting history for a newly linked item.
    public var stillLoading = false
    /// A product that failed while the rest succeeded.
    public var partialError: PlaidError?
    public init() {}
}

public struct Ledger: Codable, Equatable, Sendable {
    public var items: [Item] = []
    public var accounts: [Account] = []
    public var transactions: [Txn] = []
    public var holdings: [Holding] = []
    public var bills: [CardBill] = []
    public var snapshots: [Snapshot] = []
    /// Random ID that Plaid requires. Deliberately not a name or email.
    public var userID = UUID().uuidString
    public var prices: [PricePoint] = []
    /// In priority order.
    public var goals: [Goal] = []
    /// Cash to leave untouched when working out what's affordable.
    public var reserve = 0.0
    /// Overrides the estimate worked out from transactions.
    public var monthlySaving: Double?
    public var budget: Budget?
    /// Categories you chose, by transaction ID and by merchant name. A transaction's own choice wins.
    public var sortedTxns: [String: String] = [:]
    public var sortedNames: [String: String] = [:]
    /// IDs of detected bills you said aren't bills.
    public var hiddenBills: Set<String> = []
    /// 1 added detailed categories, which older transactions have to be downloaded again to get.
    var format = 1
    public init() {}

    /// Fields missing from files saved by older versions keep their defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decode([Item].self, forKey: .items)
        accounts = try c.decode([Account].self, forKey: .accounts)
        transactions = try c.decode([Txn].self, forKey: .transactions)
        holdings = try c.decode([Holding].self, forKey: .holdings)
        bills = try c.decode([CardBill].self, forKey: .bills)
        snapshots = try c.decode([Snapshot].self, forKey: .snapshots)
        userID = try c.decode(String.self, forKey: .userID)
        prices = try c.decodeIfPresent([PricePoint].self, forKey: .prices) ?? []
        goals = try c.decodeIfPresent([Goal].self, forKey: .goals) ?? []
        reserve = try c.decodeIfPresent(Double.self, forKey: .reserve) ?? 0
        monthlySaving = try c.decodeIfPresent(Double.self, forKey: .monthlySaving)
        budget = try c.decodeIfPresent(Budget.self, forKey: .budget)
        sortedTxns = try c.decodeIfPresent([String: String].self, forKey: .sortedTxns) ?? [:]
        sortedNames = try c.decodeIfPresent([String: String].self, forKey: .sortedNames) ?? [:]
        hiddenBills = try c.decodeIfPresent(Set<String>.self, forKey: .hiddenBills) ?? []
        if try c.decodeIfPresent(Int.self, forKey: .format) ?? 0 < 1 {
            for i in items.indices { items[i].cursor = nil }
        }
    }

    public mutating func apply(_ u: ItemUpdate, to itemID: String, now: Date = Date()) {
        guard let i = items.firstIndex(where: { $0.id == itemID }) else { return }
        if let name = u.institution { items[i].institution = name }
        if let id = u.institutionID { items[i].institutionID = id }
        items[i].cursor = u.cursor ?? items[i].cursor
        items[i].lastSync = now
        items[i].errorCode = u.partialError?.code
        items[i].errorMessage = u.partialError?.message

        let oldIDs = Set(accounts.filter { $0.itemID == itemID }.map(\.id))
        let newIDs = Set(u.accounts.map(\.id))
        let gone = oldIDs.subtracting(newIDs)
        accounts.removeAll { $0.itemID == itemID }
        accounts += u.accounts

        let replaced = Set(u.upserts.map(\.id)).union(u.removedIDs)
        transactions.removeAll {
            replaced.contains($0.id) || gone.contains($0.accountID) || (u.isFullHistory && oldIDs.contains($0.accountID))
        }
        transactions += u.upserts
        transactions.sort { ($0.date, $0.id) > ($1.date, $1.id) }

        let mine = oldIDs.union(newIDs)
        if let h = u.holdings {
            holdings.removeAll { mine.contains($0.accountID) }
            holdings += h
            recordPrices(h, on: Day.string(now))
        } else {
            holdings.removeAll { gone.contains($0.accountID) }
        }
        prices.removeAll { gone.contains($0.accountID) }
        if let b = u.bills {
            bills.removeAll { mine.contains($0.accountID) }
            bills += b
        } else {
            bills.removeAll { gone.contains($0.accountID) }
        }
    }

    public mutating func remove(itemID: String) {
        let ids = Set(accounts.filter { $0.itemID == itemID }.map(\.id))
        items.removeAll { $0.id == itemID }
        accounts.removeAll { ids.contains($0.id) }
        transactions.removeAll { ids.contains($0.accountID) }
        holdings.removeAll { ids.contains($0.accountID) }
        bills.removeAll { ids.contains($0.accountID) }
        prices.removeAll { ids.contains($0.accountID) }
    }

    /// Older items at the same bank sharing an account with `itemID`. Keeping both
    /// would double-count, and Schwab only allows one active connection anyway.
    public func duplicates(of itemID: String) -> [String] {
        guard let item = items.first(where: { $0.id == itemID }), let bank = item.institutionID else { return [] }
        func keys(_ id: String) -> Set<String> {
            Set(accounts.filter { $0.itemID == id }.compactMap { a in
                a.mask.map { "\(a.type)|\(a.subtype ?? "")|\($0)" }
            })
        }
        let mine = keys(itemID)
        return items.filter { $0.id != itemID && $0.institutionID == bank && !keys($0.id).isDisjoint(with: mine) }
            .map(\.id)
    }

    public mutating func recordSnapshot(on day: String) {
        guard !accounts.isEmpty else { return }
        snapshots.removeAll { $0.date == day }
        snapshots.append(Snapshot(date: day, netWorth: Summary.netWorth(accounts), accountIDs: accounts.map(\.id).sorted()))
        snapshots.sort { $0.date < $1.date }
    }
}
