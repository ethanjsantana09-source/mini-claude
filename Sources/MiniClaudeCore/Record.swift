import Foundation

/// One assist request, written to ~/Desktop/Mini-Claude-Mem as Markdown when it ends.
public struct AssistRecord {
    public enum Status: String { case done = "Done", failed = "Failed", stopped = "Stopped" }

    public var started: Date
    public var finished: Date
    public var action: AssistAction
    public var request: String          // what was actually asked (typed text or the button's default)
    public var typedRequest: String     // what the user typed ("" if they just clicked a button)
    public var app: String?             // front app when assist was opened
    public var selectedText: String?
    public var screenshotFile: String?  // file name next to the record
    public var folder: String
    public var steps: [String] = []     // "Clicked “Reply” in Mail"
    public var tools: [String: Int] = [:]
    public var commands: [String] = []
    public var checks: [(question: String, answer: String)] = []
    public var result: String = ""
    public var status: Status = .done
    public var cost: Double?
    public var mode: AssistMode?
    public var team: [(worker: String, title: String, status: String, result: String)] = []
    public var documents: [String] = []
    public var models: String?          // "Haiku, advisor Opus"
    public var origin: String?          // Voice, Scheduled, Phone
    public var fellBack = false         // switched to the local model mid-task
    public var workspace: String?       // Hidden / Virtual Mac (nil = the user's desktop)

    public init(started: Date, action: AssistAction, request: String, typedRequest: String, app: String?,
                selectedText: String?, screenshotFile: String?, folder: String) {
        self.started = started; self.finished = started; self.action = action; self.request = request
        self.typedRequest = typedRequest; self.app = app; self.selectedText = selectedText
        self.screenshotFile = screenshotFile; self.folder = folder
    }

    /// Short title for the file name and index: what was typed, else button + app.
    public var title: String {
        let base = typedRequest.isEmpty ? "\(action.label)\(app.map { " in \($0)" } ?? "")" : typedRequest
        let oneLine = base.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return oneLine.count > 60 ? String(oneLine.prefix(57)) + "…" : oneLine
    }
}

public func recordFileName(_ r: AssistRecord) -> String {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH.mm.ss"
    let safeTitle = r.title.map { "/:\\?%*|\"<>".contains($0) ? "-" : $0 }
    return "\(f.string(from: r.started)) — \(String(safeTitle)).md"
}

public func renderRecord(_ r: AssistRecord) -> String {
    let when = DateFormatter.localizedString(from: r.started, dateStyle: .medium, timeStyle: .short)
    let seconds = Int(r.finished.timeIntervalSince(r.started).rounded())
    var md = ["# \(r.title)", "", "\(when) · \(r.action.label) · **\(r.status.rawValue)**", ""]

    md += ["## What you asked", "", "> " + r.request.replacingOccurrences(of: "\n", with: "\n> "), ""]
    if let app = r.app { md.append("- **App in front:** \(app)") }
    md.append("- **Button:** \(r.action.label)\(r.team.isEmpty ? "" : " (Team of \(r.team.count))")")
    if let origin = r.origin { md.append("- **Started from:** \(origin)") }
    if let models = r.models { md.append("- **Models:** \(models)") }
    if let w = r.workspace { md.append("- **Worked:** \(w)") }
    if r.fellBack { md.append("- **Fallback:** Claude hit its limit, so the local model (\(fallbackBaseModel)) finished the task") }
    if let mode = r.mode, r.action.canEdit { md.append("- **Mode:** \(mode.label), \(mode.summary.prefix(1).lowercased() + mode.summary.dropFirst())") }
    md.append("- **Folder it could edit:** \(r.action.canEdit ? "`\(r.folder)`" : "none (answer only)")")
    if let text = r.selectedText {
        md += ["", "Highlighted text:", "", "```", String(text.prefix(4000)), "```"]
    }
    if let shot = r.screenshotFile { md += ["", "![The area you picked](<\(shot)>)"] }

    md += ["", "## What it did", ""]
    md += r.steps.isEmpty ? ["No actions; it answered directly."] : r.steps.enumerated().map { "\($0.offset + 1). \($0.element)" }

    if !r.team.isEmpty {
        md += ["", "## Team", ""]
        md += r.team.map { "- **\($0.worker)**, \($0.title) (\($0.status)): \($0.result.replacingOccurrences(of: "\n", with: " "))" }
    }
    if !r.documents.isEmpty {
        md += ["", "## Documents", ""] + r.documents.map { "- `\($0)`" }
    }

    md += ["", "## How it did it", ""]
    if r.tools.isEmpty {
        md.append("- No tools used.")
    } else {
        md.append("- **Tools:** " + r.tools.sorted { $0.key < $1.key }.map { "\($0.key) ×\($0.value)" }.joined(separator: ", "))
    }
    if !r.commands.isEmpty {
        md += ["- **Commands:**", ""] + r.commands.map { "  ```\n  \($0.replacingOccurrences(of: "\n", with: "\n  "))\n  ```" }
    }
    if r.checks.isEmpty {
        md.append("- It didn't need to check with you.")
    } else {
        md.append("- **Checked with you:**")
        md += r.checks.map { "  - \($0.question.replacingOccurrences(of: "\n", with: " ")) → **\($0.answer)**" }
    }

    md += ["", "## Outcome", "", r.result.isEmpty ? "_No answer._" : r.result, ""]
    var facts = ["\(r.status.rawValue) in \(seconds) s"]
    if let cost = r.cost { facts.append(String(format: "about $%.2f of usage at API prices", cost)) }
    md.append("_" + facts.joined(separator: " · ") + "_")
    return md.joined(separator: "\n") + "\n"
}

public func indexLine(_ r: AssistRecord, fileName: String) -> String {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm"
    let outcome = r.result.replacingOccurrences(of: "\n", with: " ").prefix(100)
    return "- \(f.string(from: r.started)) · [\(r.title)](<\(fileName)>) · \(r.status.rawValue) · \(outcome)"
}
