import AppKit
import MiniClaudeCore

// Work that starts without the bubble: scheduled requests and requests sent from the phone.
// Both only start when nothing else is running and no bubble is open, so they never interrupt you.

private var assistIdle: Bool {
    guard !assist.busy, !assist.picker.isActive else { return false }
    guard assist.panel != nil else { return true }
    // a finished answer left on screen can be replaced; don't interrupt typing, a team proposal or the schedule form
    switch assist.model.phase {
    case .done, .failed: return true
    default: return false
    }
}

// MARK: schedules

final class Scheduler {
    func start() {
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [unowned self] _ in tick() }
    }

    func tick(now: Date = Date()) {
        var schedules = ScheduleStore.load()
        guard assistIdle, let i = schedules.firstIndex(where: { $0.isDue(now) }) else { return }
        let s = schedules[i]
        // move it on before running, so it can't fire twice (an overdue one runs once, then reschedules)
        schedules[i].nextRun = s.following(ranAt: now)
        if schedules[i].nextRun == nil { schedules.remove(at: i) }  // a one-time schedule is done
        ScheduleStore.save(schedules)
        run(s)
    }

    func run(_ s: Schedule) {
        assist.runDirect(s.request, action: AssistAction(rawValue: s.action) ?? .doIt,
                         mode: AssistMode(rawValue: s.mode), teamSize: nil, origin: "Scheduled")
    }

    func update(_ id: String, _ change: (inout Schedule) -> Void) {
        var all = ScheduleStore.load()
        if let i = all.firstIndex(where: { $0.id == id }) { change(&all[i]); ScheduleStore.save(all) }
    }

    func delete(_ id: String) { ScheduleStore.save(ScheduleStore.load().filter { $0.id != id }) }
}

let scheduler = Scheduler()

// MARK: phone (iCloud Drive)

/// iCloud Drive/Mini Claude/inbox ← requests from an iPhone Shortcut; outbox/ → answers; approvals/ ↔ Allow / Deny.
final class PhoneBridge {
    let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Mini Claude")
    var inbox: URL { root.appendingPathComponent("inbox") }
    var outbox: URL { root.appendingPathComponent("outbox") }
    var approvals: URL { root.appendingPathComponent("approvals") }
    var enabled: Bool { UserDefaults.standard.bool(forKey: "phoneControl") }
    private var working = false

    func start() {
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [unowned self] _ in tick() }
    }

    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: "phoneControl")
        if on { makeFolders() }
    }

    private func makeFolders() {
        for dir in [inbox, outbox, approvals] { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    }

    /// Removes phone questions nothing is waiting on any more (answered on the Mac, timed out, or the run ended).
    func clearStale(pending: Set<String>) {
        guard enabled else { return }
        for f in (try? FileManager.default.contentsOfDirectory(at: approvals, includingPropertiesForKeys: nil)) ?? [] {
            let id = f.deletingPathExtension().lastPathComponent
            if !pending.contains(id) { try? FileManager.default.removeItem(at: f) }
        }
    }

    func tick() {
        if !assist.busy { clearStale(pending: []) }
        guard enabled, !working, assistIdle else { return }
        makeFolders()
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for file in files {
            let name = file.lastPathComponent
            if name.hasPrefix(".") && name.hasSuffix(".icloud") {
                // not downloaded yet: ".req.txt.icloud" → ask iCloud for "req.txt"
                let real = inbox.appendingPathComponent(String(name.dropFirst().dropLast(".icloud".count)))
                try? fm.startDownloadingUbiquitousItem(at: real)
                continue
            }
            guard !name.hasPrefix("."), let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            try? fm.removeItem(at: file)
            let parsed = parseSpokenRequest(text)
            guard !parsed.request.isEmpty else { continue }
            let base = (name as NSString).deletingPathExtension
            working = true
            assist.onFinish = { [weak self] status, result in
                guard let self else { return }
                let reply = "# \(status.rawValue)\n\n**You asked:** \(parsed.request)\n\n\(result)\n"
                try? reply.write(to: self.outbox.appendingPathComponent(base + ".md"), atomically: true, encoding: .utf8)
                self.working = false
            }
            assist.runDirect(parsed.request, action: parsed.action, mode: parsed.mode, teamSize: parsed.team, origin: "Phone")
            if !assist.busy { working = false }  // didn't start (e.g. claude missing): onFinish never fires
            return
        }
    }

    /// For runs started by the phone or a schedule: writes the question to approvals/ for the phone and returns
    /// the phone's answer once one arrives ("allow", "deny" or text).
    func mirror(_ request: ApprovalRequest) -> String? {
        guard enabled else { return nil }
        makeFolders()
        let question = approvals.appendingPathComponent(request.id + ".txt")
        let answer = approvals.appendingPathComponent(request.id + ".answer")
        if let reply = try? String(contentsOf: answer, encoding: .utf8) {
            try? FileManager.default.removeItem(at: answer)
            try? FileManager.default.removeItem(at: question)
            let r = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            if request.isQuestion { return r }
            return ["allow", "yes", "y", "ok"].contains(r.lowercased()) ? "allow" : "deny"
        }
        if !FileManager.default.fileExists(atPath: question.path) {
            var body = "\(request.title)\n\(request.detail)\n\n"
            if let choices = request.choices {
                body += choices.isEmpty ? "Reply with your answer." : "Reply with one of: \(choices.joined(separator: " / "))"
            } else {
                body += "Reply allow or deny."
            }
            try? body.write(to: question, atomically: true, encoding: .utf8)
        }
        return nil
    }
}

let phone = PhoneBridge()
