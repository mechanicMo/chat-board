import Foundation
import Testing
@testable import ChatBoardCore

private let reset = ISO8601DateFormatter().date(from: "2026-12-20T00:00:00Z")!
private let week: TimeInterval = 7 * 86400
private var pacific: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    return calendar
}
private func window(_ percent: Double, name: String = "w", length: TimeInterval? = week) -> UsageWindow {
    UsageWindow(name: name, percent: percent, resetsAt: reset, length: length)
}
private func at(_ share: Double) -> Date { reset.addingTimeInterval(-week * (1 - share)) }

@Suite struct UsageTests {
    // The shape of the app's own answer, 2026-12-14.
    @Test func readsTheFileTheModWrites() throws {
        let text = """
        {"at":1797317100000,"plan":"Ultra","windows":[
          {"label":"Weekly · all models","percentUsed":32,"resetsAt":"2026-12-19T23:59:59.574Z"},
          {"label":"Weekly · Fable","percentUsed":24,"resetsAt":"2026-12-19T23:59:59.574Z"},
          {"label":"5-hour limit","percentUsed":7.5}],
         "history":[{"at":1797300000000,"percents":{"Weekly · Fable":20}}]}
        """
        let usage = try #require(Usage.read(Data(text.utf8)))
        #expect(usage.windows.map(\.name) == ["Week, all models", "Week, Fable", "5-hour limit"])
        #expect(usage.windows[0].resetsAt == reset)
        #expect(usage.windows.map(\.length) == [week, week, 5 * 3600])
        #expect(usage.history[0].percents["Week, Fable"] == 20)
    }

    @Test func theHeaderUsesOneWord() {
        #expect(window(1, name: "Week, all models").shortName == "Week")
        #expect(window(1, name: "Week, Fable").shortName == "Fable")
        #expect(window(1, name: "5-hour limit").shortName == "5-hour")
        #expect(window(1, name: "Extra use").shortName == "Extra use")
    }

    @Test func noFileOrNoLimitsMeansNoReadout() {
        #expect(Usage.read(nil) == nil)
        #expect(Usage.read(Data("{broken".utf8)) == nil)
        #expect(Usage.read(Data(#"{"at":5,"windows":[]}"#.utf8)) == nil)
    }

    @Test func paceComparesUseWithTimeGone() {
        #expect(Usage.pace(window(25), at: at(0.5), now: at(0.5)) == .fits(50))
        #expect(Usage.pace(window(20), at: at(0.25), now: at(0.25)) == .fits(80))
        // 80% at half way reaches 100 at 62.5% of the week.
        #expect(Usage.pace(window(80), at: at(0.5), now: at(0.5)) == .runsOut(at(0.625)))
        #expect(Usage.pace(window(5), at: at(0.02), now: at(0.02)) == .early)
        #expect(Usage.pace(window(100), at: at(0.5), now: at(0.5)) == .reached)
        #expect(Usage.pace(window(50), at: at(0.9), now: reset.addingTimeInterval(60)) == .wasReset)
        #expect(Usage.pace(window(50, length: nil), at: at(0.5), now: at(0.5)) == .unknown)
    }

    // An old reading is measured to when it was taken, not to now.
    @Test func anOldReadingKeepsItsPace() {
        #expect(Usage.pace(window(80), at: at(0.5), now: at(0.6)) == .runsOut(at(0.625)))
    }

    @Test func theStripShowsTheLimitThatRunsOutFirst() {
        let usage = Usage(at: at(0.5), plan: "", windows: [window(40, name: "calm"), window(60, name: "late"), window(80, name: "soon")], history: [])
        #expect(usage.tightest(now: at(0.5))?.name == "soon")
        let full = Usage(at: at(0.5), plan: "", windows: [window(80, name: "soon"), window(100, name: "full")], history: [])
        #expect(full.tightest(now: at(0.5))?.name == "full")
    }

    @Test func theLineSaysWhereItIsHeading() {
        func line(_ percent: Double) -> String { Usage.line(window(percent), at: at(0.5), now: at(0.5), calendar: pacific) }
        // Half way is Wed Dec 16, 4 AM Pacific; the reset is Sat Dec 19, 4 PM.
        #expect(line(25) == "On pace for about 50%, resets Sat 4 PM")
        #expect(line(49.9) == "On pace for about 99%, resets Sat 4 PM")
        #expect(line(80) == "Runs out about tomorrow 1 AM, 2d 15h early")
        #expect(line(100) == "Limit reached, resets Sat 4 PM")
    }

    @Test func todayNeedsAReadingFromBeforeMidnight() {
        let now = at(0.5)
        let midnight = pacific.startOfDay(for: now)
        func today(_ history: [Usage.Sample]) -> Double? {
            Usage(at: now, plan: "", windows: [], history: history).usedToday(window(40), now: now, calendar: pacific)
        }
        #expect(today([.init(at: midnight.addingTimeInterval(-600), percents: ["w": 34])]) == 6)
        #expect(today([.init(at: midnight.addingTimeInterval(600), percents: ["w": 34])]) == nil)
        #expect(today([.init(at: midnight.addingTimeInterval(-10 * 3600), percents: ["w": 34])]) == nil)
    }

    @Test func aDayIsTheRestSplitToTheReset() {
        #expect(Usage.perDay(window(30), now: at(0.5)) == 20)
        #expect(Usage.perDay(window(30), now: reset.addingTimeInterval(-3600)) == nil)
    }
}
