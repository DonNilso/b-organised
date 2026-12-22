import SwiftUI

/// A scroll view that is as tall as its content, up to `max`.
/// (A plain ScrollView inside a menu bar window collapses to zero height.)
struct FitScroll<Content: View>: View {
    let max: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var height: CGFloat = 0
    var body: some View {
        ScrollView {
            content()
                .background(GeometryReader { g in
                    Color.clear.preference(key: HeightKey.self, value: g.size.height)
                })
        }
        .scrollIndicators(height > max ? .automatic : .never)
        .frame(height: min(Swift.max(height, 1), max))
        .onPreferenceChange(HeightKey.self) { height = $0 }
    }
}

private struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

extension Notification.Name { static let openSettings = Notification.Name("FlowOpenSettings") }
