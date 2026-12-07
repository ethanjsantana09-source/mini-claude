import AppKit
import MiniClaudeCore
import SwiftUI

let maxVisible = 6
let cellWidth: CGFloat = 64
let cellSpacing: CGFloat = 4
let edgePadding: CGFloat = 6

final class Model: ObservableObject {
    @Published var minis: [(id: String, state: SessionState)] = []
    @Published var now = Date().timeIntervalSince1970
    @Published var walking = false
    @Published var pinned = UserDefaults.standard.bool(forKey: "pinned")

    var anyAsk: Bool { minis.contains { display($0.state, now: now).ask != nil } }

    func tick() { now = Date().timeIntervalSince1970 }

    func reload() {
        // shortcut: polls a handful of tiny files at 2 Hz instead of an FSEvents watcher; fine for <50 sessions.
        minis = loadSessions()
            .filter { !isStale($0.state, now: now) }
            .sorted { ($0.state.startedAt, $0.id) < ($1.state.startedAt, $1.id) }
    }
}

struct MiniView: View {
    let state: SessionState?
    let now: Double
    let walking: Bool

    var body: some View {
        var d = state.map { display($0, now: now) } ?? Display(pose: .sleeping, ask: nil)
        if walking { d.pose = .walking }
        return VStack(spacing: 2) {
            Image(decorative: renderImage(d, t: now), scale: 1)
                .interpolation(.none).resizable()
                .frame(width: CGFloat(spriteWidth * 3), height: CGFloat(spriteHeight * 3))
            Text(state?.project ?? "no sessions")
                .font(.system(size: 10, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(.white)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(.black.opacity(0.55), in: Capsule())
        }
        .frame(width: cellWidth)  // fixed width so a click's x maps to one mini
        .opacity(state == nil ? 0.5 : 1)
        .help(tooltip(d))
        .accessibilityElement()
        .accessibilityLabel(tooltip(d))
    }

    func tooltip(_ d: Display) -> String {
        guard let s = state else { return "Mini Claude: no active Claude sessions" }
        var lines = ["\(s.project): \(d.pose.rawValue)"]
        if let ask = d.ask {
            lines.append(["permission": "Needs your permission", "question": "Has a question",
                          "reminder": "Waiting on you"][ask.rawValue]!)
        }
        if let m = s.message { lines.append(m) }
        lines.append("Double-click to jump there · drag to pin · triple-click to roam")
        return lines.joined(separator: "\n")
    }
}

struct RootView: View {
    @ObservedObject var model: Model

    var body: some View {
        HStack(alignment: .bottom, spacing: cellSpacing) {
            if model.minis.isEmpty {
                MiniView(state: nil, now: model.now, walking: model.walking)
            }
            ForEach(model.minis.prefix(maxVisible), id: \.id) { m in
                MiniView(state: m.state, now: model.now, walking: model.walking)
            }
            if model.minis.count > maxVisible {
                Text("+\(model.minis.count - maxVisible)")
                    .font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                    .padding(6).background(.black.opacity(0.55), in: Capsule())
                    .padding(.bottom, 30)
            }
        }
        .padding(edgePadding)
        .overlay(alignment: .topTrailing) {
            if model.pinned {
                Image(systemName: "pin.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                    .padding(3).background(.black.opacity(0.6), in: Circle())
                    .accessibilityLabel("Pinned")
            }
        }
        .fixedSize()
        .contextMenu {
            Button("Assist… (\(assistHotKeyLabel))") { assist.trigger() }
            Menu("Schedules") {
                let schedules = ScheduleStore.load()
                if schedules.isEmpty { Text("No schedules yet. Type a request and click the clock in the bubble.") }
                ForEach(schedules) { s in
                    Menu("\(s.paused ? "⏸ " : "")\(s.request.prefix(40)) · \(s.summary)") {
                        Button("Run now") { scheduler.run(s) }
                        Button(s.paused ? "Resume" : "Pause") { scheduler.update(s.id) { $0.paused.toggle() } }
                        Button("Delete") { scheduler.delete(s.id) }
                    }
                }
            }
            Menu("Where Mini Claude works: \(currentWorkspace.label)") {
                ForEach(Workspace.allCases, id: \.self) { w in
                    Button((currentWorkspace == w ? "✓ " : "") + w.label) {
                        currentWorkspace = w
                        if w == .otherDesktop { assist.showMessage(otherDesktopGuide()) }
                        guard w == .vm else { return }
                        if VM.isSetUp { VM.start() }  // boot it now so the first request doesn't wait
                        else { assist.showMessage("The virtual Mac isn't set up yet. In Terminal, run vm-setup.sh from the mini-claude folder (it downloads about 18 GB once). Until then, requests that act will say so.") }
                    }
                }
                if VM.isSetUp {
                    Divider()
                    Button("Show the virtual Mac") {
                        VM.show()
                        assist.showMessage("To keep the virtual Mac on Desktop 1: open Mission Control and drag its window onto Desktop 1, or right-click Lume's Dock icon › Options › Assign To › Desktop 1. It stays there after that.")
                    }
                    Button("Stop the virtual Mac (frees its memory)") { VM.stop() }
                }
            }
            Button((voice.speakAnswers ? "✓ " : "") + "Speak answers") {
                UserDefaults.standard.set(!voice.speakAnswers, forKey: "speakAnswers")
            }
            Button((localFallbackEnabled ? "✓ " : "") + "Fall back to local model (\(fallbackBaseModel)) when Claude runs out") {
                UserDefaults.standard.set(!localFallbackEnabled, forKey: "localFallback")
            }
            Button((phone.enabled ? "✓ " : "") + "Phone control (iCloud Drive › Mini Claude)") { phone.setEnabled(!phone.enabled) }
            if notify.enabled {
                Menu("✓ Phone notifications (ntfy)") {
                    Button("Show setup") { showNtfySetup() }
                    Button("Send a test notification") { notify.sendTest() }
                    Button("Turn off") { notify.disable() }
                }
            } else {
                Button("Phone notifications (ntfy)…") { notify.enable(); showNtfySetup() }
            }
            Menu("Default mode") {
                ForEach(AssistMode.allCases, id: \.self) { mode in
                    Button((AssistModel.defaultMode == mode ? "✓ " : "") + "\(mode.label): \(mode.summary)") {
                        UserDefaults.standard.set(mode.rawValue, forKey: "defaultMode")
                    }
                }
            }
            Button(model.pinned ? "Unpin and roam" : "Pin here") { controller.togglePin() }
            Button("Quit Mini Claude") { NSApp.terminate(nil) }
        }
    }
}

/// Takes over left-mouse handling: drag moves and pins, double-click jumps, triple-click unpins.
final class WidgetHostingView<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { controller.mouseDown() }
    override func mouseDragged(with e: NSEvent) { controller.mouseDragged() }
    override func mouseUp(with e: NSEvent) {
        controller.mouseUp(clickCount: e.clickCount, x: convert(e.locationInWindow, from: nil).x)
    }
}

final class Controller {
    let model = Model()
    var panel: NSPanel!
    var host: WidgetHostingView<RootView>!

    var corner: Corner?
    var walkTimer: Timer?
    // MINI_CLAUDE_HOP_SECONDS shortens the 2.5-5 min wait between corners (for testing)
    let hopRange: ClosedRange<Double> = Double(ProcessInfo.processInfo.environment["MINI_CLAUDE_HOP_SECONDS"] ?? "").map { $0...$0 } ?? 150...300
    lazy var nextHop = Date().addingTimeInterval(.random(in: hopRange))
    var dragStart = CGPoint.zero, frameStart = CGPoint.zero, didDrag = false, mouseIsDown = false
    var pendingJump: DispatchWorkItem?

    var screens: [CGRect] { NSScreen.screens.map(\.visibleFrame) }

    func start() {
        model.reload()
        host = WidgetHostingView(rootView: RootView(model: model))
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 80, height: 100),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = host
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.allowsToolTipsWhenApplicationIsInactive = true
        panel.setContentSize(host.fittingSize)

        let d = UserDefaults.standard
        if model.pinned {
            let saved = CGPoint(x: d.double(forKey: "pinnedX"), y: d.double(forKey: "pinnedY"))
            panel.setFrameOrigin(clamp(saved, size: panel.frame.size, screens: screens))
        } else {
            let main = NSScreen.main?.visibleFrame ?? screens[0]
            corner = Corner(screen: main, right: true, top: false)
            panel.setFrameOrigin(corner!.origin(for: panel.frame.size))
        }
        panel.orderFrontRegardless()

        registerAssistHotKey { assist.trigger() }
        voice.registerVoiceHotKey()
        scheduler.start()
        phone.start()
        // `mini-claude assist` from a script or another shortcut tool triggers the same thing
        DistributedNotificationCenter.default().addObserver(forName: .init("com.miniclaude.assist"), object: nil, queue: .main) { _ in
            assist.trigger()
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.miniclaude.demo"), object: nil, queue: .main) { note in
            runnerDemo(app: note.userInfo?["app"] as? String ?? "Finder")
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.miniclaude.assist.do"), object: nil, queue: .main) { note in
            guard let request = note.userInfo?["request"] as? String, !request.isEmpty else { return }
            let info = note.userInfo ?? [:]
            assist.model.forceLocal = info["local"] != nil
            assist.runDirect(request, action: AssistAction(rawValue: info["action"] as? String ?? "") ?? .doIt,
                             mode: AssistMode(rawValue: info["mode"] as? String ?? ""),
                             teamSize: (info["team"] as? String).flatMap(Int.init),
                             models: (info["model"] as? String).map { $0.components(separatedBy: ",") },
                             advisor: info["advisor"] as? String)
        }
        Timer.scheduledTimer(withTimeInterval: 0.125, repeats: true) { [unowned self] _ in model.tick() }
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [unowned self] _ in housekeeping() }
    }

    func housekeeping() {
        model.reload()
        let size = host.fittingSize
        guard walkTimer == nil, !mouseIsDown else { return }

        // re-anchor after the row grows/shrinks or a screen goes away
        var origin = panel.frame.origin
        if model.pinned {
            origin = clamp(origin, size: size, screens: screens)
        } else {
            if corner == nil || !allCorners(screens).contains(corner!) {
                corner = nearestCorner(to: origin, size: size, screens: screens)
            }
            if let c = corner { origin = c.origin(for: size) }
        }
        if panel.frame.size != size || panel.frame.origin != origin {
            panel.setFrame(NSRect(origin: origin, size: size), display: true)
        }

        guard !model.pinned, Date() >= nextHop else { return }
        // Reduce Motion: no automatic walking around the screen (HIG accessibility › Motion)
        if model.anyAsk || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || panel.frame.insetBy(dx: -20, dy: -20).contains(NSEvent.mouseLocation) {
            nextHop = Date().addingTimeInterval(30)  // someone needs you, or you're pointing at it: stay put
        } else {
            hop()
        }
    }

    // MARK: roaming

    func hop() {
        let size = panel.frame.size
        let mouse = NSEvent.mouseLocation
        let options = allCorners(screens).filter { c in
            c != corner && !CGRect(origin: c.origin(for: size), size: size).insetBy(dx: -60, dy: -60).contains(mouse)
        }
        if let next = options.randomElement() { walk(to: next) } else { scheduleHop() }
    }

    func walk(to target: Corner) {
        let start = panel.frame.origin
        let end = target.origin(for: panel.frame.size)
        let duration = min(8, max(2, hypot(end.x - start.x, end.y - start.y) / 180))
        let t0 = CACurrentMediaTime()
        model.walking = true
        walkTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [unowned self] _ in
            let p = min(1, (CACurrentMediaTime() - t0) / duration)
            let e = p < 0.5 ? 2 * p * p : 1 - pow(-2 * p + 2, 2) / 2  // ease in-out
            panel.setFrameOrigin(CGPoint(x: start.x + (end.x - start.x) * e, y: start.y + (end.y - start.y) * e))
            if p >= 1 {
                corner = target
                stopWalking()
                scheduleHop()
            }
        }
    }

    func stopWalking() {
        walkTimer?.invalidate()
        walkTimer = nil
        model.walking = false
    }

    func scheduleHop() { nextHop = Date().addingTimeInterval(.random(in: hopRange)) }

    // MARK: pinning

    func pin() {
        model.pinned = true
        corner = nil
        let d = UserDefaults.standard
        d.set(true, forKey: "pinned")
        d.set(Double(panel.frame.minX), forKey: "pinnedX")
        d.set(Double(panel.frame.minY), forKey: "pinnedY")
    }

    func unpin() {
        model.pinned = false
        UserDefaults.standard.set(false, forKey: "pinned")
        if let c = nearestCorner(to: panel.frame.origin, size: panel.frame.size, screens: screens) { walk(to: c) }
    }

    func togglePin() { model.pinned ? unpin() : pin() }

    // MARK: mouse

    func mouseDown() {
        mouseIsDown = true
        didDrag = false
        dragStart = NSEvent.mouseLocation
        frameStart = panel.frame.origin
    }

    func mouseDragged() {
        let m = NSEvent.mouseLocation
        if !didDrag {
            guard hypot(m.x - dragStart.x, m.y - dragStart.y) >= 3 else { return }
            didDrag = true
            stopWalking()
            pendingJump?.cancel()
        }
        panel.setFrameOrigin(CGPoint(x: frameStart.x + m.x - dragStart.x, y: frameStart.y + m.y - dragStart.y))
    }

    func mouseUp(clickCount: Int, x: CGFloat) {
        mouseIsDown = false
        if didDrag { pin(); return }
        switch clickCount {
        case 2:
            // wait out the system double-click interval so a triple-click doesn't also jump
            let index = cellIndex(atX: x, padding: edgePadding, cell: cellWidth, spacing: cellSpacing,
                                  count: min(model.minis.count, maxVisible))
            let work = DispatchWorkItem { [unowned self] in
                if let i = index, i < model.minis.count { jump(to: model.minis[i].state) }
            }
            pendingJump = work
            DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
        case 3:
            pendingJump?.cancel()
            if model.pinned { unpin() }
        default:
            break
        }
    }
}

let controller = Controller()

func runWidget() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)  // no Dock icon
    quitOtherInstances()
    controller.start()
    app.run()
}

/// Only one widget may run: a newly started copy asks any older one to quit (a normal quit, exit 0,
/// so the login agent doesn't restart it). Covers opening the app by hand while the login item runs.
func quitOtherInstances() {
    let me = ProcessInfo.processInfo.processIdentifier
    let others = NSRunningApplication.runningApplications(withBundleIdentifier: "com.miniclaude.widget")
        .filter { $0.processIdentifier != me }
    others.forEach { $0.terminate() }
    let deadline = Date().addingTimeInterval(3)
    while others.contains(where: { !$0.isTerminated }), Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    others.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
}

func showNtfySetup() {
    guard let topic = notify.topic else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(topic, forType: .string)
    assist.showMessage("""
    **Phone notifications are on.** On your iPhone:
    1. Install **ntfy** from the App Store.
    2. Tap **+**, and subscribe to the topic **\(topic)** (server: ntfy.sh). It's copied to your clipboard.
    3. Allow notifications. A test notification has just been sent.

    You'll get a notification when a phone, scheduled or voice task finishes, or anything that took over a minute, and when a task needs you. Approvals have **Allow / Deny** buttons right on the notification.

    Keep the topic private: anyone who knows it could read these notifications or send answers. What a notification says passes through ntfy.sh's servers.
    """)
}

/// How to pin the apps Mini Claude uses to their own desktop, naming the apps its records use most.
func otherDesktopGuide() -> String {
    let index = (try? String(contentsOfFile: assist.memDir + "/index.md", encoding: .utf8)) ?? ""
    let known = ["Google Chrome", "Safari", "TextEdit", "Pages", "Notes", "Mail", "Microsoft Word", "Finder", "Preview", "Numbers"]
    let used = known.map { app in (app, index.components(separatedBy: app).count - 1) }.filter { $0.1 > 0 }
        .sorted { $0.1 > $1.1 }.prefix(4).map(\.0)
    let apps = used.isEmpty ? "Google Chrome and TextEdit" : used.joined(separator: ", ")
    return """
    Mini Claude now works without bringing apps forward, so you can stay on your desktop while it works on another.
    Put the apps it uses on that desktop once (e.g. Desktop 1):
    1. Switch to Desktop 1.
    2. Right-click the app's Dock icon › Options › Assign To › This Desktop.
    3. Repeat for each app. Suggested: \(apps).
    Don't use those apps on your own desktop while it works, or you'll share windows.
    """
}
