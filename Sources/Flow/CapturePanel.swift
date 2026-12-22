import SwiftUI
import AppKit

/// ⌥Space capture box, floating over whatever app is in front.
/// Typing starts immediately; Area and Part of are two dropdowns under the line.
/// With Auto voice on (Settings) it starts listening the moment it opens.
@MainActor
final class CapturePanel {
    static let shared = CapturePanel()
    private var panel: KeyPanel?
    weak var field: NSTextField?
    /// The app that was in front before ⌥Space, so focus goes back there afterwards.
    private var previous: NSRunningApplication?
    static let width: CGFloat = 680
    static let boxHeight: CGFloat = 118   // top padding + the box itself
    static let height: CGFloat = 470   // box + room for an open menu; the rest is transparent

    /// `above`: screen rect of a button to sit just above (the New task button in the window).
    /// Without it, the box opens in the upper part of the screen as usual.
    func show(above anchor: NSRect? = nil) {
        if panel == nil {
            let p = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.height),
                             styleMask: [.nonactivatingPanel, .borderless],
                             backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = .floating
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.onResign = { [weak self] in self?.hide(restoreFocus: false) }   // you clicked somewhere else
            p.onCancel = { [weak self] in self?.hide() }
            panel = p
        }
        let store = TaskStore.shared
        panel?.contentView = NSHostingView(rootView:
            CaptureView { [weak self] in self?.hide() }
                .environmentObject(store)
                .environment(\.theme, Theme(dark: store.dark, areaColors: store.areaColors)))
        if let a = anchor, let p = panel {
            // The box is at the top of the panel (about 120pt tall); put its bottom edge just above the button.
            let f = (NSScreen.screens.first { $0.frame.intersects(a) } ?? NSScreen.main)?.visibleFrame ?? a
            let top = min(a.maxY + 14 + Self.boxHeight, f.maxY)
            let x = min(max(a.midX - Self.width / 2, f.minX), f.maxX - Self.width)
            p.setFrameOrigin(NSPoint(x: x, y: top - Self.height))
        } else if let screen = NSScreen.main, let p = panel {
            let f = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: f.midX - Self.width / 2, y: f.maxY - f.height * 0.22 - Self.height))
        }
        let front = NSWorkspace.shared.frontmostApplication
        previous = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
        focusField()
    }

    /// The hosting view builds the field a moment after the panel shows; retry briefly.
    func focusField(_ tries: Int = 10) {
        if let f = field, let w = f.window, w.isKeyWindow {
            w.makeFirstResponder(f)
            return
        }
        guard tries > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { self.focusField(tries - 1) }
    }

    func hide(restoreFocus: Bool = true) {
        VoiceInput.shared.stop()
        guard panel?.isVisible == true else { return }
        panel?.orderOut(nil)
        // After sending or Esc, hand focus back to where you were instead of bringing the Flow window forward.
        let prev = previous
        previous = nil
        if restoreFocus, let prev { prev.activate() }
    }
}

final class KeyPanel: NSPanel {
    var onResign: (() -> Void)?
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { if let c = onCancel { c() } else { orderOut(nil) } }
    override func resignKey() { super.resignKey(); onResign?() }   // click elsewhere closes it
}

/// Splits pasted text into one task per line: blank lines dropped, list markers ("- ", "• ", "1. ", "[ ] ") removed.
enum CaptureLines {
    static func split(_ s: String) -> [String] {
        s.components(separatedBy: .newlines).compactMap { raw in
            var t = raw.trimmingCharacters(in: .whitespaces)
            for p in ["- [ ] ", "- [x] ", "* [ ] ", "[ ] ", "[x] ", "- ", "* ", "• ", "– ", "· "] where t.hasPrefix(p) {
                t = String(t.dropFirst(p.count)); break
            }
            if let r = t.range(of: #"^\d{1,3}[.)]\s+"#, options: .regularExpression) { t.removeSubrange(r) }
            t = t.trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? nil : t
        }
    }
}

/// The capture text field: ⌘↩ adds and keeps the box open; ⌘V with several lines becomes several tasks.
/// Caught with a local key monitor while its panel is key, so the SwiftUI host and the Edit menu can't get there first.
final class CaptureTextField: NSTextField {
    var onCommandReturn: (() -> Void)?
    var onPasteLines: (([String]) -> Void)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, let w = self.window, e.window === w, w.isKeyWindow else { return e }
            return self.handle(e) ? nil : e
        }
    }


    private func handle(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
        guard mods == .command else { return false }
        if e.keyCode == 36 || e.keyCode == 76, let f = onCommandReturn {   // Return, keypad Enter
            f(); return true
        }
        if e.charactersIgnoringModifiers == "v", let f = onPasteLines,
           let str = NSPasteboard.general.string(forType: .string) {
            let lines = CaptureLines.split(str)
            if lines.count > 1 { f(lines); return true }
        }
        return false
    }
}

/// Plain AppKit text field so it can take focus the instant the panel appears.
struct CaptureField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let color: NSColor
    let placeholderColor: NSColor
    let onSubmit: () -> Void
    let onEscape: () -> Void
    let onTab: () -> Void
    var onArrow: ((Int) -> Bool)? = nil
    /// Called when you type (not when text is set from code), so typing can stop dictation.
    var onType: (() -> Void)? = nil
    var onCommandReturn: (() -> Void)? = nil
    var onPasteLines: (([String]) -> Void)? = nil

    func makeNSView(context: Context) -> NSTextField {
        let f = CaptureTextField()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = .systemFont(ofSize: 20)
        f.delegate = context.coordinator
        f.cell?.usesSingleLineMode = true
        f.lineBreakMode = .byTruncatingTail
        CapturePanel.shared.field = f
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        if f.stringValue != text { f.stringValue = text }
        f.textColor = color
        f.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .foregroundColor: placeholderColor, .font: NSFont.systemFont(ofSize: 20)])
        if let f = f as? CaptureTextField {
            f.onCommandReturn = onCommandReturn
            f.onPasteLines = onPasteLines
        }
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CaptureField
        init(_ p: CaptureField) { parent = p }
        func controlTextDidChange(_ n: Notification) {
            if let f = n.object as? NSTextField { parent.text = f.stringValue; parent.onType?() }
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            switch sel {
            case #selector(NSResponder.insertNewline(_:)):
                // Some keyboards send ⌘↩ as a plain newline command; keep the box open for those too.
                if NSApp.currentEvent?.modifierFlags.contains(.command) == true, let more = parent.onCommandReturn {
                    more()
                } else { parent.onSubmit() }
                return true
            case #selector(NSResponder.cancelOperation(_:)): parent.onEscape(); return true
            case #selector(NSResponder.insertTab(_:)): parent.onTab(); return true
            case #selector(NSResponder.moveDown(_:)): return parent.onArrow?(1) ?? false
            case #selector(NSResponder.moveUp(_:)): return parent.onArrow?(-1) ?? false
            default: return false
            }
        }
    }
}

struct CaptureView: View {
    @Environment(\.theme) var th
    @EnvironmentObject var store: TaskStore
    @ObservedObject private var voice = VoiceInput.shared
    let close: () -> Void

    enum Open { case none, area, part }
    @State private var text = ""
    @State private var area = ""          // "" = let the agent decide
    @State private var partOf = ""        // "" = new task
    @State private var ai = false          // The agent does it (robot lit, ⌘G)
    @State private var open: Open = .none
    @State private var state = ""
    @State private var hi = 0              // highlighted row in the open menu
    @State private var areaWidth: CGFloat = 90
    @State private var base = ""           // what was typed before dictation started
    @State private var batch: [String] = []   // lines pasted at once, each becomes its own task
    @State private var added = ""          // "Added: …" under the box after ⌘↩, fades out
    @State private var addedID = 0
    @State private var sending = false

    /// Colours for this box only, a touch lighter than the window so it reads as floating.
    private var c: (box: Color, boxLine: Color, btn: Color, btnLine: Color, btnOpen: Color, btnOpenLine: Color,
                    menu: Color, menuLine: Color, rowHi: Color, placeholder: Color, ring: Color) {
        th.dark
            ? (Color(hex: 0x121212), Color(hex: 0x2C2C2C), Color(hex: 0x1A1A1A), Color(hex: 0x262626),
               Color(hex: 0x242424), Color(hex: 0x3A3A3A), Color(hex: 0x181818), Color(hex: 0x2E2E2E),
               Color(hex: 0x262626), Color(hex: 0x5A5852), Color(hex: 0x6E6B64))
            : (Color(hex: 0xFFFFFF), Color(hex: 0xD1D4D7), Color(hex: 0xF7F9FA), Color(hex: 0xDCDFE2),
               Color(hex: 0xEEF0F2), Color(hex: 0xC9CED6), Color(hex: 0xFFFFFF), Color(hex: 0xD1D4D7),
               Color(hex: 0xEEF0F2), Color(hex: 0x9A9A9A), Color(hex: 0x9A9A9A))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            box
            if !added.isEmpty && open == .none {
                Text(added).font(.system(size: 12)).foregroundStyle(th.muted).lineLimit(1)
                    .padding(.leading, 22).padding(.top, 2)
                    .transition(.opacity)
            }
            if open != .none {
                menu.padding(.leading, open == .area ? 16 : 16 + areaWidth + 8)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 30).padding(.top, 4)
        .frame(width: CapturePanel.width, height: CapturePanel.height, alignment: .top)
        .preferredColorScheme(th.dark ? .dark : .light)
        .onAppear { voice.problem = nil; if VoiceInput.autoVoice { listen() } }
        .onChange(of: voice.transcript) { _, t in
            guard voice.listening else { return }
            text = base.isEmpty ? t : t.isEmpty ? base : base + " " + t
        }
    }

    // MARK: Box

    private var box: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !batch.isEmpty { batchList }
            CaptureField(text: $text,
                         placeholder: batch.isEmpty ? "What needs doing?" : "Add another, or ↩ to add these",
                         color: NSColor(th.text), placeholderColor: NSColor(c.placeholder),
                         onSubmit: {
                             if open != .none { pick(rows[min(hi, rows.count - 1)]) }
                             else { voice.stop(); submit() }
                         },
                         onEscape: {
                             if open != .none { open = .none }
                             else if voice.listening { voice.stop() }
                             else { close() }
                         },
                         onTab: { show(open == .area ? .part : open == .part ? .none : .area) },
                         onArrow: { d in
                             if open == .none { show(.area) }
                             else { hi = min(max(hi + d, 0), rows.count - 1) }
                             return true
                         },
                         onType: { if voice.listening { voice.stop() } },
                         onCommandReturn: {
                             if open != .none { open = .none }
                             voice.stop(); submit(keepOpen: true)
                         },
                         onPasteLines: { lines in
                             voice.stop()
                             let typed = text.trimmingCharacters(in: .whitespaces)
                             batch += (typed.isEmpty ? [] : [typed]) + lines
                             text = ""
                         })
                .frame(height: 28)
                .padding(.horizontal, 6)
            HStack(spacing: 8) {
                dropdown(.area, title: area.isEmpty ? "Auto" : area) {
                    if area.isEmpty { ring } else { dot(th.tint(area)) }
                }
                .background(GeometryReader { g in
                    Color.clear.onAppear { areaWidth = g.size.width }
                        .onChange(of: g.size.width) { _, w in areaWidth = w }
                })
                dropdown(.part, title: store.task(partOf.isEmpty ? nil : partOf)?.title ?? "New task") {
                    Image(systemName: partOf.isEmpty ? "plus" : "square.stack")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(th.muted)
                }
                if Config.hasAgent { aiToggle }
                Spacer(minLength: 12)
                trailing
            }
        }
        .padding(.top, 20).padding(.bottom, 16).padding(.horizontal, 16)
        .background(c.box, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(c.boxLine))
        .shadow(color: .black.opacity(th.dark ? 0.5 : 0.15), radius: 24, y: 10)
    }

    /// Right end of the bottom row: status, the listening meter, or the mic and ↩.
    @ViewBuilder private var trailing: some View {
        if !state.isEmpty {
            Text(state).font(.system(size: 13)).foregroundStyle(th.muted).lineLimit(1)
        } else if voice.listening {
            Button { voice.stop(); CapturePanel.shared.focusField() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "mic").font(.system(size: 13)).foregroundStyle(th.text)
                    meter
                    HStack(spacing: 6) {
                        KeyCap("↩"); Text("send").font(.system(size: 13)).foregroundStyle(th.muted)
                        KeyCap("esc").padding(.leading, 6); Text("stop").font(.system(size: 13)).foregroundStyle(th.muted)
                    }
                    .padding(.leading, 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Stop listening")
        } else {
            HStack(spacing: 14) {
                if let p = voice.problem {
                    Text(p).font(.system(size: 12)).foregroundStyle(th.muted).lineLimit(1)
                }
                Button { listen() } label: {
                    Image(systemName: "mic").font(.system(size: 13)).foregroundStyle(th.muted)
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Dictate")
                // ⌘↩ still adds and keeps the box open; no hint for it here (too little room).
                Button { voice.stop(); submit() } label: {
                    HStack(spacing: 8) {
                        Text(batch.isEmpty ? "Send" : "Add \(items.count)").font(.system(size: 14)).foregroundStyle(th.text)
                        KeyCap("↩")
                    }
                    .padding(.horizontal, 12).frame(height: 32)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(c.btnLine))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Robot and "AI": grey, the task is mine; lit, the agent does it. ⌘G toggles it.
    private var aiToggle: some View {
        Button { ai.toggle(); CapturePanel.shared.focusField() } label: {
            HStack(spacing: 7) {
                RobotIcon(size: 17).foregroundStyle(ai ? th.accent : c.ring)
                Text("AI").font(.system(size: 14, weight: ai ? .semibold : .regular)).foregroundStyle(ai ? th.text : c.ring)
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(ai ? c.btnOpen : c.btn, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(ai ? c.btnOpenLine : c.btnLine))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("g", modifiers: .command)
        .help(ai ? "The AI agent does this one" : "Hand it to the AI agent (⌘G)")
    }

    /// Five thin bars that follow the mic level.
    private var meter: some View {
        HStack(spacing: 2) {
            ForEach(Array([5.0, 9, 13, 7, 4].enumerated()), id: \.offset) { i, h in
                RoundedRectangle(cornerRadius: 1)
                    .fill(th.text.opacity(i == 4 ? 0.5 : 1))
                    .frame(width: 2, height: max(2, h * (0.25 + 0.75 * Double(voice.level))))
            }
        }
        .frame(height: 14)
        .animation(.easeOut(duration: 0.08), value: voice.level)
    }

    private func listen() {
        base = text.trimmingCharacters(in: .whitespaces)
        voice.start()
        CapturePanel.shared.focusField()
    }

    private func dropdown<Icon: View>(_ which: Open, title: String, @ViewBuilder icon: () -> Icon) -> some View {
        let on = open == which
        return Button {
            show(on ? .none : which)
            CapturePanel.shared.focusField()
        } label: {
            HStack(spacing: 9) {
                icon()
                Text(title.count > 34 ? String(title.prefix(32)) + "…" : title)
                    .font(.system(size: 14)).foregroundStyle(th.text).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(th.muted)
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(on ? c.btnOpen : c.btn, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(on ? c.btnOpenLine : c.btnLine))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func dot(_ color: Color) -> some View { Circle().fill(color).frame(width: 9, height: 9) }
    private var ring: some View { Circle().stroke(c.ring, lineWidth: 1.5).frame(width: 9, height: 9) }

    // MARK: Menu

    typealias Row = (id: String, title: String, area: String?)

    private var rows: [Row] {
        open == .area
            ? [("", "Auto", nil)] + Config.areas.map { ($0, $0, $0) }
            : [("", "New task", nil)] + projects.map { ($0.id, $0.title, $0.area) }
    }

    /// Opens a menu with the current choice highlighted.
    private func show(_ which: Open) {
        open = which
        let current = which == .area ? area : partOf
        hi = rows.firstIndex { $0.id == current } ?? 0
    }

    private func pick(_ r: Row) {
        if open == .area { area = r.id; if !partOf.isEmpty, store.task(partOf)?.area != r.id, !r.id.isEmpty { partOf = "" } }
        else { partOf = r.id; if let a = r.area { area = a } }
        open = .none
        CapturePanel.shared.focusField()
    }

    /// Floating menu under its button. ↑ ↓ move, Return picks, Esc closes.
    private var menu: some View {
        let rows = self.rows
        let current = open == .area ? area : partOf
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                        Button { pick(r) } label: {
                            HStack(spacing: 10) {
                                if r.id.isEmpty {
                                    if open == .area { ring }
                                    else { Image(systemName: "plus").font(.system(size: 11, weight: .medium)).foregroundStyle(th.muted).frame(width: 9) }
                                } else if let a = r.area { dot(th.tint(a)) }
                                Text(r.title).font(.system(size: 14)).foregroundStyle(th.text).lineLimit(1)
                                Spacer(minLength: 8)
                                if r.id == current {
                                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(th.text)
                                }
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(i == hi ? c.rowHi : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { if $0 { hi = i } }
                        .id(i)
                    }
                }
                .padding(5)
            }
            .scrollIndicators(.never)
            .onChange(of: hi) { _, new in proxy.scrollTo(new) }
        }
        .frame(width: open == .area ? 240 : 320, height: min(CGFloat(rows.count) * 32 + 10, 300))
        .background(c.menu, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(c.menuLine))
        .shadow(color: .black.opacity(th.dark ? 0.5 : 0.15), radius: 20, y: 8)
    }

    /// Projects in the chosen area (or all), so a capture can join one.
    private var projects: [TaskItem] {
        store.graph.projects.filter { area.isEmpty || $0.area == area }
    }

    private var hasInput: Bool { !items.isEmpty }

    /// Everything waiting to be added: pasted lines, then what's in the field.
    private var items: [String] {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return batch + (t.isEmpty ? [] : [t])
    }

    /// Pasted lines, one per task, above the field. Click a line to take it out.
    private var batchList: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(batch.enumerated()), id: \.offset) { i, line in
                Button { batch.remove(at: i); CapturePanel.shared.focusField() } label: {
                    HStack(spacing: 10) {
                        Circle().stroke(c.ring, lineWidth: 1.5).frame(width: 7, height: 7)
                        Text(line).font(.system(size: 15)).foregroundStyle(th.text).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Leave this one out")
            }
        }
        .padding(.horizontal, 6)
    }

    /// ↩ adds and closes. ⌘↩ (`keepOpen`) adds, clears the field and stays open for the next one;
    /// Area, Part of and AI stay as they are until the box closes.
    private func submit(keepOpen: Bool = false) {
        let list = items
        if list.isEmpty {
            if !keepOpen { close() }
            return
        }
        guard !sending else { return }
        sending = true
        state = list.count > 1 ? "Adding \(list.count)…" : "Sending…"
        let parent = store.task(partOf.isEmpty ? nil : partOf)
        let chosenArea = area.isEmpty ? parent?.area : area
        let handOff = ai
        Task { @MainActor in
            var last = ""
            var done = 0
            for t in list {
                let r = await store.capture(t, area: chosenArea, partOf: parent, ai: handOff)
                if case .failed(let e) = r {
                    // Keep what didn't go through, so nothing typed is lost.
                    batch = Array(list[done...]); text = ""
                    state = "Failed: \(e)"; sending = false
                    return
                }
                last = Self.status(r, ai: handOff)
                done += 1
            }
            batch = []; text = ""; sending = false
            if keepOpen {
                state = ""
                let what = list.count == 1 ? list[0] : "\(list.count) tasks"
                showAdded(last.isEmpty ? "Added: \(what)" : "Added: \(what) · \(last)")
                CapturePanel.shared.focusField()
            } else {
                state = last.isEmpty ? (list.count > 1 ? "Added \(list.count)" : "Sent to the AI agent") : last
                partOf = ""; area = ""; ai = false
                try? await Task.sleep(for: .milliseconds(700))
                state = ""
                close()
            }
        }
    }

    /// The fading confirmation under the box after ⌘↩.
    private func showAdded(_ s: String) {
        addedID += 1
        let id = addedID
        withAnimation(.easeOut(duration: 0.15)) { added = s }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            guard addedID == id else { return }
            withAnimation(.easeOut(duration: 0.6)) { added = "" }
        }
    }

    /// What happened to a capture, in a few words; empty when it simply reached the agent.
    private static func status(_ r: TaskStore.SendResult, ai: Bool) -> String {
        switch r {
        case .agent: return ai ? "The AI agent has it" : ""
        case .savedRaw: return ai ? "Filed in Notion, the AI agent picks it up when it's back"
                                  : "AI agent unreachable, saved to your Inbox in Notion"
        case .queued: return "The AI agent is slow, will send again shortly"
        case .savedNotion: return "Saved in Notion"
        case .failed(let e): return "Failed: \(e)"
        }
    }
}

/// Row highlight on hover, no system list chrome.
struct RowStyle: ButtonStyle {
    let hover: Color
    func makeBody(configuration: Configuration) -> some View { RowBody(configuration: configuration, hover: hover) }
    private struct RowBody: View {
        let configuration: ButtonStyle.Configuration
        let hover: Color
        @State private var over = false
        var body: some View {
            configuration.label
                .background(over || configuration.isPressed ? hover : .clear)
                .onHover { over = $0 }
        }
    }
}

/// Remembers an AppKit view so a SwiftUI button can tell where it is on screen.
final class ScreenAnchor {
    weak var view: NSView?
    var rect: NSRect? {
        guard let v = view, let w = v.window else { return nil }
        return w.convertToScreen(v.convert(v.bounds, to: nil))
    }
}

struct AnchorReader: NSViewRepresentable {
    let anchor: ScreenAnchor
    func makeNSView(context: Context) -> NSView { let v = NSView(); anchor.view = v; return v }
    func updateNSView(_ v: NSView, context: Context) { anchor.view = v }
}
