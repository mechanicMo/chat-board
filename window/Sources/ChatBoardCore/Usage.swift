import Foundation

// The plan's usage limits, as Claude's own usage card shows them. The mod writes them to usage.json
// (hooks/register.tsx, refreshUsage); this file reads that and works out the pace: where each limit is heading,
// not only where it stands.
public struct UsageWindow: Equatable, Sendable {
    public let name: String
    public let percent: Double
    public let resetsAt: Date?
    // How long the window runs, or nil for a kind this doesn't know: then there is a percentage but no pace.
    public let length: TimeInterval?

    public init(name: String, percent: Double, resetsAt: Date?, length: TimeInterval?) {
        self.name = name; self.percent = percent; self.resetsAt = resetsAt; self.length = length
    }

    // One word for the header: "Week", "Fable", "5-hour".
    public var shortName: String {
        if name == "Week, all models" { return "Week" }
        if name.hasPrefix("Week, ") { return String(name.dropFirst(6)) }
        return name.hasSuffix(" limit") ? String(name.dropLast(6)) : name
    }
}

public struct Usage: Equatable, Sendable {
    public struct Sample: Equatable, Sendable {
        public let at: Date
        public let percents: [String: Double]
        public init(at: Date, percents: [String: Double]) { self.at = at; self.percents = percents }
    }

    public let at: Date
    public let plan: String
    public let windows: [UsageWindow]
    public let history: [Sample]

    public init(at: Date, plan: String, windows: [UsageWindow], history: [Sample]) {
        self.at = at; self.plan = plan; self.windows = windows; self.history = history
    }

    // nil when there is no file, it can't be read, or it lists no limits: the board then shows no readout.
    public static func read(_ data: Data?) -> Usage? {
        guard let data, let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let at = (object["at"] as? NSNumber)?.doubleValue, at > 0 else { return nil }
        let windows = (object["windows"] as? [[String: Any]] ?? []).compactMap { raw -> UsageWindow? in
            guard let label = raw["label"] as? String, !label.isEmpty,
                  let percent = (raw["percentUsed"] as? NSNumber)?.doubleValue, percent.isFinite else { return nil }
            return UsageWindow(name: name(label), percent: max(0, percent),
                               resetsAt: (raw["resetsAt"] as? String).flatMap(date), length: length(label))
        }
        guard !windows.isEmpty else { return nil }
        let history = (object["history"] as? [[String: Any]] ?? []).compactMap { raw -> Sample? in
            guard let at = (raw["at"] as? NSNumber)?.doubleValue, let percents = raw["percents"] as? [String: NSNumber] else { return nil }
            return Sample(at: Date(timeIntervalSince1970: at / 1000),
                          percents: Dictionary(percents.map { (name($0.key), $0.value.doubleValue) }, uniquingKeysWith: { a, _ in a }))
        }
        return Usage(at: Date(timeIntervalSince1970: at / 1000), plan: object["plan"] as? String ?? "", windows: windows, history: history)
    }

    // "Weekly · all models" -> "Week, all models"; "Weekly · Fable" -> "Week, Fable"; anything else as Claude names it.
    static func name(_ label: String) -> String {
        let parts = label.components(separatedBy: " · ")
        guard parts.count == 2, parts[0].lowercased() == "weekly" else { return label }
        return "Week, " + parts[1]
    }

    static func length(_ label: String) -> TimeInterval? {
        let text = label.lowercased()
        if text.contains("week") || text.contains("7-day") { return 7 * 86400 }
        if text.contains("5-hour") || text.contains("5 hour") || text.contains("5h") || text.contains("session") { return 5 * 3600 }
        return nil
    }

    // Claude's reset times end a moment before the hour (23:59:59.574), so they are rounded to the minute.
    static func date(_ text: String) -> Date? {
        let reader = ISO8601DateFormatter()
        reader.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var found = reader.date(from: text)
        if found == nil { reader.formatOptions = [.withInternetDateTime]; found = reader.date(from: text) }
        return found.map { Date(timeIntervalSince1970: ($0.timeIntervalSince1970 / 60).rounded() * 60) }
    }

    // MARK: Pace

    public enum Pace: Equatable, Sendable {
        case unknown              // no reset time or length
        case early                // too soon after a reset for the rate to mean anything
        case fits(Double)         // ends the window at about this percent
        case runsOut(Date)        // reaches 100 at this time, before the reset
        case reached              // at the limit now
        case wasReset             // the reset has passed since the last reading, so the percentage is old
    }

    // Below this share of the window, one busy hour would read as "runs out tomorrow".
    static let tooEarly = 0.08

    // The share of the window gone by, 0 to 1. Even use would put the bar here.
    public static func elapsed(_ window: UsageWindow, now: Date) -> Double? {
        guard let reset = window.resetsAt, let length = window.length else { return nil }
        return min(1, max(0, 1 - reset.timeIntervalSince(now) / length))
    }

    // `at` is when the percentage was read: the rate is measured to then, not to now, so an old reading doesn't
    // look like slower use.
    public static func pace(_ window: UsageWindow, at: Date, now: Date) -> Pace {
        if let reset = window.resetsAt, reset <= now { return .wasReset }
        if window.percent >= 100 { return .reached }
        guard let reset = window.resetsAt, let length = window.length, let gone = elapsed(window, now: at) else { return .unknown }
        if gone < tooEarly { return .early }
        let projected = window.percent / gone
        if projected < 100 { return .fits(projected) }
        let start = reset.addingTimeInterval(-length)
        return .runsOut(start.addingTimeInterval(gone * length * 100 / window.percent))
    }

    // The limit to watch: one already reached, else the one that runs out first, else the one heading highest.
    public func tightest(now: Date) -> UsageWindow? {
        func rank(_ window: UsageWindow) -> (Int, Double) {
            switch Usage.pace(window, at: at, now: now) {
            case .reached: (0, -(window.resetsAt?.timeIntervalSince1970 ?? 0))
            case .runsOut(let when): (1, when.timeIntervalSince1970)
            case .fits(let projected): (2, -projected)
            case .early, .unknown: (3, -window.percent)
            case .wasReset: (4, 0)
            }
        }
        return windows.min { rank($0) < rank($1) }
    }

    // How much a day is left to spend until the reset, for limits with over a day to go.
    public static func perDay(_ window: UsageWindow, now: Date) -> Double? {
        guard let reset = window.resetsAt, window.percent < 100 else { return nil }
        let days = reset.timeIntervalSince(now) / 86400
        return days > 1 ? (100 - window.percent) / days : nil
    }

    // How much was used since midnight: needs a reading from shortly before it (or a reset since), else nil.
    public func usedToday(_ window: UsageWindow, now: Date, calendar: Calendar = .current) -> Double? {
        let midnight = calendar.startOfDay(for: now)
        guard at >= midnight else { return nil }
        if let reset = window.resetsAt, let length = window.length, reset.addingTimeInterval(-length) >= midnight { return window.percent }
        guard let before = history.filter({ $0.at <= midnight && midnight.timeIntervalSince($0.at) < 6 * 3600 })
                .max(by: { $0.at < $1.at })?.percents[window.name] else { return nil }
        return max(0, window.percent - before)
    }

    // MARK: Words

    // One plain line: where this limit is heading.
    public static func line(_ window: UsageWindow, at: Date, now: Date, calendar: Calendar = .current) -> String {
        let resets = window.resetsAt.map { "resets " + clock($0, now: now, calendar: calendar) }
        switch pace(window, at: at, now: now) {
        case .wasReset: return "Reset since the last reading"
        case .reached: return "Limit reached" + (resets.map { ", " + $0 } ?? "")
        case .unknown: return resets.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? ""
        case .early: return "Just started, " + (resets ?? "")
        case .fits(let projected): return "On pace for about \(Int(projected.rounded(.down)))%, " + (resets ?? "")
        case .runsOut(let when):
            // To the hour: it is a forecast, and minutes would claim more than it knows. Never rounded past the reset.
            let hour = Date(timeIntervalSince1970: (when.timeIntervalSince1970 / 3600).rounded(.down) * 3600)
            let early = window.resetsAt.map { span($0.timeIntervalSince(when)) } ?? ""
            return "Runs out about \(clock(hour > now ? hour : when, now: now, calendar: calendar)), \(early) early"
        }
    }

    // "4 PM" today, "tomorrow 4 PM", "Sat 4 PM" within a week, else "Dec 26, 4 PM".
    public static func clock(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let writer = DateFormatter()
        writer.locale = Locale(identifier: "en_US_POSIX")
        writer.calendar = calendar
        writer.timeZone = calendar.timeZone
        writer.dateFormat = calendar.component(.minute, from: date) == 0 ? "h a" : "h:mm a"
        let time = writer.string(from: date)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        if days == 0 { return time }
        if days == 1 { return "tomorrow " + time }
        writer.dateFormat = (2...6).contains(days) ? "EEE" : "MMM d,"
        return writer.string(from: date) + " " + time
    }

    // "2d 3h", "5h", "40m"
    public static func span(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds) / 60)
        let (days, hours) = (minutes / 1440, minutes % 1440 / 60)
        if days > 0 { return hours > 0 ? "\(days)d \(hours)h" : "\(days)d" }
        return hours > 0 ? "\(hours)h" : "\(max(1, minutes))m"
    }

    // The mod reads the limits every few minutes while any chat is open, so a reading this old means none is.
    public func isOld(now: Date) -> Bool { now.timeIntervalSince(at) > 20 * 60 }
}
