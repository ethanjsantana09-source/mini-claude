import AppKit
import MiniClaudeCore

// `mini-claude mcp`: a tiny stdio MCP server that Claude Code starts for "Do it" runs.
//  - approve: Claude Code's --permission-prompt-tool; anything not pre-approved (shell, risky cua-driver tools) lands here
//  - confirm: Claude calls it before irreversible steps (send, submit, delete, buy…)
//  - ask: Claude asks the user a question mid-task (shown in the runner mini's speech bubble)
//  - brain_read / brain_note / task_done: Team mode's shared board (only for team workers)
// Both ask the user through the assist bubble and block until they answer.

private let tools: [[String: Any]] = [
    ["name": "approve",
     "description": "Permission check used by Mini Claude. Not for direct use.",
     "inputSchema": ["type": "object",
                     "properties": ["tool_name": ["type": "string"], "input": ["type": "object"], "tool_use_id": ["type": "string"]],
                     "required": ["tool_name", "input"]]],
    ["name": "confirm",
     "description": "Ask the user to approve an irreversible or outward-facing action (sending, submitting, posting, deleting, purchasing, changing account or security settings) before doing it. Returns whether they approved.",
     "inputSchema": ["type": "object",
                     "properties": ["action": ["type": "string", "description": "One plain sentence: exactly what you are about to do."]],
                     "required": ["action"]]],
    ["name": "ask",
     "description": "Ask the user a short question when you're unsure what they want (which recipient, which file, what wording). Offer 2-4 choices when possible. Returns their answer.",
     "inputSchema": ["type": "object",
                     "properties": ["question": ["type": "string"],
                                    "choices": ["type": "array", "items": ["type": "string"], "description": "Optional short answers to pick from."]],
                     "required": ["question"]]],
]

private let brainToolList: [[String: Any]] = [
    ["name": "brain_read", "description": "Read the team's shared task board and notes.",
     "inputSchema": ["type": "object", "properties": [String: Any]()]],
    ["name": "brain_note", "description": "Post a finding your teammates can use (one or two sentences).",
     "inputSchema": ["type": "object", "properties": ["text": ["type": "string"]], "required": ["text"]]],
    ["name": "task_done", "description": "Mark your task finished, with its result.",
     "inputSchema": ["type": "object", "properties": ["result": ["type": "string"]], "required": ["result"]]],
]

private let env = ProcessInfo.processInfo.environment
private let mode = AssistMode(rawValue: env["MINI_CLAUDE_MODE"] ?? "") ?? .normal
private let worker = env["MINI_CLAUDE_WORKER"]
private let brainDir = env["MINI_CLAUDE_BRAIN"]
private let taskId = env["MINI_CLAUDE_TASK"]

func runMCPServer() {
    let dir = ProcessInfo.processInfo.environment["MINI_CLAUDE_APPROVAL_DIR"] ?? NSTemporaryDirectory() + "mini-claude-approvals"
    while let line = readLine() {
        guard let data = line.data(using: .utf8),
              let msg = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let method = msg["method"] as? String else { continue }
        let id = msg["id"]
        let params = msg["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            reply(id, ["protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                       "capabilities": ["tools": [String: Any]()],
                       "serverInfo": ["name": "miniclaude", "version": "1.2"]])
        case "tools/list":
            reply(id, ["tools": tools + (brainDir == nil ? [] : brainToolList)])
        case "tools/call":
            let args = params["arguments"] as? [String: Any] ?? [:]
            let text = call(params["name"] as? String ?? "", args, dir: dir)
            reply(id, ["content": [["type": "text", "text": text]]])
        case "ping":
            reply(id, [String: Any]())
        default:
            if id != nil { send(["jsonrpc": "2.0", "id": id!, "error": ["code": -32601, "message": "Method not found"]]) }
        }
    }
}

private func call(_ name: String, _ args: [String: Any], dir: String) -> String {
    switch name {
    case "approve":
        let tool = args["tool_name"] as? String ?? "?"
        let input = args["input"] as? [String: Any] ?? [:]
        let pid = (input["pid"] as? Int).map { pid_t($0) }
        let appName = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName }
        // the widget writes the element map as results stream in; give it a moment to catch up
        // Team mode: one worker per app at a time (enforced here, before any mode rule)
        if let brainDir, let worker, let pid = input["pid"] as? Int, changesSomething(tool),
           let owner = Brain.claim(pid: pid, worker: worker, dir: brainDir) {
            return deny("\(owner) is using \(appName ?? "that app") right now. Work on something else or try again later.")
        }
        var decision = approvalDecision(toolName: tool, input: input, elements: loadElements(dir), appName: appName, mode: mode)
        if case .ask(let title, _, _) = decision, title.hasPrefix("Click an unknown button") {
            for _ in 0..<8 {
                Thread.sleep(forTimeInterval: 0.2)
                decision = approvalDecision(toolName: tool, input: input, elements: loadElements(dir), appName: appName, mode: mode)
                if case .allow = decision { break }
            }
        }
        let allowed: Bool
        switch decision {
        case .allow: allowed = true
        case .deny(let why): return deny(why)
        case .ask(let title, let detail, let isCode):
            allowed = ApprovalBox.ask(worker.map { "\($0): \(title)" } ?? title, detail, isCode: isCode, dir: dir)
        }
        let result: [String: Any] = allowed
            ? ["behavior": "allow", "updatedInput": input]
            : ["behavior": "deny", "message": "The user denied this. Don't retry it; continue without it or stop and explain."]
        return String(decoding: try! JSONSerialization.data(withJSONObject: result), as: UTF8.self)
    case "brain_read":
        guard let brainDir else { return "There's no team brain in this run." }
        return Brain.summary(dir: brainDir)
    case "brain_note":
        guard let brainDir, let worker else { return "There's no team brain in this run." }
        Brain.note(args["text"] as? String ?? "", from: worker, dir: brainDir)
        return "Noted. Your teammates can see it."
    case "task_done":
        guard let brainDir, let worker, let taskId else { return "There's no team brain in this run." }
        Brain.update(task: taskId, dir: brainDir) { $0.status = "done"; $0.result = args["result"] as? String; $0.owner = worker }
        Brain.release(worker: worker, dir: brainDir)
        return "Marked done. You can stop now."
    case "ask":
        let question = args["question"] as? String ?? "?"
        let choices = args["choices"] as? [String] ?? []
        guard let answer = ApprovalBox.question(question, choices: choices, dir: dir), !answer.isEmpty else {
            return "The user didn't answer. Don't guess on anything that matters; stop and say what you need."
        }
        return "The user answered: \(answer)"
    case "confirm":
        let action = args["action"] as? String ?? "(no description)"
        return ApprovalBox.ask("Allow this?", action, isCode: false, dir: dir)
            ? "Approved. Go ahead with exactly that."
            : "Denied. Do not do it. Tell the user you stopped before this step."
    default:
        return "Unknown tool \(name)"
    }
}

private func reply(_ id: Any?, _ result: Any) {
    send(["jsonrpc": "2.0", "id": id ?? NSNull(), "result": result])
}

private func send(_ msg: [String: Any]) {
    guard var data = try? JSONSerialization.data(withJSONObject: msg) else { return }
    data.append(0x0A)
    FileHandle.standardOutput.write(data)
}

private func deny(_ message: String) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: ["behavior": "deny", "message": message]), as: UTF8.self)
}

private func loadElements(_ dir: String) -> [String: ElementInfo] {
    (try? Data(contentsOf: URL(fileURLWithPath: dir + "/elements.json")))
        .flatMap { try? JSONDecoder().decode([String: ElementInfo].self, from: $0) } ?? [:]
}
