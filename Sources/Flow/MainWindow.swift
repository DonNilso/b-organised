import SwiftUI

enum Page: Hashable { case overview, all, review, agent, focus, settings, checkout, area(String), project(String) }

/// Full window: sidebar with Overview and areas; area pages; project pages.
struct MainWindow: View {
    @EnvironmentObject var store: TaskStore
    @State private var page: Page = Config.notionToken.isEmpty ? .settings : .overview
    @State private var selected: String?
    @State private var closed: Set<String> = []
    /// The area whose colour box is open in the sidebar.
    @State private var colouring: String?
    // Keyboard: ↑ ↓ cursor over the ids the page reports, Enter opens, g + letter jumps.
    @State private var cursor: String?
    @State private var navIDs: [String] = []
    @State private var gPending = false
    @State private var gToken = 0
    @State private var monitor: Any?
    @StateObject private var search = SearchModel()
    @StateObject private var quick = QuickEdit()
    @Environment(\.openWindow) private var openWindow
    /// The sidebar with its icons, counts and project bars; ⌘S or the button top left hides it.
    @AppStorage("sidebarHidden") private var sidebarHidden = false
    private var sidebarShown: Bool {
        get { !sidebarHidden }
        nonmutating set { sidebarHidden = !newValue }
    }

    var body: some View {
        let th = Theme(dark: store.dark, areaColors: store.areaColors)
        Group {
            if store.focus != nil {
                // Focus takes over the whole window: the task, the timer, nothing else.
                FocusBlock(big: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            } else {
                browser(th)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.focus == nil)
        .background(th.bg)
        .environment(\.theme, th)
        .environmentObject(quick)
        .preferredColorScheme(store.dark ? .dark : .light)
        .frame(minWidth: 1000, minHeight: 620)
        .onReceive(NotificationCenter.default.publisher(for: .openSettings)) { _ in page = .settings; selected = nil }
        .onReceive(NotificationCenter.default.publisher(for: .flowShow)) { _ in showPending() }
        .onChange(of: page) { _, _ in cursor = nil }
        .onChange(of: selected) { _, new in
            if let new { cursor = new; SearchModel.opened(new) }
            if quick.editing != new { quick.editing = nil }
        }
        .onAppear {
            let open = openWindow
            WindowOpener.openMain = { NSApp.activate(ignoringOtherApps: true); open(id: "main") }
            showPending()
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in handleKey(e) ? nil : e }
        }
        .onDisappear {
            if let m = monitor { NSEvent.removeMonitor(m) }
            monitor = nil
        }
    }

    // MARK: Keyboard

    private func handleKey(_ e: NSEvent) -> Bool {
        // Only the main window, never the capture panel or the menu dropdown, and never while typing.
        guard store.focus == nil, let w = e.window, !(w is NSPanel), w.isKeyWindow else { return false }
        if search.open { return searchKey(e) }
        if e.modifierFlags.intersection([.command, .option, .control]) == .command,
           e.charactersIgnoringModifiers?.lowercased() == "k" {
            gPending = false
            search.show()                       // ⌘K searches
            return true
        }
        if e.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           e.charactersIgnoringModifiers?.lowercased() == "s" {
            withAnimation(.easeOut(duration: 0.2)) { sidebarShown.toggle() }   // ⌘S sidebar
            return true
        }
        if w.firstResponder is NSText { return false }
        if e.modifierFlags.contains(.command), e.charactersIgnoringModifiers?.lowercased() == "r" {
            Task { await store.refresh() }      // ⌘R reloads from Notion
            return true
        }
        let mods = e.modifierFlags.intersection([.command, .option, .control])
        let target = store.task(selected ?? cursor)
        if mods == .command {
            let ch = e.charactersIgnoringModifiers?.lowercased()
            if ch == "z" {                                      // ⌘Z undo, ⌘⇧Z redo
                if e.modifierFlags.contains(.shift) { Task { await store.redoLastEdit() } }
                else { Task { await store.undoLastEdit() } }
                return true
            }
            guard let t = target else { return false }
            if e.keyCode == 36 || e.keyCode == 76 {             // ⌘↩ starts focus
                Task { await store.start(t) }
                return true
            }
            if ch == "f", !store.graph.isProject(t) {           // ⌘F done: the card asks how it went
                quick.finishing = t.id
                if selected != t.id { withAnimation(.easeOut(duration: 0.15)) { selected = t.id } }
                return true
            }
            return false
        }
        guard mods.isEmpty else { return false }
        // Check-out: ↩ keeps the guess under the pointer (or confirms the day), ⌫ drops it, C comments.
        if page == .checkout, !gPending, CheckOutModel.shared.key(e) { return true }
        switch e.keyCode {
        case 125: move(1); return true            // ↓
        case 126: move(-1); return true           // ↑
        case 36, 76: return open()                // Return, Enter
        case 53:                                  // Esc
            if gPending { gPending = false; return true }
            if selected != nil { selected = nil; return true }
            if cursor != nil { cursor = nil; return true }
            return false
        default: break
        }
        guard let ch = e.charactersIgnoringModifiers?.lowercased(), ch.count == 1 else { return false }
        if gPending {
            gPending = false
            go(ch)
            return true
        }
        // Today, once planned: O checks out, P changes the plan.
        if page == .overview, store.todayPlan != nil, ch == "o" || ch == "p" {
            if ch == "o" { page = .checkout; selected = nil }
            else { selected = nil; NotificationCenter.default.post(name: .changePlan, object: nil) }
            return true
        }
        // N with nothing open, on a page that adds things: the add box at the bottom.
        if ch == "n", selected == nil, hasAddDock {
            NotificationCenter.default.post(name: .openAddDock, object: nil)
            return true
        }
        if let t = target {
            switch ch {
            case "d": quick.open(.due, t.id); return true
            case "w":
                if t.status == .waiting { Task { await store.readyAgain(t) } } else { quick.open(.waiting, t.id) }
                return true
            case "e" where !store.graph.isProject(t):
                quick.close()
                if selected != t.id { withAnimation(.easeOut(duration: 0.15)) { selected = t.id } }
                quick.editing = t.id
                return true
            case "n" where !store.graph.isProject(t):          // N: progress note
                quick.close()
                quick.noting = t.id
                if selected != t.id { withAnimation(.easeOut(duration: 0.15)) { selected = t.id } }
                return true
            case "a" where !store.graph.isProject(t):          // A: hand to the agent (⌘G too)
                guard !t.aiBusy, t.ai != .needsYou else { return true }
                // Opens the task with a box for a comment; ↩ there hands it over.
                quick.close()
                quick.handing = t.id
                if selected != t.id { withAnimation(.easeOut(duration: 0.15)) { selected = t.id } }
                return true
            default: break
            }
        }
        if ch == "g" {
            gPending = true
            gToken += 1
            let t = gToken
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if gToken == t { gPending = false } }
            return true
        }
        return false
    }

    /// Keys while the search box is open: ↑ ↓ move, Return goes, ⌘Return starts focus, Tab cycles, Esc closes.
    private func searchKey(_ e: NSEvent) -> Bool {
        let hits = search.results(store)
        let cmd = e.modifierFlags.contains(.command)
        switch e.keyCode {
        case 125: search.sel = min(search.sel + 1, max(hits.count - 1, 0)); return true
        case 126: search.sel = max(search.sel - 1, 0); return true
        case 48: search.cycle(e.modifierFlags.contains(.shift) ? -1 : 1); return true
        case 53: search.close(); return true
        case 36, 76:
            if hits.indices.contains(search.sel) { jump(hits[search.sel], focus: cmd) }
            return true
        default:
            if cmd, e.charactersIgnoringModifiers?.lowercased() == "k" { search.close(); return true }
            return false
        }
    }

    /// Where a search hit leads: pages and areas open; a task opens its project (or area) with its card open.
    private func jump(_ h: SearchModel.Hit, focus: Bool) {
        search.close()
        if h.kind == .task, let t = store.task(h.id) {
            if focus { Task { await store.start(t) }; return }
            if let p = store.graph.parent(t) { page = .project(p.id) } else { closed.remove(t.area); page = .area(t.area) }
            DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.15)) { selected = t.id } }
            return
        }
        if let p = h.page {
            if case .area(let a) = p { closed.remove(a) }
            page = p; selected = nil
        }
    }

    /// Pages with the add box at the bottom (the + and N cap): every page that adds things.
    private var hasAddDock: Bool {
        switch page {
        case .area, .project, .all, .agent, .checkout: return true
        case .overview: return store.todayPlan != nil
        default: return false
        }
    }

    private func go(_ ch: String) {
        if Keys.overview.contains(ch) { page = .overview; selected = nil; return }
        if ch == Keys.review { page = .review; selected = nil; return }
        let letters = Keys.letters(for: store.areas)
        if let a = store.areas.first(where: { letters[$0] == ch }) {
            closed.remove(a)
            page = .area(a); selected = nil
        }
    }

    private func move(_ d: Int) {
        guard !navIDs.isEmpty else { return }
        if let c = cursor, let i = navIDs.firstIndex(of: c) {
            cursor = navIDs[min(max(i + d, 0), navIDs.count - 1)]
        } else {
            cursor = d > 0 ? navIDs.first : navIDs.last
        }
        // Moving on closes an open card.
        if selected != nil, selected != cursor { withAnimation(.easeOut(duration: 0.12)) { selected = nil } }
    }

    private func open() -> Bool {
        guard let c = cursor, let t = store.task(c) else { return false }
        if store.graph.isProject(t) { page = .project(c); selected = nil }
        else { withAnimation(.easeOut(duration: 0.15)) { selected = c } }
        return true
    }

    /// The due or waiting field for a list row (a card shows its own), and the line after an edit.
    @ViewBuilder private var quickOverlay: some View {
        VStack(spacing: 10) {
            if quick.field != nil, let id = quick.taskID, id != selected, let t = store.task(id) {
                QuickEditField(edit: quick, task: t, showTitle: true)
                    .padding(14)
                    .background(Theme(dark: store.dark, areaColors: store.areaColors).raised, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme(dark: store.dark, areaColors: store.areaColors).line))
                    .frame(width: 560)
            }
            if let toast = store.toast { EditToastView(toast: toast).transition(.opacity) }
        }
        .padding(.bottom, 112)
    }

    /// A task or page asked for from the notch dropdown.
    private func showPending() {
        guard let what = WindowOpener.pending else { return }
        WindowOpener.pending = nil
        search.close()
        if what == WindowOpener.today { page = .overview; selected = nil; return }
        guard let t = store.task(what) else { return }
        if store.graph.isProject(t) { page = .project(t.id); selected = nil; return }
        if let p = store.graph.parent(t) { page = .project(p.id) } else { closed.remove(t.area); page = .area(t.area) }
        DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.15)) { selected = t.id } }
    }

    private var goToLetters: [(String, String)] {
        let l = Keys.letters(for: store.areas)
        return [(Keys.home, "Today"), (Keys.review, "Review")] + store.areas.compactMap { a in l[a].map { ($0, a) } }
    }

    private func browser(_ th: Theme) -> some View {
        HStack(spacing: 0) {
            if sidebarShown {
                sidebar(th).frame(width: 300)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                Rectangle().fill(th.line).frame(width: 1)
            }
            ZStack(alignment: .top) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .environment(\.navCursor, cursor)
                    .environment(\.bigLead, sidebarShown ? 90 : 150)
                    .onPreferenceChange(NavIDsKey.self) { navIDs = $0 }
                    .overlay(alignment: .bottom) { quickOverlay }
                    .animation(.easeOut(duration: 0.12), value: store.toast)
                    .overlay(alignment: .bottom) {
                        if gPending { GoToHint(letters: goToLetters).padding(.bottom, 120).transition(.opacity) }
                    }
                    .animation(.easeOut(duration: 0.12), value: gPending)
                topBar(th)
            }
        }
        // The sidebar toggle, no tooltip : top left, just under the window buttons, its icon in line
        // with the sidebar's icons. Same spot whether the sidebar is shown or hidden.
        .overlay(alignment: .topLeading) { SidebarToggle { withAnimation(.easeOut(duration: 0.2)) { sidebarShown.toggle() } }
            .padding(.leading, 26).padding(.top, 34) }
        .overlay {
            if search.open {
                SearchBox(model: search) { h, focus in jump(h, focus: focus) }.transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: search.open)
    }

    /// Level with the window buttons, on the right: search and the dark mode switch (simplify pass;
    /// ⌥Space adds a task, so no + here, and no date).
    private func topBar(_ th: Theme) -> some View {
        HStack(spacing: 8) {
            Spacer()
            IconTool(label: "Search", keys: ["⌘", "K"], size: 30, tipBelow: true, tipTrailing: true, action: { search.show() }) {
                Image(systemName: "magnifyingglass").font(.system(size: 14))
            }
            IconTool(label: store.dark ? "Light mode" : "Dark mode", size: 30, tipBelow: true, tipTrailing: true,
                     action: { store.dark.toggle() }) {
                Image(systemName: store.dark ? "moon" : "sun.max").font(.system(size: 14))
            }
        }
        .padding(.leading, 14).padding(.trailing, 18)
        .frame(height: 30)
        .frame(maxWidth: .infinity)
        .background(th.bg.opacity(0.94))
    }

    private func sidebar(_ th: Theme) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            item("Today", icon: "house", .overview, th)
            item("All tasks", icon: "tray.full", .all, th)
            item("Review", icon: "chart.bar", .review, dot: store.newReview, th)
            if Config.hasAgent { item("AI agent", icon: "robot", .agent, th) }
            Text("AREAS").font(.system(size: 11, weight: .semibold)).tracking(0.8).foregroundStyle(th.muted)
                .padding(.horizontal, 12).padding(.top, 26).padding(.bottom, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(store.areas, id: \.self) { a in areaSection(a, th) }
                }
            }
            Spacer(minLength: 12)
            plainRow("Settings", icon: "gearshape", right: nil, on: page == .settings, th) {
                page = .settings; selected = nil
            }
            BeeFlight().padding(.leading, 6).padding(.top, 14)
        }
        // Room above for the sidebar toggle under the window buttons.
        .padding(.top, 76).padding(.horizontal, 22).padding(.bottom, 22)
    }

    /// Area row with its own open/close button, then its projects when open.
    @ViewBuilder private func areaSection(_ a: String, _ th: Theme) -> some View {
        let isOpen = !closed.contains(a)
        HStack(spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    if isOpen { closed.insert(a) } else { closed.remove(a) }
                }
            } label: {
                Image(systemName: "arrowtriangle.right.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(th.text)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: 30, height: 30)
                    .background(th.panel, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isOpen ? "Hide projects" : "Show projects")
            Button { page = .area(a); selected = nil } label: {
                HStack {
                    AreaMark(area: a, size: 17)
                    Spacer()
                }
                .padding(.vertical, 6).padding(.trailing, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Right-click or double-click: pick the area's colour.
            .simultaneousGesture(TapGesture(count: 2).onEnded { colouring = a })
            .onRightClick { colouring = a }
            .popover(isPresented: Binding(get: { colouring == a }, set: { if !$0 { colouring = nil } }),
                     arrowEdge: .bottom) {
                AreaColorBox(area: a).environment(\.theme, th).environmentObject(store)
            }
        }
        .padding(.leading, 4).padding(.vertical, 2)
        .background(page == .area(a) ? th.panel.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .padding(.top, 4)
        if isOpen {
            ForEach(store.graph.projects.filter { $0.area == a }) { p in
                Button { page = .project(p.id); selected = nil } label: {
                    Text(p.title).font(.system(size: 15))
                        .foregroundStyle(page == .project(p.id) ? th.text : th.soft)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(page == .project(p.id) ? th.panel : .clear, in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(RowStyle(hover: th.panel.opacity(0.5)))
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .padding(.leading, 40)
            }
        }
    }

    /// Quiet sidebar row for app-level things (theme, settings), smaller than the areas.
    private func plainRow(_ label: String, icon: String, right: String?, on: Bool, _ th: Theme,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 14)).foregroundStyle(th.muted).frame(width: 18)
                Text(label).font(.system(size: 15)).foregroundStyle(th.soft)
                Spacer()
                if let right { Text(right).font(.system(size: 12)).foregroundStyle(th.muted) }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(on ? th.panel : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(RowStyle(hover: th.panel.opacity(0.5)))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func iconButton(_ name: String, help: String, _ th: Theme, on: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 13)).foregroundStyle(th.text)
                .frame(width: 30, height: 30)
                .background(on ? th.line : th.panel, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
    }

    private func isOn(_ p: Page) -> Bool {
        if p == page { return true }
        if case .area(let a) = p, case .project(let id) = page { return store.task(id)?.area == a }
        return false
    }

    /// A page in the sidebar: icon and name, no counts (simplify pass). Review keeps its dot for a new review.
    private func item(_ label: String, icon: String, _ p: Page, dot: Bool = false, _ th: Theme) -> some View {
        Button { page = p; selected = nil } label: {
            HStack(spacing: 10) {
                Group {
                    if icon == "robot" { RobotIcon(size: 16) } else { Image(systemName: icon).font(.system(size: 14)) }
                }
                .foregroundStyle(th.text).frame(width: 18)
                Text(label).font(.system(size: 16, weight: .medium)).foregroundStyle(th.text)
                Spacer()
                if dot { Circle().fill(th.text).frame(width: 6, height: 6).help("New review from your AI agent") }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(isOn(p) ? th.panel : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .overview: TodayPage(selected: $selected, page: $page)
        case .all: OverviewPage(selected: $selected, page: $page)
        case .focus: FocusBlock(big: true).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .settings: SettingsView()
        case .review: ReviewPage()
        case .checkout: CheckOutPage()
        case .agent: AgentPage(selected: $selected)
        case .area(let a): AreaPage(area: a, page: $page, selected: $selected)
        case .project(let id):
            if let p = store.task(id) { ProjectPage(project: p, selected: $selected).id(p.id) } else { OverviewPage(selected: $selected, page: $page) }
        }
    }
}

/// All tasks, grouped by project: "All tasks" as the title, then NOW: each project
/// with its title, due date and step bar, only its next task under it (↳) and "Show N more" for the rest;
/// tasks without a project as single rows. Then WAITING as a flat list. Today's tasks are ink, the rest
/// soft. A task opens in place; a project's title opens its page.
struct OverviewPage: View {
    @Environment(\.theme) var th
    @Environment(\.bigLead) var lead
    @EnvironmentObject var store: TaskStore
    @Binding var selected: String?
    @Binding var page: Page
    @State private var expanded: Set<String> = []
    @State private var showWaiting = false

    /// A project with its ready steps (next first), or a task on its own.
    private enum NowGroup: Identifiable {
        case project(TaskItem, [TaskItem])
        case task(TaskItem)
        var id: String { switch self { case .project(let p, _): "p." + p.id; case .task(let t): t.id } }
    }

    var body: some View {
        let plan = store.todayPlan ?? []
        let ready = store.graph.items(in: .now)
        let now = plan.compactMap { id in ready.first { $0.id == id } } + ready.filter { !plan.contains($0.id) }
        let groups = group(now)
        let waiting = store.lane(.waiting) + store.lane(.next)
        let shown = groups.flatMap { g -> [TaskItem] in
            switch g {
            case .task(let t): return [t]
            case .project(let p, let steps): return expanded.contains(p.id) ? steps : Array(steps.prefix(1))
            }
        } + (showWaiting ? waiting : [])
        let openHere = shown.contains { $0.id == selected }
        let old = Dictionary(store.openTooLong().map { ($0.task.id, $0.days) }, uniquingKeysWith: { a, _ in a })
        BigPage(top: 36, d2: true) {
            Text("All tasks").font(.system(size: 56, weight: .semibold)).tracking(BigType.tracking(56, 0.035))
                .foregroundStyle(th.text)
            if let e = store.error {
                Text(e).font(.system(size: 13)).foregroundStyle(th.accent).padding(.top, 8)
            }
            CapsLabel(text: "Now").padding(.top, 52).padding(.bottom, 18)
            if groups.isEmpty {
                Text("Nothing to do right now.").font(.system(size: 17)).foregroundStyle(th.muted)
            }
            VStack(alignment: .leading, spacing: 30) {
                ForEach(groups) { g in
                    switch g {
                    case .task(let t):
                        let inPlan = plan.contains(t.id)
                        BigRow(task: t, size: 34, openSize: 60, status: D2Status.now(t, store, today: inPlan, open: old[t.id]),
                               tone: inPlan ? .ink : .soft, selected: $selected, fade: openHere && selected != t.id,
                               statusWidth: D2Status.width)
                    case .project(let p, let steps):
                        projectGroup(p, steps, plan: plan, openHere: openHere)
                    }
                }
            }
            if !waiting.isEmpty {
                // Folded by default (simplify pass): "WAITING · 4 ▸".
                Button { withAnimation(.easeOut(duration: 0.2)) { showWaiting.toggle() } } label: {
                    HStack(spacing: 8) {
                        CapsLabel(text: "Waiting · \(waiting.count)")
                        Image(systemName: "arrowtriangle.right.fill").font(.system(size: 8))
                            .foregroundStyle(th.hint)
                            .rotationEffect(.degrees(showWaiting ? 90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 48).padding(.bottom, 18)
                .opacity(openHere ? 0.25 : 1)
                if showWaiting {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(waiting) { t in
                            BigRow(task: t, size: 26, openSize: 48, status: D2Status.waiting(t, store), tone: .muted,
                                   selected: $selected, fade: openHere && selected != t.id, statusWidth: D2Status.width)
                        }
                    }
                }
            }
        }
        .overlay(alignment: .bottomLeading) {
            // No area or project: the agent sorts it, as quick capture does without an area.
            AddDock(placeholder: "Add a task") { text in
                Task { _ = await store.capture(text, area: nil, partOf: nil) }
            }
            .padding(.leading, lead + 6).padding(.bottom, 28)
            .opacity(openHere ? 0.25 : 1)
        }
        .animation(.easeOut(duration: 0.3), value: openHere)
        .preference(key: NavIDsKey.self, value: shown.map(\.id))
    }

    /// Ready steps go under their project, in the order they come (today's plan first); the rest stay single.
    private func group(_ items: [TaskItem]) -> [NowGroup] {
        var out: [NowGroup] = []
        var at: [String: Int] = [:]
        for t in items {
            if let p = store.graph.parent(t), store.graph.isProject(p) {
                if let i = at[p.id], case .project(let pp, let steps) = out[i] { out[i] = .project(pp, steps + [t]) }
                else { at[p.id] = out.count; out.append(.project(p, [t])) }
            } else {
                out.append(.task(t))
            }
        }
        return out
    }

    @ViewBuilder private func projectGroup(_ p: TaskItem, _ steps: [TaskItem], plan: [String], openHere: Bool) -> some View {
        let open = expanded.contains(p.id)
        let mine = steps.contains { $0.id == selected }
        VStack(alignment: .leading, spacing: 0) {
            ProjectHead(project: p) { page = .project(p.id); selected = nil }
                .opacity(openHere && !mine ? 0.25 : 1)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(open ? steps : Array(steps.prefix(1))) { t in
                    let inPlan = plan.contains(t.id)
                    HStack(alignment: .top, spacing: 10) {
                        SubtaskConnector().stroke(th.hint, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                            .frame(width: 16, height: 16).padding(.top, 5)
                        BigRow(task: t, size: 24, openSize: 48,
                               status: D2Status.now(t, store, today: inPlan),
                               tone: inPlan ? .ink : .soft, selected: $selected, fade: openHere && selected != t.id,
                               dot: false, statusWidth: D2Status.width)
                    }
                    .padding(.leading, 2)
                }
                if steps.count > 1 {
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) { if open { expanded.remove(p.id) } else { expanded.insert(p.id) } }
                    } label: {
                        Text(open ? "Show less" : "Show \(steps.count - 1) more").font(.system(size: 15)).foregroundStyle(th.muted)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 28)
                    .opacity(openHere && !mine ? 0.25 : 1)
                }
            }
            .padding(.top, 12)
        }
    }
}

/// A project's row in a list (All tasks, Today, area pages): its area square, the title in semibold and
/// the due date in the status column (only when it's within a week or overdue). Step bars are only on the
/// project page (simplify pass). Clicking it opens the project's page.
struct ProjectHead: View {
    @Environment(\.theme) var th
    let project: TaskItem
    var size: CGFloat = 34
    var statusWidth: CGFloat = D2Status.width
    let open: () -> Void

    var body: some View {
        let p = project
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 24) {
                HStack(alignment: .firstTextBaseline, spacing: 18) {
                    TaskMark(color: th.tint(p.area))
                        .alignmentGuide(.firstTextBaseline) { d in d[.bottom] + size * 0.35 - 5 }
                    Text(p.title).font(.system(size: size, weight: .semibold)).tracking(BigType.tracking(size, 0.025))
                        .foregroundStyle(th.text).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, -28)
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(ProjectDue.word(p.due) ?? "").font(.system(size: 17)).foregroundStyle(th.muted).lineLimit(1)
                    .frame(width: statusWidth, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A project's due date outside its page: only when it's within the next 7 days or overdue.
enum ProjectDue {
    /// "overdue", "due today", "due tomorrow", "due Tue" — only within the next 7 days; nil otherwise.
    static func word(_ d: Date?, now: Date = Date()) -> String? {
        guard let d else { return nil }
        let cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: d)).day ?? 0
        if days < 0 { return "overdue" }
        if days == 0 { return "due today" }
        if days == 1 { return "due tomorrow" }
        if days <= 7 { return "due " + d.formatted(.dateTime.weekday(.abbreviated)) }
        return nil
    }
}

/// ↳ before a project's task: down, then right.
struct SubtaskConnector: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + 1, y: r.minY + 1))
        p.addLine(to: CGPoint(x: r.minX + 1, y: r.maxY - 4))
        p.addLine(to: CGPoint(x: r.maxX - 1, y: r.maxY - 4))
        return p
    }
}

/// Small caps section label, like the sidebar's AREAS: PROJECTS, TASKS, NOW, WAITING.
struct CapsLabel: View {
    @Environment(\.theme) var th
    let text: String
    var body: some View {
        Text(text.uppercased()).font(.system(size: 13, weight: .semibold)).tracking(13 * 0.08).foregroundStyle(th.hint)
    }
}

/// The status column on the D2 pages.
@MainActor
enum D2Status {
    static let width: CGFloat = 210

    /// "Tomorrow", "the agent needs you", "Fri", "Open 3 weeks" (not for today's), or empty. Today's tasks
    /// stand out by being ink, not by a word.
    static func now(_ t: TaskItem, _ store: TaskStore, today: Bool, open: Int? = nil) -> String {
        var rest: String?
        if t.ai == .needsYou { rest = "The AI agent needs you" }
        else if let d = t.due {
            let cal = Calendar.current
            rest = cal.isDateInToday(d) ? "Today" : cal.isDateInTomorrow(d) ? "Tomorrow" : Fmt.due(d)
        } else if let open, !today { rest = "Open " + Aging.label(open) }
        return rest ?? ""
    }

    /// "Sam · 3 days", "Tutor · 6 days, over", or "After <blocker>".
    static func waiting(_ t: TaskItem, _ store: TaskStore) -> String {
        if t.status != .waiting, let b = store.graph.openBlockers(t).first { return "After " + b.title }
        let who = t.waitingOn ?? "Someone"
        guard let days = store.waitDays(t) else { return who }
        return who + " · " + Aging.label(days) + (store.waitTooLong(t) ? ", over" : "")
    }

    /// Area page tasks: "Today", the due day, "Waiting on Sam" or "After …".
    static func area(_ t: TaskItem, _ store: TaskStore, today: Bool) -> String {
        if today { return "Today" }
        if t.status == .waiting { return "Waiting on \(t.waitingOn ?? "someone")" }
        if let b = store.graph.openBlockers(t).first { return "After " + b.title }
        if t.ai == .needsYou { return "The AI agent needs you" }
        return t.due.map { DueParse.word($0) } ?? ""
    }
}

/// Area page (design D2): the area's name on its highlighter mark, its projects
/// laid out as on Today and All tasks (square, title, due; the next task under ↳, "Show N more" for the
/// project's other open tasks), then its single tasks. The add box waits as a + at the bottom (N opens it).
struct AreaPage: View {
    @Environment(\.theme) var th
    @Environment(\.bigLead) var lead
    @EnvironmentObject var store: TaskStore
    let area: String
    @Binding var page: Page
    @Binding var selected: String?
    @State private var expanded: Set<String> = []

    private struct ProjectRows: Identifiable {
        let p: TaskItem
        let steps: [TaskItem]
        var id: String { p.id }
    }

    var body: some View {
        let projects = store.graph.projects.filter { $0.area == area }.map { ProjectRows(p: $0, steps: openSteps($0)) }
        let loose = store.graph.looseTasks.filter { $0.area == area }
        let plan = store.todayPlan ?? []
        let shownSteps = projects.flatMap { g in expanded.contains(g.id) ? g.steps : Array(g.steps.prefix(1)) }
        let openHere = (loose + shownSteps).contains { $0.id == selected }
        BigPage(top: 36, d2: true) {
            // The area is the page title, on its highlighter mark (as in the sidebar); the text lines up
            // with the content, so the mark sticks out to the left.
            Text(area).font(.system(size: 56, weight: .semibold)).tracking(BigType.tracking(56, 0.035))
                .foregroundStyle(th.text)
                .padding(.horizontal, 12)
                .background(th.mark(area), in: RoundedRectangle(cornerRadius: 6))
                .padding(.leading, -12)
            if loose.isEmpty && projects.isEmpty {
                Text("Nothing to do here right now.").font(.system(size: 17)).foregroundStyle(th.muted).padding(.top, 36)
            }
            if !projects.isEmpty {
                CapsLabel(text: "Projects").padding(.top, 52).padding(.bottom, 18)
                VStack(alignment: .leading, spacing: 30) {
                    ForEach(projects) { g in
                        projectGroup(g.p, g.steps, plan: plan, openHere: openHere)
                    }
                }
            }
            if !loose.isEmpty {
                CapsLabel(text: "Tasks").padding(.top, projects.isEmpty ? 52 : 56).padding(.bottom, 18)
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(loose) { t in
                        let inPlan = plan.contains(t.id)
                        let ready = store.graph.lane(t) == .now
                        BigRow(task: t, size: 34, openSize: 60, status: D2Status.area(t, store, today: inPlan),
                               tone: ready ? (inPlan ? .ink : .soft) : .muted,
                               selected: $selected, fade: openHere && selected != t.id, statusWidth: D2Status.width)
                    }
                }
            }
        }
        .overlay(alignment: .bottomLeading) {
            // The agent decides whether it's a task or a project.
            AddDock(placeholder: "Add a task or project to \(area)") { text in
                Task { _ = await store.capture(text, area: area, partOf: nil) }
            }
            .padding(.leading, lead + 6).padding(.bottom, 28)
            .opacity(openHere ? 0.25 : 1)
        }
        .animation(.easeOut(duration: 0.3), value: openHere)
        .preference(key: NavIDsKey.self, value: (shownSteps + loose).map(\.id))
    }

    /// The project's open tasks, the next ready one first.
    private func openSteps(_ p: TaskItem) -> [TaskItem] {
        let open = store.graph.steps(of: p).filter { !$0.isDone }
        guard let next = open.first(where: { store.graph.lane($0) == .now }) else { return open }
        return [next] + open.filter { $0.id != next.id }
    }

    @ViewBuilder private func projectGroup(_ p: TaskItem, _ steps: [TaskItem], plan: [String], openHere: Bool) -> some View {
        let open = expanded.contains(p.id)
        let mine = steps.contains { $0.id == selected }
        VStack(alignment: .leading, spacing: 0) {
            ProjectHead(project: p) { page = .project(p.id); selected = nil }
                .opacity(openHere && !mine ? 0.25 : 1)
            if !steps.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(open ? steps : Array(steps.prefix(1))) { t in
                        let inPlan = plan.contains(t.id)
                        let ready = store.graph.lane(t) == .now
                        HStack(alignment: .top, spacing: 10) {
                            SubtaskConnector().stroke(th.hint, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                                .frame(width: 16, height: 16).padding(.top, 5)
                            BigRow(task: t, size: 24, openSize: 48,
                                   status: D2Status.area(t, store, today: inPlan),
                                   tone: ready ? (inPlan ? .ink : .soft) : .muted,
                                   selected: $selected, fade: openHere && selected != t.id,
                                   dot: false, statusWidth: D2Status.width)
                        }
                        .padding(.leading, 2)
                    }
                    if steps.count > 1 {
                        Button {
                            withAnimation(.easeOut(duration: 0.2)) { if open { expanded.remove(p.id) } else { expanded.insert(p.id) } }
                        } label: {
                            Text(open ? "Show less" : "Show \(steps.count - 1) more").font(.system(size: 15)).foregroundStyle(th.muted)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.leading, 28)
                        .opacity(openHere && !mine ? 0.25 : 1)
                    }
                }
                .padding(.top, 12)
            }
        }
    }
}

/// Project page in big type: area, title, "3 of 8 done" and due, one bar segment per step, then the
/// steps still to do with a status column ("Tomorrow", "Waiting on Sam", "After …"). Done steps fold
/// into one "N done" line at the bottom. A step opens in place like a task.
struct ProjectPage: View {
    @Environment(\.theme) var th
    @Environment(\.bigLead) var lead
    @EnvironmentObject var store: TaskStore
    let project: TaskItem
    @Binding var selected: String?
    @State private var showDone = false

    var body: some View {
        let steps = store.graph.steps(of: project)
        let pr = store.graph.progress(project)
        let now = steps.filter { store.graph.lane($0) == .now }
        let waiting = steps.filter { store.graph.lane($0) == .waiting }
        let later = steps.filter { store.graph.lane($0) == .next }
        let done = steps.filter(\.isDone)
        let todo = now + waiting + later
        let shownDone = showDone ? done : []
        let openHere = (todo + shownDone).contains { $0.id == selected }
        BigPage(top: 68) {
            Text(project.area).font(.system(size: 24, weight: .medium)).tracking(BigType.tracking(24, 0.01))
                .foregroundStyle(th.tint(project.area))
            Text(project.title).font(.system(size: 52, weight: .semibold)).tracking(BigType.tracking(52, 0.035))
                .foregroundStyle(th.text).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
            HStack(spacing: 22) {
                Text("\(pr.done) of \(pr.total) done").monospacedDigit()
                if let d = project.due {
                    HStack(spacing: 7) {
                        Image(systemName: "calendar").font(.system(size: 16))
                        Text(DueParse.word(d))
                    }
                }
            }
            .font(.system(size: 17)).foregroundStyle(th.muted)
            .padding(.top, 18)
            HStack(spacing: 6) {
                ForEach(0..<max(pr.total, 1), id: \.self) { i in
                    RoundedRectangle(cornerRadius: 3).fill(i < pr.done ? th.tint(project.area) : th.line).frame(height: 5)
                }
            }
            .frame(maxWidth: 700).padding(.top, 16)
            VStack(alignment: .leading, spacing: 8) {
                if todo.isEmpty {
                    Text("Nothing left to do here.").font(.system(size: 17)).foregroundStyle(th.muted)
                }
                ForEach(todo) { st in
                    BigRow(task: st, size: 40, openSize: 60, status: status(st),
                           tone: store.graph.lane(st) == .now ? .ink : .muted,
                           selected: $selected, fade: openHere && selected != st.id, dot: false)
                }
            }
            .padding(.top, 36)
            if !done.isEmpty {
                Button { withAnimation(.easeOut(duration: 0.2)) { showDone.toggle() } } label: {
                    Text(showDone ? "Hide \(done.count) done" : "\(done.count) done")
                        .font(.system(size: 17)).foregroundStyle(th.muted).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 30)
                if showDone {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(done) { st in
                            BigRow(task: st, size: 28, openSize: 48, tone: .muted,
                                   selected: $selected, fade: openHere && selected != st.id, dot: false)
                        }
                    }
                    .padding(.top, 14)
                }
            }
        }
        .overlay(alignment: .bottomLeading) {
            // A new step of this project (the agent files it under the project): a + at the bottom, N opens it.
            AddDock(placeholder: "Add a step") { text in
                Task { _ = await store.capture(text, area: project.area, partOf: project) }
            }
            .padding(.leading, lead).padding(.bottom, 28)
            .opacity(openHere ? 0.25 : 1)
        }
        .preference(key: NavIDsKey.self, value: (todo + shownDone).map(\.id))
    }

    /// The status column: waiting on whom, after what, or when it's due.
    private func status(_ t: TaskItem) -> String {
        if t.status == .waiting { return "Waiting on \(t.waitingOn ?? "someone")" }
        if let b = store.graph.openBlockers(t).first { return "After " + b.title }
        return t.due.map { DueParse.word($0) } ?? ""
    }
}

/// The sidebar button: icon only, muted, a soft background on hover, no tooltip. ⌘S does the same.
private struct SidebarToggle: View {
    @Environment(\.theme) var th
    let action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            Image(systemName: "sidebar.left").font(.system(size: 15))
                .foregroundStyle(over ? th.text : th.muted)
                .frame(width: 30, height: 30)
                .background(over ? th.line : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .accessibilityLabel("Sidebar")
    }
}
