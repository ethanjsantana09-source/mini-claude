import Foundation

// Team mode: a planner splits the request, N worker minis run in parallel sharing a "brain"
// (a task board + notes on disk), and a merge run combines their results.

public struct TeamTask: Codable, Equatable {
    public var id: String
    public var title: String
    public var instructions: String
    public var app: String?
    public var owner: String?
    public var status: String = "todo"   // todo, doing, done
    public var result: String?

    enum CodingKeys: String, CodingKey { case id, title, instructions, app, owner, status, result }

    public init(id: String, title: String, instructions: String, app: String? = nil) {
        self.id = id; self.title = title; self.instructions = instructions; self.app = app
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? (try? c.decode(Int.self, forKey: .id)).map(String.init) ?? UUID().uuidString
        title = try c.decode(String.self, forKey: .title)
        instructions = (try? c.decode(String.self, forKey: .instructions)) ?? title
        app = try? c.decode(String.self, forKey: .app)
        owner = try? c.decode(String.self, forKey: .owner)
        status = (try? c.decode(String.self, forKey: .status)) ?? "todo"
        result = try? c.decode(String.self, forKey: .result)
    }
}

public struct TeamPlan: Codable, Equatable {
    public var tasks: [TeamTask]
    public var merge: String
}

/// The planner's reply may wrap the JSON in prose or a code fence: take the outermost `{…}` that parses.
public func parseTeamPlan(_ text: String, maxTasks: Int) -> TeamPlan? {
    guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
    let json = String(text[start...end])
    guard var plan = try? JSONDecoder().decode(TeamPlan.self, from: Data(json.utf8)), !plan.tasks.isEmpty else { return nil }
    plan.tasks = Array(plan.tasks.prefix(maxTasks))
    for i in plan.tasks.indices where plan.tasks[i].id.isEmpty { plan.tasks[i].id = "\(i + 1)" }
    return plan
}

public func teamPlannerPrompt(request: String, size: Int, imagePath: String?, selectedText: String?) -> String {
    var lines = ["You are the planner for a team of \(size) Mini Claude workers that run at the same time on the user's Mac."]
    if let imagePath { lines.append("A screenshot of what the user highlighted is at \(imagePath). Read it first.") }
    if let selectedText { lines.append("Text they had selected:\n\"\"\"\n\(selectedText)\n\"\"\"") }
    lines.append("Their request: \(request)")
    lines.append("""
    Split it into at most \(size) independent tasks that can run in parallel without waiting on each other. \
    Two tasks must never need the same app window at the same time; if the work can't be split that way, use fewer tasks. \
    Then say how to combine the results.
    Reply with ONLY this JSON, no other text:
    {"tasks":[{"id":"1","title":"short title","instructions":"exactly what this worker should do","app":"the app it works in, or null"}],"merge":"how to combine the results"}
    """)
    return lines.joined(separator: "\n\n")
}

public func teamWorkerPrompt(task: TeamTask, worker: String, request: String, others: [TeamTask]) -> String {
    let teammates = others.filter { $0.id != task.id }.map { "- \($0.title)\($0.app.map { " (in \($0))" } ?? "")" }.joined(separator: "\n")
    return """
    You are \(worker), one of several Mini Claude workers splitting this request: \(request)

    Your task: \(task.title)
    \(task.instructions)

    Teammates working at the same time:
    \(teammates.isEmpty ? "(none)" : teammates)

    You share a brain with them. Call mcp__miniclaude__brain_read first. Post anything a teammate could use with \
    mcp__miniclaude__brain_note. Stay in your own task\(task.app.map { " and app (\($0))" } ?? ""); if a tool says another \
    worker is using an app, work around it or wait. Finish by calling mcp__miniclaude__task_done with your result.
    """
}

public func teamMergePrompt(request: String, plan: TeamPlan, board: [TeamTask], notes: String) -> String {
    let results = board.map { "## \($0.title) (\($0.owner ?? "unassigned"), \($0.status))\n\($0.result ?? "No result.")" }
        .joined(separator: "\n\n")
    return """
    Several Mini Claude workers split this request between them: \(request)

    How to combine: \(plan.merge)

    Their results:
    \(results)

    Shared notes:
    \(notes.isEmpty ? "(none)" : notes)

    Combine these into the final answer for the user. Say plainly if any part failed or is missing. Keep it short.
    """
}

// MARK: brain on disk (shared by worker processes; every change happens under a file lock)

public enum Brain {
    public static func create(dir: String, plan: TeamPlan) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        save(plan.tasks, dir: dir)
        try? "".write(toFile: dir + "/notes.md", atomically: true, encoding: .utf8)
        try? "{}".write(toFile: dir + "/locks.json", atomically: true, encoding: .utf8)
    }

    public static func board(dir: String) -> [TeamTask] {
        (try? Data(contentsOf: URL(fileURLWithPath: dir + "/board.json"))).flatMap { try? JSONDecoder().decode([TeamTask].self, from: $0) } ?? []
    }

    public static func notes(dir: String) -> String {
        (try? String(contentsOfFile: dir + "/notes.md", encoding: .utf8)) ?? ""
    }

    static func save(_ tasks: [TeamTask], dir: String) {
        try? JSONEncoder().encode(tasks).write(to: URL(fileURLWithPath: dir + "/board.json"), options: .atomic)
    }

    /// Runs `body` while holding an exclusive lock on the brain folder.
    public static func locked<T>(dir: String, _ body: () -> T) -> T {
        let fd = open(dir + "/.lock", O_CREAT | O_RDWR, 0o600)
        if fd >= 0 { flock(fd, LOCK_EX) }
        defer { if fd >= 0 { flock(fd, LOCK_UN); close(fd) } }
        return body()
    }

    public static func update(task id: String, dir: String, _ change: (inout TeamTask) -> Void) {
        locked(dir: dir) {
            var tasks = board(dir: dir)
            if let i = tasks.firstIndex(where: { $0.id == id }) { change(&tasks[i]); save(tasks, dir: dir) }
        }
    }

    public static func note(_ text: String, from worker: String, dir: String) {
        locked(dir: dir) {
            if let h = FileHandle(forWritingAtPath: dir + "/notes.md") {
                h.seekToEndOfFile()
                h.write(Data("- **\(worker):** \(text.replacingOccurrences(of: "\n", with: " "))\n".utf8))
                try? h.close()
            }
        }
    }

    /// The first worker to act on an app (by pid) owns it until it finishes. Returns the owner if it's someone else.
    public static func claim(pid: Int, worker: String, dir: String) -> String? {
        locked(dir: dir) {
            let path = dir + "/locks.json"
            var locks = (try? Data(contentsOf: URL(fileURLWithPath: path)))
                .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
            if let owner = locks[String(pid)], owner != worker { return owner }
            locks[String(pid)] = worker
            try? JSONEncoder().encode(locks).write(to: URL(fileURLWithPath: path), options: .atomic)
            return nil
        }
    }

    public static func release(worker: String, dir: String) {
        locked(dir: dir) {
            let path = dir + "/locks.json"
            var locks = (try? Data(contentsOf: URL(fileURLWithPath: path)))
                .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
            locks = locks.filter { $0.value != worker }
            try? JSONEncoder().encode(locks).write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }

    /// Text for the brain_read tool.
    public static func summary(dir: String) -> String {
        let tasks = board(dir: dir).map { t in
            "- [\(t.status)] \(t.title)\(t.owner.map { " (\($0))" } ?? "")\(t.app.map { " · \($0)" } ?? "")\(t.result.map { ": \($0)" } ?? "")"
        }.joined(separator: "\n")
        let notes = notes(dir: dir)
        return "Task board:\n\(tasks)\n\nShared notes:\n\(notes.isEmpty ? "(none yet)" : notes)"
    }
}
