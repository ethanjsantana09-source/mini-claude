import Foundation

public enum Pose: String, Codable, CaseIterable {
    case idle, sleeping, thinking, celebrate, oops
    case researching, reading, testing, shipping, building, terminal
    case designing, writing, gaming, app, coding, delegating
    case walking, jumping  // display-only (roaming and the runner mini), never set by a hook
}

/// Declared in priority order: the first pending one is shown.
public enum Ask: String, Codable, CaseIterable, Comparable {
    case permission, question, reminder
    public static func < (a: Ask, b: Ask) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }
}

public enum ProjectType: String, Codable { case game, app, code }

public struct SessionState: Codable, Equatable {
    public var pose: Pose = .idle
    public var prevPose: Pose = .thinking
    public var asks: Set<Ask> = []
    public var lastEvent = "SessionStart"
    public var cwd = ""
    public var project = ""
    public var projectType: ProjectType = .code
    public var message: String?
    public var updatedAt: Double = 0
    public var startedAt: Double = 0
    // where the session runs, for double-click-to-jump; captured once on the first event
    public var hostApp: String?
    public var termProgram: String?
    public var tty: String?
    public init() {}
}

public struct HookEvent {
    public var name: String
    public var tool: String?
    public var input: [String: Any]
    public var response: Any?
    public var notificationType: String?
    public var message: String?

    public init(json: [String: Any]) {
        name = json["hook_event_name"] as? String ?? ""
        tool = json["tool_name"] as? String
        input = json["tool_input"] as? [String: Any] ?? [:]
        response = json["tool_response"]
        notificationType = json["notification_type"] as? String
        message = json["message"] as? String
    }
}

/// Folds one hook event into a session's state.
public func apply(_ e: HookEvent, to state: SessionState, now: Double) -> SessionState {
    var s = state
    s.updatedAt = now
    if e.name == "Notification" {
        if let a = askKind(e) { s.asks.insert(a); s.message = e.message }
        return s
    }
    // shortcut: any non-notification event means Claude moved on, so every pending ask is cleared.
    // A subagent's event during the parent's permission prompt clears it early; key asks by agent if that shows up.
    s.asks = []
    s.message = nil
    switch e.name {
    case "SessionStart":
        s.pose = .idle
    case "UserPromptSubmit":
        s.pose = .thinking
    case "PreToolUse":
        guard let t = e.tool else { break }
        if t == "AskUserQuestion" || t == "ExitPlanMode" {
            s.asks = [.question]
            s.message = firstQuestion(e.input) ?? (t == "ExitPlanMode" ? "Plan ready for review" : nil)
        } else if let p = pose(forTool: t, input: e.input, projectType: s.projectType) {
            s.pose = p
        }
    case "PostToolUse":
        if isError(e.response) { s = oops(s) }
    case "PostToolUseFailure":
        s = oops(s)
    case "Stop":
        s.pose = .celebrate
    default:
        break
    }
    s.lastEvent = e.name
    return s
}

private func oops(_ state: SessionState) -> SessionState {
    var s = state
    if s.pose != .oops { s.prevPose = s.pose }
    s.pose = .oops
    return s
}

func askKind(_ e: HookEvent) -> Ask? {
    let type = e.notificationType ?? ""
    let msg = (e.message ?? "").lowercased()
    if type == "permission_prompt" || msg.contains("permission") { return .permission }
    if type == "elicitation_dialog" { return .question }
    if type == "idle_prompt" || msg.contains("waiting for your input") { return .reminder }
    return nil
}

private func firstQuestion(_ input: [String: Any]) -> String? {
    (input["questions"] as? [[String: Any]])?.first?["question"] as? String
}

private func isError(_ response: Any?) -> Bool {
    guard let r = response as? [String: Any] else { return false }
    return r["is_error"] as? Bool == true || r["interrupted"] as? Bool == true
}

public func pose(forTool t: String, input: [String: Any], projectType: ProjectType) -> Pose? {
    switch t {
    case "Agent", "Task": return .delegating
    case "WebSearch", "WebFetch": return .researching
    case "Read", "Grep", "Glob", "LS": return .reading
    case "Bash": return bashPose(input["command"] as? String ?? "")
    case "Edit", "Write", "MultiEdit", "NotebookEdit":
        let path = (input["file_path"] ?? input["notebook_path"]) as? String ?? ""
        return editPose(path: path, projectType: projectType)
    default: break
    }
    let lower = t.lowercased()
    if lower.contains("figma") || lower.contains("canva") { return .designing }
    if ["browser", "playwright", "chrome", "navigate", "search", "fetch"].contains(where: lower.contains) {
        return .researching
    }
    return nil  // unknown tool: keep the current pose
}

public func bashPose(_ cmd: String) -> Pose {
    func has(_ p: String) -> Bool { cmd.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil }
    // shipping first: commit messages often mention "test" or "build"
    if has(#"\b(git\s+(commit|push)|gh\s+pr)\b"#) { return .shipping }
    if has(#"\b(test|tests|jest|pytest|vitest|mocha|rspec)\b"#) { return .testing }
    if has(#"\b(install|build|make|cargo|gradle|xcodebuild|tsc|webpack)\b"#) { return .building }
    return .terminal
}

public func editPose(path: String, projectType: ProjectType) -> Pose {
    let ext = (path as NSString).pathExtension.lowercased()
    if ["css", "scss", "sass", "less", "svg", "png", "jpg", "fig", "sketch"].contains(ext) { return .designing }
    if ["md", "mdx", "txt", "rst"].contains(ext) { return .writing }
    switch projectType {
    case .game: return .gaming
    case .app: return .app
    case .code: return .coding
    }
}

public func detectProjectType(_ dir: String) -> ProjectType {
    let fm = FileManager.default
    func exists(_ n: String) -> Bool { fm.fileExists(atPath: dir + "/" + n) }
    let names = (try? fm.contentsOfDirectory(atPath: dir)) ?? []
    func suffix(_ s: String...) -> Bool { names.contains { n in s.contains { n.hasSuffix($0) } } }
    let pkg = (try? String(contentsOfFile: dir + "/package.json", encoding: .utf8)) ?? ""
    func dep(_ d: String...) -> Bool { d.contains { pkg.contains("\"\($0)\"") } }

    if exists("project.godot") || suffix(".uproject") || (exists("Assets") && exists("ProjectSettings"))
        || (exists("main.lua") && exists("conf.lua")) || dep("phaser", "three", "pixi.js", "kaboom", "babylonjs") {
        return .game
    }
    if suffix(".xcodeproj", ".xcworkspace") || exists("Package.swift") || exists("build.gradle")
        || exists("build.gradle.kts") || exists("pubspec.yaml")
        || dep("react", "next", "vue", "svelte", "electron", "expo", "@tauri-apps/api") {
        return .app
    }
    return .code
}

public struct Display: Equatable {
    public var pose: Pose
    public var ask: Ask?
    public init(pose: Pose, ask: Ask?) { self.pose = pose; self.ask = ask }
}

/// What the widget shows right now, including time-based changes (celebrate → idle → sleeping, reminders).
public func display(_ s: SessionState, now: Double) -> Display {
    let age = now - s.updatedAt
    var asks = s.asks
    var pose = s.pose
    switch s.lastEvent {
    case "Stop":
        if age > 60 { asks.insert(.reminder) }
        pose = age > 600 ? .sleeping : (age > 3 ? .idle : .celebrate)
    case "SessionStart":
        pose = age > 600 ? .sleeping : .idle
    default:
        if pose == .oops && age > 4 { pose = s.prevPose }
    }
    return Display(pose: pose, ask: asks.min())
}

/// Sessions with no event for 30 min are treated as dead.
public func isStale(_ s: SessionState, now: Double) -> Bool { now - s.updatedAt > 1800 }
