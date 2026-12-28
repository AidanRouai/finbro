import AppKit
import FinbroCore
import SwiftUI

@MainActor @Observable
final class AppModel {
    private(set) var ledger: Ledger
    private(set) var summary: Summary
    private(set) var vault = Vault()
    private(set) var isRefreshing = false
    private(set) var isLinking = false
    var message: String?
    var hideAmounts = UserDefaults.standard.bool(forKey: "hideAmounts") {
        didSet { UserDefaults.standard.set(hideAmounts, forKey: "hideAmounts") }
    }

    private(set) var isDemo: Bool
    @ObservationIgnored private let file = LedgerFile()
    @ObservationIgnored private var vaultLoaded = false
    @ObservationIgnored private var linkTask: Task<Void, Never>?
    @ObservationIgnored private var lastAttempt = Date.distantPast
    @ObservationIgnored var openSettings: () -> Void = {}

    init(demo: Bool) {
        isDemo = demo
        let l = demo ? Ledger.demo() : file.load()
        ledger = l
        summary = Summary(l)
        if !demo { loadVault() }
    }

    var isConfigured: Bool { vault.credentials != nil }
    var lastSync: Date? { ledger.items.compactMap(\.lastSync).min() }
    private var client: PlaidClient? { vault.credentials.map { PlaidClient($0) } }

    // MARK: Setup

    private func loadVault() {
        do {
            vault = try Vault.load()
            vaultLoaded = true
            // If the data file was lost, rebuild connections from their saved tokens.
            for id in vault.tokens.keys where !ledger.items.contains(where: { $0.id == id }) {
                ledger.items.append(Item(id: id, institution: "Reconnecting…"))
            }
        } catch {
            message = error.localizedDescription
        }
    }

    /// Saves to the Keychain first, so memory never holds something that wasn't stored.
    private func updateVault(_ change: (inout Vault) -> Void) throws {
        if !vaultLoaded { loadVault() }
        guard vaultLoaded else {
            throw PlaidError(code: "KEYCHAIN", message: "finbro needs Keychain access to store your Plaid keys.")
        }
        var next = vault
        change(&next)
        try next.save()
        vault = next
    }

    func saveCredentials(_ c: Credentials) -> Bool {
        do {
            try updateVault { $0.credentials = c }
            if isDemo { showDemo(false) }
            message = nil
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    func showDemo(_ on: Bool) {
        isDemo = on
        ledger = on ? .demo() : file.load()
        summary = Summary(ledger)
        if !on, !vaultLoaded { loadVault() }
    }

    private func commit(_ l: Ledger) {
        guard !isDemo else { return }
        ledger = l
        summary = Summary(l)
        do { try file.save(l) } catch { message = "Couldn't save your data: \(error.localizedDescription)" }
    }

    /// Goals and their settings. Sample-data edits work but aren't saved.
    func editPlan(_ change: (inout Ledger) -> Void) {
        var l = ledger
        change(&l)
        if isDemo { ledger = l } else { commit(l) }
    }

    // MARK: Refreshing

    /// Called often; does real work at most hourly. Also rolls the summary over at midnight.
    func tick() {
        summary = Summary(ledger)
        if Date().timeIntervalSince(lastAttempt) > 3600 { Task { await refresh() } }
    }

    func refresh() async {
        guard !isDemo, !isRefreshing, let client, !ledger.items.isEmpty else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        lastAttempt = Date()
        message = nil
        var allFresh = true
        for id in ledger.items.map(\.id) { if !(await sync(id, client)).ok { allFresh = false } }
        if allFresh, !isDemo {
            var l = ledger
            l.recordSnapshot(on: Day.string(Date()))
            commit(l)
        }
    }

    private func sync(_ id: String, _ client: PlaidClient) async -> (ok: Bool, stillLoading: Bool) {
        guard let token = vault.tokens[id], let cursorItem = ledger.items.first(where: { $0.id == id }) else { return (false, false) }
        do {
            let u = try await client.sync(itemID: id, token: token, cursor: cursorItem.cursor)
            guard !isDemo else { return (false, false) }
            var l = ledger
            l.apply(u, to: id)
            commit(l)
            return (u.partialError == nil, u.stillLoading)
        } catch {
            guard !isDemo else { return (false, false) }
            var l = ledger
            if let e = error as? PlaidError, let i = l.items.firstIndex(where: { $0.id == id }) {
                l.items[i].errorCode = e.code
                l.items[i].errorMessage = e.message
                commit(l)
            } else {
                message = "Couldn't reach Plaid. Showing your last saved data."
            }
            return (false, false)
        }
    }

    // MARK: Connections

    func link(_ kind: LinkKind) {
        beginLink { client, user in try await client.startLink(kind, userID: user) }
    }

    func reconnect(_ item: Item) {
        guard let token = vault.tokens[item.id] else { return }
        beginLink(reconnecting: item.id) { client, user in try await client.startReconnect(token: token, userID: user) }
    }

    func cancelLink() { linkTask?.cancel() }

    private func beginLink(reconnecting: String? = nil,
                           _ start: @escaping (PlaidClient, String) async throws -> LinkSession) {
        guard !isLinking else { return }
        guard let client, !isDemo else { openSettings(); return }
        isLinking = true
        message = "Finish signing in using your browser."
        // The ID must be on disk before it's used, so every connection shares it.
        commit(ledger)
        let user = ledger.userID
        linkTask = Task {
            defer { isLinking = false }
            do {
                let session = try await start(client, user)
                NSWorkspace.shared.open(session.url)
                let publicTokens = try await waitForSignIn(client, session)
                if let reconnecting {
                    message = nil
                    _ = await sync(reconnecting, client)
                } else if publicTokens.isEmpty {
                    message = "Sign-in ended without connecting an account."
                } else {
                    for t in publicTokens { try await add(t, client) }
                }
            } catch is CancellationError {
                message = nil
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func waitForSignIn(_ client: PlaidClient, _ session: LinkSession) async throws -> [String] {
        let deadline = Date().addingTimeInterval(1800)
        var finishedPolls = 0
        while Date() < deadline {
            try await Task.sleep(for: .seconds(3))
            let status: LinkSession.Status
            do { status = try await client.linkStatus(session.token) }
            catch let e as PlaidError { throw e }
            catch { try Task.checkCancellation(); continue } // Brief network drop.
            switch status {
            case .linked(let tokens): return tokens
            case .finished:
                finishedPolls += 1 // The result can trail the finish time slightly.
                if finishedPolls >= 3 { return [] }
            case .waiting: break
            }
        }
        throw PlaidError(code: "TIMEOUT", message: "The sign-in page expired. Try again.")
    }

    private func add(_ publicToken: String, _ client: PlaidClient) async throws {
        let (id, token) = try await client.exchange(publicToken)
        do {
            try updateVault { $0.tokens[id] = token }
        } catch {
            try? await client.removeItem(token) // Don't leave access open that we can't manage.
            throw error
        }
        var l = ledger
        if !l.items.contains(where: { $0.id == id }) { l.items.append(Item(id: id, institution: "New connection")) }
        commit(l)
        message = "Connected. Loading your accounts…"
        var result = await sync(id, client)
        for old in ledger.duplicates(of: id) { await disconnect(old) }
        // Plaid gathers history in the background after a new connection.
        for wait in [10, 20, 40, 60] where result.stillLoading {
            try await Task.sleep(for: .seconds(wait))
            result = await sync(id, client)
        }
        message = nil
    }

    func disconnect(_ id: String) async {
        guard !isDemo, let client else { return }
        if let token = vault.tokens[id] {
            do { try await client.removeItem(token) }
            catch let e as PlaidError where ["ITEM_NOT_FOUND", "INVALID_ACCESS_TOKEN"].contains(e.code) {}
            catch {
                message = "Couldn't disconnect: \(error.localizedDescription)"
                return
            }
            do { try updateVault { $0.tokens[id] = nil } } catch { message = error.localizedDescription }
        }
        var l = ledger
        l.remove(itemID: id)
        commit(l)
    }
}
