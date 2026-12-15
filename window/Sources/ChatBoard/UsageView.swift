import SwiftUI
import ChatBoardCore

// The usage strip at the bottom of the board: the limit to watch, with its pace. A click opens every limit.
// Its bars are blue because orange, purple, green and gray already mean chat statuses here; red is kept for a limit
// that is heading past 100.
struct UsageStrip: View {
    let usage: Usage
    let isOpen: Bool

    var body: some View {
        // Redrawn each minute, so "runs out" and "updated" move on even when no new reading arrives.
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = context.date
            VStack(alignment: .leading, spacing: isOpen ? 11 : 0) {
                if isOpen {
                    heading("Usage", now: now)
                    ForEach(usage.windows, id: \.name) { UsageRow(usage: usage, window: $0, now: now, showsDay: true) }
                } else if let window = usage.tightest(now: now) {
                    HStack(spacing: 8) {
                        UsageRow(usage: usage, window: window, now: now, showsDay: false)
                        chevron
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, isOpen ? 10 : 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
            .contentShape(Rectangle())
            .opacity(usage.isOld(now: now) && !isOpen ? 0.6 : 1)
        }
        .background(reportHit("usage:toggle"))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .help(isOpen ? "Click to fold" : "Click for every limit")
    }

    private var chevron: some View {
        Image(systemName: isOpen ? "chevron.down" : "chevron.up")
            .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
    }

    private func heading(_ text: String, now: Date) -> some View {
        HStack(spacing: 6) {
            Text(text).font(.system(size: 14, weight: .semibold))
            Text([usage.plan.isEmpty ? nil : usage.plan + " plan",
                  now.timeIntervalSince(usage.at) < 90 ? "updated just now" : "updated \(Usage.span(now.timeIntervalSince(usage.at))) ago"]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
            chevron
        }
    }
}

private struct UsageRow: View {
    let usage: Usage
    let window: UsageWindow
    let now: Date
    let showsDay: Bool

    private var pace: Usage.Pace { Usage.pace(window, at: usage.at, now: now) }
    private var isShort: Bool {
        switch pace { case .runsOut, .reached: true; default: false }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(window.name).font(.system(size: 13, weight: .medium)).lineLimit(1).fixedSize()
                if showsDay { Spacer(minLength: 0) } else { bar }
                Text(pace == .wasReset ? "-" : "\(Int(window.percent.rounded()))%")
                    .font(.system(size: 13, weight: .semibold)).monospacedDigit().fixedSize()
            }
            // With every limit open the bars sit on their own lines, so they start and end alike and compare at a glance.
            if showsDay { bar }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if isShort { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.red) }
                Text(Usage.line(window, at: usage.at, now: now)).foregroundStyle(isShort ? .primary : .secondary)
            }
            .font(.system(size: 12)).lineLimit(showsDay ? 2 : 1).fixedSize(horizontal: false, vertical: true)
            if showsDay, let day = dayLine {
                Text(day).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
            }
        }
    }

    private var bar: some View {
        UsageBar(percent: pace == .wasReset ? 0 : window.percent, even: Usage.elapsed(window, now: now), isShort: isShort)
    }

    // "6% used today, room for 14% a day"
    private var dayLine: String? {
        guard pace != .wasReset, let budget = Usage.perDay(window, now: now) else { return nil }
        let room = "oom for \(Int(budget.rounded(.down)))% a day"
        guard let today = usage.usedToday(window, now: now) else { return "R" + room }
        return "\(Int(today.rounded()))% used today, r" + room
    }
}

private extension Color {
    // One calm blue on any accent color: orange, purple and green already mean something on a chat.
    static let usageBlue = Color(red: 0.25, green: 0.55, blue: 0.95)
}

// How much is used, with a tick where even use would be by now: fill short of the tick is room to spare.
private struct UsageBar: View {
    let percent: Double
    let even: Double?
    let isShort: Bool

    var body: some View {
        GeometryReader { space in
            let used = min(1, percent / 100) * space.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.13)).frame(height: 6)
                Capsule().fill(isShort ? Color.red : Color.usageBlue).frame(width: percent > 0 ? max(6, used) : 0, height: 6)
                if let even {
                    RoundedRectangle(cornerRadius: 1).fill(Color.primary.opacity(0.75)).frame(width: 2, height: 12)
                        .offset(x: min(space.size.width - 2, even * space.size.width))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 12)
        .help("The tick is where even use would be by now")
    }
}
