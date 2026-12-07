import AppKit
import ApplicationServices
import MiniClaudeCore
import SwiftUI

// The runner: a second mini that acts out a "Do it" run. It walks to each button Claude presses,
// hops on it (or "types" at a field), and walks home when idle. When Claude needs the user it walks
// to wherever the pointer is (any desktop, any screen) and asks in a speech bubble above its head.
// It only illustrates: the real clicks happen in the background through cua-driver.

let runnerSize = CGSize(width: 150, height: 96)
let runnerSprite = CGSize(width: CGFloat(spriteWidth * 3), height: CGFloat(spriteHeight * 3))

final class RunnerModel: ObservableObject {
    @Published var pose: Pose = .idle
    @Published var now = 0.0
    @Published var lift: CGFloat = 0
    @Published var label: String?
    @Published var asking: Ask?
    @Published var tag: String?     // Team: "Mini 2"
    @Published var badge: String?   // mode: "Ask", "Plan", "Auto" (Normal shows none)
}

struct RunnerView: View {
    @ObservedObject var m: RunnerModel

    var body: some View {
        VStack(spacing: 2) {
            Spacer(minLength: 0)
            if let label = [m.tag, m.label].compactMap({ $0 }).joined(separator: " · ").nilIfBlank {
                Text(label).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    .padding(.horizontal, 5).padding(.vertical, 1).background(.black.opacity(0.6), in: Capsule())
            }
            Image(decorative: renderImage(Display(pose: m.pose, ask: m.asking), t: m.now), scale: 1)
                .interpolation(.none).resizable()
                .frame(width: runnerSprite.width, height: runnerSprite.height)
                .overlay(alignment: .bottomTrailing) {
                    if let badge = m.badge {
                        Text(badge).font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 3).background(.black.opacity(0.7), in: Capsule())
                    }
                }
                .offset(y: -m.lift)
        }
        .frame(width: runnerSize.width, height: runnerSize.height, alignment: .bottom)
        .accessibilityHidden(true)
    }
}

/// The speech bubble above the runner's head: Allow / Deny, or a question with choices or a text box.
struct SpeechBubble: View {
    let request: ApprovalRequest
    let answer: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(request.title).font(.headline).fixedSize(horizontal: false, vertical: true)
            if !request.detail.isEmpty {
                ScrollView {
                    Text(request.detail)
                        .font(request.isCode ? .system(.callout, design: .monospaced) : .callout)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
            }
            if let choices = request.choices {
                if !choices.isEmpty {
                    ForEach(choices, id: \.self) { c in
                        Button(c) { answer(c) }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                HStack {
                    TextField(choices.isEmpty ? "Your answer…" : "Or type something else…", text: $text)
                        .textFieldStyle(.roundedBorder).focused($focused)
                        .onSubmit { if !text.isEmpty { answer(text) } }
                    Button("Send") { answer(text) }.disabled(text.isEmpty)
                }
                Button("Skip") { answer("") }.buttonStyle(.link).font(.caption)
            } else {
                HStack {
                    Spacer()
                    Button("Deny") { answer("deny") }
                    // deliberately no Return shortcut: approving should take a real click
                    Button("Allow") { answer("allow") }
                }
            }
        }
        .padding(12)
        .frame(width: 300)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.2)))
        .onAppear { focused = request.choices?.isEmpty == true }
    }
}

final class RunnerController {
    let model = RunnerModel()
    let index: Int                 // 0 = the solo runner; 1… = Team minis, standing apart at home

    init(index: Int = 0, tag: String? = nil) {
        self.index = index
        model.tag = tag
    }
    var panel: NSPanel?
    var bubble: KeyPanel?
    var walkTimer: Timer?
    var tick: Timer?
    var queue: [() -> Void] = []   // steps run one after another
    var busy = false
    var paused = false             // while a question is up, queued moves wait instead of being dropped
    var lastActivity = Date()
    var active = false
    var bubbleRequestId: String?
    var lastBubbleMove = Date()
    let lookup = DispatchQueue(label: "mini-claude.runner.ax")

    var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    // MARK: lifecycle

    func begin() {
        guard !active else { return }
        active = true
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(origin: .zero, size: runnerSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.contentView = NSHostingView(rootView: RunnerView(m: model))
            p.isFloatingPanel = true
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = false
            p.ignoresMouseEvents = true  // never in the way of the user's clicks
            panel = p
        }
        panel?.setFrameOrigin(home())
        panel?.orderFrontRegardless()
        model.pose = .idle
        model.label = nil
        lastActivity = Date()
        tick?.invalidate()  // an end() still walking home leaves its timer running
        tick = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [unowned self] _ in
            model.now = Date().timeIntervalSince1970
            followPointer()
            // idle for a moment: head back to the widget's corner
            if !busy, !paused, queue.isEmpty, bubble == nil, Date().timeIntervalSince(lastActivity) > 1.5,
               let p = panel, hypot(p.frame.minX - home().x, p.frame.minY - home().y) > 4 {
                lastActivity = Date()
                enqueue { [unowned self] in walk(to: home()) { [unowned self] in model.pose = .idle; next() } }
            }
        }
    }

    func end() {
        guard active else { return }
        active = false
        hideBubble()
        model.asking = nil
        paused = false
        queue = []
        walk(to: home()) { [weak self] in
            guard self?.active == false else { return }  // asked again while walking home
            self?.tick?.invalidate()
            self?.tick = nil
            self?.panel?.orderOut(nil)
            self?.busy = false
        }
    }

    /// Next to the widget, so it looks like it came from there.
    func home() -> CGPoint {
        let w = controller.panel?.frame ?? .zero
        let screen = NSScreen.screens.first { $0.frame.intersects(w) }?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let spread = CGFloat(max(index - 1, 0)) * 46
        var x = w.minX - runnerSize.width + 30 - spread
        if x < screen.minX { x = w.maxX - 30 + spread }
        return CGPoint(x: x, y: max(w.minY, screen.minY))
    }

    // MARK: acting out actions

    /// One action from the run. `shot` is the screenshot size for that window (for coordinate clicks).
    func perform(_ target: ActionTarget, shot: CGSize?) {
        guard active else { return }
        lastActivity = Date()
        if currentWorkspace != .desktop {  // nothing to walk to on your screen: act it out at home
            let label = currentWorkspace == .vm ? "working in the virtual Mac" : "working on another desktop in \(target.app ?? "an app")"
            enqueue { [unowned self] in
                model.label = label
                walk(to: home()) { [unowned self] in act(target.kind) }
            }
            return
        }
        lookup.async { [weak self] in
            guard let self else { return }
            let spot = self.locate(target, shot: shot)
            DispatchQueue.main.async {
                self.enqueue {
                    switch spot {
                    case .hidden(let app):
                        self.model.label = "working in \(app) (hidden)"
                        self.walk(to: self.home()) { self.act(target.kind) }
                    case .point(let p, let note):
                        self.model.label = note
                        // stand on top of the button: feet just overlapping its top edge
                        self.walk(to: CGPoint(x: p.x - runnerSize.width / 2, y: p.y - 8)) { self.act(target.kind) }
                    }
                }
            }
        }
    }

    private func act(_ kind: ActionTarget.Kind) {
        lastActivity = Date()
        switch kind {
        case .click, .key:
            model.pose = .jumping
            animateLift([10, 16, 10, 0], step: 0.07) { [unowned self] in model.pose = .idle; next() }
        case .type:
            model.pose = .coding
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in self?.model.pose = .idle; self?.next() }
        }
    }

    private func animateLift(_ values: [CGFloat], step: Double, done: @escaping () -> Void) {
        guard let first = values.first else { done(); return }
        model.lift = first
        DispatchQueue.main.asyncAfter(deadline: .now() + step) { [weak self] in
            self?.animateLift(Array(values.dropFirst()), step: step, done: done)
        }
    }

    // MARK: asking the user

    /// Walks to wherever the pointer is and shows the request in a bubble above its head.
    func ask(_ request: ApprovalRequest, answer: @escaping (String) -> Void) {
        guard bubbleRequestId != request.id else { return }
        bubbleRequestId = request.id
        if !active { begin() }
        paused = true
        walkTimer?.invalidate()
        walkTimer = nil
        model.asking = request.isQuestion ? .question : .permission
        NSSound(named: "Glass")?.play()
        walk(to: spotNearPointer(), speed: 1400) { [weak self] in
            self?.model.pose = .idle
            self?.showBubble(request, answer: answer)
        }
    }

    /// Where the runner stands to ask: just below and right of the pointer, on the pointer's screen.
    private func spotNearPointer() -> CGPoint {
        let mouse = NSEvent.mouseLocation
        let screen = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame ?? .zero
        var target = CGPoint(x: mouse.x + 24, y: mouse.y - runnerSize.height - 12)
        target.x = min(max(target.x, screen.minX), screen.maxX - runnerSize.width)
        target.y = min(max(target.y, screen.minY), screen.maxY - runnerSize.height - 220)
        return target
    }

    /// Every 10 s the asking runner and its bubble hop to the pointer; in between they hold still so you can click.
    private func followPointer() {
        guard let b = bubble, b.isVisible, let p = panel, walkTimer == nil else { return }
        let mouse = NSEvent.mouseLocation
        let onBubble = b.frame.insetBy(dx: -30, dy: -30).contains(mouse) || p.frame.contains(mouse)
        if onBubble { lastBubbleMove = Date() }  // after you leave it, it waits a full 10 s
        guard bubbleShouldMove(lastMove: lastBubbleMove, now: Date(), pointerOnBubble: onBubble) else { return }
        lastBubbleMove = Date()
        let target = spotNearPointer()
        guard hypot(p.frame.minX - target.x, p.frame.minY - target.y) > 40 else { return }
        b.orderOut(nil)
        walk(to: target, speed: 1400) { [weak self] in
            guard let self, let b = self.bubble else { return }
            self.model.pose = .idle
            self.placeBubble(b)
            b.orderFrontRegardless()
        }
    }

    private func placeBubble(_ b: NSPanel) {
        let size = b.contentViewController?.view.fittingSize ?? b.frame.size
        let r = panel?.frame ?? .zero
        let screen = (NSScreen.screens.first { $0.frame.intersects(r) } ?? NSScreen.main)?.visibleFrame ?? .zero
        var origin = CGPoint(x: r.midX - size.width / 2, y: r.minY + runnerSprite.height + 6)
        origin.x = min(max(origin.x, screen.minX + 8), screen.maxX - size.width - 8)
        origin.y = min(max(origin.y, screen.minY + 8), screen.maxY - size.height - 8)
        b.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    private func showBubble(_ request: ApprovalRequest, answer: @escaping (String) -> Void) {
        bubble?.orderOut(nil)  // not hideBubble(): that clears bubbleRequestId, and the next poll would re-ask (the bubble kept jumping)
        // closing the bubble lets macOS pick the next app, which can be one on another desktop and switch you there;
        // so hand focus back to whatever you were using
        let previous = NSWorkspace.shared.frontmostApplication.flatMap { $0 == NSRunningApplication.current ? nil : $0 }
        let host = NSHostingController(rootView: SpeechBubble(request: request) { [weak self] reply in
            self?.hideBubble()
            previous?.activate()
            self?.model.asking = nil
            self?.lastActivity = Date()
            self?.resume()
            answer(reply)
        })
        host.sizingOptions = [.preferredContentSize]
        let b = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        b.contentViewController = host
        b.isFloatingPanel = true
        b.level = .floating
        b.backgroundColor = .clear
        b.isOpaque = false
        b.hasShadow = true
        b.hidesOnDeactivate = false
        b.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        placeBubble(b)
        NSApp.activate(ignoringOtherApps: true)
        b.makeKeyAndOrderFront(nil)
        bubble = b
        lastBubbleMove = Date()
    }

    func hideBubble() {
        bubble?.orderOut(nil)
        bubble = nil
        bubbleRequestId = nil
    }

    /// The request went away without an answer (task stopped or timed out).
    func cancelAsk() {
        hideBubble()
        model.asking = nil
        resume()
    }

    private func resume() {
        guard paused else { return }
        paused = false
        busy = false
        next()
    }

    // MARK: movement

    private func enqueue(_ step: @escaping () -> Void) {
        queue.append(step)
        if !busy && !paused { next() }
    }

    private func next() {
        guard !paused else { return }
        guard !queue.isEmpty else { busy = false; return }
        busy = true
        queue.removeFirst()()
    }

    private func walk(to end: CGPoint, speed: CGFloat = 900, done: @escaping () -> Void) {
        guard let panel else { done(); return }
        walkTimer?.invalidate()
        let start = panel.frame.origin
        let distance = hypot(end.x - start.x, end.y - start.y)
        guard distance > 2 else { done(); return }
        let duration = min(1.4, max(0.25, distance / speed))
        let t0 = CACurrentMediaTime()
        model.pose = .walking
        walkTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let p = min(1, (CACurrentMediaTime() - t0) / duration)
            let e = p < 0.5 ? 2 * p * p : 1 - pow(-2 * p + 2, 2) / 2
            panel.setFrameOrigin(CGPoint(x: start.x + (end.x - start.x) * e, y: start.y + (end.y - start.y) * e))
            if p >= 1 {
                timer.invalidate()
                self.walkTimer = nil
                done()
            }
        }
    }

    // MARK: finding the button on screen

    enum Spot { case point(CGPoint, note: String?), hidden(String) }

    /// Where on screen the action lands (Cocoa coordinates, top-centre of the target).
    func locate(_ target: ActionTarget, shot: CGSize?) -> Spot {
        var t = target
        // steps can name the app instead of giving pid / window_id
        if t.pid == 0, let name = t.app?.lowercased() {
            t.pid = Int(NSWorkspace.shared.runningApplications.first {
                $0.localizedName?.lowercased() == name || $0.bundleIdentifier?.lowercased() == name
            }?.processIdentifier ?? 0)
        }
        if t.windowId == 0, t.pid != 0 {
            // that app's frontmost normal window on screen
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            t.windowId = windows.first { ($0[kCGWindowOwnerPID as String] as? Int) == t.pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
                .flatMap { $0[kCGWindowNumber as String] as? Int } ?? 0
        }
        let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(t.windowId)) as? [[String: Any]])?.first
        let owner = info?[kCGWindowOwnerName as String] as? String
            ?? NSRunningApplication(processIdentifier: pid_t(t.pid))?.localizedName ?? t.app ?? "an app"
        guard let info, info[kCGWindowIsOnscreen as String] as? Bool == true,
              let b = info[kCGWindowBounds as String] as? [String: CGFloat] else { return .hidden(owner) }
        let window = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)  // top-left origin

        var hit: CGPoint?
        if let e = t.element, !e.label.isEmpty, let frame = axFrame(pid: pid_t(t.pid), role: e.role, label: e.label, near: window) {
            hit = CGPoint(x: frame.midX, y: frame.minY)
        } else if let x = t.x, let y = t.y, let shot, shot.width > 0 {
            let scale = window.width / shot.width
            hit = CGPoint(x: window.minX + x * scale, y: window.minY + y * scale)
        }
        let p = hit ?? CGPoint(x: window.midX, y: window.minY + window.height * 0.4)
        // is another app's window on top of that spot? (on-screen list is ordered front to back)
        let front = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
            .first { w in
                guard (w[kCGWindowLayer as String] as? Int) == 0, let wb = w[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
                return CGRect(x: wb["X"] ?? 0, y: wb["Y"] ?? 0, width: wb["Width"] ?? 0, height: wb["Height"] ?? 0).contains(p)
            }
        let covered = front.map { ($0[kCGWindowOwnerPID as String] as? Int) != t.pid } ?? false
        return .point(CGPoint(x: p.x, y: primaryHeight - p.y), note: covered ? "in \(owner) (behind)" : nil)
    }

    /// Searches the app's accessibility tree for an element with this role and name inside the window.
    private func axFrame(pid: pid_t, role: String, label: String, near window: CGRect) -> CGRect? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        func attr<T>(_ el: AXUIElement, _ name: String) -> T? {
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success else { return nil }
            return v as? T
        }
        func frame(_ el: AXUIElement) -> CGRect? {
            var pos = CGPoint.zero, size = CGSize.zero
            guard let p: AXValue = attr(el, kAXPositionAttribute), let s: AXValue = attr(el, kAXSizeAttribute),
                  AXValueGetValue(p, .cgPoint, &pos), AXValueGetValue(s, .cgSize, &size) else { return nil }
            return CGRect(origin: pos, size: size)
        }
        var stack: [AXUIElement] = attr(app, kAXWindowsAttribute) ?? []
        var visited = 0
        while let el = stack.popLast(), visited < 6000 {
            visited += 1
            if attr(el, kAXRoleAttribute) == role {
                let names: [String?] = [attr(el, kAXTitleAttribute), attr(el, kAXDescriptionAttribute), attr(el, kAXValueAttribute)]
                if names.contains(label), let f = frame(el), f.width > 0, window.insetBy(dx: -4, dy: -4).intersects(f) { return f }
            }
            let kids: [AXUIElement] = attr(el, kAXChildrenAttribute) ?? []
            stack.append(contentsOf: kids.reversed())
        }
        return nil
    }
}

let runner = RunnerController()

/// `mini-claude demo <App>`: the runner walks to that app's front window, hops, and goes home. No Claude involved.
func runnerDemo(app: String) {
    runner.begin()
    let target = ActionTarget(kind: .click, pid: 0, windowId: 0, element: nil, x: nil, y: nil, app: app)
    runner.perform(target, shot: nil)
    runner.perform(ActionTarget(kind: .type, pid: 0, windowId: 0, element: nil, x: nil, y: nil, app: app), shot: nil)
    DispatchQueue.main.asyncAfter(deadline: .now() + 6) { runner.end() }
}

private extension String {
    var nilIfBlank: String? { isEmpty ? nil : self }
}
