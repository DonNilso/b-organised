import Testing
import SwiftUI
import AppKit
@testable import Flow

@MainActor struct SettingsLayoutTests {
    /// A settings row offers its control less room than it needs at the default window width,
    /// so a button has to keep its label rather than give it up to the field beside it.
    @Test func buttonKeepsItsLabelWhenTheRowIsTight() {
        for label in ["Save", "Create databases", "Add"] {
            let natural = width(of: label, offered: nil)
            #expect(natural > 24, "\(label) has room for its text")
            #expect(width(of: label, offered: 177) == natural, "\(label) beside a field in a tight row")
        }
    }

    /// The width a button ends up with next to a 236pt field, as in the Notion rows of Settings.
    private func width(of label: String, offered: CGFloat?) -> CGFloat {
        var measured: CGFloat = 0
        let row = HStack(spacing: 8) {
            Color.clear.frame(width: 236, height: 32)
            SmallButton(label: label, primary: true) {}
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { measured = $0 }
        }
        .frame(width: offered)
        let host = NSHostingView(rootView: row)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        return measured
    }
}
