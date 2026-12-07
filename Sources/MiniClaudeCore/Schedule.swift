import Foundation

/// A request Mini Claude runs by itself at a set time.
public struct Schedule: Codable, Equatable, Identifiable {
    public enum Repeat: String, Codable, CaseIterable { case once, daily, weekdays, hourly }

    public var id: String
    public var request: String
    public var action: String       // AssistAction raw value
    public var mode: String         // AssistMode raw value
    public var repeatRule: Repeat
    public var hour: Int
    public var minute: Int
    public var nextRun: Date?       // nil = finished (a one-time schedule that already ran)
    public var paused = false

    public init(request: String, action: String, mode: String, repeatRule: Repeat,
                hour: Int, minute: Int, now: Date = Date(), calendar: Calendar = .current) {
        id = UUID().uuidString
        self.request = request; self.action = action; self.mode = mode
        self.repeatRule = repeatRule; self.hour = hour; self.minute = minute
        nextRun = Schedule.firstRun(hour: hour, minute: minute, repeatRule: repeatRule, after: now, calendar: calendar)
    }

    /// The first time at hour:minute strictly after `date` that fits the rule.
    public static func firstRun(hour: Int, minute: Int, repeatRule: Repeat, after date: Date, calendar: Calendar = .current) -> Date? {
        if repeatRule == .hourly {
            return calendar.nextDate(after: date, matching: DateComponents(minute: minute), matchingPolicy: .nextTime)
        }
        var candidate = calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute), matchingPolicy: .nextTime)
        if repeatRule == .weekdays {
            while let c = candidate, calendar.isDateInWeekend(c) {
                candidate = calendar.nextDate(after: c, matching: DateComponents(hour: hour, minute: minute), matchingPolicy: .nextTime)
            }
        }
        return candidate
    }

    /// After a run at `ranAt`: when it runs next (nil for a one-time schedule).
    public func following(ranAt: Date, calendar: Calendar = .current) -> Date? {
        repeatRule == .once ? nil : Schedule.firstRun(hour: hour, minute: minute, repeatRule: repeatRule, after: ranAt, calendar: calendar)
    }

    public func isDue(_ now: Date) -> Bool { !paused && (nextRun.map { $0 <= now } ?? false) }

    public var summary: String {
        let time = String(format: "%02d:%02d", hour, minute)
        switch repeatRule {
        case .once: return "once at \(time)"
        case .daily: return "every day at \(time)"
        case .weekdays: return "weekdays at \(time)"
        case .hourly: return String(format: "every hour at :%02d", minute)
        }
    }
}

public enum ScheduleStore {
    public static var path: URL { sessionsDir.deletingLastPathComponent().appendingPathComponent("schedules.json") }

    public static func load(_ url: URL = path) -> [Schedule] {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([Schedule].self, from: $0) } ?? []
    }

    public static func save(_ schedules: [Schedule], _ url: URL = path) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(schedules).write(to: url, options: .atomic)
    }
}

// MARK: phone and voice requests

public struct ParsedRequest: Equatable {
    public var action: AssistAction
    public var mode: AssistMode?
    public var team: Int?
    public var request: String
}

/// "do reply to Sam", "doc an essay…", "plan clean my desktop", "team 3 research…", "explain this"; else Ask.
/// Used for phone requests and voice commands.
public func parseSpokenRequest(_ text: String) -> ParsedRequest {
    var words = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", omittingEmptySubsequences: true).map(String.init)
    func take() -> String? { words.isEmpty ? nil : words.removeFirst() }
    var result = ParsedRequest(action: .ask, mode: nil, team: nil, request: "")
    switch words.first?.lowercased().trimmingCharacters(in: .punctuationCharacters) {
    case "do":
        _ = take()
        if words.first?.lowercased().trimmingCharacters(in: .punctuationCharacters) == "it" { _ = take() }
        result.action = .doIt
    case "doc", "document", "write":
        _ = take(); result.action = .document
    case "plan":
        _ = take(); result.action = .doIt; result.mode = .plan
    case "team":
        _ = take()
        result.action = .doIt
        if let n = words.first.flatMap({ Int($0) }) { _ = take(); result.team = min(max(n, 2), 4) } else { result.team = 3 }
    case "explain":
        _ = take(); result.action = .explain
    case "fix":
        _ = take(); result.action = .fix
    case "ask":
        _ = take()
    default:
        break
    }
    result.request = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ":,. "))
    return result
}
