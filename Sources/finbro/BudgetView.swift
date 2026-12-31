import FinbroCore
import SwiftUI

extension Budget.Period {
    var title: String { rawValue.capitalized }
    var current: String { self == .weekly ? "this week" : self == .biweekly ? "these two weeks" : "this month" }
    var plural: String { self == .weekly ? "weeks" : self == .biweekly ? "two-week periods" : "months" }
}

func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }

/// Icon and words as well as color, so the state never depends on color alone.
struct BudgetHeadline: View {
    @Environment(\.hideAmounts) private var hidden
    let status: BudgetStatus
    var body: some View {
        let amount = hidden ? "$•••" : dollars(abs(status.left))
        Label(status.isOver ? "Over budget by \(amount)" : "Within budget, \(amount) left",
              systemImage: status.isOver ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            .foregroundStyle(status.isOver ? Color.alert : Color.up)
    }
}

struct BudgetTab: View {
    let model: AppModel
    @State private var editing = false
    @State private var showAllUnsorted = false

    var body: some View {
        if let s = BudgetStatus(model.ledger), !editing {
            if s.needsPay {
                Note("finbro hasn't found any paychecks to base your savings target on. Enter your take-home pay to continue.")
                Button("Edit budget") { editing = true }
            } else {
                current(s)
                if !s.unsorted.isEmpty { unsorted(s) }
                categories(s)
                if !s.history.periods.isEmpty { PastPeriods(status: s) }
                counted(s)
            }
        } else {
            BudgetForm(model: model, existing: model.ledger.budget) { editing = false }
        }
    }

    private func current(_ s: BudgetStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(s.budget.period.title) budget · \(shortDate(s.start)) – \(shortDate(s.end))")
                    .font(.caption).foregroundStyle(Color.muted)
                Spacer()
                Button("Edit") { editing = true }.controlSize(.small)
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Money(value: s.spent).font(.title2.weight(.semibold))
                Text("of").foregroundStyle(Color.muted)
                Money(value: s.limit).foregroundStyle(Color.muted)
            }
            .font(.callout)
            BudgetBar(spent: s.spent, limit: s.limit, elapsed: s.elapsed)
            BudgetHeadline(status: s).font(.callout.weight(.medium))
            HStack(spacing: 3) {
                if !s.isOver {
                    Money(value: s.perDay)
                    Text("a day for the")
                }
                Text(s.daysLeft == 1 ? (s.isOver ? "Last day" : "last day") : "\(s.isOver ? "" : "next ")\(s.daysLeft) days\(s.isOver ? " left" : "")")
            }
            .font(.caption).foregroundStyle(Color.muted)
            if let target = s.budget.savePercent, let pay = s.pay, let keep = s.keepable { saving(s, target, pay, keep) }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background((s.isOver ? Color.alert : Color.up).opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }

    private func saving(_ s: BudgetStatus, _ target: Double, _ pay: Double, _ keep: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            HStack(spacing: 4) {
                Text("Save \(percent(target)) of pay").fontWeight(.medium)
                Spacer()
                Money(value: pay * target).fontWeight(.medium)
            }
            .font(.callout)
            HStack(spacing: 3) {
                if s.isOver { Text("Spending so far leaves at most \(percent(keep)).") }
                Money(value: s.received)
                Text("of about")
                Money(value: pay)
                Text("pay received")
            }
            .font(.caption).foregroundStyle(Color.muted)
        }
    }

    private func unsorted(_ s: BudgetStatus) -> some View {
        Section(title: "Needs sorting (\(s.unsorted.count))") {
            Note("finbro can't tell what these were for, so they aren't counted yet.").font(.caption)
            ForEach(showAllUnsorted ? s.unsorted : Array(s.unsorted.prefix(3))) { t in
                HStack {
                    Row(title: t.name, detail: shortDate(t.date), value: t.amount)
                    SortMenu(model: model, txn: t, label: "Sort")
                }
            }
            if s.unsorted.count > 3 {
                Button(showAllUnsorted ? "Show fewer" : "Show all \(s.unsorted.count)") { showAllUnsorted.toggle() }.controlSize(.small)
            }
        }
    }

    @ViewBuilder private func categories(_ s: BudgetStatus) -> some View {
        if s.lines.isEmpty {
            Section(title: "Where it went") {
                Categories(items: amounts(s.purchases))
                Button("Set category limits") { editing = true }.controlSize(.small)
            }
        } else {
            Section(title: "Categories") {
                ForEach(s.lines) { line in CategoryLine(line: line, elapsed: s.elapsed, includes: line.key == nil ? others(s) : nil) }
            }
        }
    }

    private func amounts(_ list: [Movement]) -> [Amount] {
        Dictionary(grouping: list) { $0.category ?? "" }
            .map { Amount(label: Summary.categoryName($0.key), value: $0.value.reduce(0) { $0 + $1.txn.amount }) }
            .filter { $0.value > 0 }.sorted { ($0.value, $1.label) > ($1.value, $0.label) }
    }

    private func others(_ s: BudgetStatus) -> String? {
        let list = amounts(s.purchases.filter { s.budget.limits[$0.category ?? ""] == nil }).prefix(3).map(\.label)
        return list.isEmpty ? nil : list.joined(separator: ", ")
    }

    private func counted(_ s: BudgetStatus) -> some View {
        Section(title: "What counted") {
            if s.purchases.isEmpty { Note("No spending yet \(s.budget.period.current).") }
            ForEach(s.purchases.prefix(40)) { m in
                HStack {
                    Row(title: m.txn.name, detail: [shortDate(m.txn.date), Summary.categoryName(m.category), m.txn.pending ? "Pending" : nil]
                        .compactMap { $0 }.joined(separator: " · "), value: m.txn.amount)
                    SortMenu(model: model, txn: m.txn, label: nil)
                }
            }
            if s.purchases.count > 40 { Note("And \(s.purchases.count - 40) more.") }
        }
    }
}

/// Moves a transaction, or everything from a merchant, to another category.
struct SortMenu: View {
    let model: AppModel
    let txn: Txn
    let label: String?
    var body: some View {
        Menu {
            choices { key in model.editPlan { $0.sortedTxns[txn.id] = key } }
            Divider()
            Menu("Always for “\(txn.name)”") {
                choices { key in model.editPlan { $0.sortedNames[txn.name] = key; $0.sortedTxns[txn.id] = nil } }
            }
            if model.ledger.sortedCategory(txn) != nil {
                Button("Undo Sorting") {
                    model.editPlan { l in
                        // Undo the most specific choice first.
                        if l.sortedTxns.removeValue(forKey: txn.id) == nil { l.sortedNames[txn.name] = nil }
                    }
                }
            }
        } label: {
            if let label { Text(label) } else { Image(systemName: "ellipsis") }
        }
        .menuStyle(.borderlessButton).menuIndicator(label == nil ? .hidden : .visible).fixedSize()
        .font(.caption).accessibilityLabel("Change category for \(txn.name)")
    }

    @ViewBuilder private func choices(_ pick: @escaping (String) -> Void) -> some View {
        ForEach(Category.all, id: \.self) { key in Button(Summary.categoryName(key)) { pick(key) } }
        Divider()
        Button("Not spending (saved, invested or my own account)") { pick(Category.notSpending) }
    }
}

struct CategoryLine: View {
    @Environment(\.hideAmounts) private var hidden
    let line: BudgetStatus.Line
    let elapsed: Double
    let includes: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(line.label)
                Spacer()
                Money(value: line.spent)
                Text("of").foregroundStyle(Color.muted)
                Money(value: line.limit).foregroundStyle(Color.muted)
            }
            .font(.callout)
            BudgetBar(spent: line.spent, limit: line.limit, elapsed: elapsed, height: 6)
            HStack(spacing: 4) {
                if line.isOver {
                    Label("Over by \(hidden ? "$•••" : dollars(-line.left))", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.alert)
                } else {
                    Text(hidden ? "$••• left" : "\(dollars(line.left)) left")
                }
                if let includes { Text("· \(includes)").lineLimit(1) }
            }
            .font(.caption).foregroundStyle(Color.muted)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The tick marks today: spending past it is running ahead of an even pace.
struct BudgetBar: View {
    let spent: Double, limit: Double, elapsed: Double
    var height: CGFloat = 8
    var body: some View {
        let share = limit > 0 ? spent / limit : spent > 0 ? 1 : 0
        let over = spent - limit > 0.005
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.ink.opacity(0.12)).frame(height: height)
                Capsule().fill(over ? Color.alert : Color.up).frame(width: g.size.width * min(max(share, 0), 1), height: height)
                Rectangle().fill(Color.ink).frame(width: 2, height: height + 6)
                    .offset(x: min(g.size.width * elapsed, g.size.width - 2))
            }
            .frame(height: height + 6)
        }
        .frame(height: height + 6)
        .help("The line shows where today falls in the period.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(percent(share)) of limit used, \(percent(elapsed)) of the period gone")
    }
}

struct PastPeriods: View {
    let status: BudgetStatus
    var body: some View {
        let h = status.history
        Section(title: "Earlier periods, against today's limit") {
            if let target = status.budget.savePercent, let kept = h.keptShare {
                Label("Kept \(percent(kept)) of pay over \(h.periods.count) \(status.budget.period.plural). Target \(percent(target)).",
                      systemImage: kept >= target ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(kept >= target ? Color.up : Color.alert)
                if !status.unsorted.isEmpty { Note("This may be too high until everything above is sorted.").font(.caption) }
            }
            ForEach(h.periods.suffix(5).reversed()) { p in
                let over = p.spent - status.limit > 0.005
                HStack(spacing: 6) {
                    Text(status.budget.period == .monthly ? month(p.start) : "From \(shortDate(p.start))")
                    Spacer()
                    Money(value: p.spent)
                    Label(over ? "Over" : "Within", systemImage: over ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(over ? Color.alert : Color.up).frame(width: 66, alignment: .leading)
                }
                .font(.caption)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func month(_ day: String) -> String {
        Day.date(day)?.formatted(.dateTime.month(.wide)) ?? day
    }
}

struct BudgetForm: View {
    let model: AppModel
    let existing: Budget?
    let done: () -> Void
    @State private var bySaving: Bool
    @State private var save: String
    @State private var pay: String
    @State private var amount: String
    @State private var period: Budget.Period
    @State private var anchor: String
    @State private var limits: [String: String]

    init(model: AppModel, existing: Budget?, done: @escaping () -> Void) {
        self.model = model; self.existing = existing; self.done = done
        let period = existing?.period ?? .weekly
        _bySaving = State(initialValue: existing == nil || existing?.savePercent != nil)
        _save = State(initialValue: existing?.savePercent.map { Self.plain($0 * 100) } ?? "")
        _pay = State(initialValue: existing?.pay.map(Self.plain) ?? "")
        _amount = State(initialValue: existing.flatMap { $0.amount > 0 ? Self.plain($0.amount) : nil } ?? "")
        _period = State(initialValue: period)
        _anchor = State(initialValue: Self.currentStart(existing?.anchor, period))
        _limits = State(initialValue: existing?.limits.mapValues(Self.plain) ?? [:])
    }

    var body: some View {
        let history = BudgetHistory(model.ledger, Budget(amount: 0, period: period, anchor: anchor))
        let total = total(history)
        VStack(alignment: .leading, spacing: 12) {
            Text(existing == nil ? "Set a budget" : "Edit budget").font(.headline)
            Picker("How often", selection: $period) {
                ForEach(Budget.Period.allCases, id: \.self) { Text($0.title) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .onChange(of: period) {
                anchor = Self.currentStart(anchor, period)
                limits = [:] // A weekly limit makes no sense as a monthly one.
            }
            if let days = period.days {
                Picker("This period started", selection: $anchor) {
                    ForEach(Self.starts(days), id: \.self) { Text(label($0)).tag($0) }
                }
            } else {
                Text("Starts on the 1st of each month.").font(.caption).foregroundStyle(Color.muted)
            }
            Picker("Budget by", selection: $bySaving) {
                Text("Save a share of pay").tag(true)
                Text("Fixed amount").tag(false)
            }
            if bySaving {
                field("Save (%)", "45", $save)
                field("Take-home pay per period", history.averagePay.map { "\(Self.plain($0.rounded())) (avg.)" } ?? "Amount", $pay)
            } else {
                field("Spend up to", "$", $amount)
            }
            if let total { limitFields(history, total) }
            HStack {
                Button("Save") { submit(total) }.buttonStyle(.borderedProminent).disabled(total == nil || !limitsValid)
                if existing != nil {
                    Button("Cancel", action: done)
                    Spacer()
                    Button("Remove budget") { model.editPlan { $0.budget = nil }; done() }
                }
            }
        }
        .font(.callout).textFieldStyle(.roundedBorder)
    }

    private func field(_ title: String, _ prompt: String, _ text: Binding<String>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title, text: text, prompt: Text(prompt)).labelsHidden().frame(width: 100)
        }
    }

    private func limitFields(_ h: BudgetHistory, _ total: Double) -> some View {
        let usual = h.averageSpending
        let keys = Category.all.filter { usual[$0] != nil || limits[$0] != nil }
        let rest = total - limits.values.compactMap(parseDollars).reduce(0, +)
        return VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack {
                Text("Category limits").font(.subheadline.weight(.semibold))
                Spacer()
                if !usual.isEmpty {
                    Button("Fill in from usual") { limits = h.suggestedLimits(total: total).mapValues(Self.plain) }.controlSize(.small)
                }
            }
            Text(rest < -0.005 ? "\(dollars(-rest)) more than your \(dollars(total)) limit"
                 : "\(dollars(total)) to spend, \(dollars(rest)) left for everything without a limit")
                .font(.caption).foregroundStyle(rest < -0.005 ? Color.alert : Color.muted)
            ForEach(keys, id: \.self) { key in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Summary.categoryName(key))
                        if let u = usual[key] { Text("Usually \(dollars(u))").font(.caption).foregroundStyle(Color.muted) }
                    }
                    Spacer()
                    TextField(Summary.categoryName(key), text: Binding(get: { limits[key] ?? "" }, set: { limits[key] = $0.isEmpty ? nil : $0 }),
                              prompt: Text("No limit")).labelsHidden().frame(width: 100)
                }
            }
        }
    }

    // MARK: Values

    private var share: Double? {
        parseDollars(save.replacingOccurrences(of: "%", with: "")).flatMap { $0 > 0 && $0 < 100 ? $0 / 100 : nil }
    }
    private var limitsValid: Bool { limits.values.allSatisfy { parseDollars($0) != nil } }

    /// Spending limit from what's been typed, or nil while it's incomplete.
    private func total(_ h: BudgetHistory) -> Double? {
        guard bySaving else { return parseDollars(amount).flatMap { $0 > 0 ? $0 : nil } }
        guard let share, let income = pay.isEmpty ? h.averagePay : parseDollars(pay), income > 0 else { return nil }
        return income * (1 - share)
    }

    private func submit(_ total: Double?) {
        guard let total, limitsValid else { return }
        model.editPlan {
            $0.budget = Budget(amount: bySaving ? 0 : total, period: period, anchor: anchor, savePercent: bySaving ? share : nil,
                               pay: bySaving ? parseDollars(pay) : nil, limits: limits.compactMapValues(parseDollars))
        }
        done()
    }

    private static func plain(_ v: Double) -> String {
        abs(v - v.rounded()) < 0.001 ? String(format: "%.0f", v) : String(format: "%.2f", v)
    }

    /// Today and the days before it that the current period could have started on.
    private static func starts(_ days: Int) -> [String] {
        (0..<days).map { Day.string(Day.calendar.date(byAdding: .day, value: -$0, to: Date())!) }
    }

    /// Carries an earlier start day forward to the current period. Defaults to the latest Monday.
    private static func currentStart(_ anchor: String?, _ period: Budget.Period) -> String {
        Budget(amount: 0, period: period.days == nil ? .weekly : period, anchor: anchor ?? "2024-01-01").currentStart()
    }

    private func label(_ day: String) -> String {
        Day.date(day)?.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()) ?? day
    }
}
