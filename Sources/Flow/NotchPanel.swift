import SwiftUI
import AppKit
import Combine

/// While a timer runs: a black strip around the notch, task on the left, time on the right.
/// Hover expands it into Pause / Stop / Done. Screens without a notch fall back to the menu bar title.
@MainActor
final class NotchPanel {
    static let shared = NotchPanel()
    private var panel: NSPanel?
    private var bag: AnyCancellable?

    var hasNotch: Bool { (NSScreen.screens.first?.safeAreaInsets.top ?? 0) > 0 }

    /// Hidden while the dropdown is open: it shows the timer itself.
    var suspended = false {
        didSet { if suspended || TaskStore.shared.focus == nil { hide() } else { show() } }
    }

    func start() {
        bag = TaskStore.shared.$focus.receive(on: RunLoop.main).sink { [weak self] f in
            if f == nil || self?.suspended == true { self?.hide() } else { self?.show() }
        }
    }

    private func show() {
        guard hasNotch, let screen = NSScreen.screens.first else { return }
        let notchH = screen.safeAreaInsets.top
        let left = screen.auxiliaryTopLeftArea?.width ?? (screen.frame.width / 2 - 100)
        let right = screen.auxiliaryTopRightArea?.width ?? (screen.frame.width / 2 - 100)
        let notchW = screen.frame.width - left - right
        let wing: CGFloat = 150
        let width = notchW + wing * 2
        let height: CGFloat = notchH + 64   // room to expand on hover
        let frame = NSRect(x: screen.frame.minX + left - wing, y: screen.frame.maxY - height, width: width, height: height)
        if panel == nil {
            let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = .statusBar + 1
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            p.ignoresMouseEvents = false
            panel = p
        }
        panel?.setFrame(frame, display: true)
        panel?.contentView = NSHostingView(rootView:
            NotchView(notchWidth: notchW, notchHeight: notchH, wing: wing).environmentObject(TaskStore.shared))
        panel?.orderFrontRegardless()
    }

    private func hide() { panel?.orderOut(nil) }
}

struct NotchView: View {
    @EnvironmentObject var store: TaskStore
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let wing: CGFloat
    @State private var hover = false
    private let coral = Color(hex: 0xFF5A3C)
    private let ink = Color(hex: 0xEDEAE3)

    var body: some View {
        VStack(spacing: 0) {
            if let f = store.focus {
                VStack(spacing: 6) {
                    HStack(spacing: 0) {
                        Text(f.title).font(.system(size: 11, weight: .medium)).foregroundStyle(ink).lineLimit(1)
                            .frame(width: wing - 16, alignment: .leading).padding(.leading, 14)
                        Spacer().frame(width: notchWidth)
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            Text(Fmt.clock(f.elapsed(ctx.date))).font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(f.paused ? ink.opacity(0.5) : coral)
                        }
                        .frame(width: wing - 16, alignment: .trailing).padding(.trailing, 14)
                    }
                    .frame(height: notchHeight)
                    if hover {
                        HStack(spacing: 16) {
                            button(f.paused ? "Resume" : "Pause") { store.togglePause() }
                            button("Stop") { Task { await store.stop() } }
                            if let t = store.task(f.taskID) { button("Done") { Task { await store.done(t) } } }
                        }
                        .padding(.bottom, 10)
                    }
                }
                .background(Color.black, in: UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12))
                .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
            }
            Spacer(minLength: 0)
        }
    }

    private func button(_ s: String, _ a: @escaping () -> Void) -> some View {
        Button(action: a) { Text(s).font(.system(size: 11)).foregroundStyle(ink) }.buttonStyle(.plain)
    }
}
