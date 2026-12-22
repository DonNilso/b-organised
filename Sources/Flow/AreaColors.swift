import SwiftUI

/// Area colours I pick in the app (Settings → Areas, or right-click / double-click an area in the
/// sidebar). Kept on this Mac only, by the area's Notion name; Notion is never touched.
/// Each colour has a readable tint (dots, text, bars) and a highlighter mark, for dark and light.
enum AreaColor: String, CaseIterable, Codable {
    case blue, amber, coral, violet, green, teal, rose, grey

    var label: String { rawValue.capitalized }

    /// (dark tint, dark mark, light tint, light mark)
    private var hex: (UInt32, UInt32, UInt32, UInt32) {
        switch self {
        case .blue: return (0x8FB0EA, 0x27406E, 0x2F5A9E, 0xCFE0F2)
        case .amber: return (0xDDB06A, 0x6B4D1C, 0x8A6420, 0xF1DFC0)
        case .coral: return (0xE5907F, 0x6A2C2C, 0xB3452F, 0xFFD6CC)
        case .violet: return (0xB39AE0, 0x4B2E6B, 0x6A4BA8, 0xDED6F0)
        case .green: return (0x8CC79A, 0x2C5236, 0x3C7A4C, 0xD3E8D6)
        case .teal: return (0x7CC6C0, 0x1F4F4C, 0x2F7A74, 0xCDEBE8)
        case .rose: return (0xE39AC0, 0x5E2A47, 0xA43D74, 0xF6D5E6)
        case .grey: return (0xB5B2AA, 0x3A3A3A, 0x555555, 0xE6E9EC)
        }
    }
    func tint(dark: Bool) -> Color { Color(hex: dark ? hex.0 : hex.2) }
    func mark(dark: Bool) -> Color { Color(hex: dark ? hex.1 : hex.3) }

    /// The colours areas had before they could be changed.
    /// Before a colour is picked, areas take one in order of Config.areas (blue, amber, coral, ...);
    /// an area not in that list gets one from its name, so it keeps the same colour.
    static func fallback(_ area: String) -> AreaColor {
        let palette = allCases.filter { $0 != .grey }
        if let i = Config.areas.firstIndex(of: area) { return palette[i % palette.count] }
        let sum = area.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return palette[sum % palette.count]
    }

    /// Picked colours, by area. Read by every Theme; TaskStore.areaColors writes it.
    static var picked: [String: AreaColor] = load()

    static func of(_ area: String, in picked: [String: AreaColor] = picked) -> AreaColor? {
        picked[area] ?? (["Inbox", "Other", ""].contains(area) ? nil : fallback(area))
    }

    private static let key = "areaColors"
    static func load() -> [String: AreaColor] {
        guard let raw = Config.defaults.dictionary(forKey: key) as? [String: String] else { return [:] }
        return raw.compactMapValues(AreaColor.init(rawValue:))
    }
    static func save(_ p: [String: AreaColor]) {
        picked = p
        Config.defaults.set(p.mapValues(\.rawValue), forKey: key)
    }
}

/// Eight round swatches in a row; the current one ringed.
struct AreaSwatches: View {
    @Environment(\.theme) var th
    let current: AreaColor?
    var size: CGFloat = 24
    let pick: (AreaColor) -> Void
    var body: some View {
        HStack(spacing: size < 26 ? 6 : 8) {
            ForEach(AreaColor.allCases, id: \.self) { c in
                Button { pick(c) } label: {
                    Circle().fill(c.tint(dark: th.dark)).frame(width: size, height: size)
                        .overlay(Circle().stroke(c == current ? th.text : .clear, lineWidth: 2).padding(-3))
                        .padding(3)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(c.label)
                .accessibilityLabel(c.label)
            }
        }
    }
}

/// The small box under an area in the sidebar: its name and the colours.
struct AreaColorBox: View {
    @Environment(\.theme) var th
    @EnvironmentObject var store: TaskStore
    let area: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AreaMark(area: area, size: 15)
            AreaSwatches(current: AreaColor.of(area, in: store.areaColors)) { store.setColor($0, for: area) }
        }
        .padding(14)
        .background(th.panel)
    }
}

/// Catches a right click on the view it sits behind, and lets every other click through.
struct RightClick: NSViewRepresentable {
    let action: () -> Void
    func makeNSView(context: Context) -> Catcher { Catcher(action: action) }
    func updateNSView(_ v: Catcher, context: Context) { v.action = action }

    final class Catcher: NSView {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override func hitTest(_ point: NSPoint) -> NSView? {
            let t = NSApp.currentEvent?.type
            return t == .rightMouseDown || t == .rightMouseUp ? super.hitTest(point) : nil
        }
        override func rightMouseDown(with event: NSEvent) { action() }
    }
}

extension View {
    func onRightClick(_ action: @escaping () -> Void) -> some View { overlay(RightClick(action: action)) }
}
