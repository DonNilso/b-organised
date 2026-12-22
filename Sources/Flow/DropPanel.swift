import SwiftUI
import AppKit
import Combine

/// Opens the main window from outside it (the dropdown, the Dock), and remembers what it should show.
@MainActor
enum WindowOpener {
    static var openMain: (() -> Void)?
    /// A task id, or `today`, for the window to show once it's up.
    static var pending: String?
    static let today = "page.today"

    static func show(_ what: String? = nil) {
        pending = what
        if let open = openMain {
            open()
        } else {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first { $0.identifier?.rawValue == "main" }?.makeKeyAndOrderFront(nil)
        }
        NotificationCenter.default.post(name: .flowShow, object: nil)
    }
}

extension Notification.Name { static let flowShow = Notification.Name("FlowShow") }

/// The menu bar dropdown: a black panel that slides straight out of the notch, no gap.
/// Today's plan (or a pointer to the check-in), one switch for all open tasks, and while a timer runs
/// just the task and the time. Typing filters all open tasks.
@MainActor
final class DropPanel: NSObject {
    static let shared = DropPanel()
    static let width: CGFloat = 360
    static let ear: CGFloat = 14
    static let height: CGFloat = 640   // room for the longest list; the rest of the panel is transparent

    let model = DropModel()
    private var item: NSStatusItem?
    private var panel: KeyPanel?
    private var keys: Any?
    private var bag = Set<AnyCancellable>()
    private var ticker: Timer?
    private var hiddenAt = Date.distantPast

    func start() {
        let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        it.button?.target = self
        it.button?.action = #selector(toggle)
        it.button?.imagePosition = .imageLeading
        item = it
        model.close = { [weak self] in self?.hide() }
        TaskStore.shared.$focus.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateLabel() }
            .store(in: &bag)
        updateLabel()
    }

    // MARK: Menu bar item

    /// The river icon. While focusing: a dot (the notch strip shows the time), or the task and the time
    /// on screens without a notch.
    private func updateLabel() {
        ticker?.invalidate(); ticker = nil
        guard let b = item?.button else { return }
        let f = TaskStore.shared.focus
        if f != nil, NotchPanel.shared.hasNotch {
            let dot = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: "Focusing")
            dot?.isTemplate = true
            b.image = dot?.withSymbolConfiguration(.init(pointSize: 9, weight: .regular))
            b.title = ""
        } else if f != nil {
            b.image = nil
            tick()
            ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                MainActor.assumeIsolated { DropPanel.shared.tick() }
            }
        } else {
            b.image = MenuIcon.image
            b.title = ""
        }
    }

    private func tick() {
        guard let f = TaskStore.shared.focus else { return }
        item?.button?.title = "▶ \(String(f.title.prefix(18))) · \(Fmt.clock(f.elapsed()))"
    }

    // MARK: Show and hide

    @objc func toggle() {
        if panel?.isVisible == true { hide(); return }
        // Clicking the icon while open first closes it (the panel loses key); don't reopen straight away.
        guard Date().timeIntervalSince(hiddenAt) > 0.3 else { return }
        show()
    }

    func show() {
        let screen = item?.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens[0]
        let notch = screen.safeAreaInsets.top
        let hasNotch = notch > 0
        let bar = max(screen.frame.maxY - screen.visibleFrame.maxY, 24)
        let w = Self.width + Self.ear * 2
        var midX = screen.frame.midX
        var top = screen.frame.maxY
        if hasNotch, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            midX = screen.frame.minX + l.width + (screen.frame.width - l.width - r.width) / 2
        } else if !hasNotch {
            // No notch: hang it from the bottom of the menu bar, under the icon.
            top -= bar
            if let b = item?.button, let bw = b.window {
                let r = bw.convertToScreen(b.convert(b.bounds, to: nil))
                midX = min(max(r.midX, screen.frame.minX + w / 2 + 8), screen.frame.maxX - w / 2 - 8)
            }
        }
        if panel == nil {
            let p = KeyPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
                             backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            p.onResign = { [weak self] in self?.hide() }
            p.onCancel = { [weak self] in self?.hide() }
            panel = p
        }
        model.reset()
        model.shown = false
        panel?.contentView = NSHostingView(rootView:
            DropView(model: model, top: hasNotch ? notch : 0).environmentObject(TaskStore.shared))
        panel?.setFrame(NSRect(x: midX - w / 2, y: top - Self.height, width: w, height: Self.height), display: true)
        NotchPanel.shared.suspended = true
        panel?.makeKeyAndOrderFront(nil)
        if keys == nil {
            keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, e.window === self.panel else { return e }
                return self.model.key(e, TaskStore.shared) ? nil : e
            }
        }
        DispatchQueue.main.async {
            withAnimation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.35)) { self.model.shown = true }
        }
        Task { await TaskStore.shared.refresh() }
    }

    func hide() {
        guard panel?.isVisible == true else { return }
        hiddenAt = Date()
        panel?.orderOut(nil)
        model.shown = false
        NotchPanel.shared.suspended = false
    }
}

/// What the dropdown shows. Lives outside the view so the key monitor can drive it.
@MainActor
final class DropModel: ObservableObject {
    enum Mode { case today, all }
    @Published var shown = false
    @Published var mode: Mode = .today
    @Published var more = false
    @Published var query = ""
    @Published var cursor: String?
    var close: () -> Void = {}

    func reset() { mode = .today; more = false; query = ""; cursor = nil }

    var words: [String] { query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init) }

    /// Before the morning check-in, Today only points there.
    func needsCheckIn(_ store: TaskStore) -> Bool { query.isEmpty && mode == .today && store.todayPlan == nil }

    /// The rows on screen, in order.
    func rows(_ store: TaskStore) -> [TaskItem] {
        let open = store.tasks.filter { !$0.isDone && !$0.external }
        if !words.isEmpty {
            let w = words
            return open.compactMap { t -> (TaskItem, Int)? in
                let hay = [t.title, store.graph.parent(t)?.title ?? "", t.area].joined(separator: " ").lowercased()
                return SearchModel.score(hay, w).map { (t, $0) }
            }
            .sorted { a, b in a.1 != b.1 ? a.1 > b.1 : TaskGraph.order(a.0, b.0) }
            .prefix(8).map(\.0)
        }
        switch mode {
        case .today:
            return (store.todayPlan ?? []).compactMap { store.task($0) }
        case .all:
            let all = outstanding(store)
            return more ? all : Array(all.prefix(5))
        }
    }

    /// Every open task of mine: not done, not the agent's while it works on it, not a project row
    /// (its steps are listed). Soonest due first, then by name.
    func outstanding(_ store: TaskStore) -> [TaskItem] {
        store.tasks.filter { !$0.isDone && !$0.external && !$0.aiBusy && !store.graph.isProject($0) }
            .sorted(by: TaskGraph.order)
    }

    func open(_ t: TaskItem) { close(); WindowOpener.show(t.id) }
    func openCheckIn() { close(); WindowOpener.show(WindowOpener.today) }
    func start(_ t: TaskItem) { Task { await TaskStore.shared.start(t) } }

    /// ↑ ↓ move, ↩ opens (⌘↩ starts), Tab switches Today and All, typing filters, Esc clears or closes.
    func key(_ e: NSEvent, _ store: TaskStore) -> Bool {
        if e.keyCode == 53 {                                    // Esc
            if !query.isEmpty { query = ""; cursor = nil } else { close() }
            return true
        }
        let mods = e.modifierFlags.intersection([.command, .option, .control])
        if mods == .command, e.charactersIgnoringModifiers?.lowercased() == "z" {   // ⌘Z undo, ⌘⇧Z redo
            if e.modifierFlags.contains(.shift) { Task { await store.redoLastEdit() } }
            else { Task { await store.undoLastEdit() } }
            return true
        }
        if store.focus != nil { return false }
        let ids = rows(store).map(\.id)
        switch e.keyCode {
        case 125, 126:                                          // ↓ ↑
            guard !ids.isEmpty else { return true }
            let d = e.keyCode == 125 ? 1 : -1
            if let c = cursor, let i = ids.firstIndex(of: c) {
                cursor = ids[min(max(i + d, 0), ids.count - 1)]
            } else {
                cursor = d > 0 ? ids.first : ids.last
            }
            return true
        case 36, 76:                                            // Return
            if needsCheckIn(store) { openCheckIn(); return true }
            guard let t = store.task(cursor ?? ids.first) else { return true }
            if mods == .command { start(t) } else { open(t) }
            return true
        case 48:                                                // Tab
            mode = mode == .today ? .all : .today
            more = false; cursor = nil
            return true
        case 51:                                                // Delete
            if !query.isEmpty { query.removeLast(); cursor = nil }
            return true
        default:
            break
        }
        guard mods.isEmpty, let s = e.characters, s.count == 1, let c = s.first,
              c.isLetter || c.isNumber || (c == " " && !query.isEmpty) || "-'.&".contains(c) else { return false }
        query.append(c)
        cursor = nil
        return true
    }
}

/// The panel's shape: square under the menu bar, rounded at the bottom, with small inward curves
/// at the top corners so it flows out of the notch.
struct DropShape: Shape {
    var ear: CGFloat = 14
    var radius: CGFloat = 22

    func path(in r: CGRect) -> Path {
        let e = ear, w = r.width, h = r.height, rad = min(radius, h / 2)
        var p = Path()
        p.move(to: CGPoint(x: 0, y: 0))
        p.addArc(tangent1End: CGPoint(x: e, y: 0), tangent2End: CGPoint(x: e, y: e), radius: e)
        p.addLine(to: CGPoint(x: e, y: h - rad))
        p.addArc(tangent1End: CGPoint(x: e, y: h), tangent2End: CGPoint(x: e + rad, y: h), radius: rad)
        p.addLine(to: CGPoint(x: w - e - rad, y: h))
        p.addArc(tangent1End: CGPoint(x: w - e, y: h), tangent2End: CGPoint(x: w - e, y: h - rad), radius: rad)
        p.addLine(to: CGPoint(x: w - e, y: e))
        p.addArc(tangent1End: CGPoint(x: w - e, y: 0), tangent2End: CGPoint(x: w, y: 0), radius: e)
        p.closeSubpath()
        return p
    }
}

struct DropView: View {
    @EnvironmentObject var store: TaskStore
    @ObservedObject var model: DropModel
    /// Notch height: the content starts below it.
    let top: CGFloat
    let th = Theme(dark: true)

    var body: some View {
        let focusing = store.focus != nil
        VStack(spacing: 0) {
            Group {
                VStack(spacing: 0) {
                    if focusing { focusView } else { listView }
                    // Feedback for ⌘Z here ("Undone: Marked done").
                    if let toast = store.toast, !toast.undo {
                        Text(toast.text).font(.system(size: 12)).foregroundStyle(th.muted).lineLimit(1)
                            .padding(.horizontal, 18).padding(.bottom, 10)
                    }
                }
            }
            .padding(.top, top + 10)
            .frame(width: focusing ? 300 : DropPanel.width)
            .padding(.horizontal, DropPanel.ear)
            .background(DropShape().fill(Color.black))
            .shadow(color: .black.opacity(0.45), radius: 20, y: 18)
            .mask(alignment: .top) {
                Rectangle().padding(.bottom, -60)
                    .scaleEffect(x: 1, y: model.shown ? 1 : 0.001, anchor: .top)
            }
            Spacer(minLength: 0)
        }
        .frame(width: DropPanel.width + DropPanel.ear * 2, height: DropPanel.height, alignment: .top)
        .environment(\.theme, th)
        .preferredColorScheme(.dark)
        .animation(.easeOut(duration: 0.15), value: focusing)
    }

    // MARK: Focusing

    private var focusView: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let f = store.focus {
                Text("Working on").font(.system(size: 12)).foregroundStyle(th.muted)
                Text(f.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(th.text).lineLimit(2)
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(Fmt.clock(f.elapsed(ctx.date)))
                        .font(.system(size: 34, weight: .light).monospacedDigit())
                        .foregroundStyle(f.paused ? th.muted : th.accent)
                }
                HStack(spacing: 16) {
                    textButton(f.paused ? "Resume" : "Pause") { store.togglePause() }
                    textButton("Stop") { Task { await store.stop() } }
                    if let t = store.task(f.taskID) {
                        textButton("Done", strong: true) { Task { await store.done(t) } }
                    }
                }
                .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.bottom, 14)
    }

    private func textButton(_ s: String, strong: Bool = false, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            Text(s).font(.system(size: 13, weight: strong ? .semibold : .regular))
                .foregroundStyle(strong ? th.text : th.muted)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Today and Due

    private var listView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if !model.query.isEmpty {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(th.muted)
                    Text(model.query).font(.system(size: 13)).foregroundStyle(th.text).lineLimit(1)
                    KeyCap("esc")
                }
                Spacer()
                switcher
            }
            .padding(.horizontal, 18).padding(.bottom, 8)
            if model.needsCheckIn(store) {
                checkIn
            } else {
                let rows = model.rows(store)
                if rows.isEmpty {
                    Text(emptyText).font(.system(size: 13)).foregroundStyle(th.muted)
                        .frame(maxWidth: .infinity).padding(.vertical, 18)
                } else {
                    FitScroll(max: 330) {
                        VStack(spacing: 0) {
                            ForEach(rows) { t in
                                DropRow(task: t, sub: sub(t), when: t.isDone ? "" : Fmt.due(t.due),
                                        late: late(t), selected: model.cursor == t.id,
                                        open: { model.open(t) }, start: { model.start(t) })
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                }
                let total = model.outstanding(store).count
                if model.query.isEmpty, model.mode == .all, !model.more, total > 5 {
                    Button { model.more = true } label: {
                        Text("See \(total - 5) more").font(.system(size: 12)).foregroundStyle(th.muted)
                            .frame(maxWidth: .infinity).padding(.top, 8).padding(.bottom, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.bottom, 10)
    }

    private var emptyText: String {
        if !model.query.isEmpty { return "Nothing matches." }
        if store.lastRefresh == nil { return store.loading ? "Loading…" : "Connect Notion in Settings." }
        return model.mode == .all ? "Nothing open. Nice." : "Nothing planned for today."
    }

    private var switcher: some View {
        HStack(spacing: 2) {
            seg("Today", .today)
            seg("All", .all)
        }
        .padding(2)
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(th.line))
    }

    private func seg(_ label: String, _ m: DropModel.Mode) -> some View {
        let on = model.mode == m && model.query.isEmpty
        return Button {
            model.query = ""; model.mode = m; model.more = false; model.cursor = nil
        } label: {
            Text(label).font(.system(size: 12)).foregroundStyle(on ? th.text : th.muted)
                .padding(.horizontal, 10).frame(minHeight: 22)
                .background(on ? th.line : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var checkIn: some View {
        VStack(spacing: 4) {
            Text("Plan your day first.").font(.system(size: 17, weight: .semibold)).foregroundStyle(th.text)
            let picks = store.tasks.filter { !$0.isDone && store.freshPick($0) }.count
            if picks > 0 {
                Text("The AI agent has \(picks) pick\(picks == 1 ? "" : "s") ready.")
                    .font(.system(size: 13)).foregroundStyle(th.muted)
            }
            Button { model.openCheckIn() } label: {
                HStack(spacing: 10) {
                    Text("Open check-in").font(.system(size: 13, weight: .semibold)).foregroundStyle(th.text)
                    KeyCap("↩")
                }
                .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 6)
                .background(Color(hex: 0x111111), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(th.line))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 10)
    }

    private func sub(_ t: TaskItem) -> String? {
        guard store.graph.isProject(t) else { return model.mode == .all ? store.graph.parent(t)?.title : nil }
        guard let next = store.graph.steps(of: t).first(where: { !$0.isDone }) else { return nil }
        return "Next: " + next.title
    }

    private func late(_ t: TaskItem) -> Bool {
        guard let d = t.due, !t.isDone else { return false }
        return d < Calendar.current.startOfDay(for: Date())
    }
}

/// One row: area dot, name (and a project's next step), date on the right. Hover shows Start.
struct DropRow: View {
    @Environment(\.theme) var th
    let task: TaskItem
    let sub: String?
    let when: String
    let late: Bool
    let selected: Bool
    let open: () -> Void
    let start: () -> Void
    @State private var over = false

    var body: some View {
        let done = task.isDone
        HStack(spacing: 11) {
            Circle().fill(th.tint(task.area)).frame(width: 7, height: 7).opacity(done ? 0.4 : 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(task.title).font(.system(size: 14, weight: done ? .medium : .semibold))
                    .foregroundStyle(done ? th.muted : th.text)
                    .strikethrough(done, color: th.muted).lineLimit(1)
                if let sub {
                    Text(sub).font(.system(size: 12)).foregroundStyle(th.muted).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if (over || selected) && !done {
                Button(action: start) {
                    Text("Start").font(.system(size: 12, weight: .semibold)).foregroundStyle(th.accent)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Text(when).font(.system(size: 12).monospacedDigit()).foregroundStyle(late ? th.accent : th.muted)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(over || selected ? Color(hex: 0x141414) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onHover { over = $0 }
    }
}
