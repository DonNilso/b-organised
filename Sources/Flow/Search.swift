import SwiftUI

/// ⌘K search over what Flow already has loaded: pages, areas, projects and tasks. No Notion call.
@MainActor
final class SearchModel: ObservableObject {
    enum Filter: String, CaseIterable { case all = "All", area = "Areas", project = "Projects", task = "Tasks" }
    enum Kind: Int { case page, area, project, task }

    struct Hit: Identifiable {
        var id: String
        var kind: Kind
        var title: String
        var area: String?
        var sub: String?
        var right: String
        var laneRank = 0
        var page: Page?
        var hay: String
    }

    @Published var open = false
    @Published var query = "" { didSet { sel = 0 } }
    @Published var filter: Filter = .all { didSet { sel = 0 } }
    @Published var sel = 0

    private static let recentKey = "searchRecent"
    static var recent: [String] {
        get { Config.defaults.stringArray(forKey: recentKey) ?? [] }
        set { Config.defaults.set(Array(newValue.prefix(5)), forKey: recentKey) }
    }
    static func opened(_ id: String) { recent = [id] + recent.filter { $0 != id } }

    func show() { query = ""; filter = .all; sel = 0; open = true }
    func close() { open = false }

    func cycle(_ d: Int) {
        let all = Filter.allCases
        filter = all[(all.firstIndex(of: filter)! + d + all.count) % all.count]
    }

    var words: [String] { query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init) }

    /// Every typed word must appear; a match at the start of a word counts more.
    static func score(_ hay: String, _ words: [String]) -> Int? {
        var s = 0
        for w in words {
            guard let r = hay.range(of: w) else { return nil }
            let atStart = r.lowerBound == hay.startIndex || " :,-/(".contains(hay[hay.index(before: r.lowerBound)])
            s += atStart ? 3 : 1
        }
        return s
    }

    func results(_ store: TaskStore) -> [Hit] {
        let all = items(store)
        let f = filter
        let ok: (Hit) -> Bool = { h in
            switch f {
            case .all: return true
            case .area: return h.kind == .area
            case .project: return h.kind == .project
            case .task: return h.kind == .task
            }
        }
        let words = self.words
        if words.isEmpty {
            if filter == .all || filter == .task {
                let byID = Dictionary(all.filter { $0.kind == .task }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                return Self.recent.compactMap { byID[$0] }
            }
            return Array(all.filter(ok).prefix(30))
        }
        return all.filter(ok).compactMap { h in Self.score(h.hay, words).map { (h, $0) } }
            .sorted { a, b in
                if a.0.kind != b.0.kind { return a.0.kind.rawValue < b.0.kind.rawValue }
                if a.0.laneRank != b.0.laneRank { return a.0.laneRank < b.0.laneRank }
                if a.1 != b.1 { return a.1 > b.1 }
                return a.0.title.localizedCompare(b.0.title) == .orderedAscending
            }
            .prefix(8).map(\.0)
    }

    private func items(_ store: TaskStore) -> [Hit] {
        let g = store.graph
        var out: [Hit] = [
            Hit(id: "page.today", kind: .page, title: "Today", right: "", page: .overview, hay: "today overview plan"),
            Hit(id: "page.all", kind: .page, title: "All tasks", right: "", page: .all, hay: "all tasks"),
            Hit(id: "page.review", kind: .page, title: "Review", right: "", page: .review, hay: "review"),
            Hit(id: "page.settings", kind: .page, title: "Settings", right: "", page: .settings, hay: "settings"),
        ]
        if Config.hasAgent {
            out.insert(Hit(id: "page.agent", kind: .page, title: "AI agent", right: "", page: .agent, hay: "ai agent"), at: 3)
        }
        out += store.areas.map { a in
            Hit(id: "area." + a, kind: .area, title: a, area: a, right: "", page: .area(a), hay: a.lowercased())
        }
        let monthAgo = Date().addingTimeInterval(-30 * 86_400)
        for t in store.tasks where !t.external {
            if t.isDone, (t.edited ?? .distantPast) < monthAgo { continue }
            let parent = g.parent(t)
            let waiting = t.status == .waiting ? t.waitingOn.map { "waiting on " + $0 } : nil
            let hay = [t.title, parent?.title ?? "", t.area, waiting ?? ""].joined(separator: " ").lowercased()
            if g.isProject(t) {
                let steps = g.steps(of: t)
                out.append(Hit(id: t.id, kind: .project, title: t.title, area: t.area, sub: "project",
                               right: "\(steps.filter(\.isDone).count) of \(steps.count)",
                               laneRank: t.isDone ? 3 : 0, page: .project(t.id), hay: hay))
            } else {
                var rank = 2
                if t.isDone { rank = 3 } else if g.lane(t) == .now { rank = 0 } else if g.lane(t) == .next { rank = 1 }
                out.append(Hit(id: t.id, kind: .task, title: t.title, area: t.area, sub: waiting ?? parent?.title,
                               right: t.isDone ? "Done" : Fmt.due(t.due), laneRank: rank, hay: hay))
            }
        }
        return out
    }
}

/// The ⌘K box: dropped in at the top of the window like quick capture, over the page dimmed behind it.
struct SearchBox: View {
    @Environment(\.theme) var th
    @EnvironmentObject var store: TaskStore
    @ObservedObject var model: SearchModel
    let go: (SearchModel.Hit, Bool) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let hits = model.results(store)
        ZStack(alignment: .top) {
            Color.black.opacity(th.dark ? 0.45 : 0.25).ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { model.close() }
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass").font(.system(size: 15)).foregroundStyle(th.muted)
                    TextField("Search tasks, projects, areas", text: $model.query)
                        .textFieldStyle(.plain).font(.system(size: 18)).foregroundStyle(th.text)
                        .focused($focused)
                    KeyCap("esc")
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
                divider
                HStack(spacing: 4) {
                    ForEach(SearchModel.Filter.allCases, id: \.self) { f in
                        Button { model.filter = f; focused = true } label: {
                            Text(f.rawValue).font(.system(size: 13))
                                .foregroundStyle(model.filter == f ? th.text : th.muted)
                                .padding(.horizontal, 12).frame(height: 28)
                                .background(model.filter == f ? th.panel : .clear, in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    KeyCap("tab")
                    Text("switch").font(.system(size: 12)).foregroundStyle(th.muted)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                divider
                list(hits)
                divider
                HStack(spacing: 20) {
                    hint(KeyCaps("↑", "↓"), "move")
                    hint(KeyCap("↩"), "open")
                    hint(KeyCaps("⌘", "↩"), "start focus")
                    Spacer()
                }
                .padding(.horizontal, 18).padding(.vertical, 10)
            }
            .frame(maxWidth: 640)
            .background(th.card, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(th.line))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(th.dark ? 0.45 : 0.15), radius: 25, y: 20)
            .padding(.horizontal, 16).padding(.top, 56)
        }
        .onAppear { focused = true }
    }

    private var divider: some View { Rectangle().fill(th.line).frame(height: 1) }

    private func hint<K: View>(_ keys: K, _ label: String) -> some View {
        HStack(spacing: 7) { keys; Text(label).font(.system(size: 12)).foregroundStyle(th.muted) }
    }

    @ViewBuilder private func list(_ hits: [SearchModel.Hit]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.words.isEmpty && (model.filter == .all || model.filter == .task) {
                Text("Recent").font(.system(size: 12)).foregroundStyle(th.muted)
                    .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 4)
            }
            if hits.isEmpty {
                Text(model.words.isEmpty ? "Tasks you open show up here."
                     : "Nothing matches. Tasks done more than a month ago aren't searched.")
                    .font(.system(size: 14)).foregroundStyle(th.muted)
                    .padding(.horizontal, 12).padding(.vertical, 18)
            }
            ScrollViewReader { proxy in
                FitScroll(max: 8 * 40) {
                    VStack(spacing: 0) {
                        ForEach(Array(hits.enumerated()), id: \.element.id) { i, h in
                            row(h, on: i == model.sel).id(i)
                                .onTapGesture { model.sel = i; go(h, false) }
                        }
                    }
                }
                .onChange(of: model.sel) { _, s in proxy.scrollTo(s) }
            }
        }
        .padding(6)
        .onChange(of: hits.count) { _, n in if model.sel >= n { model.sel = max(n - 1, 0) } }
    }

    private func row(_ h: SearchModel.Hit, on: Bool) -> some View {
        HStack(spacing: 12) {
            Group {
                switch h.kind {
                case .page: Text("Page").font(.system(size: 12)).foregroundStyle(th.muted)
                case .area:
                    Text("Area").font(.system(size: 12, weight: .medium)).foregroundStyle(th.text)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(th.mark(h.area ?? ""), in: RoundedRectangle(cornerRadius: 3))
                case .project, .task: AreaMark(area: h.area ?? "", size: 12)
                }
            }
            .frame(width: 92, alignment: .leading)
            HStack(spacing: 8) {
                Text(highlighted(h.title)).font(.system(size: 15)).lineLimit(1)
                if let sub = h.sub, !sub.isEmpty {
                    Text(sub).font(.system(size: 13)).foregroundStyle(th.muted).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(h.right).font(.system(size: 13).monospacedDigit()).foregroundStyle(th.muted)
        }
        .padding(.horizontal, 12).frame(height: 40)
        .background(on ? th.panel : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }

    /// The title with each typed word's first match in bold.
    private func highlighted(_ title: String) -> AttributedString {
        var a = AttributedString(title)
        a.foregroundColor = th.soft
        for w in model.words {
            if let r = a.range(of: w, options: .caseInsensitive) {
                a[r].foregroundColor = th.text
                a[r].font = .system(size: 15, weight: .semibold)
            }
        }
        return a
    }
}
