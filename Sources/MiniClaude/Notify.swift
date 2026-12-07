import AppKit
import MiniClaudeCore

// Phone notifications via ntfy: tasks that finish or need you show up on your phone, and approvals carry
// Allow / Deny buttons whose answers come back through "<topic>-reply".

final class Notifier {
    private(set) var topic: String? = UserDefaults.standard.string(forKey: "ntfyTopic")
    var enabled: Bool { topic != nil }
    private var notified: Set<String> = []          // approval ids already sent
    private var firstSeen: [String: Date] = [:]
    private var replies: [String: String] = [:]     // request id → answer from a notification button
    private var lastPoll = Date.distantPast
    private var pollSince: String?
    private var polling = false

    func enable() {
        let t = makeNtfyTopic()
        topic = t
        UserDefaults.standard.set(t, forKey: "ntfyTopic")
        sendTest()
    }

    func disable() {
        topic = nil
        UserDefaults.standard.removeObject(forKey: "ntfyTopic")
    }

    func sendTest() {
        guard let topic else { return }
        post(ntfyMessage(topic: topic, title: "Mini Claude is connected", message: "You'll get a notification here when a task finishes or needs you.",
                         tags: ["white_check_mark"]))
    }

    /// A run needs approval or an answer. Background runs notify right away; others after 20 s unanswered.
    func approvalPending(_ r: ApprovalRequest, background: Bool) {
        guard let topic, !notified.contains(r.id) else { return }
        let seen = firstSeen[r.id] ?? Date()
        firstSeen[r.id] = seen
        guard background || Date().timeIntervalSince(seen) >= 20 else { return }
        notified.insert(r.id)
        if pollSince == nil { pollSince = String(Int(Date().timeIntervalSince1970) - 5) }
        post(ntfyMessage(topic: topic, title: r.isQuestion ? "Mini Claude has a question" : "Mini Claude needs your OK",
                         message: r.detail.isEmpty ? r.title : "\(r.title)\n\(r.detail)", priority: 4, tags: ["raising_hand"],
                         actions: ntfyAnswerButtons(topic: topic, requestId: r.id, choices: r.choices)))
    }

    /// The answer tapped on the phone for this request, if one has arrived.
    func reply(for id: String) -> String? {
        guard notified.contains(id) else { return nil }
        pollIfDue()
        return replies.removeValue(forKey: id)
    }

    func finished(status: AssistRecord.Status, title: String, result: String, seconds: TimeInterval, origin: String?) {
        guard let topic, shouldNotifyFinish(origin: origin, seconds: seconds) else { return }
        post(ntfyMessage(topic: topic, title: "\(status.rawValue): \(title)", message: result.isEmpty ? status.rawValue : result,
                         priority: status == .done ? 3 : 4, tags: [status == .done ? "white_check_mark" : "x"]))
    }

    private func pollIfDue() {
        guard let topic, !polling, Date().timeIntervalSince(lastPoll) >= 3,
              let url = URL(string: "\(ntfyServer)/\(topic)-reply/json?poll=1&since=\(pollSince ?? "1m")") else { return }
        polling = true
        lastPoll = Date()
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            let lines = data.map { String(decoding: $0, as: UTF8.self).split(separator: "\n").map(String.init) } ?? []
            DispatchQueue.main.async {
                guard let self else { return }
                self.polling = false
                for reply in lines.compactMap(parseNtfyReply) {
                    self.replies[reply.requestId] = reply.answer
                    self.pollSince = reply.id   // next poll starts after this message
                }
            }
        }.resume()
    }

    private func post(_ body: [String: Any]) {
        guard let url = URL(string: ntfyServer), let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = data
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        URLSession.shared.dataTask(with: req).resume()
    }
}

let notify = Notifier()
