import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
}

/// The whole palette. Dark: near-black, off-white, coral for what is active.
/// Light: a cool off-white and ink.
struct Theme {
    let dark: Bool
    var bg: Color { dark ? Color(hex: 0x0B0B0B) : Color(hex: 0xF7F9FA) }
    var panel: Color { dark ? Color(hex: 0x1C1C1C) : Color(hex: 0xFFFFFF) }
    var line: Color { dark ? Color(hex: 0x2A2A2A) : Color(hex: 0xD1D4D7) }
    var text: Color { dark ? Color(hex: 0xEDEAE3) : Color(hex: 0x1A1A1A) }
    var muted: Color { dark ? Color(hex: 0x8A877F) : Color(hex: 0x5F6368) }
    /// Other tasks while one is open: almost the background.
    var faded: Color { dark ? Color(hex: 0x2A2926) : Color(hex: 0xDDE1E4) }
    /// Small caps section labels and the subtask connector: between muted and faint.
    var hint: Color { dark ? Color(hex: 0x5E5B55) : Color(hex: 0x9AA0A6) }
    var faint: Color { dark ? Color(hex: 0x3A3A3A) : Color(hex: 0xC9CED6) }
    var accent: Color { Color(hex: 0xFF5A3C) }

    /// Area colours picked in the app (AreaColors.swift), read when the theme is made.
    var areaColors: [String: AreaColor] = AreaColor.picked

    /// Highlighter colour behind an area name. Never used for anything else.
    func mark(_ area: String) -> Color {
        AreaColor.of(area, in: areaColors)?.mark(dark: dark) ?? Color(hex: dark ? 0x2A2A2A : 0xE6E9EC)
    }

    /// Readable text colour for an area label (small coloured text above a task, progress fill).
    func tint(_ area: String) -> Color {
        AreaColor.of(area, in: areaColors)?.tint(dark: dark) ?? Color(hex: dark ? 0xB5B2AA : 0x555555)
    }
    /// The opened task card, lifted above the list.
    var raised: Color { dark ? Color(hex: 0x161616) : Color(hex: 0xFFFFFF) }
    /// Card background, a step off the window background.
    var card: Color { dark ? Color(hex: 0x141414) : Color(hex: 0xFFFFFF) }
    /// Project names under an area in the sidebar.
    var soft: Color { dark ? Color(hex: 0xC9C6BE) : Color(hex: 0x3A3A3A) }
}

private struct ThemeKey: EnvironmentKey { static let defaultValue = Theme(dark: true) }
extension EnvironmentValues {
    var theme: Theme { get { self[ThemeKey.self] } set { self[ThemeKey.self] = newValue } }
}

/// Area label with a highlighter mark behind it.
struct AreaMark: View {
    @Environment(\.theme) var th
    let area: String
    var size: CGFloat = 11
    var body: some View {
        Text(size < 13 ? Self.short(area) : area)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(th.text)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(th.mark(area), in: RoundedRectangle(cornerRadius: 3))
    }

    /// A long area name in small places: its capitals ("ParlamentTracker" → "PT"), or its first 12 letters.
    static func short(_ area: String) -> String {
        guard area.count > 12 else { return area }
        let caps = area.filter(\.isUppercase)
        return caps.count >= 2 ? String(caps.prefix(4)) : String(area.prefix(12))
    }
}

/// Small text button used everywhere instead of system buttons.
struct PlainAction: View {
    @Environment(\.theme) var th
    let label: String
    var primary = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12, weight: primary ? .semibold : .regular))
                .foregroundStyle(primary ? Color.white : th.text)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(primary ? th.accent : th.panel, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(primary ? .clear : th.line))
        }
        .buttonStyle(.plain)
    }
}

enum Fmt {
    static func due(_ d: Date?) -> String {
        guard let d else { return "" }
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInTomorrow(d) { return "Tmrw" }
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: d)).day ?? 0
        let f = DateFormatter()
        f.dateFormat = (0..<7).contains(days) ? "EEE" : "d MMM"
        return f.string(from: d)
    }
    static func clock(_ seconds: Double) -> String {
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%02d:%02d", s / 60, s % 60)
    }
    static func minutes(_ m: Double) -> String {
        let m = Int(m.rounded())
        return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
    }
    static func since(_ d: Date?) -> String {
        guard let d else { return "" }
        let days = Calendar.current.dateComponents([.day], from: d, to: Date()).day ?? 0
        return days <= 0 ? "today" : "\(days)d"
    }
}
