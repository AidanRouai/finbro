import FinbroCore
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel
    let setOnTop: (Bool) -> Void
    @AppStorage("onTop") private var onTop = false
    @State private var clientID = ""
    @State private var secret = ""
    @State private var environment = Credentials.Environment.production
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var removing: Item?

    var body: some View {
        Form {
            SwiftUI.Section("Connections") {
                if model.isDemo {
                    Text("You're viewing sample data.").foregroundStyle(.secondary)
                    Button("Leave sample data") { model.showDemo(false) }
                } else {
                    ForEach(model.ledger.items) { item in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(item.institution)
                                if let e = item.errorMessage {
                                    Text(e).font(.caption).foregroundStyle(Color.alert)
                                }
                            }
                            Spacer()
                            if item.needsReconnect { Button("Reconnect") { model.reconnect(item) }.disabled(model.isLinking) }
                            Button("Disconnect") { removing = item }
                        }
                    }
                    if model.isConfigured {
                        LinkButtons(model: model)
                        Text("For Chase, choose “Add bank or card” and select every account, including your brokerage. For a Schwab IRA, choose “Add brokerage or IRA”.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("Add your Plaid keys below first.").foregroundStyle(.secondary)
                    }
                    if let m = model.message { Text(m).font(.caption) }
                }
            }
            SwiftUI.Section("Plaid keys") {
                TextField("Client ID", text: $clientID)
                SecureField("Secret", text: $secret, prompt: Text(model.isConfigured ? "Saved in Keychain" : ""))
                Picker("Environment", selection: $environment) {
                    Text("Production (real accounts)").tag(Credentials.Environment.production)
                    Text("Sandbox (test banks)").tag(Credentials.Environment.sandbox)
                }
                .disabled(!model.vault.tokens.isEmpty)
                if !model.vault.tokens.isEmpty {
                    Text("Disconnect everything to change environment.").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Save keys") {
                        let c = Credentials(clientID: clientID.trimmingCharacters(in: .whitespacesAndNewlines),
                                            secret: secret.trimmingCharacters(in: .whitespacesAndNewlines), environment: environment)
                        if model.saveCredentials(c) { secret = "" }
                    }
                    .disabled(clientID.isEmpty || secret.isEmpty)
                    Link("Get keys from Plaid", destination: URL(string: "https://dashboard.plaid.com/developers/keys")!)
                }
            }
            SwiftUI.Section("Widget") {
                Toggle("Keep above other windows", isOn: $onTop).onChange(of: onTop) { setOnTop(onTop) }
                Toggle("Open at login", isOn: $openAtLogin).onChange(of: openAtLogin) { _, on in
                    guard on != (SMAppService.mainApp.status == .enabled) else { return }
                    do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
                    catch {
                        model.message = "Couldn't change the login setting: \(error.localizedDescription)"
                        openAtLogin = SMAppService.mainApp.status == .enabled
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 540)
        .onAppear {
            clientID = model.vault.credentials?.clientID ?? ""
            environment = model.vault.credentials?.environment ?? .production
        }
        .confirmationDialog("Disconnect \(removing?.institution ?? "")?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { item in
            Button("Disconnect", role: .destructive) { Task { await model.disconnect(item.id) } }
        } message: { _ in
            Text("This deletes its accounts and transactions from finbro. On Plaid's Trial plan, it doesn't free up one of your 10 connections.")
        }
    }
}
