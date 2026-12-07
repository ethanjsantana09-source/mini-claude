import AppKit
import ApplicationServices
import Carbon.HIToolbox
import MiniClaudeCore
import SwiftUI

// Assist mode: ⌃⌥Space → highlight text or drag around part of the screen → ask, Explain, Fix or Do it
// → a background `claude -p` answers in a bubble. It runs as a real Claude session, so it also shows up as a mini.

let assistHotKeyLabel = "⌃⌥Space"

// MARK: hotkey (Carbon hotkeys need no Accessibility permission)

private var hotKeyHandlers: [UInt32: (pressed: () -> Void, released: (() -> Void)?)] = [:]
private var hotKeyRefs: [EventHotKeyRef?] = []
private var hotKeyHandlerInstalled = false

/// ⌃⌥ + `keyCode`. `released` makes it hold-to-use (push-to-talk).
func registerHotKey(id: UInt32, keyCode: Int, pressed: @escaping () -> Void, released: (() -> Void)? = nil) {
    hotKeyHandlers[id] = (pressed, released)
    if !hotKeyHandlerInstalled {
        hotKeyHandlerInstalled = true
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let isPress = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            DispatchQueue.main.async {
                guard let h = hotKeyHandlers[hk.id] else { return }
                if isPress { h.pressed() } else { h.released?() }
            }
            return noErr
        }, 2, &specs, nil, nil)
    }
    var ref: EventHotKeyRef?
    RegisterEventHotKey(UInt32(keyCode), UInt32(controlKey | optionKey), EventHotKeyID(signature: OSType(0x4D43_4C44), id: id),
                        GetApplicationEventTarget(), 0, &ref)
    hotKeyRefs.append(ref)
}

func registerAssistHotKey(_ action: @escaping () -> Void) {
    registerHotKey(id: 1, keyCode: kVK_Space, pressed: action)
}

// MARK: highlighted text (needs Accessibility; silently skipped without it)

func highlightedText() -> String? {
    guard AXIsProcessTrusted() else { return nil }
    let system = AXUIElementCreateSystemWide()
    var focused: CFTypeRef?
    guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
          let element = focused, CFGetTypeID(element) == AXUIElementGetTypeID() else { return nil }
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element as! AXUIElement, kAXSelectedTextAttribute as CFString, &value) == .success,
          let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return String(text.prefix(20_000))
}

// MARK: area picker

final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

final class AreaPicker {
    var windows: [OverlayWindow] = []
    var start: CGPoint?
    var current: CGPoint?
    private var completion: ((CGRect?) -> Void)?

    var isActive: Bool { !windows.isEmpty }

    var selection: CGRect? {
        guard let s = start, let c = current else { return nil }
        return CGRect(x: min(s.x, c.x), y: min(s.y, c.y), width: abs(s.x - c.x), height: abs(s.y - c.y))
    }

    func begin(_ done: @escaping (CGRect?) -> Void) {
        completion = done
        for screen in NSScreen.screens {
            let w = OverlayWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.level = .screenSaver
            w.isOpaque = false
            w.backgroundColor = .clear
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            w.contentView = AreaView(picker: self)
            w.orderFrontRegardless()
            windows.append(w)
        }
        NSApp.activate(ignoringOtherApps: true)
        let main = windows.first { $0.screen == NSScreen.main } ?? windows.first
        main?.makeKey()
        main?.makeFirstResponder(main?.contentView)
    }

    func finish(_ rect: CGRect?) {
        windows.forEach { $0.orderOut(nil) }
        windows = []
        start = nil
        current = nil
        let done = completion
        completion = nil
        done?(rect)
    }

    func redraw() { windows.forEach { $0.contentView?.needsDisplay = true } }
}

final class AreaView: NSView {
    unowned let picker: AreaPicker

    init(picker: AreaPicker) {
        self.picker = picker
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func mouseDown(with e: NSEvent) {
        picker.start = NSEvent.mouseLocation
        picker.current = picker.start
        picker.redraw()
    }

    override func mouseDragged(with e: NSEvent) {
        picker.current = NSEvent.mouseLocation
        picker.redraw()
    }

    override func mouseUp(with e: NSEvent) {
        picker.current = NSEvent.mouseLocation
        let r = picker.selection
        picker.finish(r.map { $0.width >= 8 && $0.height >= 8 } == true ? r : nil)  // a plain click cancels
    }

    override func keyDown(with e: NSEvent) {
        if e.keyCode == UInt16(kVK_Escape) { picker.finish(nil) }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill()
        if let sel = picker.selection, let win = window {
            let local = win.convertFromScreen(sel)
            NSColor.clear.setFill()
            local.fill(using: .copy)
            NSColor.white.setStroke()
            let path = NSBezierPath(rect: local.insetBy(dx: 0.75, dy: 0.75))
            path.lineWidth = 1.5
            path.stroke()
        } else {
            let hint = "Drag around what you want help with  ·  Esc to cancel" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15, weight: .semibold),
                                                        .foregroundColor: NSColor.white]
            let size = hint.size(withAttributes: attrs)
            hint.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.maxY - 90), withAttributes: attrs)
        }
    }
}

// MARK: bubble

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

enum AssistPhase {
    case asking, working
    case done(String)
    case failed(String)
    case needsScreenRecording
    case teamProposal(TeamPlan)
    case scheduling
}

struct WorkerStatus: Identifiable {
    let id: String
    var name: String
    var title: String
    var progress: String
    var state: String   // working, done, failed
}

final class AssistModel: ObservableObject {
    @Published var phase = AssistPhase.asking
    @Published var request = ""
    @Published var now = 0.0
    @Published var imagePath: String?
    @Published var selectedText: String?
    @Published var folder = ""
    @Published var progress = ""
    @Published var approval: ApprovalRequest?
    @Published var skills: [String] = []
    @Published var mode = AssistMode.normal
    @Published var team = false
    @Published var teamSize = 3
    @Published var workers: [WorkerStatus] = []
    /// Models that do the work (Team cycles through them); empty = Claude Code's default.
    @Published var pickedModels: [String] = UserDefaults.standard.stringArray(forKey: "workerModels") ?? [] {
        didSet { UserDefaults.standard.set(pickedModels, forKey: "workerModels") }
    }
    /// Lead / advisor model; nil = the user's own advisorModel setting.
    @Published var advisor: String? = UserDefaults.standard.string(forKey: "advisorModel") {
        didSet { UserDefaults.standard.set(advisor, forKey: "advisorModel") }
    }
    @Published var listening = false
    var forceLocal = false   // `mini-claude do --local`: run on the fallback model straight away (testing)
    @Published var scheduleTime = Date().addingTimeInterval(3600)
    @Published var scheduleRepeat = Schedule.Repeat.daily
    @Published var scheduleAction = AssistAction.doIt
    var origin: String?
    var frontApp: String?
    var autoStartTeam = false
    /// The last finished request, for Plan mode's Go buttons.
    var lastRun: (action: AssistAction, request: String, mode: AssistMode)?

    static var defaultMode: AssistMode {
        AssistMode(rawValue: UserDefaults.standard.string(forKey: "defaultMode") ?? "") ?? .normal
    }
}

struct AssistView: View {
    @ObservedObject var m: AssistModel
    let run: (AssistAction) -> Void
    let pickArea: () -> Void
    let close: () -> Void
    let go: (AssistMode) -> Void
    let startTeam: () -> Void
    let listen: () -> Void
    let schedule: () -> Void
    let saveSchedule: () -> Void
    @FocusState private var fieldFocused: Bool

    var pose: Pose {
        switch m.phase {
        case .asking, .teamProposal, .scheduling: return .idle
        case .working: return .thinking
        case .done: return .celebrate
        case .failed, .needsScreenRecording: return .oops
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(decorative: renderImage(Display(pose: pose, ask: m.approval == nil ? nil : .permission), t: m.now), scale: 1)
                    .interpolation(.none).resizable()
                    .frame(width: CGFloat(spriteWidth * 2), height: CGFloat(spriteHeight * 2))
                    .accessibilityHidden(true)
                Text("Mini Claude").font(.headline)
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).keyboardShortcut(.cancelAction)
                    .help("Close (Esc)").accessibilityLabel("Close")
            }
            content
        }
        .padding(14)
        .frame(width: 400)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.15)))
    }

    @ViewBuilder var content: some View {
        switch m.phase {
        case .asking:
            asking
        case .working:
            if m.approval != nil {
                HStack {
                    Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                    Text("Mini Claude is asking you something. Look for its speech bubble.").lineLimit(2)
                    Spacer()
                    Button("Stop", action: close)
                }
            } else if !m.workers.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(m.workers) { w in
                        HStack(spacing: 6) {
                            Image(systemName: w.state == "done" ? "checkmark.circle.fill" : w.state == "failed" ? "xmark.circle.fill" : "circle.dotted")
                                .foregroundStyle(w.state == "done" ? .green : w.state == "failed" ? .red : .secondary)
                            Text("\(w.name)").font(.callout.bold())
                            Text(w.progress).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    HStack { Spacer(); Button("Stop team", action: close) }
                }
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(m.progress.isEmpty ? "Working on it…" : m.progress)
                        .foregroundStyle(.secondary).lineLimit(2)
                    Spacer()
                    Button("Stop", action: close)
                }
            }
        case .done(let text):
            ScrollView {
                Text(markdown(text)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 320)
            HStack {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                Button("Ask again") { m.request = ""; m.phase = .asking }
                Spacer()
                if let last = m.lastRun, last.mode == .plan, last.action.canEdit {
                    Button("Go (Ask)") { go(.ask) }.help("Carry out this plan, checking every step with you")
                    Button("Go") { go(.normal) }.keyboardShortcut(.defaultAction).help("Carry out this plan in Normal mode")
                } else {
                    Button("Done", action: close).keyboardShortcut(.defaultAction)
                }
            }
        case .teamProposal(let plan):
            Text("Here's how \(plan.tasks.count) minis would split it:").font(.callout.bold())
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(plan.tasks.enumerated()), id: \.offset) { i, t in
                    Text("**Mini \(i + 1)**: \(t.title)\(t.app.map { " · \($0)" } ?? "")").font(.callout)
                }
            }
            Text("They'll share a task board and notes, and never use the same app at once. This uses about \(plan.tasks.count + 2) runs of your Claude usage.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: close)
                Button("Start team", action: startTeam).keyboardShortcut(.defaultAction)
            }
        case .scheduling:
            Text("Schedule “\(m.request.prefix(80))”").font(.callout.bold()).lineLimit(2)
            Picker("Button", selection: $m.scheduleAction) {
                ForEach([AssistAction.ask, .doIt, .document], id: \.self) { Text($0.label).tag($0) }
            }
            HStack {
                DatePicker("Time", selection: $m.scheduleTime, displayedComponents: .hourAndMinute)
                Picker("Repeat", selection: $m.scheduleRepeat) {
                    Text("Once").tag(Schedule.Repeat.once)
                    Text("Every day").tag(Schedule.Repeat.daily)
                    Text("Weekdays").tag(Schedule.Repeat.weekdays)
                    Text("Every hour").tag(Schedule.Repeat.hourly)
                }
            }
            Text("Runs in \(m.mode.label) mode with your current models, only while your Mac is awake. If it needs approval and nobody answers within 10 minutes, it skips that step.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { m.phase = .asking }
                Button("Save schedule") { saveSchedule() }.keyboardShortcut(.defaultAction)
            }
        case .failed(let message):
            Text(message).foregroundStyle(.secondary).textSelection(.enabled)
            HStack { Spacer(); Button("Close", action: close).keyboardShortcut(.defaultAction) }
        case .needsScreenRecording:
            Text("To see the area you pick, Mini Claude needs Screen Recording permission. Turn it on in System Settings → Privacy & Security → Screen & System Audio Recording, then restart Mini Claude.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Open Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                }
                Spacer()
                // non-zero exit: the login agent starts a fresh copy, which picks up the new permission
                Button("Restart Mini Claude") { exit(1) }.keyboardShortcut(.defaultAction)
            }
        }
    }

    var modelsLabel: String {
        let workers = m.pickedModels.isEmpty ? "Default" : m.pickedModels.map(\.capitalized).joined(separator: "+")
        return m.advisor.map { "\(workers) · lead \($0.capitalized)" } ?? workers
    }

    func modeIcon(_ mode: AssistMode) -> String {
        switch mode {
        case .ask: return "hand.raised"
        case .normal: return "checkmark.shield"
        case .plan: return "list.bullet.clipboard"
        case .auto: return "bolt"
        }
    }

    @ViewBuilder var asking: some View {
        if let path = m.imagePath, let image = NSImage(contentsOfFile: path) {
            Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 90)
                .clipShape(RoundedRectangle(cornerRadius: 6)).accessibilityLabel("The area you picked")
        } else if let text = m.selectedText {
            VStack(alignment: .leading, spacing: 4) {
                Text("“\(text.prefix(240))”").font(.callout).lineLimit(3).foregroundStyle(.secondary)
                Button("Pick an area instead", action: pickArea).buttonStyle(.link).font(.caption)
            }
        }
        TextField("Ask anything, or say what to do…", text: $m.request, axis: .vertical)
            .textFieldStyle(.roundedBorder).lineLimit(1...4)
            .focused($fieldFocused)
            .onSubmit { if !m.request.isEmpty { run(.ask) } }
            .onAppear { fieldFocused = true }
        HStack {
            ForEach([AssistAction.explain, .fix, .doIt, .document], id: \.self) { a in
                Button(a.label) { run(a) }
            }
            Spacer()
            Button(action: listen) { Image(systemName: m.listening ? "mic.fill" : "mic") }
                .help("Talk instead of typing (or hold ⌃⌥V)").accessibilityLabel("Voice input")
            Button(action: schedule) { Image(systemName: "clock") }
                .disabled(m.request.isEmpty).help("Run this later or on repeat").accessibilityLabel("Schedule")
            Button("Ask") { run(.ask) }.keyboardShortcut(.defaultAction).disabled(m.request.isEmpty)
        }
        HStack(spacing: 10) {
            Menu {
                ForEach(AssistMode.allCases, id: \.self) { mode in
                    Button("\(mode.label): \(mode.summary)") { m.mode = mode }
                }
            } label: {
                Label(m.mode.label, systemImage: modeIcon(m.mode))
            }
            .fixedSize().help("Mode for Do it and Document (⇧⇥ to switch)")
            // ⇧⇥ cycles modes, like Claude Code
            Button("") { m.mode = m.mode.next }
                .keyboardShortcut(.tab, modifiers: .shift).frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
            Menu {
                Section("Who does the work") {
                    ForEach(workerModels, id: \.self) { name in
                        Toggle(name.capitalized, isOn: Binding(
                            get: { m.pickedModels.contains(name) },
                            set: { on in m.pickedModels = on ? m.pickedModels + [name] : m.pickedModels.filter { $0 != name } }))
                    }
                }
                Section("Lead / advisor") {
                    Button((m.advisor == nil ? "✓ " : "") + "Your default") { m.advisor = nil }
                    ForEach(["sonnet", "opus", "fable"], id: \.self) { name in
                        Button((m.advisor == name ? "✓ " : "") + name.capitalized) { m.advisor = name }
                    }
                }
            } label: {
                Label(modelsLabel, systemImage: "cpu")
            }
            .fixedSize().help("Pick the models that do the work, and the lead that plans and advises them")
            Toggle("Team", isOn: $m.team).toggleStyle(.checkbox).help("Split Do it / Document between several minis")
            if m.team {
                Picker("", selection: $m.teamSize) { ForEach(2...4, id: \.self) { Text("\($0)").tag($0) } }
                    .pickerStyle(.segmented).frame(width: 96).labelsHidden()
            }
            Spacer()
            if !m.skills.isEmpty {
                Menu("Skills") {
                    ForEach(m.skills, id: \.self) { name in
                        Button(name) { m.request = "Use the /\(name) skill: " + m.request; fieldFocused = true }
                    }
                }
                .fixedSize().help("Ask with one of your skills")
            }
        }
        Text("\(m.mode.label) mode: \(m.mode.summary) \(m.team ? "Team: \(m.teamSize) minis share the work." : "")")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }
}

// MARK: controller

final class AssistController {
    let model = AssistModel()
    let picker = AreaPicker()
    var panel: KeyPanel?
    var anchor = CGRect.zero
    var processes: [Process] = []          // every live run: single, planner, team workers, merge
    var runners: [RunnerController] = []   // Team minis (the solo runner is the global `runner`)
    var approvalSources: [(dir: String, runner: RunnerController)] = []
    var animation: Timer?
    var runDir: String?
    var runId = UUID()                     // stale callbacks from a stopped run are ignored
    var record: AssistRecord?
    var docsBefore: Set<String> = []
    var teamPlan: TeamPlan?
    var teamAction = AssistAction.doIt
    var teamRequest = ""
    var memDir: String { "\(home)/Desktop/Mini-Claude-Mem" }
    var docsDir: String { memDir + "/Documents" }
    var busy: Bool { !processes.isEmpty }
    /// Called once with the final text when a run ends (phone requests write it back to the phone).
    var onFinish: ((AssistRecord.Status, String) -> Void)?

    let home = FileManager.default.homeDirectoryForCurrentUser.path
    var previousApp: NSRunningApplication?
    var shotDir: String { sessionsDir.deletingLastPathComponent().appendingPathComponent("assist").path }

    func trigger() {
        if picker.isActive { return }
        if busy, panel != nil { panel?.makeKeyAndOrderFront(nil); return }
        askForAccessibilityOnce()
        let text = highlightedText()  // read before we take focus from the user's app
        let front = NSWorkspace.shared.frontmostApplication?.localizedName
        close()
        model.frontApp = front
        model.origin = nil
        model.skills = availableSkills()
        model.mode = AssistModel.defaultMode
        model.phase = .asking
        model.request = ""
        model.selectedText = text
        model.imagePath = nil
        try? FileManager.default.createDirectory(atPath: shotDir, withIntermediateDirectories: true)
        model.folder = assistFolder(sessions: loadSessions().map(\.state), fallback: shotDir) {
            var dir: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0, isDirectory: &dir) && dir.boolValue
        }
        if text != nil {
            show(near: CGRect(origin: NSEvent.mouseLocation, size: .zero))
        } else {
            pickArea()
        }
    }

    /// `mini-claude do "<request>"`: start a request without the bubble's input step (scripts, Shortcuts).
    func runDirect(_ request: String, action: AssistAction, mode: AssistMode?, teamSize: Int?,
                   origin: String? = nil, models: [String]? = nil, advisor: String? = nil) {
        if picker.isActive || busy { return }
        let front = NSWorkspace.shared.frontmostApplication?.localizedName
        close()
        model.frontApp = front
        model.skills = availableSkills()
        model.selectedText = nil
        model.imagePath = nil
        model.request = request
        model.mode = mode ?? AssistModel.defaultMode
        model.team = teamSize != nil
        model.teamSize = min(max(teamSize ?? 3, 2), 4)
        model.autoStartTeam = teamSize != nil
        model.origin = origin
        if let models { model.pickedModels = models }
        if let advisor { model.advisor = advisor }
        try? FileManager.default.createDirectory(atPath: shotDir, withIntermediateDirectories: true)
        model.folder = assistFolder(sessions: loadSessions().map(\.state), fallback: shotDir) {
            var dir: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0, isDirectory: &dir) && dir.boolValue
        }
        show(near: CGRect(origin: NSEvent.mouseLocation, size: .zero))
        run(action)
    }

    func pickArea() {
        panel?.orderOut(nil)
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            model.phase = .needsScreenRecording
            show(near: CGRect(origin: NSEvent.mouseLocation, size: .zero))
            return
        }
        picker.begin { [unowned self] rect in
            guard let rect else {
                if model.selectedText != nil { panel?.makeKeyAndOrderFront(nil) } else { close() }
                return
            }
            let path = shotDir + "/shot-\(UUID().uuidString).png"
            capture(rect, to: path) { [unowned self] ok in
                if ok {
                    removeShot()
                    model.imagePath = path
                    model.selectedText = nil
                } else {
                    model.phase = .failed("Couldn't capture that area.")
                }
                show(near: rect)
            }
        }
    }

    func capture(_ rect: CGRect, to path: String, done: @escaping (Bool) -> Void) {
        let primaryHeight = NSScreen.screens[0].frame.height
        // give the dimmed overlay a moment to leave the screen so it isn't in the shot
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-R", screencaptureRect(rect, primaryHeight: primaryHeight), path]
            p.terminationHandler = { proc in
                let ok = proc.terminationStatus == 0 && FileManager.default.fileExists(atPath: path)
                DispatchQueue.main.async { done(ok) }
            }
            do { try p.run() } catch { done(false) }
        }
    }

    private func badge(_ mode: AssistMode) -> String? { mode == .normal ? nil : mode.label }

    private func docsListing() -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: docsDir)) ?? [])
    }

    /// Fresh run folder, record and run id.
    private func beginRun(action: AssistAction, request: String, typed: String, mode: AssistMode) -> String {
        removeRunDir()
        runId = UUID()
        let dir = shotDir + "/run-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        runDir = dir
        record = AssistRecord(started: Date(), action: action, request: request, typedRequest: typed, app: model.frontApp,
                              selectedText: model.selectedText, screenshotFile: nil, folder: model.folder)
        record?.mode = mode
        record?.origin = model.origin
        if currentWorkspace != .desktop { record?.workspace = currentWorkspace.label }
        let workersText = model.pickedModels.isEmpty ? "Claude Code's default" : model.pickedModels.map(\.capitalized).joined(separator: ", ")
        record?.models = workersText + (model.advisor.map { ", lead/advisor \($0.capitalized)" } ?? "")
        docsBefore = docsListing()
        return dir
    }

    private func memoryIndex() -> String? {
        let index = memDir + "/index.md"
        return FileManager.default.fileExists(atPath: index) ? index : nil
    }

    func run(_ action: AssistAction, mode override: AssistMode? = nil, planned: String? = nil, levelAsked: Bool = false) {
        let typed = model.request.trimmingCharacters(in: .whitespacesAndNewlines)
        var request = typed.isEmpty ? action.defaultRequest : typed
        let mode = override ?? model.mode
        // Humanizer without a level: ask which one in the pointer bubble (only when someone's at the Mac)
        if !levelAsked, planned == nil, model.origin == nil || model.origin == "Voice", needsHumanizerLevel(request) {
            let question = ApprovalRequest(id: UUID().uuidString, title: "Which Humanizer level?",
                                           detail: "Skip uses Professional.", isCode: false, choices: humanizerLevels)
            runner.ask(question) { [weak self] level in
                guard let self else { return }
                if !level.isEmpty { self.model.request = typed + " (Humanizer \(level))" }
                if !action.canEdit { runner.end() }
                self.run(action, mode: override, levelAsked: true)
            }
            return
        }
        if model.team, action.canEdit, planned == nil { planTeam(action, request: request, typed: typed); return }
        if let planned { request += "\n\nFollow this plan you made earlier:\n" + planned }

        let dir = beginRun(action: action, request: request, typed: typed, mode: mode)
        let index = memoryIndex()
        let prompt = assistPrompt(action: action, request: request, imagePath: model.imagePath, selectedText: model.selectedText,
                                  folder: model.folder, memoryIndex: index)
        var spec = LaunchSpec(action: action, mode: mode, prompt: prompt, folder: model.folder, runDir: dir, shotDir: shotDir,
                              memoryDir: index == nil ? nil : memDir, docsDir: action == .document ? docsDir : nil)
        spec.model = model.pickedModels.first
        spec.advisor = model.advisor
        spec.local = model.forceLocal
        if spec.local { record?.fellBack = true; runner.model.badge = "qwen" }
        model.forceLocal = false
        if action.canEdit {
            runner.model.badge = badge(mode)
            runner.begin()
            approvalSources = [(dir, runner)]
        }
        let id = runId
        switch launchClaude(spec, events: { [weak self] e in
            guard let self, id == self.runId else { return }
            switch e {
            case .finished(let text, let isError, let cost, let errText, let status):
                self.processes = []
                self.model.approval = nil
                runner.end()
                if let text, !isError, !text.isEmpty {
                    self.model.lastRun = (action, typed, mode)
                    self.model.phase = .done(text)
                    self.finishRecord(.done, result: text, cost: cost)
                } else {
                    let message = "Claude Code stopped (exit \(status)). \((text ?? errText).prefix(400))"
                    self.model.phase = .failed(message)
                    self.finishRecord(.failed, result: message, cost: cost)
                }
                self.removeRunDir()
                self.resize()
            default:
                self.recordEvent(e, worker: nil, runner: runner)
            }
        }) {
        case .failure(let e):
            model.phase = .failed(e.message)
            runner.end()
            return
        case .success(let p):
            processes = [p]
        }
        model.progress = ""
        model.approval = nil
        model.phase = .working
        let cap: Double = action.canEdit ? 900 : 300  // acting runs get longer: they may wait on your approvals
        DispatchQueue.main.asyncAfter(deadline: .now() + cap) { [weak self] in
            if self?.runId == id { self?.processes.forEach { $0.terminate() } }
        }
        resize()
    }

    /// Progress, steps and runner moves shared by every kind of run.
    private func recordEvent(_ e: RunEvent, worker: String?, runner r: RunnerController) {
        switch e {
        case .progress(let text): model.progress = text
        case .step(let step): record?.steps.append(worker.map { "\($0): \(step)" } ?? step)
        case .tool(let tool): record?.tools[tool, default: 0] += 1
        case .command(let cmd): record?.commands.append(cmd)
        case .targets(let targets, let shots): targets.forEach { r.perform($0, shot: shots[$0.windowId]) }
        case .fellBack(let next):
            processes.append(next)
            record?.fellBack = true
            model.progress = "Claude hit its limit. Continuing on \(fallbackBaseModel) (local, slower, less reliable)…"
            r.model.badge = "qwen"
        case .finished: break
        }
    }

    /// Plan mode's Go: run the same request again in `mode`, following the plan it wrote.
    func go(_ mode: AssistMode) {
        guard let last = model.lastRun, case .done(let plan) = model.phase else { return }
        model.request = last.request
        run(last.action, mode: mode, planned: plan)
    }

    // MARK: Team mode

    func planTeam(_ action: AssistAction, request: String, typed: String) {
        let dir = beginRun(action: action, request: request, typed: typed, mode: model.mode)
        teamAction = action
        teamRequest = request
        let spec = LaunchSpec(action: .ask, mode: .plan,
                              prompt: teamPlannerPrompt(request: request, size: model.teamSize, imagePath: model.imagePath,
                                                        selectedText: model.selectedText),
                              folder: model.folder, runDir: dir + "/planner", shotDir: shotDir,
                              model: model.advisor)  // the lead plans
        let id = runId
        switch launchClaude(spec, events: { [weak self] e in
            guard let self, id == self.runId else { return }
            guard case .finished(let text, let isError, _, let errText, _) = e else {
                if case .progress = e { self.model.progress = "Splitting the work between \(self.model.teamSize) minis…" }
                if case .fellBack(let next) = e { self.processes.append(next); self.record?.fellBack = true }
                return
            }
            self.processes = []
            guard !isError, let text, let plan = parseTeamPlan(text, maxTasks: self.model.teamSize) else {
                let message = "The planner couldn't split this into parallel tasks. Try it without Team. \((text ?? errText).prefix(200))"
                self.model.phase = .failed(message)
                self.finishRecord(.failed, result: message, cost: nil)
                self.resize()
                return
            }
            self.teamPlan = plan
            if self.model.autoStartTeam { self.startTeam() } else { self.model.phase = .teamProposal(plan); self.resize() }
        }) {
        case .failure(let e): model.phase = .failed(e.message); return
        case .success(let p): processes = [p]
        }
        model.progress = "Splitting the work between \(model.teamSize) minis…"
        model.workers = []
        model.phase = .working
        resize()
    }

    func startTeam() {
        guard let plan = teamPlan, let dir = runDir else { return }
        let brain = dir + "/brain"
        Brain.create(dir: brain, plan: plan)
        let mode: AssistMode = model.mode == .plan ? .normal : model.mode  // the proposal was the plan
        record?.mode = mode
        model.workers = plan.tasks.enumerated().map { i, t in
            WorkerStatus(id: t.id, name: "Mini \(i + 1)", title: t.title, progress: "Starting…", state: "working")
        }
        model.phase = .working
        approvalSources = []
        var remaining = plan.tasks.count
        let id = runId
        for (i, task) in plan.tasks.enumerated() {
            let name = "Mini \(i + 1)"
            let workerModelName = workerModel(i, picked: model.pickedModels)
            let r = RunnerController(index: i + 1, tag: workerModelName.map { "\(name) · \($0)" } ?? name)
            r.model.badge = badge(mode)
            r.begin()
            runners.append(r)
            let workerDir = dir + "/w\(i + 1)"
            approvalSources.append((workerDir, r))
            Brain.update(task: task.id, dir: brain) { $0.owner = name; $0.status = "doing" }
            let spec = LaunchSpec(action: teamAction, mode: mode,
                                  prompt: teamWorkerPrompt(task: task, worker: name, request: teamRequest, others: plan.tasks),
                                  folder: model.folder, runDir: workerDir, shotDir: shotDir,
                                  docsDir: teamAction == .document ? docsDir : nil, worker: name, brainDir: brain, taskId: task.id,
                                  model: workerModelName, advisor: model.advisor)
            let launched = launchClaude(spec, events: { [weak self] e in
                guard let self, id == self.runId else { return }
                switch e {
                case .progress(let text):
                    self.updateWorker(i) { $0.progress = text }
                case .finished(let text, let isError, _, let errText, _):
                    r.end()
                    // a worker that never called task_done still leaves its final reply on the board
                    Brain.update(task: task.id, dir: brain) { t in
                        if t.status != "done" { t.status = isError ? "failed" : "done"; t.result = text ?? errText }
                    }
                    Brain.release(worker: name, dir: brain)
                    self.updateWorker(i) { $0.state = isError ? "failed" : "done"; $0.progress = isError ? "Stopped" : "Done" }
                    remaining -= 1
                    if remaining == 0 { self.mergeTeam() }
                default:
                    self.recordEvent(e, worker: name, runner: r)
                }
            })
            switch launched {
            case .success(let p): processes.append(p)
            case .failure(let e):
                r.end()
                updateWorker(i) { $0.state = "failed"; $0.progress = e.message }
                remaining -= 1
            }
        }
        if remaining == 0 { mergeTeam() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 900) { [weak self] in
            if self?.runId == id { self?.processes.forEach { $0.terminate() } }
        }
        resize()
    }

    private func updateWorker(_ i: Int, _ change: (inout WorkerStatus) -> Void) {
        guard model.workers.indices.contains(i) else { return }
        change(&model.workers[i])
    }

    func mergeTeam() {
        guard let plan = teamPlan, let dir = runDir else { return }
        let brain = dir + "/brain"
        let board = Brain.board(dir: brain)
        record?.team = board.map { ($0.owner ?? "?", $0.title, $0.status, $0.result ?? "") }
        runners.forEach { $0.end() }
        runners = []
        model.workers = []
        model.progress = "Putting it together…"
        let mergeAction: AssistAction = teamAction == .document ? .document : .ask
        let mergeDir = dir + "/merge"
        let mode = record?.mode ?? .normal
        approvalSources = []
        if mergeAction.canEdit {
            runner.model.badge = badge(mode)
            runner.begin()
            approvalSources = [(mergeDir, runner)]
        }
        let spec = LaunchSpec(action: mergeAction, mode: mode,
                              prompt: teamMergePrompt(request: teamRequest, plan: plan, board: board, notes: Brain.notes(dir: brain)),
                              folder: model.folder, runDir: mergeDir, shotDir: shotDir,
                              docsDir: mergeAction == .document ? docsDir : nil, model: model.advisor)
        let id = runId
        switch launchClaude(spec, events: { [weak self] e in
            guard let self, id == self.runId else { return }
            switch e {
            case .finished(let text, let isError, let cost, let errText, let status):
                self.processes = []
                self.model.approval = nil
                runner.end()
                if let text, !isError, !text.isEmpty {
                    self.model.lastRun = nil
                    self.model.phase = .done(text)
                    self.finishRecord(.done, result: text, cost: cost)
                } else {
                    let message = "The merge step stopped (exit \(status)). \((text ?? errText).prefix(300))"
                    self.model.phase = .failed(message)
                    self.finishRecord(.failed, result: message, cost: cost)
                }
                self.removeRunDir()
                self.resize()
            default:
                self.recordEvent(e, worker: nil, runner: runner)
            }
        }) {
        case .failure(let e):
            processes = []
            model.phase = .failed(e.message)
        case .success(let p):
            processes = [p]
        }
        resize()
    }

    /// Shows a message in the bubble (setup instructions and the like).
    func showMessage(_ text: String) {
        if busy { return }
        close()
        model.lastRun = nil
        model.phase = .done(text)
        show(near: CGRect(origin: NSEvent.mouseLocation, size: .zero))
    }

    // MARK: schedules

    func showScheduleForm() {
        model.scheduleAction = .doIt
        model.phase = .scheduling
        resize()
    }

    func saveSchedule() {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: model.scheduleTime)
        let schedule = Schedule(request: model.request, action: model.scheduleAction.rawValue, mode: model.mode.rawValue,
                                repeatRule: model.scheduleRepeat, hour: parts.hour ?? 9, minute: parts.minute ?? 0)
        ScheduleStore.save(ScheduleStore.load() + [schedule])
        model.lastRun = nil
        model.phase = .done("Scheduled: “\(schedule.request)” \(schedule.summary), as \(model.scheduleAction.label) in \(model.mode.label) mode.\n\nManage it from the widget's right-click menu → Schedules.")
        resize()
    }

    // MARK: approvals

    /// Called on the animation tick: hands each run's pending question to its runner mini.
    func checkApprovals() {
        guard busy else { return }
        var first: ApprovalRequest?
        for source in approvalSources {
            let r = source.runner, dir = source.dir
            guard let request = ApprovalBox.pending(dir: dir) else { continue }
            first = first ?? request
            if model.origin != nil, let reply = phone.mirror(request) {  // answered from the phone
                ApprovalBox.answer(request.id, text: reply, dir: dir)
                r.cancelAsk()
                record?.checks.append((request.title, "\(reply) (from phone)"))
                continue
            }
            notify.approvalPending(request, background: model.origin != nil)
            if let tapped = notify.reply(for: request.id) {  // answered from the notification
                let reply = request.isQuestion ? tapped : (tapped.lowercased() == "allow" ? "allow" : "deny")
                ApprovalBox.answer(request.id, text: reply, dir: dir)
                r.cancelAsk()
                record?.checks.append((request.title, "\(tapped) (from notification)"))
                continue
            }
            r.ask(request) { [weak self] reply in
                ApprovalBox.answer(request.id, text: reply, dir: dir)
                let shown = request.isQuestion ? (reply.isEmpty ? "(skipped)" : reply) : (reply == "allow" ? "Allowed" : "Denied")
                let question = request.detail.isEmpty || request.isQuestion ? request.title : "\(request.title) \(request.detail)"
                self?.record?.checks.append((question, shown))
            }
        }
        if model.origin != nil {
            phone.clearStale(pending: Set(approvalSources.compactMap { ApprovalBox.pending(dir: $0.dir)?.id }))
        }
        if first != model.approval {
            model.approval = first
            resize()
        }
    }

    /// Writes the request's record to ~/Desktop/Mini-Claude-Mem and adds it to the index.
    func finishRecord(_ status: AssistRecord.Status, result: String, cost: Double?) {
        if let done = onFinish { onFinish = nil; done(status, result) }
        if status == .done, voice.speakAnswers { voice.speak(result) }
        guard var r = record else { return }
        record = nil
        notify.finished(status: status, title: r.title, result: result, seconds: Date().timeIntervalSince(r.started), origin: model.origin)
        // AI Checker scores pop up at the pointer, the same way approvals do
        if status == .done, r.tools.keys.contains(where: { $0.contains("ai-checker") }) {
            let scores = ApprovalRequest(id: UUID().uuidString, title: "AI Checker", detail: result, isCode: false, choices: ["OK"])
            runner.ask(scores) { _ in runner.end() }
        }
        r.finished = Date()
        r.status = status
        r.documents = docsListing().subtracting(docsBefore).sorted().map { docsDir + "/" + $0 }
        r.result = result
        r.cost = cost
        let memDir = self.memDir, shotPath = model.imagePath
        // background: the first write may wait on macOS's one-time Desktop folder prompt
        DispatchQueue.global(qos: .utility).async { Self.writeRecord(r, memDir: memDir, shotPath: shotPath) }
    }

    static func writeRecord(_ record: AssistRecord, memDir: String, shotPath: String?) {
        var r = record
        let fm = FileManager.default
        try? fm.createDirectory(atPath: memDir, withIntermediateDirectories: true)
        let name = recordFileName(r)
        if let shot = shotPath {
            let shotName = (name as NSString).deletingPathExtension + ".png"
            if (try? fm.copyItem(atPath: shot, toPath: memDir + "/" + shotName)) != nil { r.screenshotFile = shotName }
        }
        try? renderRecord(r).write(toFile: memDir + "/" + name, atomically: true, encoding: .utf8)
        let index = memDir + "/index.md"
        if !fm.fileExists(atPath: index) {
            try? "# Mini-Claude-Mem\n\nOne line per assist request, newest last.\n\n".write(toFile: index, atomically: true, encoding: .utf8)
        }
        if let h = FileHandle(forWritingAtPath: index) {
            h.seekToEndOfFile()
            h.write(Data((indexLine(r, fileName: name) + "\n").utf8))
            try? h.close()
        }
    }

    /// Personal skills plus the skills of the plugins assist loads, minus the blocked ones.
    func availableSkills() -> [String] {
        let fm = FileManager.default
        var names: [String] = []
        let personal = "\(home)/.claude/skills"
        for d in (try? fm.contentsOfDirectory(atPath: personal)) ?? [] where fm.fileExists(atPath: "\(personal)/\(d)/SKILL.md") {
            names.append(d)
        }
        if let data = try? Data(contentsOf: URL(fileURLWithPath: "\(home)/.claude/plugins/installed_plugins.json")),
           let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            let plugins = json["plugins"] as? [String: Any] ?? json
            for (id, value) in plugins {
                let plugin = String(id.split(separator: "@").first ?? "")
                guard assistPlugins.contains(plugin) else { continue }
                let entry = (value as? [[String: Any]])?.first ?? value as? [String: Any]
                guard let path = entry?["installPath"] as? String else { continue }
                for d in (try? fm.contentsOfDirectory(atPath: path + "/skills")) ?? []
                where fm.fileExists(atPath: "\(path)/skills/\(d)/SKILL.md") {
                    names.append("\(plugin):\(d)")
                }
            }
        }
        for dir in bundledPluginDirs() {
            let plugin = (dir as NSString).lastPathComponent
            for d in (try? fm.contentsOfDirectory(atPath: dir + "/skills")) ?? [] where fm.fileExists(atPath: "\(dir)/skills/\(d)/SKILL.md") {
                names.append("\(plugin):\(d)")
            }
        }
        return names.filter { n in !blockedSkills.contains { n == $0 || n.hasSuffix(":" + $0) } }.sorted()
    }

    /// Deleting the run folder also tells a waiting approval server the answer is no.
    func removeRunDir() {
        if let dir = runDir { try? FileManager.default.removeItem(atPath: dir) }
        runDir = nil
    }

    func show(near rect: CGRect) {
        anchor = rect
        if panel == nil {
            let host = NSHostingController(rootView: AssistView(
                m: model, run: { [unowned self] in run($0) }, pickArea: { [unowned self] in pickArea() },
                close: { [unowned self] in close() }, go: { [unowned self] in go($0) },
                startTeam: { [unowned self] in startTeam() },
                listen: { voice.toggle() }, schedule: { [unowned self] in showScheduleForm() },
                saveSchedule: { [unowned self] in saveSchedule() }))
            host.sizingOptions = [.preferredContentSize]
            let p = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.contentViewController = host
            p.isFloatingPanel = true
            p.level = .floating
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel = p
            animation = Timer.scheduledTimer(withTimeInterval: 0.125, repeats: true) { [unowned self] _ in
                model.now = Date().timeIntervalSince1970
                checkApprovals()
            }
        }
        resize()
        if let front = NSWorkspace.shared.frontmostApplication, front != NSRunningApplication.current { previousApp = front }
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
    }

    /// Places the bubble just below the anchor (or above it if there's no room), kept on screen.
    func resize() {
        guard let panel, let view = panel.contentViewController?.view else { return }
        let size = view.fittingSize
        let screen = (NSScreen.screens.first { $0.frame.intersects(anchor.insetBy(dx: -1, dy: -1)) } ?? NSScreen.main)?.visibleFrame
            ?? .zero
        var origin = CGPoint(x: anchor.minX, y: anchor.minY - size.height - 10)
        if origin.y < screen.minY { origin.y = anchor.maxY + 10 }
        origin.x = min(max(origin.x, screen.minX + 8), screen.maxX - size.width - 8)
        origin.y = min(max(origin.y, screen.minY + 8), screen.maxY - size.height - 8)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    func close() {
        if busy { finishRecord(.stopped, result: "You stopped the task.", cost: nil) }
        record = nil
        runId = UUID()
        processes.forEach { $0.terminate() }
        processes = []
        runner.end()
        runners.forEach { $0.end() }
        runners = []
        approvalSources = []
        teamPlan = nil
        model.workers = []
        model.autoStartTeam = false
        removeRunDir()
        model.approval = nil
        animation?.invalidate()
        animation = nil
        panel?.orderOut(nil)
        panel = nil
        // hand focus back so macOS doesn't pick an app on another desktop and switch you there
        if NSApp.isActive { previousApp?.activate() }
        previousApp = nil
        removeShot()
        model.phase = .asking
    }

    /// Screenshots never outlive the bubble.
    func removeShot() {
        if let path = model.imagePath { try? FileManager.default.removeItem(atPath: path) }
        model.imagePath = nil
    }

    func claudeExecutable() -> URL? {
        ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", "\(home)/.claude/local/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    func cuaDriverExecutable() -> String? {
        ["\(home)/.local/bin/cua-driver", "/opt/homebrew/bin/cua-driver", "/usr/local/bin/cua-driver"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func askForAccessibilityOnce() {
        let d = UserDefaults.standard
        guard !AXIsProcessTrusted(), !d.bool(forKey: "askedAccessibility") else { return }
        d.set(true, forKey: "askedAccessibility")
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }
}

let assist = AssistController()
