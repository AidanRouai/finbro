import FinbroCore
import SwiftUI

struct Invest: View {
    let model: AppModel
    var body: some View {
        let l = model.ledger
        let accounts = l.accounts.filter { $0.group == .investment }.sorted { !$0.isRetirement && $1.isRetirement }
        if accounts.isEmpty {
            Note("No brokerage or IRA connected yet. Add one in Settings.")
        } else {
            let week = l.weekChange(accountIDs: Set(accounts.map(\.id)))
            WeekSummary(total: model.summary.investments, change: week)
            ForEach(accounts) { a in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(a.name).lineLimit(1)
                        Spacer()
                        if let c = l.weekChange(accountIDs: [a.id]) { ChangeText(percent: c.percent) }
                        Money(value: a.balance)
                    }
                    .font(.subheadline.weight(.semibold))
                    let list = l.holdings.filter { $0.accountID == a.id }
                    if list.isEmpty { Note("No holdings reported for this account.") }
                    ForEach(list) { HoldingRow(holding: $0, week: l.weekChange(of: $0)) }
                }
            }
        }
    }
}

func trendColor(_ v: Double) -> Color { abs(v) < 0.0005 ? .muted : v > 0 ? .up : .alert }

/// The arrow repeats what the color says, for anyone who can't tell red from green.
struct ChangeText: View {
    let percent: Double
    var body: some View {
        let flat = abs(percent) < 0.0005
        let size = abs(percent).formatted(.percent.precision(.fractionLength(1)))
        Text(flat ? "0.0%" : "\(percent > 0 ? "▲" : "▼") \(size)")
            .monospacedDigit().foregroundStyle(trendColor(percent))
            .accessibilityLabel(flat ? "no change" : "\(percent > 0 ? "up" : "down") \(size)")
    }
}

struct WeekSummary: View {
    let total: Double
    let change: Change?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("All investments").font(.caption).foregroundStyle(Color.muted)
            Money(value: total).font(.title2.weight(.semibold))
            if let change {
                HStack(spacing: 6) {
                    ChangeText(percent: change.percent)
                    Money(value: change.amount, signed: true).foregroundStyle(trendColor(change.percent))
                    Text(isWeek(change) ? "this week" : "since \(shortDate(change.since))").foregroundStyle(Color.muted)
                }
                .font(.callout.weight(.medium))
            } else {
                Text("Weekly change starts once finbro has prices from an earlier day.")
                    .font(.caption).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background((change.map { trendColor($0.percent) } ?? .muted).opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private func isWeek(_ c: Change) -> Bool {
        Day.calendar.date(byAdding: .day, value: -7, to: Date()).map(Day.string) == c.since
    }
}

struct HoldingRow: View {
    let holding: Holding
    let week: Change?
    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5).fill(week.map { trendColor($0.percent) } ?? Color.muted.opacity(0.35)).frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text(holding.ticker ?? holding.name).lineLimit(1)
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(Color.muted).lineLimit(1) }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Money(value: holding.value, cents: true)
                if let week { ChangeText(percent: week.percent).font(.caption) }
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        if holding.isCash { return holding.name == "Cash" ? "" : "Cash" }
        var parts = holding.ticker == nil ? [] : [holding.name]
        if let cost = holding.costBasis, cost > 0 {
            let gain = (holding.value - cost) / cost
            parts.insert("\(gain >= 0 ? "Up" : "Down") \(abs(gain).formatted(.percent.precision(.fractionLength(1)))) overall", at: 0)
        }
        return parts.joined(separator: " · ")
    }
}
