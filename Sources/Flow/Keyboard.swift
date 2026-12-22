import SwiftUI

/// Letters for "g then a letter" navigation. g h is always Overview.
enum Keys {
    static let home = "h"
    /// Both g h (home) and g o (overview) go to Overview, so neither is given to an area.
    static let overview: Set<String> = ["h", "o"]
    /// g r opens Review.
    static let review = "r"

    /// Custom letters from Settings, area -> letter.
    static var custom: [String: String] {
        get { (Config.defaults.dictionary(forKey: "areaKeys") as? [String: String]) ?? [:] }
        set { Config.defaults.set(newValue, forKey: "areaKeys") }
    }

    /// Letter for each area: the custom one if set, otherwise the initial,
    /// or the next letter of the name when the initial is already taken.
    static func letters(for areas: [String]) -> [String: String] {
        let custom = self.custom
        var taken: Set<String> = overview.union([review])
        var out: [String: String] = [:]
        for a in areas {
            if let c = custom[a]?.lowercased(), c.count == 1 { out[a] = c; taken.insert(c) }
        }
        for a in areas where out[a] == nil {
            let pick = a.lowercased().map(String.init).first { $0.first!.isLetter && !taken.contains($0) }
            if let pick { out[a] = pick; taken.insert(pick) }
        }
        return out
    }
}

// MARK: Cursor for arrow-key navigation

private struct NavCursorKey: EnvironmentKey { static let defaultValue: String? = nil }
extension EnvironmentValues {
    var navCursor: String? {
        get { self[NavCursorKey.self] }
        set { self[NavCursorKey.self] = newValue }
    }
}

/// Each page reports the ids it shows, in order, so ↑ ↓ can walk them.
struct NavIDsKey: PreferenceKey {
    static var defaultValue: [String] { [] }
    static func reduce(value: inout [String], nextValue: () -> [String]) { value += nextValue() }
}

/// Highlights the row or card under the keyboard cursor and makes it a scroll target.
struct NavItem: ViewModifier {
    @Environment(\.navCursor) var cursor
    @Environment(\.theme) var th
    let id: String
    var card = false

    func body(content: Content) -> some View {
        let on = cursor == id
        content
            .background {
                if on && !card {
                    RoundedRectangle(cornerRadius: 8).fill(th.panel.opacity(0.7)).padding(.horizontal, -10)
                }
            }
            .overlay {
                if on && card { RoundedRectangle(cornerRadius: 12).stroke(th.muted, lineWidth: 1) }
            }
            .id(id)
    }
}

extension View {
    func navItem(_ id: String, card: Bool = false) -> some View { modifier(NavItem(id: id, card: card)) }

    /// Keeps the cursor's row on screen inside a ScrollViewReader.
    func followsCursor(_ cursor: String?, _ proxy: ScrollViewProxy) -> some View {
        onChange(of: cursor) { _, new in
            if let new { withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(new) } }
        }
    }
}

/// Small hint shown after pressing g.
struct GoToHint: View {
    @Environment(\.theme) var th
    let letters: [(String, String)]   // (letter, name)

    var body: some View {
        HStack(spacing: 14) {
            Text("Go to").font(.system(size: 12, weight: .semibold)).foregroundStyle(th.muted)
            ForEach(letters, id: \.0) { item in
                HStack(spacing: 5) {
                    KeyCap(item.0.uppercased())
                    Text(item.1).font(.system(size: 12)).foregroundStyle(th.soft)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(th.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(th.line))
        .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
    }
}

// MARK: Key caps

/// One key drawn as a small box, symbol centred: how every shortcut is shown in Flow.
/// ↩ is drawn as a vector, because the text glyph sits high in its box.
struct KeyCap: View {
    @Environment(\.theme) var th
    let key: String
    /// On a filled ink button (Send in the hand-to-the agent box): ink cap, glyph and a faint border in bg.
    var onInk = false
    /// Own fill and border (the add panel's lifted look).
    var fill: Color? = nil
    var edge: Color? = nil
    init(_ key: String, onInk: Bool = false, fill: Color? = nil, edge: Color? = nil) {
        self.key = key; self.onInk = onInk; self.fill = fill; self.edge = edge
    }

    var body: some View {
        let ink = onInk ? th.bg : th.soft
        Group {
            if key == "↩" {
                ReturnGlyph().stroke(ink, style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
                    .frame(width: 11, height: 9)
            } else {
                Text(key).font(.system(size: key.count == 1 && !key.first!.isLetter ? 13 : 12, weight: .medium))
                    .foregroundStyle(ink)
            }
        }
        .padding(.horizontal, key.count > 1 ? 6 : 0)
        .frame(minWidth: 22, minHeight: 22, maxHeight: 22)
        .background(fill ?? (onInk ? th.text : th.bg), in: RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(edge ?? (onInk ? th.bg.opacity(0.28) : th.line), lineWidth: 1))
        .fixedSize()
    }
}

/// Several keys pressed together, one box each: KeyCaps("⌥", "Space").
struct KeyCaps: View {
    let keys: [String]
    init(_ keys: String...) { self.keys = keys }
    init(keys: [String]) { self.keys = keys }
    var body: some View {
        HStack(spacing: 3) { ForEach(Array(keys.enumerated()), id: \.offset) { KeyCap($0.element) } }
    }
}

/// The return arrow: down from the top right, then left, with an arrow head.
struct ReturnGlyph: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - r.height * 0.3))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - r.height * 0.3))
        p.move(to: CGPoint(x: r.minX + r.width * 0.32, y: r.minY + r.height * 0.32))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - r.height * 0.3))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.32, y: r.maxY + r.height * 0.02))
        return p
    }
}
