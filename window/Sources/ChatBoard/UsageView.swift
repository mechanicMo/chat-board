import SwiftUI
import ChatBoardCore

// The usage readout in the board's header: the limit to watch, small enough to sit in a line that is already there.
// A click opens every limit in a panel that floats over the list, so nothing below it moves.
// Its bars are blue because orange, purple, green and gray already mean chat statuses here; red is kept for a limit
// that is heading past 100.
struct UsagePill: View {
    // How much of it fits: the name, bar and number, down to the number alone on a narrow board.
    enum Detail { case name, bar, number }
    let usage: Usage
    let isOpen: Bool
    var detail = Detail.name

    var body: some View {
        // Redrawn each minute, so the tick and the pace move on even when no new reading arrives.
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = context.date
            if let window = usage.tightest(now: now) {
                let pace = Usage.pace(window, at: usage.at, now: now)
                HStack(spacing: 5) {
                    if pace.isShort {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(Color.red)
                    }
                    if detail == .name { Text(window.shortName).foregroundStyle(.secondary) }
                    if detail != .number {
                        UsageBar(percent: pace == .wasReset ? 0 : window.percent, even: Usage.elapsed(window, now: now), isShort: pace.isShort)
                            .frame(width: 44)
                    }
                    Text(pace == .wasReset ? "-" : "\(Int(window.percent.rounded()))%").fontWeight(.semibold).monospacedDigit()
                }
                .font(.system(size: 12)).lineLimit(1).fixedSize()
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(isOpen ? 0.18 : 0.07)))
                .contentShape(Rectangle())
                .opacity(usage.isOld(now: now) ? 0.6 : 1)
                .help("\(window.name): \(Usage.line(window, at: usage.at, now: now)). Click for every limit")
            }
        }
        .fixedSize()
        .background(reportHit("usage:toggle"))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Usage limits")
        .accessibilityAddTraits(.isButton)
    }
}

// Every limit, open under the header. A click on it, on the readout or anywhere else on the board closes it.
struct UsagePanel: View {
    let usage: Usage

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = context.date
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 6) {
                    Text("Usage").font(.system(size: 14, weight: .semibold))
                    Text([usage.plan.isEmpty ? nil : usage.plan + " plan",
                          now.timeIntervalSince(usage.at) < 90 ? "updated just now" : "updated \(Usage.span(now.timeIntervalSince(usage.at))) ago"]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                }
                ForEach(usage.windows, id: \.name) { UsageRow(usage: usage, window: $0, now: now) }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Solid, so the chats under it never show through. The shadow is the shape's alone: on the whole panel it blurs the text.
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .windowBackgroundColor))
            .shadow(color: .black.opacity(0.25), radius: 8, y: 2))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.15)))
        .contentShape(Rectangle())
        .background(reportHit("usage:panel"))
    }
}

private extension Usage.Pace {
    var isShort: Bool {
        switch self { case .runsOut, .reached: true; default: false }
    }
}

private struct UsageRow: View {
    let usage: Usage
    let window: UsageWindow
    let now: Date

    private var pace: Usage.Pace { Usage.pace(window, at: usage.at, now: now) }
    private var isShort: Bool { pace.isShort }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(window.name).font(.system(size: 13, weight: .medium)).lineLimit(1).fixedSize()
                Spacer(minLength: 0)
                Text(pace == .wasReset ? "-" : "\(Int(window.percent.rounded()))%")
                    .font(.system(size: 13, weight: .semibold)).monospacedDigit().fixedSize()
            }
            // The bars sit on their own lines, so they start and end alike and compare at a glance.
            bar
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if isShort { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.red) }
                Text(Usage.line(window, at: usage.at, now: now)).foregroundStyle(isShort ? .primary : .secondary)
            }
            .font(.system(size: 12)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            if let day = dayLine {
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
