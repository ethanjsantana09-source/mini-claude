import Foundation

// Phone notifications through ntfy (ntfy.sh): one secret topic for notifications, "<topic>-reply" for
// answers sent back by tapping Allow / Deny (or a choice) on the notification.

public let ntfyServer = "https://ntfy.sh"

/// An unguessable topic name: anyone who knows it can read and post, so it acts as the password.
public func makeNtfyTopic() -> String {
    "mini-claude-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(20)
}

/// JSON body for POST https://ntfy.sh/ (publish).
public func ntfyMessage(topic: String, title: String, message: String, priority: Int = 3, tags: [String] = [],
                        actions: [[String: Any]] = []) -> [String: Any] {
    var m: [String: Any] = ["topic": topic, "title": String(title.prefix(120)), "message": String(message.prefix(1000)),
                            "priority": priority]
    if !tags.isEmpty { m["tags"] = tags }
    if !actions.isEmpty { m["actions"] = Array(actions.prefix(3)) }  // ntfy allows 3 buttons
    return m
}

/// Buttons that post the answer back to the reply topic: Allow / Deny, or up to 3 choices.
public func ntfyAnswerButtons(topic: String, requestId: String, choices: [String]?) -> [[String: Any]] {
    let labels = choices.map { $0.isEmpty ? [] : Array($0.prefix(3)) } ?? ["Allow", "Deny"]
    return labels.map { label in
        let answer = choices == nil ? label.lowercased() : label
        return ["action": "http", "label": String(label.prefix(30)), "url": "\(ntfyServer)/\(topic)-reply",
                "method": "POST", "body": "\(requestId) \(answer)", "clear": true]
    }
}

public struct NtfyReply: Equatable {
    public var id: String       // ntfy message id (for `since=`)
    public var requestId: String
    public var answer: String
}

/// One line of `GET /<topic>-reply/json?poll=1`: a message event whose text is "<requestId> <answer>".
public func parseNtfyReply(_ line: String) -> NtfyReply? {
    guard let j = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
          j["event"] as? String == "message", let id = j["id"] as? String,
          let text = (j["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
          let space = text.firstIndex(of: " ") else { return nil }
    let answer = text[text.index(after: space)...].trimmingCharacters(in: .whitespaces)
    guard !answer.isEmpty else { return nil }
    return NtfyReply(id: id, requestId: String(text[..<space]), answer: answer)
}

/// Whether a finished run is worth a notification: anything started away from the bubble, or a long one.
public func shouldNotifyFinish(origin: String?, seconds: TimeInterval) -> Bool {
    origin != nil || seconds >= 60
}
