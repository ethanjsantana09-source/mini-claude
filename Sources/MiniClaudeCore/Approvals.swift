import Foundation

/// File handshake between the approval server (run by Claude Code) and the widget's bubble:
/// the server writes `<id>.req.json`, the bubble shows Allow / Deny and writes `<id>.ans`.
public struct ApprovalRequest: Codable, Equatable {
    public var id: String
    public var title: String
    public var detail: String
    public var isCode: Bool
    /// nil = Allow / Deny approval; non-nil = a question (empty list means free text)
    public var choices: [String]?
    public var isQuestion: Bool { choices != nil }

    public init(id: String, title: String, detail: String, isCode: Bool, choices: [String]?) {
        self.id = id; self.title = title; self.detail = detail; self.isCode = isCode; self.choices = choices
    }
}

public enum ApprovalBox {
    /// Server side: blocks until the user answers, the bubble closes, or `timeout` passes (then it's a deny).
    public static func ask(_ title: String, _ detail: String, isCode: Bool, dir: String, timeout: TimeInterval = 600,
                           poll: TimeInterval = 0.2) -> Bool {
        request(ApprovalRequest(id: UUID().uuidString, title: title, detail: detail, isCode: isCode, choices: nil),
                dir: dir, timeout: timeout, poll: poll) == "allow"
    }

    /// Server side: a question for the user; returns their answer, or nil if unanswered.
    public static func question(_ text: String, choices: [String], dir: String, timeout: TimeInterval = 600,
                                poll: TimeInterval = 0.2) -> String? {
        request(ApprovalRequest(id: UUID().uuidString, title: text, detail: "", isCode: false, choices: choices),
                dir: dir, timeout: timeout, poll: poll)
    }

    static func request(_ req: ApprovalRequest, dir: String, timeout: TimeInterval, poll: TimeInterval) -> String? {
        let reqPath = dir + "/\(req.id).req.json", ansPath = dir + "/\(req.id).ans"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        guard (try? JSONEncoder().encode(req).write(to: URL(fileURLWithPath: reqPath), options: .atomic)) != nil else { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let answer = try? String(contentsOfFile: ansPath, encoding: .utf8) {
                try? FileManager.default.removeItem(atPath: ansPath)
                return answer.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !FileManager.default.fileExists(atPath: dir) { return nil }  // bubble closed
            Thread.sleep(forTimeInterval: poll)
        }
        try? FileManager.default.removeItem(atPath: reqPath)
        return nil
    }

    /// Widget side: the oldest unanswered request, if any.
    public static func pending(dir: String) -> ApprovalRequest? {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return files.filter { $0.hasSuffix(".req.json") }.sorted().compactMap { name in
            (try? Data(contentsOf: URL(fileURLWithPath: dir + "/" + name)))
                .flatMap { try? JSONDecoder().decode(ApprovalRequest.self, from: $0) }
        }.first
    }

    public static func answer(_ id: String, allow: Bool, dir: String) {
        answer(id, text: allow ? "allow" : "deny", dir: dir)
    }

    public static func answer(_ id: String, text: String, dir: String) {
        try? FileManager.default.removeItem(atPath: dir + "/\(id).req.json")
        try? text.write(toFile: dir + "/\(id).ans", atomically: true, encoding: .utf8)
    }
}
