import Foundation

// MARK: stream events (`claude -p --output-format stream-json`)

public enum StreamEvent: Equatable {
    case text(String)
    case toolUse(id: String, name: String, inputJSON: String)
    case toolResult(id: String, text: String)
    case result(String, isError: Bool, cost: Double?)

    public var input: [String: Any] {
        guard case .toolUse(_, _, let json) = self else { return [:] }
        return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
    }
}

public func parseStreamEvents(_ line: String) -> [StreamEvent] {
    guard let data = line.data(using: .utf8),
          let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let type = j["type"] as? String else { return [] }
    switch type {
    case "result":
        let text = (j["result"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return [.result(text, isError: j["is_error"] as? Bool ?? (j["subtype"] as? String != "success"),
                        cost: j["total_cost_usd"] as? Double)]
    case "assistant", "user":
        guard let content = (j["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return [] }
        return content.compactMap { item in
            switch item["type"] as? String {
            case "text":
                return (item["text"] as? String).map { .text($0) }
            case "tool_use":
                let input = item["input"] ?? [String: Any]()
                let json = (try? JSONSerialization.data(withJSONObject: input, options: .sortedKeys))
                    .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                return .toolUse(id: item["id"] as? String ?? "", name: item["name"] as? String ?? "", inputJSON: json)
            case "tool_result":
                return .toolResult(id: item["tool_use_id"] as? String ?? "", text: resultText(item["content"]))
            default:
                return nil
            }
        }
    default:
        return []
    }
}

private func resultText(_ content: Any?) -> String {
    if let s = content as? String { return s }
    if let parts = content as? [[String: Any]] { return parts.compactMap { $0["text"] as? String }.joined(separator: "\n") }
    return ""
}

/// First non-empty line of Claude's text, for the progress line.
public func progressLine(_ text: String) -> String? {
    text.split(separator: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map { String($0.prefix(140)) }
}

// MARK: element map (what cua-driver's element tokens point at)

public struct ElementInfo: Codable, Equatable {
    public var role: String
    public var label: String
    public var pid: Int
    public var windowId: Int
    public var shotWidth: Double
    public var shotHeight: Double
}

/// `[6] AXButton "Back" [actions=[press]]` → 6: (AXButton, Back)
public func parseWindowTree(_ markdown: String) -> [Int: (role: String, label: String)] {
    var out: [Int: (String, String)] = [:]
    let re = try! NSRegularExpression(pattern: #"\[(\d+)\]\s+(AX\w+)(?:\s+"((?:[^"\\]|\\.)*)")?"#)
    for line in markdown.split(separator: "\n") {
        let s = String(line)
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let i = Range(m.range(at: 1), in: s).flatMap({ Int(s[$0]) }),
              let role = Range(m.range(at: 2), in: s).map({ String(s[$0]) }) else { continue }
        let label = Range(m.range(at: 3), in: s).map { String(s[$0]).replacingOccurrences(of: #"\""#, with: "\"") } ?? ""
        out[i] = (role, label)
    }
    return out
}

/// Turns one get_window_state result (JSON or text form) into token → element entries.
public func elements(fromWindowState text: String, input: [String: Any]) -> [String: ElementInfo] {
    var snapshot = "", pid = input["pid"] as? Int ?? 0, windowId = input["window_id"] as? Int ?? 0
    var shotW = 0.0, shotH = 0.0, tree = text
    if let j = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] {
        snapshot = j["snapshot_id"] as? String ?? ""
        pid = j["pid"] as? Int ?? pid
        shotW = j["screenshot_width"] as? Double ?? 0
        shotH = j["screenshot_height"] as? Double ?? 0
        tree = j["tree_markdown"] as? String ?? ""
    } else {
        func field(_ name: String) -> String? {
            text.range(of: name + #"=(\S+)"#, options: .regularExpression)
                .map { String(text[$0].dropFirst(name.count + 1)) }
        }
        snapshot = field("snapshot_id") ?? ""
        pid = field("pid").flatMap(Int.init) ?? pid
        windowId = field("window_id").flatMap(Int.init) ?? windowId
        if let size = field("size")?.split(separator: "x"), size.count == 2 {
            shotW = Double(size[0]) ?? 0
            shotH = Double(size[1]) ?? 0
        }
    }
    guard !snapshot.isEmpty else { return [:] }
    var map: [String: ElementInfo] = [:]
    for (i, e) in parseWindowTree(tree) {
        map["\(snapshot):\(i)"] = ElementInfo(role: e.role, label: e.label, pid: pid, windowId: windowId,
                                             shotWidth: shotW, shotHeight: shotH)
    }
    return map
}

// MARK: run_steps batches and target labels

private let stepTools: Set<String> = ["click", "double_click", "right_click", "set_value", "type_text", "press_key",
                                      "hotkey", "scroll", "drag", "move_cursor"]
private let stepMeta: Set<String> = ["tool", "args", "wait_for", "expect", "timeout_ms"]

/// cua-driver accepts `{tool, args}`, `{tool, <fields beside tool>}` or `{<tool>: args}`; steps may also arrive as a JSON string.
public func normalizedSteps(_ input: [String: Any]) -> [(tool: String, args: [String: Any])] {
    var raw = input["steps"]
    if let s = raw as? String { raw = try? JSONSerialization.jsonObject(with: Data(s.utf8)) }
    return (raw as? [[String: Any]] ?? []).compactMap { step in
        if let tool = step["tool"] as? String {
            return (tool, step["args"] as? [String: Any] ?? step.filter { !stepMeta.contains($0.key) })
        }
        if let (tool, args) = step.first(where: { stepTools.contains($0.key) }) {
            return (tool, args as? [String: Any] ?? [:])
        }
        return nil  // a pure wait_for / expect check
    }
}

/// The element an action targets: by token from the element map, or named directly (`role` + `name`).
public func targetElement(_ input: [String: Any], elements: [String: ElementInfo]) -> ElementInfo? {
    if let token = input["element_token"] as? String, let e = elements[token] { return e }
    if let name = input["name"] as? String, !name.isEmpty {
        return ElementInfo(role: input["role"] as? String ?? "", label: name, pid: input["pid"] as? Int ?? 0,
                           windowId: input["window_id"] as? Int ?? 0, shotWidth: 0, shotHeight: 0)
    }
    return nil
}

// MARK: action targets (where the runner mini should go)

public struct ActionTarget: Equatable {
    public enum Kind: String { case click, type, key }
    public var kind: Kind
    public var pid: Int
    public var windowId: Int
    public var element: ElementInfo?
    public var x: Double?
    public var y: Double?
    public var app: String?   // when the step names its target by app instead of pid/window_id

    public init(kind: Kind, pid: Int, windowId: Int, element: ElementInfo?, x: Double?, y: Double?, app: String? = nil) {
        self.kind = kind; self.pid = pid; self.windowId = windowId; self.element = element; self.x = x; self.y = y; self.app = app
    }
}

private let clickTools: Set<String> = ["click", "double_click", "right_click", "browser_click"]
private let typeTools: Set<String> = ["type_text", "set_value", "browser_type"]
private let keyTools: Set<String> = ["press_key", "hotkey"]

public func actionTargets(toolName: String, input: [String: Any], elements: [String: ElementInfo]) -> [ActionTarget] {
    let short = toolName.components(separatedBy: "__").last ?? toolName
    if short == "run_steps" {
        return normalizedSteps(input).flatMap { step in
            var args = step.args
            for key in ["pid", "window_id", "app"] where args[key] == nil { args[key] = input[key] }
            return actionTargets(toolName: step.tool, input: args, elements: elements)
        }
    }
    let kind: ActionTarget.Kind
    if clickTools.contains(short) { kind = .click } else if typeTools.contains(short) { kind = .type }
    else if keyTools.contains(short) { kind = .key } else { return [] }
    let element = targetElement(input, elements: elements)
    let pid = input["pid"] as? Int ?? element?.pid ?? 0
    let windowId = input["window_id"] as? Int ?? element?.windowId ?? 0
    return [ActionTarget(kind: kind, pid: pid, windowId: windowId, element: element,
                         x: input["x"] as? Double, y: input["y"] as? Double, app: input["app"] as? String)]
}

// MARK: approval policy for actions routed through Mini Claude's `approve`

public let riskyLabelPattern =
    #"\b(send|submit|post|publish|delete|remove|trash|erase|discard|buy|purchase|pay|order|checkout|transfer|confirm|sign|accept|agree|unsubscribe|reply all)\b"#

public func isRiskyLabel(_ label: String) -> Bool {
    label.range(of: riskyLabelPattern, options: [.regularExpression, .caseInsensitive]) != nil
}

public enum ApprovalDecision: Equatable {
    case allow
    case ask(title: String, detail: String, isCode: Bool)
    case deny(String)
}

/// Whether a tool call changes anything (vs. only looking).
public func changesSomething(_ toolName: String) -> Bool {
    if ["Read", "Grep", "Glob", "WebSearch", "WebFetch", "Skill", "ToolSearch"].contains(toolName) { return false }
    if toolName.hasPrefix("mcp__miniclaude__") { return false }
    if toolName.hasPrefix("mcp__cua-driver__") {
        return !readOnlyCuaTools.contains(toolName.components(separatedBy: "__").last ?? "")
    }
    return true
}

/// Auto mode still stops for these: money moving, and passwords or card details.
public let paymentLabelPattern = #"\b(buy|purchase|pay|payment|checkout|check out|place order|order now|transfer|send money|subscribe)\b"#

func touchesPaymentOrSecret(toolName: String, input: [String: Any], elements: [String: ElementInfo]) -> String? {
    let short = toolName.components(separatedBy: "__").last ?? toolName
    if short == "run_steps" {
        return normalizedSteps(input).lazy.compactMap {
            touchesPaymentOrSecret(toolName: "mcp__cua-driver__" + $0.tool, input: $0.args, elements: elements)
        }.first
    }
    if toolName == "Bash", let cmd = input["command"] as? String,
       cmd.range(of: #"\bsudo\b|rm\s+-rf"#, options: .regularExpression) != nil { return "This command needs admin rights or deletes a folder." }
    guard let e = targetElement(input, elements: elements) else { return nil }
    if e.role == "AXSecureTextField" || e.label.range(of: #"password|passcode|card number|cvv|cvc|security code"#,
                                                        options: [.regularExpression, .caseInsensitive]) != nil {
        return "This is a password or card field."
    }
    if e.label.range(of: paymentLabelPattern, options: [.regularExpression, .caseInsensitive]) != nil {
        return "This looks like it pays, buys or moves money."
    }
    return nil
}

/// The mode decides first; Normal falls through to the label-based rules below.
public func approvalDecision(toolName: String, input: [String: Any], elements: [String: ElementInfo], appName: String?,
                             mode: AssistMode) -> ApprovalDecision {
    guard changesSomething(toolName) else { return .allow }
    let step = recordStep(toolName: toolName, input: input, elements: elements, appName: appName)
        ?? describeTool(toolName, input: input).replacingOccurrences(of: "…", with: "")
    switch mode {
    case .plan:
        return .deny("Plan mode: don't change anything. Look only, then reply with a numbered plan.")
    case .ask:
        let t = approvalText(toolName: toolName, input: input)
        return toolName.hasPrefix("mcp__cua-driver__") ? .ask(title: "Allow this step?", detail: step, isCode: false)
            : .ask(title: t.title, detail: t.detail, isCode: t.isCode)
    case .auto:
        if let why = touchesPaymentOrSecret(toolName: toolName, input: input, elements: elements) {
            return .ask(title: "Allow this step?", detail: "\(step)\n\(why)", isCode: false)
        }
        return .allow
    case .normal:
        return approvalDecision(toolName: toolName, input: input, elements: elements, appName: appName)
    }
}

/// cua-driver actions that can be irreversible are checked against the element's real label;
/// everything else that reaches `approve` (shell, AppleScript, risky tools) always asks.
public func approvalDecision(toolName: String, input: [String: Any], elements: [String: ElementInfo], appName: String?) -> ApprovalDecision {
    let short = toolName.components(separatedBy: "__").last ?? toolName
    let place = appName.map { " in \($0)" } ?? ""
    guard toolName.hasPrefix("mcp__cua-driver__") else {
        let t = approvalText(toolName: toolName, input: input)
        return .ask(title: t.title, detail: t.detail, isCode: t.isCode)
    }
    switch short {
    case "click", "double_click", "browser_click":
        guard let e = targetElement(input, elements: elements) else {
            if short == "browser_click" { return .allow }  // shortcut: browser element labels aren't mapped yet
            if input["element_token"] != nil {
                return .ask(title: "Click an unknown button\(place)?", detail: "Mini Claude couldn't read this button's name.", isCode: false)
            }
            return .ask(title: "Click here\(place)?", detail: "A spot on the screen with no button label (x \(input["x"] ?? "?"), y \(input["y"] ?? "?")).", isCode: false)
        }
        return isRiskyLabel(e.label) ? .ask(title: "Click “\(e.label)”\(place)?", detail: "This looks like it can't be undone.", isCode: false) : .allow
    case "press_key", "hotkey":
        let keys = [input["key"], input["keys"], input["combo"]].compactMap { $0 }.map { "\($0)" }.joined(separator: " ").lowercased()
        return keys.contains("return") || keys.contains("enter")
            ? .ask(title: "Press Return\(place)?", detail: "Return can send or submit what's in the focused field.", isCode: false)
            : .allow
    case "type_text", "browser_type":
        let text = input["text"] as? String ?? ""
        return text.contains("\n") || text.contains("\r")
            ? .ask(title: "Type this and press Return\(place)?", detail: text, isCode: false)
            : .allow
    case _ where harmlessCuaActions.contains(short):
        return .allow  // can't send, submit or destroy anything
    case "run_steps":
        let steps = normalizedSteps(input)
        for step in steps {
            if case .ask(let title, let detail, let isCode) = approvalDecision(toolName: "mcp__cua-driver__" + step.tool, input: step.args,
                                                                             elements: elements, appName: appName) {
                return .ask(title: title, detail: detail + "\n(part of a batch of \(steps.count) steps)", isCode: isCode)
            }
        }
        return .allow
    default:
        let t = approvalText(toolName: toolName, input: input)
        return .ask(title: t.title, detail: t.detail, isCode: t.isCode)
    }
}

// MARK: steps for the Mini-Claude-Mem record

/// A plain-English line for actions worth recording ("Clicked “Reply” in Mail"); nil for lookups.
public func recordStep(toolName: String, input: [String: Any], elements: [String: ElementInfo], appName: String?) -> String? {
    let short = toolName.components(separatedBy: "__").last ?? toolName
    let place = appName.map { " in \($0)" } ?? ""
    let label = targetElement(input, elements: elements)?.label.nilIfEmpty
    switch short {
    case "click", "double_click", "right_click", "browser_click":
        return label.map { "Clicked “\($0)”\(place)" } ?? "Clicked\(place)"
    case "type_text", "set_value", "browser_type":
        let text = (input["text"] ?? input["value"]).map { "\($0)" } ?? ""
        let shown = text.count > 80 ? String(text.prefix(77)) + "…" : text
        return "Typed “\(shown)”" + (label.map { " into “\($0)”" } ?? "") + place
    case "press_key", "hotkey":
        return "Pressed \([input["key"], input["keys"], input["combo"]].compactMap { $0 }.map { "\($0)" }.joined(separator: " "))\(place)"
    case "launch_app":
        return "Opened \((input["name"] ?? input["app"] ?? input["bundle_id"]).map { "\($0)" } ?? "an app")"
    case "invoke_menu":
        return "Chose a menu item\(place)"
    case "browser_navigate":
        return "Opened \(input["url"] as? String ?? "a page")"
    case "run_steps":
        let lines = normalizedSteps(input).compactMap { recordStep(toolName: $0.tool, input: $0.args, elements: elements, appName: appName) }
        return lines.isEmpty ? nil : lines.joined(separator: ", then ")
    case "Bash":
        return "Ran a command: `\((input["command"] as? String ?? "").prefix(120))`"
    case "Edit", "Write", "MultiEdit":
        return "Edited \((input["file_path"] as? String).map { ($0 as NSString).lastPathComponent } ?? "a file")"
    case "WebSearch":
        return "Searched the web for “\(input["query"] as? String ?? "")”"
    case "WebFetch":
        return "Read \(input["url"] as? String ?? "a web page")"
    case "Skill":
        return "Used the \(input["skill"] as? String ?? input["name"] as? String ?? "") skill"
    case "confirm", "ask", "approve":
        return nil  // recorded under "Checked with you"
    default:
        return nil
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
