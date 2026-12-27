import SwiftUI

/// Settings as a quiet page: grouped boxes, one setting per row, label left and control right.
/// Everything saves as you go; secrets save when you press Return or Save.
struct SettingsView: View {
    @EnvironmentObject var store: TaskStore
    var onSaved: (() -> Void)? = nil
    @State private var me = Config.myUserID
    @State private var reviews = Config.reviewsDataSourceID
    @State private var reflections = Config.reflectionsDataSourceID
    @State private var focusSessions = Config.focusSessionsDataSourceID
    @State private var plans = Config.plansDataSourceID
    @State private var hook = Config.agentURL
    @State private var sources = Config.sources
    @State private var openSource: String?
    @State private var setupPage = ""
    @State private var addLink = ""
    @State private var notionBusy = false
    @State private var notionNote: String?
    @State private var people: [NotionSetup.Person] = []
    @State private var keys: [String: String] = [:]
    @State private var autoVoice = VoiceInput.autoVoice
    @State private var voiceLanguage = VoiceInput.language
    @State private var notionChanged = false
    @State private var hasToken = !Config.notionToken.isEmpty
    @State private var hasSecret = !Config.agentSecret.isEmpty
    @State private var waitLimit = Config.waitLimitDays
    @State private var sites = SiteBlock.sites
    @State private var blockOn = SiteBlock.enabled
    @State private var blockReady = SiteBlock.installed
    @State private var blockOutdated = SiteBlock.outdated
    @State private var newSite = ""
    @State private var siteNote: String?
    @State private var setupError: String?

    private var th: Theme { Theme(dark: store.dark, areaColors: store.areaColors) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Settings").font(.system(size: 26, weight: .semibold)).foregroundStyle(th.text)

                section("LOOK") {
                    row("Theme", last: true) {
                        Segmented(options: ["Dark", "Light"], selection: Binding(
                            get: { store.dark ? "Dark" : "Light" }, set: { store.dark = $0 == "Dark" }))
                    }
                }
                section("AREAS") {
                    let areas = Config.areas + store.areas.filter { !Config.areas.contains($0) }
                    ForEach(Array(areas.enumerated()), id: \.element) { i, a in
                        HStack(spacing: 20) {
                            AreaMark(area: a, size: 15)
                            Spacer(minLength: 12)
                            AreaSwatches(current: AreaColor.of(a, in: store.areaColors), size: 20) { store.setColor($0, for: a) }
                        }
                        .padding(.horizontal, 20).padding(.vertical, 10)
                        .frame(minHeight: 56)
                        .overlay(alignment: .bottom) {
                            if i < areas.count - 1 { Rectangle().fill(th.line.opacity(0.6)).frame(height: 1) }
                        }
                    }
                }
                section("WAITING") {
                    row("Follow up after", hint: "A wait this long fills its clock mark, and the AI agent adds a follow-up task", last: true) {
                        Dropdown(value: Aging.label(waitLimit),
                                 options: [2, 3, 5, 7].map { (String($0), Aging.label($0)) },
                                 pick: { waitLimit = Int($0) ?? 3; Config.waitLimitDays = waitLimit })
                    }
                }
                section("CAPTURE") {
                    row("Shortcut", hint: "Opens quick capture from anywhere") {
                        KeyCaps("⌥", "Space")
                    }
                    row("Auto voice", hint: "Starts listening when quick capture opens") {
                        Switch(on: $autoVoice)
                    }
                    row("Voice language", last: true) {
                        Dropdown(value: languages.first { $0.0 == voiceLanguage }?.1 ?? "Same as Mac",
                                 options: languages, pick: { voiceLanguage = $0 })
                    }
                }
                section("BLOCKED WEBSITES") {
                    row("Block while focusing",
                        hint: setupError ?? (blockReady ? "In every browser, until the focus session ends"
                                                        : "Needs your Mac password once, to change the hosts file")) {
                        if !blockReady { SmallButton(label: "Set up", primary: true, action: setUpBlocking) }
                        else if blockOutdated { SmallButton(label: "Update", action: setUpBlocking) }
                        else { Switch(on: $blockOn) }
                    }
                    ForEach(sites, id: \.self) { site in
                        HStack(spacing: 20) {
                            Text(site).font(.system(size: 15)).foregroundStyle(th.text)
                            Spacer(minLength: 12)
                            Button { SiteBlock.remove(site); sites = SiteBlock.sites } label: {
                                Image(systemName: "xmark").font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(th.muted).frame(width: 26, height: 26).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(site)")
                        }
                        .padding(.horizontal, 20).padding(.vertical, 6)
                        .frame(minHeight: 44)
                        .overlay(alignment: .bottom) { Rectangle().fill(th.line.opacity(0.6)).frame(height: 1) }
                    }
                    HStack(spacing: 12) {
                        Image(systemName: "plus").font(.system(size: 12, weight: .medium)).foregroundStyle(th.muted)
                        TextField("", text: $newSite, prompt: Text("Add a website").foregroundStyle(th.muted))
                            .textFieldStyle(.plain).font(.system(size: 15)).foregroundStyle(th.text)
                            .onSubmit(addSite)
                            .onChange(of: newSite) { _, _ in siteNote = nil }
                        if let siteNote { Text(siteNote).font(.system(size: 12)).foregroundStyle(th.muted) }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 6)
                    .frame(minHeight: 48)
                }
                section("KEYBOARD") {
                    row("Search", hint: "Tasks, projects, areas and pages") { KeyCaps("⌘", "K") }
                    row("Jump to an area", hint: "G, then the letter. G H goes to Today, G R to Review.", last: true) {
                        HStack(spacing: 16) {
                            ForEach(store.areas, id: \.self) { a in
                                HStack(spacing: 7) {
                                    Text(AreaMark.short(a)).font(.system(size: 13)).foregroundStyle(th.tint(a))
                                    KeyCap("G")
                                    TextField("", text: Binding(
                                        get: { (keys[a] ?? "").uppercased() },
                                        set: { keys[a] = String($0.lowercased().filter(\.isLetter).suffix(1)); saveKeys() }))
                                        .textFieldStyle(.plain)
                                        .font(.system(size: 12, weight: .medium))
                                        .multilineTextAlignment(.center)
                                        .frame(width: 22, height: 22)
                                        .background(th.bg, in: RoundedRectangle(cornerRadius: 5))
                                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(th.line))
                                }
                            }
                        }
                    }
                }
                section("NOTION") {
                    row("Integration token", hint: "From notion.so/profile/integrations") {
                        SecretField(saved: hasToken) { Config.notionToken = $0; hasToken = true; notionChanged = true; reload() }
                    }
                    if sources.isEmpty {
                        row("Set up", hint: "Share an empty Notion page with your integration and paste its link. "
                                            + "The app makes its databases there.") {
                            HStack(spacing: 8) {
                                Field(text: $setupPage, mono: true, prompt: "Page link", width: 220)
                                SmallButton(label: notionBusy ? "Creating…" : "Create databases", primary: true, action: createDatabases)
                            }
                        }
                    }
                    ForEach($sources) { $s in
                        row(s.name, hint: s.assignee == nil ? "Tasks database" : "Shared database, only tasks assigned to me") {
                            HStack(spacing: 8) {
                                SmallButton(label: openSource == s.id ? "Done" : "Columns") {
                                    openSource = openSource == s.id ? nil : s.id
                                }
                                SmallButton(label: "Remove") { sources.removeAll { $0.id == s.id } }
                            }
                        }
                        if openSource == s.id { columns($s) }
                    }
                    row(sources.isEmpty ? "Or use a database you have" : "Add a database",
                        hint: notionNote ?? "Paste a database link; columns are matched by name") {
                        HStack(spacing: 8) {
                            Field(text: $addLink, mono: true, prompt: "Database link", width: 220)
                            SmallButton(label: notionBusy ? "Reading…" : "Add", action: addDatabase)
                        }
                    }
                    if sources.contains(where: { $0.assignee != nil }) {
                        row("Me in Notion", hint: "Who \"assigned to me\" means") {
                            if people.isEmpty { Field(text: $me, mono: true, prompt: "Notion user id") }
                            else {
                                Dropdown(value: people.first { $0.id.notionID == me.notionID }?.name ?? "Pick yourself",
                                         options: people.map { ($0.id, $0.name) }, pick: { me = $0 })
                            }
                        }
                    }
                    row("Day plans database", hint: "Optional: today's plan, so your agent can see and set it") {
                        Field(text: $plans, mono: true) }
                    row("Focus sessions database", hint: "Optional: every focus session, live") {
                        Field(text: $focusSessions, mono: true) }
                    row("Reflections database", hint: "Optional: what you write when a task is done") {
                        Field(text: $reflections, mono: true) }
                    row("Reviews database", hint: "Optional: your agent's daily and weekly reviews", last: true) {
                        Field(text: $reviews, mono: true) }
                }
                section("AI AGENT") {
                    row("Webhook URL", hint: "Optional. Without one, captures go straight into Notion and the agent's parts stay hidden") {
                        Field(text: $hook, mono: true)
                    }
                    row("Shared secret", hint: "Sent as Authorization: Bearer", last: true) {
                        SecretField(saved: hasSecret) { Config.agentSecret = $0 }
                    }
                }
            }
            .padding(.horizontal, 64).padding(.top, 72).padding(.bottom, 150)
            .frame(maxWidth: 860, alignment: .leading)
        }
        .environment(\.theme, th)
        .preferredColorScheme(store.dark ? .dark : .light)
        .background(th.bg)
        .onAppear { keys = Keys.letters(for: store.areas) }
        .onChange(of: autoVoice) { _, on in VoiceInput.autoVoice = on }
        .onChange(of: blockOn) { _, on in SiteBlock.enabled = on }
        .onChange(of: voiceLanguage) { _, l in VoiceInput.language = l }
        .onChange(of: hook) { _, v in Config.agentURL = v.trimmingCharacters(in: .whitespacesAndNewlines) }
        .onChange(of: me) { _, v in Config.myUserID = v.trimmingCharacters(in: .whitespacesAndNewlines); notionChanged = true }
        .onChange(of: reviews) { _, v in Config.reviewsDataSourceID = v.trimmingCharacters(in: .whitespacesAndNewlines); notionChanged = true }
        .onChange(of: reflections) { _, v in Config.reflectionsDataSourceID = v.trimmingCharacters(in: .whitespacesAndNewlines) }
        .onChange(of: focusSessions) { _, v in Config.focusSessionsDataSourceID = v.trimmingCharacters(in: .whitespacesAndNewlines) }
        .onChange(of: plans) { _, v in Config.plansDataSourceID = v.trimmingCharacters(in: .whitespacesAndNewlines) }
        .onChange(of: sources) { _, v in Config.sources = v; notionChanged = true }
        .task(id: sources.contains { $0.assignee != nil }) { await loadPeople() }
        .onDisappear { if notionChanged { reload() } }
    }

    private let languages: [(String, String)] = [("", "Same as Mac"), ("en-GB", "English (UK)"),
                                                  ("en-US", "English (US)"), ("de-DE", "Deutsch")]

    private func addSite() {
        guard !newSite.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        if SiteBlock.add(newSite) { newSite = ""; sites = SiteBlock.sites } else { siteNote = "Not a website" }
    }

    /// Asks for the Mac password (macOS's own prompt) and installs the helper.
    private func setUpBlocking() {
        setupError = SiteBlock.install()
        blockReady = SiteBlock.installed
        blockOutdated = SiteBlock.outdated
    }

    /// The column names of one database, editable; shown under it after "Columns".
    @ViewBuilder private func columns(_ s: Binding<SourceMapping>) -> some View {
        let opt: (WritableKeyPath<SourceMapping, String?>, String) -> Binding<String> = { kp, fallback in
            Binding(get: { s.wrappedValue[keyPath: kp] ?? fallback },
                    set: { s.wrappedValue[keyPath: kp] = $0.isEmpty ? nil : $0 })
        }
        VStack(spacing: 0) {
            colRow("Title", s.title)
            colRow("Status", s.status)
            colRow("Area (select)", opt(\.area, ""))
            colRow("Due", s.due)
            colRow("Waiting on", s.waitingOn)
            colRow("Parent task", s.parent)
            colRow("Blocked by", s.blockedBy)
            colRow("Time spent", s.minutes)
            colRow("Notes", s.notes)
            colRow("Assigned to (shared databases)", opt(\.assignee, ""))
            colRow("AI agent", opt(\.agent, "AI agent"))
            colRow("AI agent note", opt(\.agentNote, "AI agent note"))
        }
        .padding(.vertical, 6)
        .background(th.panel.opacity(0.5))
        .overlay(alignment: .bottom) { Rectangle().fill(th.line.opacity(0.6)).frame(height: 1) }
    }

    private func colRow(_ label: String, _ text: Binding<String>) -> some View {
        HStack(spacing: 20) {
            Text(label).font(.system(size: 13)).foregroundStyle(th.muted)
            Spacer(minLength: 12)
            Field(text: text, width: 240)
        }
        .padding(.horizontal, 32).padding(.vertical, 4)
    }

    /// Makes every database under the pasted page and switches the app to them.
    private func createDatabases() {
        guard !notionBusy else { return }
        guard let page = NotionSetup.pageID(setupPage) else { notionNote = "Paste the link of a Notion page"; return }
        notionBusy = true; notionNote = nil
        Task {
            defer { notionBusy = false }
            do {
                let made = try await NotionSetup.createAll(NotionClient(token: Config.notionToken), page: page)
                NotionSetup.use(made)
                sources = Config.sources
                plans = made.plans; focusSessions = made.focusSessions
                reflections = made.reflections; reviews = made.reviews
                setupPage = ""
                notionNote = "Made Tasks, Day plans, Focus sessions, Reflections and Reviews"
                reload()
            } catch {
                notionNote = error.localizedDescription
            }
        }
    }

    /// Reads an existing database's columns and adds it.
    private func addDatabase() {
        guard !notionBusy, !addLink.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        notionBusy = true; notionNote = nil
        Task {
            defer { notionBusy = false }
            do {
                let (m, areas) = try await NotionSetup.detect(NotionClient(token: Config.notionToken), addLink)
                guard !sources.contains(where: { $0.dataSourceID.notionID == m.dataSourceID.notionID }) else {
                    notionNote = "That database is already added"; return
                }
                sources.append(m)
                Config.areas = (Config.areas + areas + [m.fixedArea].compactMap { $0 }).uniqued()
                addLink = ""
                openSource = m.id
                notionNote = "Added \(m.name). Check its columns below"
            } catch {
                notionNote = error.localizedDescription
            }
        }
    }

    private func loadPeople() async {
        guard sources.contains(where: { $0.assignee != nil }), !Config.notionToken.isEmpty else { return }
        people = (try? await NotionSetup.people(NotionClient(token: Config.notionToken))) ?? []
    }

    /// Keep only letters that differ from the automatic ones, so new areas still get a sensible default.
    private func saveKeys() {
        let auto: [String: String] = { let c = Keys.custom; Keys.custom = [:]; defer { Keys.custom = c }; return Keys.letters(for: store.areas) }()
        Keys.custom = keys.filter { k, v in v.count == 1 && !Keys.overview.contains(v) && auto[k] != v }
    }

    private func reload() {
        notionChanged = false
        Task { await store.refresh(); onSaved?() }
    }

    // MARK: Layout pieces

    @ViewBuilder private func section<C: View>(_ title: String, @ViewBuilder _ rows: () -> C) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).tracking(0.8).foregroundStyle(th.muted)
            .padding(.top, 34).padding(.bottom, 10)
        VStack(spacing: 0) { rows() }
            .background(th.card, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(th.line.opacity(0.8)))
    }

    private func row<C: View>(_ label: String, hint: String? = nil, last: Bool = false,
                              @ViewBuilder _ control: () -> C) -> some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.system(size: 15)).foregroundStyle(th.text)
                if let hint { Text(hint).font(.system(size: 12)).foregroundStyle(th.muted) }
            }
            Spacer(minLength: 12)
            control()
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .frame(minHeight: 56)
        .overlay(alignment: .bottom) { if !last { Rectangle().fill(th.line.opacity(0.6)).frame(height: 1) } }
    }
}

// MARK: Controls in the app's own style

private struct Field: View {
    @Environment(\.theme) var th
    @Binding var text: String
    var mono = false
    var prompt = ""
    var width: CGFloat = 320
    var body: some View {
        TextField("", text: $text, prompt: Text(prompt).foregroundStyle(th.muted))
            .textFieldStyle(.plain)
            .font(mono ? .system(size: 12, design: .monospaced) : .system(size: 13))
            .foregroundStyle(th.text)
            .padding(.horizontal, 12)
            .frame(width: width, height: 32)
            .background(th.panel, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(th.line))
    }
}

/// Shows "Saved" with a Replace button; replacing opens a secure field that saves on Return.
private struct SecretField: View {
    @Environment(\.theme) var th
    let saved: Bool
    let save: (String) -> Void
    @State private var editing = false
    @State private var value = ""
    @State private var justSaved = false

    var body: some View {
        if editing || !saved && !justSaved {
            HStack(spacing: 8) {
                SecureField("Paste here", text: $value)
                    .textFieldStyle(.plain).font(.system(size: 13))
                    .padding(.horizontal, 12)
                    .frame(width: 236, height: 32)
                    .background(th.panel, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(th.line))
                    .onSubmit(commit)
                SmallButton(label: "Save", primary: true, action: commit)
            }
        } else {
            HStack(spacing: 10) {
                Text("Saved").font(.system(size: 13)).foregroundStyle(th.muted)
                SmallButton(label: "Replace") { editing = true }
            }
        }
    }

    private func commit() {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !v.isEmpty else { editing = false; return }
        save(v)
        value = ""; editing = false; justSaved = true
    }
}

struct SmallButton: View {
    @Environment(\.theme) var th
    let label: String
    var primary = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label).font(.system(size: 13, weight: primary ? .semibold : .regular))
                .foregroundStyle(primary ? th.bg : th.text)
                .fixedSize()
                .padding(.horizontal, 12).frame(height: 32)
                .background(primary ? th.text : .clear, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(primary ? .clear : th.line))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct Segmented: View {
    @Environment(\.theme) var th
    let options: [String]
    @Binding var selection: String
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { o in
                Button { selection = o } label: {
                    Text(o).font(.system(size: 13)).foregroundStyle(selection == o ? th.text : th.muted)
                        .padding(.horizontal, 14).frame(height: 26)
                        .background(selection == o ? th.line : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(th.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(th.line))
    }
}

private struct Switch: View {
    @Environment(\.theme) var th
    @Binding var on: Bool
    var body: some View {
        Button { withAnimation(.easeOut(duration: 0.15)) { on.toggle() } } label: {
            Capsule().fill(on ? th.text : th.line)
                .frame(width: 38, height: 22)
                .overlay(alignment: on ? .trailing : .leading) {
                    Circle().fill(on ? th.bg : th.muted).frame(width: 16, height: 16).padding(3)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct Dropdown: View {
    @Environment(\.theme) var th
    let value: String
    let options: [(String, String)]
    let pick: (String) -> Void
    var body: some View {
        Menu {
            ForEach(options, id: \.0) { o in Button(o.1) { pick(o.0) } }
        } label: {
            HStack(spacing: 8) {
                Text(value).font(.system(size: 13)).foregroundStyle(th.text)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(th.muted)
            }
            .padding(.horizontal, 12)
            .frame(width: 180, height: 32)
            .background(th.panel, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(th.line))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

