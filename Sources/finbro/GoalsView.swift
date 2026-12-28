import FinbroCore
import SwiftUI

struct Goals: View {
    @Environment(\.hideAmounts) private var hidden
    let model: AppModel
    @State private var name = ""
    @State private var cost = ""
    @State private var editing: String?
    @State private var adjusting = false
    @State private var reserve = ""
    @State private var monthly = ""

    var body: some View {
        let plan = Plan(model.ledger)
        HStack(spacing: 8) {
            Tile("Available now", plan.available)
            if let m = plan.monthly {
                Tile(model.ledger.monthlySaving == nil ? "Saving a month (est.)" : "Saving a month", m)
            }
        }
        VStack(alignment: .leading, spacing: 6) {
            Text(explanation(plan)).font(.caption).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            if adjusting { adjustForm(plan) } else {
                Button("Adjust") {
                    reserve = plain(model.ledger.reserve)
                    monthly = model.ledger.monthlySaving.map(plain) ?? ""
                    adjusting = true
                }
                .controlSize(.small)
            }
        }
        goalForm
        ForEach(plan.forecasts) { f in
            GoalRow(forecast: f, menu: menu(f.goal))
        }
        if plan.forecasts.count > 1 { Text("Goals are paid for from top to bottom.").font(.caption).foregroundStyle(Color.muted) }
    }

    private func explanation(_ p: Plan) -> String {
        let r = model.ledger.reserve
        let reserve = r > 0 ? ", keeping \(hidden ? "$•••" : dollars(r)) in reserve" : ""
        let pace = p.monthly == nil ? " Enter how much you save a month to get dates." : ""
        return "Cash minus what you owe on cards\(reserve). Investments aren't included.\(pace)"
    }

    // MARK: Goal form

    private var goalForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(editing == nil ? "What do you want to afford?" : "Edit goal").font(.subheadline.weight(.semibold))
            HStack {
                TextField("Name", text: $name)
                TextField("Cost", text: $cost).frame(width: 80)
                Button(editing == nil ? "Add" : "Save", action: saveGoal).disabled(!canSave)
            }
            .onSubmit(saveGoal)
            if editing != nil { Button("Cancel", action: clear).controlSize(.small) }
        }
        .textFieldStyle(.roundedBorder)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { !trimmed.isEmpty && (parseDollars(cost) ?? 0) > 0 }

    private func saveGoal() {
        guard canSave, let amount = parseDollars(cost) else { return }
        model.editPlan { l in
            if let i = l.goals.firstIndex(where: { $0.id == editing }) {
                l.goals[i].name = trimmed
                l.goals[i].cost = amount
            } else {
                l.goals.append(Goal(name: trimmed, cost: amount))
            }
        }
        clear()
    }

    private func clear() { name = ""; cost = ""; editing = nil }

    private func menu(_ g: Goal) -> some View {
        let goals = model.ledger.goals
        return Menu {
            Button("Edit") { name = g.name; cost = plain(g.cost); editing = g.id }
            Button("Move Up") { move(g, -1) }.disabled(goals.first?.id == g.id)
            Button("Move Down") { move(g, 1) }.disabled(goals.last?.id == g.id)
            Divider()
            Button("Remove") {
                model.editPlan { $0.goals.removeAll { $0.id == g.id } }
                if editing == g.id { clear() }
            }
        } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Options for \(g.name)")
    }

    private func move(_ g: Goal, _ by: Int) {
        model.editPlan { l in
            guard let i = l.goals.firstIndex(where: { $0.id == g.id }), l.goals.indices.contains(i + by) else { return }
            l.goals.swapAt(i, i + by)
        }
    }

    // MARK: Adjusting

    private func adjustForm(_ p: Plan) -> some View {
        let valid = (reserve.isEmpty || parseDollars(reserve) != nil) && (monthly.isEmpty || parseDollars(monthly) != nil)
        return VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Keep in reserve") { TextField("0", text: $reserve).frame(width: 100) }
            LabeledContent("Save each month") {
                TextField(p.estimate.map { "\(plain($0)) (est.)" } ?? "Amount", text: $monthly).frame(width: 100)
            }
            HStack {
                Button("Save") {
                    model.editPlan { $0.reserve = parseDollars(reserve) ?? 0; $0.monthlySaving = parseDollars(monthly) }
                    adjusting = false
                }
                .disabled(!valid)
                Button("Cancel") { adjusting = false }
            }
            .controlSize(.small)
        }
        .font(.callout).textFieldStyle(.roundedBorder)
    }

    private func plain(_ v: Double) -> String {
        v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.2f", v)
    }
}

struct GoalRow<M: View>: View {
    @Environment(\.hideAmounts) private var hidden
    let forecast: Forecast
    let menu: M
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(forecast.goal.name).font(.callout.weight(.medium)).lineLimit(1)
                Spacer()
                Money(value: forecast.goal.cost).font(.callout)
                menu
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.raised)
                    Capsule().fill(Color.mark).frame(width: g.size.width * forecast.progress)
                }
            }
            .frame(height: 6)
            .accessibilityLabel("\(Int(forecast.progress * 100)) percent covered")
            HStack {
                switch forecast.when {
                case .now:
                    Label("You can afford this now", systemImage: "checkmark.circle.fill").foregroundStyle(Color.up)
                case .on(let d):
                    Text("Around \(d.formatted(.dateTime.month(.wide).year()))").foregroundStyle(Color.ink)
                    Text(wait(d)).foregroundStyle(Color.muted)
                case .notAtThisPace:
                    Text("No date at your current saving pace").foregroundStyle(Color.muted)
                }
                Spacer()
                if forecast.when != .now { Text("\(Int(forecast.progress * 100))% covered").foregroundStyle(Color.muted) }
            }
            .font(.caption)
        }
    }

    private func wait(_ d: Date) -> String {
        let days = Day.calendar.dateComponents([.day], from: Date(), to: d).day ?? 0
        let months = Int((Double(days) / 30.44).rounded())
        if months < 1 { return "within a month" }
        if months < 24 { return "about \(months) month\(months == 1 ? "" : "s")" }
        return "about \(Int((Double(months) / 12).rounded())) years"
    }
}
