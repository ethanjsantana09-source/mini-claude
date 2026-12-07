import Foundation

/// One JSON file per Claude session. `MINI_CLAUDE_DIR` overrides the location (used for testing).
public let sessionsDir: URL = {
    if let d = ProcessInfo.processInfo.environment["MINI_CLAUDE_DIR"] { return URL(fileURLWithPath: d) }
    return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/mini-claude/sessions")
}()

/// Hook mode: reads one hook payload from stdin and updates that session's file.
/// Never throws or prints, so it can't block or break Claude.
public func runHook(stdin: Data, dir: URL = sessionsDir, now: Double = Date().timeIntervalSince1970) {
    guard let json = (try? JSONSerialization.jsonObject(with: stdin)) as? [String: Any],
          let rawID = json["session_id"] as? String else { return }
    let id = String(rawID.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }.prefix(80))
    guard !id.isEmpty else { return }
    let fm = FileManager.default
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent(id + ".json")

    let event = HookEvent(json: json)
    if event.name == "SessionEnd" { try? fm.removeItem(at: file); return }

    // shortcut: read-modify-write without a lock; parallel tool hooks can drop one update, the next event corrects it.
    var s = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(SessionState.self, from: $0) } ?? SessionState()
    if s.startedAt == 0 { s.startedAt = now }
    if s.hostApp == nil {  // first event: remember which app/terminal this session lives in
        let env = ProcessInfo.processInfo.environment
        s.hostApp = env["__CFBundleIdentifier"] ?? ""
        s.termProgram = env["TERM_PROGRAM"]
        s.tty = controllingTTY()
    }
    if let cwd = json["cwd"] as? String, cwd != s.cwd {
        s.cwd = cwd
        s.project = (cwd as NSString).lastPathComponent
        s.projectType = detectProjectType(cwd)
    }
    s = apply(event, to: s, now: now)
    try? JSONEncoder().encode(s).write(to: file, options: .atomic)
}

public func loadSessions(dir: URL = sessionsDir) -> [(id: String, state: SessionState)] {
    let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
    return files.filter { $0.pathExtension == "json" }.compactMap { url in
        guard let d = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(SessionState.self, from: d) else { return nil }
        return (url.deletingPathExtension().lastPathComponent, s)
    }
}

/// The terminal device of the nearest ancestor process that has one (Claude itself, when run in a terminal).
func controllingTTY() -> String? {
    var pid = getppid()
    for _ in 0..<6 {
        guard pid > 1 else { return nil }
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0, size > 0 else { return nil }
        let dev = kp.kp_eproc.e_tdev
        if dev != -1, let name = devname(dev, S_IFCHR) {
            let n = String(cString: name)
            if n != "??" { return "/dev/" + n }
        }
        pid = kp.kp_eproc.e_ppid
    }
    return nil
}
