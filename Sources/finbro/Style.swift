import FinbroCore
import SwiftUI

extension Color {
    init(light: Int, dark: Int) {
        self.init(nsColor: NSColor(name: nil) { a in
            let v = a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255,
                           blue: CGFloat(v & 255) / 255, alpha: 1)
        })
    }
    static let surface = Color(light: 0xFFFFFF, dark: 0x191919)
    static let raised = Color(light: 0xF3F3F3, dark: 0x262626)
    static let ink = Color(light: 0x191919, dark: 0xEFEFEF)
    static let muted = Color(light: 0x666666, dark: 0x9C9C9C)
    static let mark = Color(light: 0x257DE0, dark: 0x338CED)
    static let up = Color(light: 0x006C10, dark: 0x53C556)
    static let alert = Color(light: 0xB3261E, dark: 0xFF8A80)
}

private struct HideAmounts: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var hideAmounts: Bool {
        get { self[HideAmounts.self] }
        set { self[HideAmounts.self] = newValue }
    }
}

func dollars(_ v: Double, cents: Bool = false) -> String {
    v.formatted(.currency(code: "USD").precision(.fractionLength(cents ? 2 : 0)).locale(Locale(identifier: "en_US")))
}

struct Money: View {
    @Environment(\.hideAmounts) private var hidden
    let value: Double
    var cents = false
    var signed = false
    var body: some View {
        Text(hidden ? "$•••" : (signed && value > 0 ? "+" : "") + dollars(value, cents: cents)).monospacedDigit()
    }
}

func shortDate(_ day: String) -> String {
    Day.date(day)?.formatted(.dateTime.month(.abbreviated).day()) ?? day
}
