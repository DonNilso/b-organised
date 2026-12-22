import SwiftUI

/// One task line. Fixed columns so text lines up: [area 76] [title] [due 52].
struct TaskRow: View {
    @Environment(\.theme) var th
    @EnvironmentObject var store: TaskStore
    let task: TaskItem
    var detail: String? = nil
    var showArea = true

    var body: some View {
        HStack(spacing: 10) {
            if showArea { AreaMark(area: task.area).frame(width: 76, alignment: .leading) }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 10) {
                    Text(task.title).font(.system(size: 13)).foregroundStyle(th.text).lineLimit(1)
                    if task.followUpFor != nil { FollowUpBadge() }
                }
                if let sub = detail ?? store.graph.parent(task)?.title {
                    Text(sub).font(.system(size: 11)).foregroundStyle(th.muted).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if store.focus?.taskID == task.id {
                Circle().fill(th.accent).frame(width: 6, height: 6)
            }
            if let d = store.waitDays(task) {
                AgeChip(text: Aging.label(d), filled: d >= Config.waitLimitDays)
            } else {
                Text(Fmt.due(task.due))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(task.dueSoon ? th.accent : th.muted)
                    .frame(width: 52, alignment: .trailing)
            }
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }
}

/// Second line for Next and Waiting rows.
@MainActor func laneDetail(_ t: TaskItem, _ store: TaskStore) -> String? {
    if t.status == .waiting {
        return "Waiting on \(t.waitingOn ?? "someone")"
    }
    let b = store.graph.openBlockers(t).map(\.title)
    return b.isEmpty ? nil : "After: " + b.joined(separator: ", ")
}

/// The task card: area and project, name and description on the left, due and waiting as chips in the
/// top right corner, the actions below, and a faint row with the keys at the bottom.
/// Quick edits (D due, W waiting, E edit) go straight to Notion; ⌘Z undoes the last one.
struct TaskDetail: View {
    @Environment(\.theme) var th
    @EnvironmentObject var store: TaskStore
    @EnvironmentObject var edit: QuickEdit
    let task: TaskItem
    /// Big type: the open task in place, title at this size. nil = the card (All tasks, area pages).
    var big: CGFloat? = nil
    var bigDot = true
    var onClose: (() -> Void)? = nil

    enum Input { case none, note, reflect, agent }
    @State private var input: Input = .none
    @State private var text = ""
    @State private var flash = ""
    @State private var newTitle = ""
    @State private var newNotes = ""
    @FocusState private var focused: Bool
    @FocusState private var titleFocused: Bool

    private var editing: Bool { edit.editing == task.id }
    private var fieldOpen: Bool { edit.field != nil && edit.taskID == task.id }
    private var waiting: Bool { task.status == .waiting }

    var body: some View {
        Group {
            if let size = big { bigLayout(size) } else { card }
        }
        .onExitCommand { onClose?() }
        .onAppear { takeFinish(); takeNote(); takeHand(); if editing { loadEdit() } }
        .onChange(of: edit.finishing) { _, _ in takeFinish() }
        .onChange(of: edit.noting) { _, _ in takeNote() }
        .onChange(of: edit.handing) { _, _ in takeHand() }
        .onChange(of: edit.editing) { _, id in if id == task.id { loadEdit() } }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            if waiting {
                WaitStrip(who: task.waitingOn ?? "someone", days: store.waitDays(task) ?? 0)
                    .padding(.horizontal, -24).padding(.top, -22).padding(.bottom, 18)
            }
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 0) {
                    if !editing {
                        PencilButton { startEditing() }.padding(.leading, -5).padding(.top, -4).padding(.bottom, 6)
                    }
                    HStack(spacing: 0) {
                        Text(task.area).fontWeight(.medium).foregroundStyle(th.tint(task.area))
                        if let p = store.graph.parent(task) { Text(" · " + p.title).foregroundStyle(th.muted) }
                    }
                    .font(.system(size: 12)).lineLimit(1)
                    if editing {
                        TextField("Title", text: $newTitle)
                            .textFieldStyle(.plain).font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(th.text)
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(th.bg, in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(th.line))
                            .focused($titleFocused)
                            .onSubmit(saveEdit)
                            .padding(.top, 4)
                    } else {
                        Text(task.title).font(.system(size: 24, weight: .semibold)).tracking(-0.2)
                            .foregroundStyle(th.text).fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                chips
            }
            if editing {
                notesEditor.padding(.top, 12)
            } else if let n = task.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty {
                Text(n).font(.system(size: 14)).foregroundStyle(th.muted).lineSpacing(2)
                    .lineLimit(3).frame(maxWidth: 560, alignment: .leading).padding(.top, 12)
            }
            if task.aiBusy || AINoteLine.shows(task) {
                HStack(spacing: 10) {
                    AILabel()
                    AIBubble(text: task.aiNote ?? (task.ai == .queued ? "Queued, I'll start shortly." : "On it."),
                             needsYou: task.ai == .needsYou)
                }
                .padding(.top, 12)
            }
            if fieldOpen { QuickEditField(edit: edit, task: task).padding(.top, 14) }
            if input != .none { inputBox.padding(.top, 14) }
            actions.padding(.top, 20)
            keyRow.padding(.top, 18)
        }
        .padding(.horizontal, 24).padding(.top, 22)
        .background(th.raised)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(th.line))
        .shadow(color: .black.opacity(th.dark ? 0.5 : 0.12), radius: 24, y: 12)
    }

    // MARK: Corner

    private var chips: some View {
        HStack(spacing: 6) {
            Button { edit.open(.due, task.id) } label: {
                chip(task.due.map { "Due " + DueParse.word($0) } ?? "No due date",
                     color: task.due == nil ? th.faint : th.accent)
            }
            .buttonStyle(.plain).help("Change the due date (D)")
            if !waiting, let b = store.graph.openBlockers(task).first {
                chip("After " + b.title, color: th.soft)
            }
        }
        .fixedSize()
    }

    private func chip(_ s: String, color: Color) -> some View {
        Text(s).font(.system(size: 12)).foregroundStyle(color).lineLimit(1)
            .padding(.horizontal, 9).padding(.vertical, 3)
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(th.line))
            .contentShape(Rectangle())
    }

    // MARK: Actions

    private var actions: some View {
        HStack(spacing: 8) {
            if store.focus?.taskID == task.id {
                cardButton(store.focus?.paused == true ? "Resume" : "Pause", primary: true) { store.togglePause() }
                cardButton("Stop") { Task { await store.stop() }; open(.note) }
            } else {
                cardButton("Start", primary: true) { Task { await store.start(task) } }
            }
            cardButton("Done") { open(.reflect) }
            if !flash.isEmpty { Text(flash).font(.system(size: 11)).foregroundStyle(th.muted).padding(.leading, 6) }
            Spacer()
            if waiting {
                cardButton("Ready again") { let t = task; Task { await store.readyAgain(t) } }
            } else {
                cardButton("Waiting") { edit.open(.waiting, task.id) }
            }
            cardButton("Note") { open(.note) }
            if task.aiBusy || task.ai == .needsYou {
                cardButton("Take back") { Task { await store.takeBack(task) } }
            } else if Config.hasAgent {
                Button { open(.agent) } label: {
                    HStack(spacing: 6) {
                        RobotIcon(size: 14)
                        Text("Hand to AI").font(.system(size: 13))
                    }
                    .foregroundStyle(th.text)
                    .padding(.horizontal, 13).padding(.vertical, 7)
                    .background(th.panel, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(th.line))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("g", modifiers: .command)
                .help("The AI agent does this one (⌘G)")
            }
        }
    }

    /// The keys, faint, under a line at the bottom of the card.
    private var keyRow: some View {
        HStack(spacing: 18) {
            hint(["⌘", "↩"], "start")
            hint(["⌘", "F"], "done")
            hint(["D"], "due")
            hint(["W"], waiting ? "ready again" : "waiting")
            hint(["E"], "edit")
            hint(["⌘", "Z"], "undo")
        }
        .padding(.horizontal, 24).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(th.line).frame(height: 1) }
        .padding(.horizontal, -24)
    }

    private func hint(_ keys: [String], _ label: String) -> some View {
        HStack(spacing: 6) {
            KeyCaps(keys: keys)
            Text(label).font(.system(size: 12)).foregroundStyle(th.muted)
        }
    }

    private func cardButton(_ label: String, primary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.system(size: 13, weight: primary ? .semibold : .regular))
                .foregroundStyle(primary ? th.bg : th.text)
                .padding(.horizontal, 15).padding(.vertical, 7)
                .background(primary ? th.text : th.panel, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(primary ? .clear : th.line))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Edit title and description

    private var notesEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextEditor(text: $newNotes)
                .font(.system(size: big == nil ? 14 : 18)).foregroundStyle(th.text)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 4).padding(.vertical, 5)
                .frame(minHeight: big == nil ? 64 : 90, maxHeight: big == nil ? 140 : 220)
                .background(th.bg, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(th.line))
                .frame(maxWidth: big == nil ? 560 : 640)
            HStack(spacing: 14) {
                Button(action: saveEdit) {
                    HStack(spacing: 6) { KeyCaps("⌘", "↩"); Text("save").font(.system(size: 12)).foregroundStyle(th.muted) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).keyboardShortcut(.return, modifiers: .command)
                Button(action: cancelEdit) {
                    HStack(spacing: 6) { KeyCap("esc"); Text("cancel").font(.system(size: 12)).foregroundStyle(th.muted) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).keyboardShortcut(.cancelAction)
            }
        }
    }

    private func startEditing() { edit.close(); edit.editing = task.id }

    private func loadEdit() {
        newTitle = task.title
        newNotes = task.notes ?? ""
        DispatchQueue.main.async { titleFocused = true }
    }

    private func saveEdit() {
        let t = task
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = newNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        edit.editing = nil
        guard !title.isEmpty else { return }
        Task { await store.saveText(t, title: title, notes: notes) }
    }

    private func cancelEdit() { edit.editing = nil }

    // MARK: Note and reflection

    /// ⌘F on this task (here or on its row) opens the reflection box.
    private func takeFinish() {
        guard edit.finishing == task.id else { return }
        edit.finishing = nil
        open(.reflect)
    }

    /// N on this task opens the note box.
    private func takeNote() {
        guard edit.noting == task.id else { return }
        edit.noting = nil
        open(.note)
    }

    /// A on this task (or ⌘G, or the robot) opens the comment box for the agent.
    private func takeHand() {
        guard edit.handing == task.id else { return }
        edit.handing = nil
        guard Config.hasAgent, !task.aiBusy, task.ai != .needsYou else { return }
        open(.agent)
    }

    private func open(_ i: Input) { edit.close(); input = i; text = ""; DispatchQueue.main.async { focused = true } }

    /// Hands the task over, with my comment if I wrote one.
    private func handOff(comment: String? = nil) {
        Task { @MainActor in
            switch await store.handOff(task, comment: comment) {
            case .agent, .queued: flash = "The AI agent has it"
            case .savedRaw, .savedNotion: flash = "Marked for the AI agent. It picks it up when it's back."
            case .failed(let e): flash = e
            }
        }
    }

    private var prompt: String {
        switch input {
        case .note: "Progress note. The AI agent turns it into steps or blockers"
        case .reflect: "How did it go? (Esc skips)"
        case .agent: "Anything the AI agent should know? ↩ hands it over"
        case .none: ""
        }
    }

    private var inputBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(prompt, text: $text, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: big == nil ? 12 : 16)).foregroundStyle(th.text)
                .lineLimit(1...4)
                .padding(big == nil ? 8 : 12)
                .background(th.panel, in: RoundedRectangle(cornerRadius: big == nil ? 5 : 10))
                .overlay(RoundedRectangle(cornerRadius: big == nil ? 5 : 10).stroke(th.line))
                .focused($focused)
                .onSubmit(submit)
                .onExitCommand {
                    if input == .reflect { finish(reflection: nil) } else { input = .none }
                }
            HStack {
                Spacer()
                if input == .reflect { PlainAction(label: "Skip") { finish(reflection: nil) } }
                PlainAction(label: input == .reflect ? "Done" : input == .agent ? "Hand over" : "Save", primary: true, action: submit)
            }
        }
    }

    private func submit() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch input {
        case .note:
            guard !t.isEmpty else { input = .none; return }
            input = .none
            Task { report(await store.note(task, t, kind: .note)) }
        case .reflect:
            finish(reflection: t.isEmpty ? nil : t)
        case .agent:
            input = .none
            handOff(comment: t.isEmpty ? nil : t)
        case .none: break
        }
    }

    private func finish(reflection: String?) {
        input = .none
        let t = task
        Task {
            if let reflection { report(await store.reflect(t, reflection)) }
            await store.done(t)
            onClose?()
        }
    }

    private func report(_ r: TaskStore.SendResult) {
        switch r {
        case .agent: flash = "Sent to the AI agent"
        case .savedRaw: flash = "AI agent unreachable, saved on the task"
        case .savedNotion: flash = "Saved in Notion"
        case .queued: flash = "The AI agent is slow, will retry"
        case .failed(let e): flash = "Failed: \(e)"
        }
    }
}

// MARK: Big type (design D)

extension TaskDetail {
    /// The open task in big type: title, area · project with the pencil and the due date at the right,
    /// notes, the agent's bubble, then Start and the icon toolbars. No card around it.
    func bigLayout(_ size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if editing {
                TextField("Title", text: $newTitle, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: size * 0.7, weight: .medium)).tracking(BigType.tracking(size * 0.7))
                    .foregroundStyle(th.text)
                    .lineLimit(1...3)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(th.panel, in: RoundedRectangle(cornerRadius: 10))
                    .focused($titleFocused)
                    .onSubmit(saveEdit)
                    .padding(.leading, -10)
                    .frame(maxWidth: 820, alignment: .leading)
            } else {
                Button { onClose?() } label: {
                    BigTitle(task: task, size: size, dot: bigDot).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            VStack(alignment: .leading, spacing: 18) {
                if waiting {
                    WaitStrip(who: task.waitingOn ?? "someone", days: store.waitDays(task) ?? 0)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .frame(maxWidth: 640, alignment: .leading)
                        .fixedSize(horizontal: true, vertical: false)
                }
                bigMeta
                if editing {
                    notesEditor
                } else if let n = task.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty {
                    Text(n).font(.system(size: 18)).foregroundStyle(th.soft).lineSpacing(5)
                        .lineLimit(8).frame(maxWidth: 600, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if task.aiBusy || AINoteLine.shows(task) {
                    BigBubble(text: task.aiNote ?? (task.ai == .queued ? "Queued, I'll start shortly." : "On it."))
                }
                if fieldOpen { QuickEditField(edit: edit, task: task).frame(maxWidth: 640, alignment: .leading) }
                if input == .agent { agentBox.padding(.top, 6) }
                else if input != .none { inputBox.frame(maxWidth: 640) }
                bigActions.padding(.top, 14)
            }
            .padding(.top, 14).padding(.bottom, 34)
        }
        .frame(maxWidth: BigType.maxWidth, alignment: .leading)
    }

    /// Hand to the agent with a comment: quick capture's box under the notes, the comment in big type,
    /// Esc to cancel, a filled Send with ↩. ↩ on an empty box hands it over as it is.
    private var agentBox: some View {
        let dark = th.dark
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                RobotIcon(size: 17)
                Text("Hand to the AI agent").font(.system(size: 15))
            }
            .foregroundStyle(th.muted)
            TextField("Anything the AI agent should know?", text: $text, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 24)).tracking(BigType.tracking(24, 0.01))
                .foregroundStyle(th.text).lineLimit(1...6)
                .focused($focused)
                .onSubmit(submit)
                .onExitCommand { input = .none }
            HStack(spacing: 8) {
                Button { input = .none } label: {
                    HStack(spacing: 8) {
                        KeyCap("esc")
                        Text("cancel").font(.system(size: 13)).foregroundStyle(th.muted)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                Button(action: submit) {
                    HStack(spacing: 8) {
                        Text("Send").font(.system(size: 14, weight: .semibold)).foregroundStyle(th.bg)
                        KeyCap("↩", onInk: true)
                    }
                    .padding(.horizontal, 12).frame(height: 32)
                    .background(th.text, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 14)
        .background(Color(hex: dark ? 0x121212 : 0xFFFFFF), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color(hex: dark ? 0x2C2C2C : 0xD1D4D7)))
        .frame(maxWidth: 860, alignment: .leading)
    }

    /// Area in its colour, " · project", the pencil; the due date at the right edge.
    private var bigMeta: some View {
        HStack(alignment: .center, spacing: 10) {
            (Text(task.area).fontWeight(.medium).foregroundColor(th.tint(task.area))
             + Text(store.graph.parent(task).map { " · " + $0.title } ?? "").foregroundColor(th.muted))
                .font(.system(size: 24)).tracking(BigType.tracking(24, 0.01)).lineLimit(1)
            if !editing {
                IconTool(label: "Edit", keys: ["E"], size: 34, action: startEditing) {
                    Image(systemName: "pencil").font(.system(size: 16))
                }
            }
            Spacer(minLength: 26)
            if !waiting, let b = store.graph.openBlockers(task).first {
                Text("After " + b.title).font(.system(size: 17)).foregroundStyle(th.muted).lineLimit(1)
            }
            Button { edit.open(.due, task.id) } label: {
                HStack(spacing: 7) {
                    Image(systemName: "calendar").font(.system(size: 16))
                    Text(task.due.map { DueParse.word($0) } ?? "No due date").font(.system(size: 17))
                }
                .foregroundStyle(task.due == nil ? th.faint : th.muted)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tip("Due date", ["D"])
        }
        .frame(maxWidth: 820)
    }

    /// Start (or Pause while focusing), then Done, Due, Note; at the right edge Waiting and Hand to the agent.
    private var bigActions: some View {
        HStack(spacing: 16) {
            if store.focus?.taskID == task.id {
                InkPill(label: store.focus?.paused == true ? "Resume" : "Pause",
                        symbol: store.focus?.paused == true ? "play.fill" : "pause.fill") { store.togglePause() }
            } else {
                InkPill(label: "Start", symbol: "play.fill") { let t = task; Task { await store.start(t) } }
                    .tip("Start focus", ["⌘", "↩"])
            }
            ToolBar {
                if store.focus?.taskID == task.id {
                    IconTool(label: "Stop", action: { Task { await store.stop() }; open(.note) }) { ToolSymbol(name: "stop") }
                }
                IconTool(label: "Done", keys: ["⌘", "F"], action: { open(.reflect) }) { ToolSymbol(name: "checkmark") }
                IconTool(label: "Due date", keys: ["D"], action: { edit.open(.due, task.id) }) { ToolSymbol(name: "calendar") }
                IconTool(label: "Note", keys: ["N"], action: { open(.note) }) { ToolSymbol(name: "doc.plaintext") }
            }
            if !flash.isEmpty {
                Text(flash).font(.system(size: 13)).foregroundStyle(th.muted).lineLimit(2)
            }
            Spacer(minLength: 16)
            ToolBar {
                if waiting {
                    IconTool(label: "Ready again", keys: ["W"], action: { let t = task; Task { await store.readyAgain(t) } }) {
                        ToolSymbol(name: "arrow.uturn.backward")
                    }
                } else {
                    IconTool(label: "Waiting", keys: ["W"], action: { edit.open(.waiting, task.id) }) { ToolSymbol(name: "hourglass") }
                }
                if task.aiBusy || task.ai == .needsYou {
                    IconTool(label: "Take back from the AI agent", action: { let t = task; Task { await store.takeBack(t) } }) {
                        ToolSymbol(name: "arrow.uturn.left")
                    }
                } else if Config.hasAgent {
                    IconTool(label: "Hand to the AI agent", keys: ["A"], action: { open(.agent) }) { RobotIcon(size: 20) }
                        .keyboardShortcut("g", modifiers: .command)
                }
            }
        }
        .frame(maxWidth: 820)
    }
}

/// The small pencil at the top left of the card: edit title and description (E).
struct PencilButton: View {
    @Environment(\.theme) var th
    let action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            Image(systemName: "pencil").font(.system(size: 12, weight: .medium))
                .foregroundStyle(over ? th.text : th.muted)
                .frame(width: 24, height: 22)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(over ? th.line : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .help("Edit (E)")
    }
}

/// Big "Working on" block with the timer.
struct FocusBlock: View {
    @Environment(\.theme) var th
    @EnvironmentObject var store: TaskStore
    var big = false

    var body: some View {
        if let f = store.focus {
            VStack(alignment: big ? .center : .leading, spacing: big ? 18 : 8) {
                Text("Working on").font(.system(size: big ? 13 : 11)).foregroundStyle(th.muted)
                Text(f.title).font(.system(size: big ? 26 : 14, weight: .semibold)).foregroundStyle(th.text)
                    .multilineTextAlignment(big ? .center : .leading)
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(Fmt.clock(f.elapsed(ctx.date)))
                        .font(.system(size: big ? 64 : 28, weight: .light).monospacedDigit())
                        .foregroundStyle(f.paused ? th.muted : th.accent)
                }
                if let gap = f.awayGap {
                    HStack(spacing: 10) {
                        Text("Paused while you were away, \(Fmt.minutes(gap / 60))").foregroundStyle(th.muted)
                        Button("Count it") { store.countAway() }.buttonStyle(.plain).foregroundStyle(th.text)
                        Button("Skip") { store.dropAway() }.buttonStyle(.plain).foregroundStyle(th.muted)
                    }
                    .font(.system(size: 12))
                }
                HStack(spacing: 6) {
                    PlainAction(label: f.paused ? "Resume" : "Pause") { store.togglePause() }
                    PlainAction(label: "Stop") { Task { await store.stop() } }
                    if let t = store.task(f.taskID) {
                        PlainAction(label: "Done", primary: true) { Task { await store.done(t) } }
                    }
                }
            }
        }
    }
}
