import FinbroCore
import SwiftUI

enum Tab: String, CaseIterable { case overview = "Overview", cards = "Cards", accounts = "Accounts", invest = "Invest", budget = "Budget", goals = "Goals" }

let widgetSize = CGSize(width: 380, height: 500)

struct WidgetView: View {
    let model: AppModel
    @State var tab = Tab.overview

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if model.ledger.accounts.isEmpty && model.ledger.items.isEmpty {
                Welcome(model: model)
            } else {
                Picker("View", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented).controlSize(.small).labelsHidden()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch tab {
                        case .overview: Overview(model: model)
                        case .cards: Cards(model: model)
                        case .accounts: Accounts(model: model)
                        case .invest: Invest(model: model)
                        case .budget: BudgetTab(model: model)
                        case .goals: Goals(model: model)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.never)
            }
            footer
        }
        .padding(16)
        .frame(width: widgetSize.width, height: widgetSize.height)
        .foregroundStyle(Color.ink)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.ink.opacity(0.12)))
        .environment(\.hideAmounts, model.hideAmounts)
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.isDemo ? "Net worth (sample data)" : "Net worth").font(.caption).foregroundStyle(Color.muted)
                Money(value: model.summary.netWorth).font(.system(size: 30, weight: .semibold))
            }
            Spacer()
            IconButton(model.hideAmounts ? "eye.slash" : "eye", model.hideAmounts ? "Show amounts" : "Hide amounts") {
                model.hideAmounts.toggle()
            }
            IconButton("gearshape", "Settings") { model.openSettings() }
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Group {
                if let m = model.message {
                    Text(m).lineLimit(2)
                } else if model.isDemo {
                    Text("These numbers are made up.")
                } else if let d = model.lastSync {
                    Text("Updated \(d.formatted(.relative(presentation: .named)))")
                }
            }
            .font(.caption).foregroundStyle(Color.muted)
            Spacer()
            if model.isLinking { Button("Cancel") { model.cancelLink() }.controlSize(.small) }
            if model.isRefreshing {
                ProgressView().controlSize(.small)
            } else if !model.isDemo, !model.ledger.items.isEmpty {
                IconButton("arrow.clockwise", "Refresh") { Task { await model.refresh() } }
            }
        }
        .frame(minHeight: 20)
    }
}

struct IconButton: View {
    let symbol: String, label: String, action: () -> Void
    init(_ symbol: String, _ label: String, action: @escaping () -> Void) {
        self.symbol = symbol; self.label = label; self.action = action
    }
    var body: some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 24, height: 24).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(Color.muted).help(label).accessibilityLabel(label)
    }
}

struct Welcome: View {
    let model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Spacer()
            if model.isConfigured {
                Text("Connect your accounts").font(.headline)
                Text("You'll sign in on Plaid's page in your browser. finbro never sees your bank password.")
                    .foregroundStyle(Color.muted)
                LinkButtons(model: model)
            } else {
                Text("Set up finbro").font(.headline)
                Text("Add your free Plaid keys, then connect your cards, bank and investment accounts.")
                    .foregroundStyle(Color.muted)
                Button("Add Plaid keys") { model.openSettings() }.buttonStyle(.borderedProminent)
                Button("Preview with sample data") { model.showDemo(true) }
            }
            Spacer()
        }
        .font(.callout).fixedSize(horizontal: false, vertical: false)
    }
}

struct LinkButtons: View {
    let model: AppModel
    var body: some View {
        HStack {
            Button("Add bank or card") { model.link(.bank) }
            Button("Add brokerage or IRA") { model.link(.brokerage) }
        }
        .disabled(model.isLinking)
    }
}

struct Section<Content: View>: View {
    let title: String
    var total: Double?
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                if let total { Money(value: total).font(.subheadline.weight(.semibold)) }
            }
            content
        }
    }
}

struct Row: View {
    let title: String
    var detail: String?
    let value: Double
    var cents = true
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1)
                if let detail { Text(detail).font(.caption).foregroundStyle(Color.muted).lineLimit(1) }
            }
            Spacer()
            Money(value: value, cents: cents)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.callout).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Tabs

struct Overview: View {
    let model: AppModel
    var body: some View {
        let s = model.summary
        ForEach(model.ledger.items.filter(\.needsReconnect)) { item in
            HStack {
                Label("\(item.institution) needs you to sign in again", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(Color.alert)
                Spacer()
                Button("Reconnect") { model.reconnect(item) }.controlSize(.small).disabled(model.isLinking)
            }
        }
        if s.history.count >= 2 { Trend(points: s.history) }
        HStack(spacing: 8) {
            Tile("Cash", s.cash)
            Tile("Cards owed", s.cardDebt)
            Tile("Investments", s.investments)
        }
        if let b = BudgetStatus(model.ledger), !b.needsPay {
            HStack {
                BudgetHeadline(status: b)
                Text(b.budget.period.current).foregroundStyle(Color.muted)
            }
            .font(.callout)
        }
        Bills(model: model)
        Spending(summary: s)
        Categories(items: s.categories)
    }
}

struct Bills: View {
    let model: AppModel
    @State private var showAll = false
    var body: some View {
        let bills = model.ledger.bills()
        let hidden = model.ledger.hiddenBills
        if !bills.isEmpty || !hidden.isEmpty {
            Section(title: "Monthly bills", total: bills.reduce(0) { $0 + $1.amount }) {
                ForEach(showAll ? bills : Array(bills.prefix(4))) { b in
                    HStack {
                        Row(title: b.name, detail: due(b), value: b.amount)
                        Menu {
                            Button("Not a Bill") { model.editPlan { $0.hiddenBills.insert(b.id) } }
                        } label: { Image(systemName: "ellipsis") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .accessibilityLabel("Options for \(b.name)")
                    }
                }
                HStack {
                    if bills.count > 4 { Button(showAll ? "Show fewer" : "Show all \(bills.count)") { showAll.toggle() } }
                    if !hidden.isEmpty, showAll || bills.count <= 4 {
                        Button("Restore \(hidden.count) hidden") { model.editPlan { $0.hiddenBills = [] } }
                    }
                }
                .controlSize(.small)
            }
        }
    }

    private func due(_ b: Bill) -> String {
        b.nextDate < Day.string(Date()) ? "Expected \(shortDate(b.nextDate)), not seen yet" : "Next around \(shortDate(b.nextDate))"
    }
}

struct Tile: View {
    let label: String, value: Double
    init(_ label: String, _ value: Double) { self.label = label; self.value = value }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(Color.muted)
            Money(value: value).font(.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.raised, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}

struct Spending: View {
    @Environment(\.hideAmounts) private var hidden
    let summary: Summary
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Card spending this month").font(.caption).foregroundStyle(Color.muted)
            Money(value: summary.spent).font(.title2.weight(.semibold))
            if let last = summary.spentLastMonthToDate, !hidden {
                let d = summary.spent - last
                Text(abs(d) < 1 ? "Same as this point last month"
                     : "\(dollars(abs(d))) \(d > 0 ? "more" : "less") than this point last month")
                    .font(.caption).foregroundStyle(Color.muted)
            }
        }
    }
}

struct Categories: View {
    let items: [Amount]
    var body: some View {
        let top = items.count > 5
            ? Array(items.prefix(4)) + [Amount(label: "Everything else", value: items.dropFirst(4).reduce(0) { $0 + $1.value })]
            : items
        let most = top.map(\.value).max() ?? 1
        VStack(spacing: 8) {
            ForEach(top) { c in
                VStack(spacing: 3) {
                    HStack { Text(c.label); Spacer(); Money(value: c.value) }.font(.caption)
                    GeometryReader { g in
                        UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4).fill(Color.mark)
                            .frame(width: max(2, g.size.width * c.value / most))
                    }
                    .frame(height: 6)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

struct Trend: View {
    @Environment(\.hideAmounts) private var hidden
    let points: [Snapshot]
    @State private var hover: Int?

    var body: some View {
        let first = points[0], shown = points[hover ?? points.count - 1]
        let change = shown.netWorth - first.netWorth
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                if hover != nil {
                    Text(shortDate(shown.date)).foregroundStyle(Color.muted)
                    Money(value: shown.netWorth)
                } else {
                    Money(value: change, signed: true)
                        .foregroundStyle(hidden ? Color.muted : change >= 0 ? Color.up : Color.alert)
                    Text("since \(shortDate(first.date))").foregroundStyle(Color.muted)
                }
            }
            .font(.caption)
            GeometryReader { g in
                let xy = layout(g.size)
                Path { $0.addLines(xy) }
                    .stroke(Color.mark, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                let p = xy[hover ?? xy.count - 1]
                if hover != nil {
                    Path { $0.move(to: CGPoint(x: p.x, y: 0)); $0.addLine(to: CGPoint(x: p.x, y: g.size.height)) }
                        .stroke(Color.muted.opacity(0.5), lineWidth: 1)
                }
                Circle().fill(Color.mark).stroke(Color.surface, lineWidth: 2).frame(width: 10, height: 10).position(p)
                Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                    if case .active(let at) = phase {
                        hover = xy.indices.min { abs(xy[$0].x - at.x) < abs(xy[$1].x - at.x) }
                    } else { hover = nil }
                }
            }
            .frame(height: 54)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hidden ? "Net worth trend" : "Net worth changed \(dollars(change)) since \(shortDate(first.date))")
    }

    private func layout(_ size: CGSize) -> [CGPoint] {
        let days = points.map { (Day.date($0.date) ?? .distantPast).timeIntervalSinceReferenceDate }
        let values = points.map(\.netWorth)
        let low = values.min()!, span = max(values.max()! - low, 1), range = max(days.last! - days[0], 1)
        return zip(days, values).map { d, v in
            CGPoint(x: 5 + (size.width - 10) * (d - days[0]) / range,
                    y: 5 + (size.height - 10) * (1 - (v - low) / span))
        }
    }
}

struct Cards: View {
    let model: AppModel
    var body: some View {
        let l = model.ledger, s = model.summary
        let cards = l.accounts.filter { $0.group == .card }
        if cards.isEmpty {
            Note("No credit cards connected yet. Add one in Settings.")
        } else {
            Section(title: "Balances", total: s.cardDebt) {
                ForEach(cards) { c in
                    Row(title: c.name, detail: detail(c), value: c.balance)
                }
            }
            if s.months.count > 1 { Months(items: s.months) }
            Section(title: "Recent purchases") {
                let ids = Set(cards.map(\.id))
                ForEach(l.transactions.filter { ids.contains($0.accountID) }.prefix(25)) { t in
                    Row(title: t.name, detail: [shortDate(t.date), t.pending ? "Pending" : Summary.categoryName(l.sortedCategory(t) ?? t.category)]
                        .joined(separator: " · "), value: t.amount)
                }
            }
        }
    }

    private func detail(_ c: Account) -> String {
        var parts = [c.mask.map { "••\($0)" }].compactMap { $0 }
        if let b = model.ledger.bills.first(where: { $0.accountID == c.id }) {
            if b.isOverdue { parts.append("Payment overdue") }
            else if let d = b.dueDate, d >= Day.string(Date()) { parts.append("Due \(shortDate(d))") }
        }
        if let limit = c.limit, limit > 0 { parts.append("\(Int((c.balance / limit * 100).rounded()))% of limit") }
        return parts.joined(separator: " · ")
    }
}

struct Months: View {
    @Environment(\.hideAmounts) private var hidden
    let items: [Amount]
    @State private var hover: String?
    var body: some View {
        let most = max(items.map(\.value).max() ?? 1, 1)
        Section(title: "Spending by month") {
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(items) { m in
                    VStack(spacing: 4) {
                        Text(hidden ? "•••" : dollars(m.value)).font(.caption2).monospacedDigit()
                            .foregroundStyle(hover == m.label ? Color.ink : Color.muted).lineLimit(1).minimumScaleFactor(0.7)
                        UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4)
                            .fill(Color.mark.opacity(hover == nil || hover == m.label ? 1 : 0.5))
                            .frame(maxWidth: 24).frame(height: max(2, 60 * max(m.value, 0) / most))
                        Text(m.label).font(.caption2).foregroundStyle(Color.muted)
                    }
                    .frame(maxWidth: .infinity).contentShape(Rectangle())
                    .onHover { hover = $0 ? m.label : nil }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

struct Accounts: View {
    let model: AppModel
    var body: some View {
        ForEach(Account.Group.allCases, id: \.self) { g in
            let list = model.ledger.accounts.filter { $0.group == g }
            if !list.isEmpty {
                Section(title: g.rawValue, total: list.reduce(0) { $0 + $1.balance }) {
                    ForEach(list) { a in
                        let bank = model.ledger.items.first { $0.id == a.itemID }?.institution
                        Row(title: a.name, detail: [bank, a.mask.map { "••\($0)" }].compactMap { $0 }.joined(separator: " "), value: a.balance)
                    }
                }
            }
        }
        if model.ledger.accounts.isEmpty { Note("Your accounts will appear here once they've loaded.") }
    }
}
