import Foundation

public struct PlaidError: Error, LocalizedError, Equatable, Sendable {
    public var code: String
    public var message: String
    public init(code: String, message: String) { self.code = code; self.message = message }
    public var errorDescription: String? { message }
}

public struct Credentials: Codable, Equatable, Sendable {
    public enum Environment: String, Codable, CaseIterable, Sendable { case production, sandbox }
    public var clientID: String
    public var secret: String
    public var environment: Environment
    public init(clientID: String, secret: String, environment: Environment) {
        self.clientID = clientID; self.secret = secret; self.environment = environment
    }
}

public enum LinkKind: Sendable {
    /// Banks and card issuers. Also picks up any brokerage accounts at the same bank, such as Chase.
    case bank
    /// Investment-only logins, such as a Schwab IRA.
    case brokerage
}

public struct LinkSession: Sendable, Equatable {
    public enum Status: Sendable, Equatable { case waiting, finished, linked([String]) }
    public var url: URL
    public var token: String
}

public struct PlaidClient: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> Data

    let credentials: Credentials
    let transport: Transport

    public init(_ credentials: Credentials, transport: @escaping Transport = PlaidClient.network) {
        self.credentials = credentials
        self.transport = transport
    }

    /// Ephemeral so responses holding financial data are never cached to disk.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 60
        return URLSession(configuration: c)
    }()

    /// Plaid sends its error details in the body, so error statuses are decoded by `post`.
    public static let network: Transport = { try await session.data(for: $0).0 }

    // MARK: Linking

    public func startLink(_ kind: LinkKind, userID: String) async throws -> LinkSession {
        var body = linkBody(userID)
        switch kind {
        case .bank:
            body["products"] = ["transactions"]
            body["required_if_supported_products"] = ["investments"]
            body["optional_products"] = ["liabilities"]
            body["transactions"] = ["days_requested": 180]
        case .brokerage:
            body["products"] = ["investments"]
        }
        return try await createLink(body)
    }

    /// Update mode: repairs an existing connection, so it must not list products.
    public func startReconnect(token: String, userID: String) async throws -> LinkSession {
        var body = linkBody(userID)
        body["access_token"] = token
        return try await createLink(body)
    }

    private func linkBody(_ userID: String) -> [String: Any] {
        ["client_name": "finbro", "language": "en", "country_codes": ["US"],
         "user": ["client_user_id": userID], "hosted_link": ["url_lifetime_seconds": 1800]]
    }

    private func createLink(_ body: [String: Any]) async throws -> LinkSession {
        struct R: Decodable { let link_token: String; let hosted_link_url: String? }
        let r: R = try await post("/link/token/create", body)
        guard let url = r.hosted_link_url.flatMap(URL.init(string:)), url.scheme == "https" else {
            throw PlaidError(code: "NO_LINK_URL", message: "Plaid didn't return a sign-in page.")
        }
        return LinkSession(url: url, token: r.link_token)
    }

    public func linkStatus(_ token: String) async throws -> LinkSession.Status {
        struct R: Decodable {
            struct Session: Decodable { let finished_at: String?; let results: Results? }
            struct Results: Decodable { let item_add_results: [Added]? }
            struct Added: Decodable { let public_token: String }
            let link_sessions: [Session]?
        }
        let r: R = try await post("/link/token/get", ["link_token": token])
        let sessions = r.link_sessions ?? []
        let tokens = sessions.flatMap { $0.results?.item_add_results ?? [] }.map(\.public_token)
        if !tokens.isEmpty { return .linked(tokens) }
        return sessions.contains { $0.finished_at != nil } ? .finished : .waiting
    }

    public func exchange(_ publicToken: String) async throws -> (itemID: String, accessToken: String) {
        struct R: Decodable { let access_token: String; let item_id: String }
        let r: R = try await post("/item/public_token/exchange", ["public_token": publicToken])
        return (r.item_id, r.access_token)
    }

    public func removeItem(_ token: String) async throws {
        struct R: Decodable {}
        let _: R = try await post("/item/remove", ["access_token": token])
    }

    // MARK: Syncing

    public func sync(itemID: String, token: String, cursor: String?) async throws -> ItemUpdate {
        struct ItemR: Decodable {
            struct Info: Decodable {
                let institution_id: String?, institution_name: String?
                let products: [String]?, billed_products: [String]?, consented_products: [String]?
                let error: ErrorBody?
            }
            let item: Info
        }
        let info: ItemR = try await post("/item/get", ["access_token": token])
        if let e = info.item.error { throw e.asError }

        var u = ItemUpdate()
        u.institution = info.item.institution_name
        u.institutionID = info.item.institution_id

        let accounts: AccountsR = try await post("/accounts/get", ["access_token": token])
        u.accounts = accounts.accounts.map { $0.account(itemID) }

        let products = Set((info.item.products ?? []) + (info.item.billed_products ?? []) + (info.item.consented_products ?? []))
        if products.contains("transactions") {
            do {
                try await syncTransactions(token, from: cursor, into: &u)
            } catch let e as PlaidError where e.code == "PRODUCT_NOT_READY" {
                u.stillLoading = true
            } catch let e as PlaidError where !Self.meansNotApplicable(e) {
                u.partialError = e
            } catch is PlaidError {}
        }
        if products.contains("investments"), u.accounts.contains(where: { $0.group == .investment }) {
            do {
                try await syncHoldings(itemID, token, into: &u)
            } catch let e as PlaidError where e.code == "PRODUCT_NOT_READY" {
                u.stillLoading = true
            } catch let e as PlaidError where !Self.meansNotApplicable(e) {
                u.partialError = e
            } catch is PlaidError {}
        }
        if products.contains("liabilities"), u.accounts.contains(where: { $0.group == .card }) {
            // Due dates are a bonus; some issuers don't provide them.
            u.bills = try? await bills(token)
        }
        return u
    }

    static func meansNotApplicable(_ e: PlaidError) -> Bool {
        ["NO_ACCOUNTS", "NO_INVESTMENT_ACCOUNTS", "NO_LIABILITY_ACCOUNTS",
         "PRODUCTS_NOT_SUPPORTED", "PRODUCT_NOT_ENABLED"].contains(e.code)
    }

    private func syncTransactions(_ token: String, from start: String?, into u: inout ItemUpdate) async throws {
        struct R: Decodable {
            struct T: Decodable {
                struct Category: Decodable { let primary: String?, detailed: String? }
                let transaction_id: String, account_id: String, date: String
                let authorized_date: String?, name: String?, merchant_name: String?
                let amount: Double, pending: Bool?
                let personal_finance_category: Category?
                var txn: Txn {
                    Txn(id: transaction_id, accountID: account_id, date: authorized_date ?? date,
                        name: merchant_name ?? name ?? "Unknown", amount: amount,
                        category: personal_finance_category?.primary,
                        detail: personal_finance_category?.detailed, pending: pending ?? false)
                }
            }
            struct Removed: Decodable { let transaction_id: String }
            let added: [T], modified: [T], removed: [Removed]
            let next_cursor: String, has_more: Bool
            let transactions_update_status: String?
        }

        for attempt in 0..<3 {
            var cursor = start ?? ""
            var changes: [String: Txn?] = [:]
            do {
                while true {
                    var body: [String: Any] = ["access_token": token, "count": 500]
                    if !cursor.isEmpty { body["cursor"] = cursor }
                    let r: R = try await post("/transactions/sync", body)
                    for t in r.added + r.modified { changes[t.transaction_id] = .some(t.txn) }
                    for t in r.removed { changes[t.transaction_id] = .some(nil) }
                    cursor = r.next_cursor
                    if !r.has_more {
                        let status = r.transactions_update_status ?? ""
                        u.stillLoading = cursor.isEmpty || status == "NOT_READY" || status == "INITIAL_UPDATE_COMPLETE"
                        break
                    }
                }
                u.upserts = changes.values.compactMap { $0 }
                u.removedIDs = changes.filter { $0.value == nil }.map(\.key)
                u.cursor = cursor.isEmpty ? nil : cursor
                u.isFullHistory = start == nil && u.cursor != nil && !u.stillLoading
                return
            } catch let e as PlaidError where e.code == "TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION" && attempt < 2 {
                continue // Data changed mid-read: start again from the original cursor.
            }
        }
    }

    private func syncHoldings(_ itemID: String, _ token: String, into u: inout ItemUpdate) async throws {
        struct R: Decodable {
            struct H: Decodable {
                let account_id: String, security_id: String
                let quantity: Double, institution_value: Double, cost_basis: Double?
            }
            struct S: Decodable {
                let security_id: String, name: String?, ticker_symbol: String?, type: String?, is_cash_equivalent: Bool?
            }
            let accounts: [AccountsR.A], holdings: [H], securities: [S]
        }
        let r: R = try await post("/investments/holdings/get", ["access_token": token])
        let securities = Dictionary(r.securities.map { ($0.security_id, $0) }, uniquingKeysWith: { a, _ in a })

        // One security can be listed several times (one row per lot).
        var merged: [String: Holding] = [:]
        for h in r.holdings {
            let s = securities[h.security_id]
            let row = Holding(accountID: h.account_id, securityID: h.security_id, ticker: s?.ticker_symbol,
                              name: s?.name ?? s?.ticker_symbol ?? "Unknown holding", quantity: h.quantity,
                              value: h.institution_value, costBasis: h.cost_basis,
                              isCash: s?.type == "cash" || s?.is_cash_equivalent == true)
            if var m = merged[row.id] {
                m.quantity += row.quantity
                m.value += row.value
                m.costBasis = m.costBasis.flatMap { a in row.costBasis.map { a + $0 } }
                merged[row.id] = m
            } else {
                merged[row.id] = row
            }
        }
        u.holdings = merged.values.sorted { ($0.value, $1.id) > ($1.value, $0.id) }

        // These balances match the holdings, so prefer them.
        for a in r.accounts.map({ $0.account(itemID) }) where a.group == .investment {
            if let i = u.accounts.firstIndex(where: { $0.id == a.id }) { u.accounts[i] = a }
        }
    }

    private func bills(_ token: String) async throws -> [CardBill] {
        struct R: Decodable {
            struct L: Decodable { let credit: [C]? }
            struct C: Decodable {
                let account_id: String?, next_payment_due_date: String?
                let minimum_payment_amount: Double?, last_statement_balance: Double?, is_overdue: Bool?
            }
            let liabilities: L
        }
        let r: R = try await post("/liabilities/get", ["access_token": token])
        return (r.liabilities.credit ?? []).compactMap { c in
            c.account_id.map {
                CardBill(accountID: $0, dueDate: c.next_payment_due_date, minimum: c.minimum_payment_amount,
                         statementBalance: c.last_statement_balance, isOverdue: c.is_overdue ?? false)
            }
        }
    }

    // MARK: Requests

    struct AccountsR: Decodable {
        struct A: Decodable {
            struct B: Decodable { let current: Double?, available: Double?, limit: Double? }
            let account_id: String, name: String, mask: String?, type: String, subtype: String?, balances: B
            func account(_ itemID: String) -> Account {
                Account(id: account_id, itemID: itemID, name: name, mask: mask, type: type, subtype: subtype,
                        current: balances.current, available: balances.available, limit: balances.limit)
            }
        }
        let accounts: [A]
    }

    struct ErrorBody: Decodable {
        let error_code: String
        let error_message: String?, display_message: String?
        var asError: PlaidError {
            PlaidError(code: error_code, message: display_message ?? error_message ?? error_code)
        }
    }

    private func post<R: Decodable>(_ path: String, _ body: [String: Any]) async throws -> R {
        var req = URLRequest(url: URL(string: "https://\(credentials.environment.rawValue).plaid.com\(path)")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(credentials.clientID, forHTTPHeaderField: "PLAID-CLIENT-ID")
        req.setValue(credentials.secret, forHTTPHeaderField: "PLAID-SECRET")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data = try await transport(req)
        if let e = try? JSONDecoder().decode(ErrorBody.self, from: data) { throw e.asError }
        do {
            return try JSONDecoder().decode(R.self, from: data)
        } catch {
            throw PlaidError(code: "BAD_RESPONSE", message: "Plaid sent a response finbro couldn't read (\(path)).")
        }
    }
}
