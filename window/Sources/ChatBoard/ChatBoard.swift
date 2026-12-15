import AppKit
import ChatBoardCore
import Combine
import SwiftUI

// MARK: Views

private func age(_ ms: Double) -> String {
    guard ms > 0 else { return "" }
    let minutes = Int(max(0, Date().timeIntervalSince1970 * 1000 - ms) / 60000)
    if minutes < 1 { return "now" }
    if minutes < 60 { return "\(minutes)m" }
    let hours = minutes / 60
    return hours < 48 ? "\(hours)h" : "\(hours / 24)d"
}

// A row's side bar. In the merged view a regular chat's is a line of dots, so the two kinds of chat tell apart
// without spending a color on it: the colors stay for status (Mo picked this layout, 2026-12-12).
struct SideBar: View {
    let color: Color
    let width: Double
    var dotted = false

    var body: some View {
        if dotted {
            DottedLine()
                .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round, dash: [0.01, width * 2.3]))
                .frame(width: width)
        } else {
            RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: width)
        }
    }
}

struct DottedLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY + rect.width / 2))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - rect.width / 2))
        return path
    }
}

extension ChatSource {
    var symbol: String {
        switch self {
        case .chat: "bubble.left"
        case .code: "chevron.left.forwardslash.chevron.right"
        }
    }
}

extension Showing {
    var symbol: String {
        switch self {
        case .chat: ChatSource.chat.symbol
        case .code: ChatSource.code.symbol
        case .both: "square.stack.3d.up"
        }
    }
}

struct ChatRow: View {
    let chat: Chat
    let isCurrent: Bool
    let isUnread: Bool
    var isSelected = false
    // Shown instead of the full title, e.g. just the task inside a project.
    var displayTitle: String? = nil
    // The chat's priority: 1 is the normal size, 0.85 low, 1.3 high. Every font and gap scales with it.
    var scale: Double = 1
    // Set while the title is being edited in place: the field, and what Return and Esc do.
    var editText: Binding<String>? = nil
    var onCommit: () -> Void = {}
    var onCancel: () -> Void = {}
    // The question's one or two buttons, or an orange chat's go-ahead, drawn side by side under the line. Empty for low priority chats.
    var buttons: [AnswerButton] = []
    // While Cmd is held, the number that opens this chat (Cmd+1 to Cmd+9), shown in place of the time.
    var shortcut: Int? = nil
    // Pinned to the top of the board: a pin under the time.
    var isPinned = false
    // A purple or orange chat that has waited past config.json's coldAfterMinutes: its age turns bold with a clock.
    var waitedTooLong = false
    // The start of Claude's last reply, shown under the line once the pointer rests on the row (or always, for a
    // snapshot's --hover). Where the chat left off, without opening it (research 2026-12-10, complaint 6).
    var leftOff = ""
    var previewHover = false
    // Something is being dragged, or a menu is open: the last reply and the tooltip stay away, since they would cover
    // the spots to drop on and the menu (Mo, 2026-12-14).
    var isBusy = false
    // Goes up with every press on the board, either button. A press on this row closes its last reply and its tooltip
    // until the pointer leaves the row and comes back (Mo, 2026-12-14: "any kind of click actions").
    var presses = 0
    // Whether the pointer has moved since the last click, drop or menu, so nothing opens under a pointer that is only
    // sitting where that ended.
    var hasMovedSinceClick: () -> Bool = { true }
    // Set right after the chat moved (BoardModel.movedHere): a "Moved here" tag until it's opened, and a blue wash
    // that fades over about 5 s (Mo picked option B, 2026-12-11).
    var movedAt: Double? = nil
    // Set in the merged view, where both kinds of chat are listed: the row shows which kind it is, and a regular
    // chat's side bar is dotted.
    var mark: ChatSource? = nil
    @State private var isHovered = false
    @State private var showsLeftOff = false
    @State private var washes = false
    @State private var overButtons = false
    @State private var overLine = false
    @State private var dismissed = false

    var body: some View {
        HStack(alignment: .top, spacing: 7 * scale) {
            SideBar(color: isCurrent ? Color.white.opacity(0.9) : chat.kind.color.opacity(isUnread ? 1 : 0.4),
                    width: 3 * max(scale, 0.67), dotted: mark == .chat)
            VStack(alignment: .leading, spacing: 1) {
                // The time and, for a phone chat, a phone icon sit in their own column at the right, so the icon
                // under the time never pushes the second line down (Mo, 2026-11-25).
                HStack(alignment: .top, spacing: 4) {
                    VStack(alignment: .leading, spacing: 1) {
                        if let editText {
                            TitleField(text: editText, size: 16 * scale, onCommit: onCommit, onCancel: onCancel)
                        } else {
                            HStack(alignment: .firstTextBaseline) {
                                if chat.routineId != nil {
                                    // A run of a scheduled routine, which Claude keeps out of its own chat list.
                                    Text("ROUTINE")
                                        .font(.system(size: 10 * scale, weight: .bold))
                                        .foregroundStyle(isCurrent ? chat.kind.color : Color.white)
                                        .padding(.horizontal, 5 * scale)
                                        .padding(.vertical, 1.5 * scale)
                                        .background(Capsule().fill(isCurrent ? Color.white : Color.purple.opacity(0.8)))
                                        .fixedSize()
                                        .help("Started by the \(chat.routineId ?? "") routine")
                                }
                                // Up to two lines, so a narrow window still shows enough of the title to recognize it.
                                Text(displayTitle ?? chat.title)
                                    .font(.system(size: 16 * scale, weight: isUnread || isCurrent ? .bold : .regular))
                                    .foregroundStyle(isCurrent ? Color.white : Color.primary.opacity(isUnread ? 1 : 0.62))
                                    .lineLimit(scale < 1 ? 1 : 2)
                                    .truncationMode(.tail)
                                if movedAt != nil {
                                    Text("Moved here")
                                        .font(.system(size: 10.5 * scale, weight: .bold))
                                        .foregroundStyle(isCurrent ? Color.accentColor : Color.white)
                                        .padding(.horizontal, 5 * scale)
                                        .padding(.vertical, 1.5 * scale)
                                        .background(Capsule().fill(isCurrent ? Color.white : Color.accentColor))
                                        .fixedSize()
                                        .help("This chat just moved here. The tag goes once you open it.")
                                }
                            }
                        }
                        if !chat.line.isEmpty {
                            Text(chat.line)
                                .font(.system(size: 14 * scale))
                                .foregroundStyle(isCurrent ? Color.white.opacity(0.85) : Color.primary.opacity(isUnread ? 0.75 : 0.42))
                                .lineLimit(scale < 1 ? 1 : 2)
                                .truncationMode(.tail)
                                // Only the line under the title opens the last reply, not the title (Mo, 2026-12-11).
                                .onHover { overLine = $0 }
                        }
                    }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 4 * scale) {
                        HStack(spacing: 6) {
                            if hasIcons && iconsBesideTime { icons }
                            if isUnread {
                                Circle().fill(chat.kind.color).frame(width: 8 * scale, height: 8 * scale)
                            }
                            if let shortcut {
                                Text("\u{2318}\(shortcut)")
                                    .font(.system(size: 12 * scale, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(isCurrent ? chat.kind.color : Color.primary)
                                    .padding(.horizontal, 5 * scale)
                                    .padding(.vertical, 1 * scale)
                                    .background(RoundedRectangle(cornerRadius: 4)
                                        .fill(isCurrent ? Color.white : Color.primary.opacity(0.14)))
                                    .fixedSize()
                            } else {
                                if waitedTooLong {
                                    // Its age counts from when it started waiting, so the mark and the number agree.
                                    HStack(spacing: 3) {
                                        Image(systemName: "clock")
                                            .font(.system(size: 11 * scale, weight: .semibold))
                                        Text(age(chat.waitingSince))
                                            .font(.system(size: 13 * scale, weight: .bold).monospacedDigit())
                                    }
                                    .foregroundStyle(isCurrent ? Color.white : chat.kind.color)
                                    .help("Waiting on you for \(age(chat.waitingSince)). Its saved context has likely gone cold, so the next reply re-reads the whole chat.")
                                } else {
                                    Text(age(chat.activeAt))
                                        .font(.system(size: 13 * scale).monospacedDigit())
                                }
                            }
                        }
                        .frame(height: 19 * scale)   // one title line tall, so the time lines up with the title
                        if hasIcons && !iconsBesideTime { icons }
                        // The chat's pull request, as plain text in an outline: the board's colors stay for status, and it
                        // borrows nothing from Claude's own icon. Merged or closed ones are dimmer.
                        if let pr = chat.pullRequest {
                            Text(pr.isOpen ? "PR #\(pr.number)" : "PR #\(pr.number) \(pr.state.lowercased())")
                                .font(.system(size: 10.5 * scale, weight: .semibold).monospacedDigit())
                                .padding(.horizontal, 4 * scale)
                                .padding(.vertical, 1)
                                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(lineWidth: 1))
                                .opacity(pr.isOpen ? 1 : 0.55)
                                .fixedSize()
                                .help("Pull request #\(pr.number) is \(pr.state.lowercased())" + (pr.url.isEmpty ? "" : ": \(pr.url)"))
                        }
                    }
                    .foregroundStyle(isCurrent ? Color.white.opacity(0.85) : .secondary)
                }
                if !buttons.isEmpty {
                    HStack(spacing: 6 * scale) {
                        ForEach(Array(buttons.enumerated()), id: \.offset) { index, button in
                            AnswerButtonView(button: button, color: chat.kind.color, scale: scale, isCurrent: isCurrent)
                                .background(reportHit("answer:\(index):\(chat.id)"))
                        }
                    }
                    .padding(.top, 4 * scale)
                    // Pointing at a button never opens the last reply (Mo, 2026-12-11: reaching for a button opened it
                    // and the click landed on the chat instead).
                    .onHover { overButtons = $0 }
                }
            }
        }
        .foregroundStyle(isCurrent ? Color.white : Color.primary)
        .padding(.vertical, 6 * scale)
        .padding(.horizontal, 7)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isCurrent ? chat.kind.color : (isHovered || isSelected ? Color.primary.opacity(0.08) : Color.clear))
        )
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(washes ? 0.28 : 0)))
        .task(id: movedAt) {
            guard let movedAt else { washes = false; return }
            let left = 5000 - (Date().timeIntervalSince1970 * 1000 - movedAt)
            guard left > 0 else { washes = false; return }
            washes = true
            try? await Task.sleep(nanoseconds: UInt64(max(0, left - 1500) * 1_000_000))
            withAnimation(.easeOut(duration: 1.5)) { washes = false }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.accentColor, lineWidth: isSelected ? 2 : 0)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0; if !$0 { dismissed = false } }
        .onChange(of: presses) { if isHovered || overLine { dismissed = true } }
        // A short rest before the last reply opens, so sweeping the pointer across the board doesn't flash cards.
        .task(id: wantsLeftOff) {
            guard wantsLeftOff else { showsLeftOff = false; return }
            try? await Task.sleep(nanoseconds: 450_000_000)
            if !Task.isCancelled { showsLeftOff = wantsLeftOff && hasMovedSinceClick() }
        }
        // The last reply floats over the rows below as a card (BoardView draws it), so nothing on the board moves
        // (Mo, 2026-12-11: the in-row version pushed everything down).
        .anchorPreference(key: HoverCards.self, value: .bounds) { bounds in
            (showsLeftOff || previewHover) && hasLeftOff && !isBusy && !dismissed
                ? [HoverCard(id: chat.id, text: leftOff, color: chat.kind.color, scale: scale, bounds: bounds,
                             bar: isCurrent ? Color.white.opacity(0.9) : chat.kind.color.opacity(isUnread ? 1 : 0.4),
                             barWidth: 3 * max(scale, 0.67), tint: isCurrent ? chat.kind.color : nil)] : []
        }
        .help(isBusy || dismissed ? "" : chat.line)
    }

    // The small marks under the time: starred, pinned, from the phone, by voice, and which kind of chat it is.
    private var hasIcons: Bool { chat.isPhone || isPinned || chat.isVoice || chat.isStarred || mark != nil }
    // A row with no second line keeps its marks beside the time, so it stays one line tall.
    private var iconsBesideTime: Bool { chat.line.isEmpty && chat.pullRequest == nil && shortcut == nil }

    private var icons: some View {
        HStack(spacing: 4 * scale) {
            if chat.isStarred {
                Image(systemName: "star.fill")
                    .font(.system(size: 10.5 * scale))
                    .help("Starred in Claude")
            }
            if isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 11 * scale))
                    .rotationEffect(.degrees(45))
                    .help("Pinned")
            }
            if chat.isPhone {
                Image(systemName: "iphone")
                    .font(.system(size: 12 * scale))
                    .help("Started from your phone")
            }
            if chat.isVoice {
                Image(systemName: "mic")
                    .font(.system(size: 11 * scale))
                    .help("A voice chat")
            }
            if let mark {
                Image(systemName: mark.symbol)
                    .font(.system(size: (mark == .chat ? 11 : 9.5) * scale, weight: .medium))
                    .help(mark == .chat ? "A Claude chat" : "A Claude Code chat")
            }
        }
    }

    // Low priority chats never open it (Mo, 2026-12-11): only normal and high.
    private var hasLeftOff: Bool { !leftOff.isEmpty && editText == nil && scale >= 1 }
    private var wantsLeftOff: Bool { hasLeftOff && overLine && !overButtons && !isBusy && !dismissed }
}

// The hovered row's last reply, passed up to BoardView, which draws it above every row. `bar` and `barWidth` are the
// row's own side bar, so the card can carry it on; `tint` is the row's fill when it is the chat in front.
struct HoverCard: Equatable {
    let id: String
    let text: String
    let color: Color
    let scale: Double
    let bounds: Anchor<CGRect>
    let bar: Color
    let barWidth: Double
    let tint: Color?
    static func == (a: HoverCard, b: HoverCard) -> Bool { a.id == b.id && a.text == b.text && a.scale == b.scale }
}

struct HoverCards: PreferenceKey {
    static let defaultValue: [HoverCard] = []
    static func reduce(value: inout [HoverCard], nextValue: () -> [HoverCard]) { value += nextValue() }
}

// The card itself: the row's own continuation, the same width and flush against it, its side bar running straight
// down into the card (Mo, 2026-12-11: "it should look connected"). See-through, so the rows behind show faintly
// without being readable. It takes no pointer events, so it never steals the hover or a click.
struct HoverCardLayer: View {
    let cards: [HoverCard]
    // How solid the card is: enough to read its text over the rows, not so much the rows vanish.
    static let glass = 0.92

    var body: some View {
        GeometryReader { geometry in
            if let card = cards.last {
                let row = geometry[card.bounds]
                // Opens below the row, or above it when the row sits near the bottom of the list.
                let below = row.maxY + 150 <= geometry.size.height || row.minY < geometry.size.height / 2
                content(card, below: below)
                    .frame(width: row.width, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .alignmentGuide(.leading) { _ in -row.minX }
                    .alignmentGuide(.top) { d in below ? -row.maxY : -(row.minY - d.height) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .transition(.opacity)
                    .id(card.id)
            }
        }
        .animation(.easeOut(duration: 0.12), value: cards.last?.id)
        .allowsHitTesting(false)
    }

    private func content(_ card: HoverCard, below: Bool) -> some View {
        // The row's insets (ChatRow: 7 pt sides, its bar, then 7 x scale), so the text lines up under the row's text.
        let rowPad = 6 * card.scale
        let shape = UnevenRoundedRectangle(topLeadingRadius: below ? 0 : 6, bottomLeadingRadius: below ? 6 : 0,
                                           bottomTrailingRadius: below ? 6 : 0, topTrailingRadius: below ? 0 : 6)
        return VStack(alignment: .leading, spacing: 3) {
            Text("LAST REPLY")
                .font(.system(size: 9.5 * min(card.scale, 1.15), weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(card.tint == nil ? card.color : Color.white)
            Text(card.text)
                .font(.system(size: 12.5 * min(card.scale, 1.15)))
                .foregroundStyle(card.tint == nil ? Color.primary.opacity(0.9) : Color.white)
                .lineLimit(6)
                .truncationMode(.tail)
        }
        .padding(.top, 4)
        .padding(.bottom, 9)
        .padding(.leading, 7 + card.barWidth + 7 * card.scale)
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The row's bar, carried on: it reaches back across the row's padding so the two read as one line.
        .overlay(alignment: .topLeading) {
            GeometryReader { g in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(card.bar)
                    .frame(width: card.barWidth, height: g.size.height - 9 + rowPad + 2)
                    .offset(x: 7, y: below ? -rowPad - 2 : 9)
            }
        }
        // See-through on purpose (Mo, 2026-12-11: "not see-through even a little"): the rows behind show faintly,
        // too faint to read. A system blur can't be used: NSVisualEffectView over SwiftUI content draws solid gray here
        // (checked in a live demo window, 2026-12-11).
        .background(card.tint.map { $0.opacity(0.6) } ?? Color.primary.opacity(0.05), in: shape)
        .background(Color(nsColor: .windowBackgroundColor).opacity(HoverCardLayer.glass), in: shape)
        .background(
            // A shadow on the far side only, so no dark seam where the card meets the row.
            shape.fill(Color.black.opacity(0.4)).blur(radius: 10).offset(y: below ? 8 : -8)
                .padding(.horizontal, 6).padding(below ? .top : .bottom, 14)
        )
    }
}

// One of a question's buttons on the board. It takes no clicks itself: its frame goes to BoardModel.click(at:),
// which presses the same button in Claude's window.
struct AnswerButtonView: View {
    let button: AnswerButton
    let color: Color
    let scale: Double
    let isCurrent: Bool
    @State private var isHovered = false

    var body: some View {
        Text(button.label)
            .font(.system(size: 13 * scale, weight: .semibold))
            .lineLimit(1)
            .truncationMode(.tail)
            .foregroundStyle(isCurrent ? color : Color.white)
            .padding(.vertical, 4 * scale)
            .padding(.horizontal, 10 * scale)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isCurrent ? Color.white : color.opacity(isHovered ? 1 : 0.85))
            )
            .onHover { isHovered = $0 }
            .help(button.reply.map { "Sends \"\($0)\" to the chat" }
                ?? (button.action == nil ? "Answers \"\(button.label)\" in the chat" : "Presses \(button.label) in the chat"))
    }
}

// Right-click > Priority: High draws the item 30% bigger, Low at 85%, one line for the title and one for the summary. The current one is ticked.
struct PriorityMenu: View {
    @ObservedObject var board: BoardModel
    let node: Node

    var body: some View {
        Menu("Priority") {
            ForEach(Priority.allCases, id: \.self) { level in
                Button {
                    board.setPriority(node, to: level)
                } label: {
                    if board.priority(of: node) == level { Label(level.label, systemImage: "checkmark") } else { Text(level.label) }
                }
            }
        }
    }
}

// Lays its items left to right and wraps to a new line when the row is full, so the color key fits any width.
struct Flow: Layout {
    var spacing: CGFloat = 10
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                y += line + lineSpacing
                x = 0
                line = 0
            }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += line + lineSpacing
                x = bounds.minX
                line = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

struct RowFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

// Where the search button and search box sit in the window, for the end-to-end tests to click.
struct ControlFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

private func reportFrame(_ name: String) -> some View {
    GeometryReader { geometry in
        Color.clear.preference(key: ControlFrames.self, value: [name: geometry.frame(in: .global)])
    }
}

// Undo and redo for moves, groups, pins, priorities and group names. Gray when there is nothing to step to.
// Clicks arrive through the panel like every other click on the board (BoardModel.click).
struct UndoButtons: View {
    let history: LayoutHistory

    var body: some View {
        HStack(spacing: 2) {
            button("undo", "Undo", "arrow.uturn.backward", history.undoName)
            button("redo", "Redo", "arrow.uturn.forward", history.redoName)
        }
        .fixedSize()
    }

    private func button(_ hit: String, _ label: String, _ symbol: String, _ step: String?) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(step == nil ? Color.secondary.opacity(0.4) : Color.primary)
            .frame(width: 26, height: 21)
            .contentShape(Rectangle())
            .background(reportHit(hit))
            .help(step.map { "\(label): \($0)" } ?? "Nothing to \(hit)")
            .accessibilityLabel(label)
    }
}

struct WindowFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

// Watches the notice on its own, so the X and the 5-second auto-clear redraw just this bar.
// It floats over the bottom of the board, so showing or clearing it never moves the list.
struct NoticeBar: View {
    @ObservedObject var notice: Notice

    var body: some View {
        if let text = notice.text {
            HStack(alignment: .top, spacing: 6) {
                Text(text)
                    .font(.system(size: 14))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    notice.text = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Dismiss")
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(.regularMaterial))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12)))
            .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
            .padding(10)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

// The search box. Typing filters the list, up and down pick a chat, Return opens it, Escape closes the search.
// A chat's title, edited in place on its row. Return saves, Esc cancels.
struct TitleField: View {
    @Binding var text: String
    let size: Double
    let onCommit: () -> Void
    let onCancel: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $text, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: size))
            .lineLimit(1...3)
            .focused($focused)
            .onSubmit(onCommit)
            .onKeyPress(.return) { onCommit(); return .handled }
            .onKeyPress(.escape) { onCancel(); return .handled }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.accentColor, lineWidth: 1.5))
            // The panel can already have the keyboard when the field is drawn, and a focus asked for that early is
            // sometimes dropped: the field then looked ready but took no typing. Ask until it has the cursor.
            .task {
                for _ in 0..<20 {
                    if NSApp.windows.contains(where: { $0.isKeyWindow && $0.firstResponder is NSText }) { return }
                    focused = false
                    await Task.yield()
                    focused = true
                    try? await Task.sleep(for: .milliseconds(50))
                    if Task.isCancelled { return }
                }
            }
            // The panel only takes the keyboard a moment after the field appears, so ask again once it has.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in focused = true }
    }
}

struct SearchField: View {
    @ObservedObject var board: BoardModel
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search chats", text: $board.query)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .focused($focused)
                .onSubmit { board.openSelected() }
                .onKeyPress(.downArrow) { board.moveSelection(by: 1); return .handled }
                .onKeyPress(.upArrow) { board.moveSelection(by: -1); return .handled }
                .onKeyPress(.escape) { board.endSearch(); return .handled }
            Button {
                board.endSearch()
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Close search (Esc)")
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 7)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.07)))
        .background(reportFrame("searchField"))
        .onAppear { focused = true }
        // The panel only takes the keyboard a moment after the field appears, so ask again once it has.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in focused = true }
    }
}

struct BoardView: View {
    @ObservedObject var board: BoardModel
    // Reports a draggable thing's frame and container, and fades it while it's being dragged. The drag itself is
    // run by BoardModel from the panel's mouse events.
    private func draggable<V: View>(_ view: V, _ node: Node, in container: Container) -> some View {
        view
            .background(GeometryReader { geometry in
                Color.clear.preference(key: DragSlots.self,
                                       value: [node: DropSlot(node: node, container: container, frame: geometry.frame(in: .global))])
            })
            .opacity(board.drag?.node == node ? 0.35 : 1)
    }

    // `card` is the project card the row sits in: a low priority card hides its chats' buttons too.
    // `shrink` draws a side chat inside a family a little smaller than its parent.
    private func row(_ chat: Chat, title: String? = nil, card: String? = nil, indent: Bool = true,
                     shrink: Double = 1) -> some View {
        let isLow = board.priority(of: .chat(chat.id)) == .low || card.map { board.priority(of: .group($0)) == .low } == true
        return ChatRow(chat: chat, isCurrent: chat.id == board.currentId, isUnread: board.isUnread(chat),
                displayTitle: board.pendingName(chat) ?? title,
                scale: board.priority(of: .chat(chat.id)).scale * shrink,
                editText: board.editingId == chat.id ? $board.editText : nil,
                onCommit: { board.commitRename() }, onCancel: { board.cancelRename() },
                buttons: isLow || board.editingId == chat.id ? [] : chat.buttons,
                shortcut: board.shortcutNumbers[chat.id],
                isPinned: chat.depth == 0 && board.isPinned(chat),
                waitedTooLong: board.waitedTooLong(chat), leftOff: board.leftOff(chat),
                previewHover: board.hoverPreview.map { chat.title.localizedCaseInsensitiveContains($0) } ?? false,
                isBusy: board.drag != nil || board.isMenuOpen, presses: board.presses,
                hasMovedSinceClick: { [weak board] in board?.hasMovedSinceClick ?? true },
                movedAt: board.movedHere[chat.id], mark: board.showing == .both ? chat.source : nil)
            .padding(.leading, indent && chat.depth > 0 ? 18 : 0)
            .background(GeometryReader { geometry in
                Color.clear.preference(key: WindowFrames.self, value: [chat.id: geometry.frame(in: .global)])
            })
            .id(chat.id)
            .contextMenu {
                Button("Open") { board.open(chat) }
                if chat.depth == 0 {
                    if board.isPinned(chat) {
                        Button("Unpin") { board.unpin(chat) }
                        if !board.groupPartners(chat.id).isEmpty {
                            Menu("New group with") {
                                ForEach(board.groupPartners(chat.id)) { other in
                                    Button(untaggedTitle(other)) { board.makeGroup(chat.id, with: other.id) }
                                }
                            }
                        }
                    } else {
                        Button("Pin to top") { board.pin(chat) }
                        MoveToMenu(board: board, node: .chat(chat.id))
                    }
                }
                PriorityMenu(board: board, node: .chat(chat.id))
                Button("Rename chat") { board.startRename(chat) }
                if chat.depth > 0 { Button("Detach to top level") { board.detach(chat) } }
                Divider()
                Button("Archive") { board.archive(chat) }
            }
    }

    @ViewBuilder
    private func entryView(_ entry: Tree.Entry, in container: Container) -> some View {
        switch entry {
        case .chat(let chat, let children):
            let inSection = container != .top && container != .pinned
            if children.isEmpty {
                draggable(row(chat, title: inSection ? untaggedTitle(chat) : nil), .chat(chat.id), in: container)
            } else {
                draggable(familyCard(board.family(chat, children: children), short: inSection), .chat(chat.id), in: container)
                    .padding(.vertical, 2)
            }
        case .group(let card):
            let expanded = board.isExpanded(card.id)
            draggable(
                GroupCardView(card: card, isUnread: board.isUnread(card), holdsCurrent: !expanded && board.holdsCurrent(card),
                              summary: GroupSummary.parts(card.chats) { board.isUnread($0) },
                              scale: board.priority(of: .group(card.id)).scale, expanded: expanded,
                              isPinned: board.isPinned(group: card.id),
                              edit: groupEdit(card.id)) {
                    cardRows(card)
                }
                    .background(reportHit("group:" + card.id))
                    .contextMenu {
                        Button("Open project") { board.openProject(card.id) }
                        Button(expanded ? "Fold here" : "Expand here") { board.toggleExpanded(card.id) }
                        Button("Rename group") { board.renameGroup(card.id) }
                        Button("Ungroup") { board.ungroup(card.id) }
                        if !board.cardPartners(card.id).isEmpty {
                            Menu("Combine with") {
                                ForEach(board.cardPartners(card.id), id: \.id) { other in
                                    Button(other.name) { board.combineCards(card.id, with: other.id) }
                                }
                            }
                        }
                        if board.isPinned(group: card.id) {
                            Button("Unpin") { board.unpin(group: card.id) }
                        } else {
                            Button("Pin to top") { board.pin(group: card.id) }
                            MoveToMenu(board: board, node: .group(card.id))
                        }
                        PriorityMenu(board: board, node: .group(card.id))
                    }
                    .padding(.vertical, 2),
                .group(card.id), in: container)
        }
    }

    private func groupEdit(_ id: String) -> GroupEdit {
        GroupEdit(id: id, text: board.isEditing(group: id) ? $board.editText : nil,
                  onCommit: { board.commitRename() }, onCancel: { board.cancelRename() })
    }

    private static func node(_ entry: Tree.Entry) -> Node {
        switch entry {
        case .chat(let chat, _): .chat(chat.id)
        case .group(let card): .group(card.id)
        }
    }

    // The whole board: sections with their cards and loose chats, and loose chats outside every section.
    @ViewBuilder
    private var home: some View {
        ForEach(board.tree, id: \.key) { top in
            switch top {
            case .section(let block):
                // A faint panel marks where a section ends, so a loose chat after it never reads as part of it.
                VStack(spacing: 2) {
                    SectionHeader(block: block, unreadKind: board.unreadKind(block)).background(reportHit("section:" + block.id))
                    if !block.collapsed {
                        ForEach(block.entries, id: \.key) { entry in
                            entryView(entry, in: .section(block.id))
                        }
                    }
                }
                .padding(.horizontal, 3)
                .padding(.bottom, block.collapsed ? 6 : 4)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035)))
                .padding(.vertical, 3)
                .modifier(Dragged(view: self, node: .section(block.id)))
            case .entry(let entry):
                entryView(entry, in: .top)
            case .pinned(let entries):
                // The pinned chats and cards share one gold-edged panel under a "Pinned" label, so the band stands out
                // from the rest of the board (Mo, 2026-12-13, border plus label; gold since 2026-12-14, see Color.pinnedGold).
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Image(systemName: "pin.fill").font(.system(size: 10))
                        Text("Pinned · \(entries.count)").font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(Color.pinnedGoldText)
                    .padding(.horizontal, 6).padding(.top, 2).padding(.bottom, 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .bottom) { Rectangle().fill(Color.pinnedGold.opacity(0.45)).frame(height: 0.5).padding(.horizontal, 4) }
                    ForEach(entries, id: \.key) { entry in
                        entryView(entry, in: .pinned)
                    }
                }
                .padding(3)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.03)))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.pinnedGold, lineWidth: 1.5))
                .padding(.bottom, 8)
            }
        }
        if board.showing == .chat, board.chats.isEmpty {
            Text(board.claudeChatsUnreadable ? "Claude's chat list can't be read right now."
                 : board.claudeChatsChecked ? "No Claude chats yet." : "Reading Claude's chat list...")
                .font(.system(size: 14)).foregroundStyle(.secondary).padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        if board.showing == .both, board.quietCount > 0 { quietChats }
        // Closed today lists Claude Code chats, so the Chat view leaves it out.
        if board.showing != .chat, !board.closed.isEmpty { closedToday }
    }

    // The merged view leaves out regular chats with nothing new (ClaudeChats.showsInMerged). This line says how many,
    // and a click lists them all in the Chat view.
    @ViewBuilder
    private var quietChats: some View {
        HStack(spacing: 5) {
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 12)
            Text(board.quietCount == 1 ? "1 quiet Claude chat hidden" : "\(board.quietCount) quiet Claude chats hidden")
                .font(.system(size: 13, weight: .semibold)).textCase(.uppercase)
            Spacer(minLength: 4)
            Image(systemName: ChatSource.chat.symbol).font(.system(size: 12))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .background(reportHit("quiet:show"))
        .help("Claude chats with nothing new. Click to see them all in the Chat view.")
        .padding(.top, 10)
    }

    // Chats archived in the last 24 hours, folded and dimmed at the bottom, so one closed too early is a click away.
    @ViewBuilder
    private var closedToday: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Image(systemName: board.closedOpen ? "chevron.down" : "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 12)
                Text("Closed today").font(.system(size: 13, weight: .semibold)).textCase(.uppercase)
                Spacer(minLength: 4)
                Text("\(board.closed.count)").font(.system(size: 12).monospacedDigit())
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .background(reportHit("closed:toggle"))
            if board.closedOpen {
                ForEach(board.closed) { closedChat in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(closedChat.title).font(.system(size: 14)).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 4)
                        Text(age(closedChat.archivedAt)).font(.system(size: 12).monospacedDigit())
                    }
                    .foregroundStyle(Color.primary.opacity(0.5))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                    .background(reportHit("reopen:" + closedChat.id))
                    .help("Open in Claude")
                }
            }
        }
        .padding(.top, 10)
    }

    // A section moves as a whole at the top level.
    private struct Dragged: ViewModifier {
        let view: BoardView
        let node: Node
        func body(content: Content) -> some View { view.draggable(content, node, in: .top) }
    }

    // One project: its chats in the order the person put them, never sorted by status (Mo, 2026-11-14).
    @ViewBuilder
    private func page(_ card: Tree.Card) -> some View {
        cardRows(card)
    }

    // A parent chat and its side chats (FamilyCardView): the parent's row leads, its side chats fold under it.
    @ViewBuilder
    private func familyCard(_ family: Family.Block, short: Bool, card: String? = nil) -> some View {
        let title = { (chat: Chat) in short ? taskTitle(chat) : chat.title }
        FamilyCardView(block: family, isUnread: family.children.contains { board.isUnread($0) },
                       holdsCurrent: family.folded && family.children.contains { $0.id == board.currentId }) {
            row(family.parent, title: title(family.parent), card: card)
        } kids: {
            ForEach(family.children) { chat in row(chat, title: title(chat), card: card, indent: false, shrink: 0.88) }
        }
        .background(reportHit("family:" + family.parent.id))
    }

    // A project's chats, on its page or inside its card when expanded on the board.
    @ViewBuilder
    private func cardRows(_ card: Tree.Card) -> some View {
        VStack(spacing: 2) {
            ForEach(card.items, id: \.key) { item in
                switch item {
                case .chat(let chat, let children):
                    // A parent card's name may not be the chat's project, and then the title keeps it.
                    let project = TitleParse.parse(chat.title).project.map(TitleParse.key)
                    let short = !card.items.contains { !$0.cards.isEmpty } || project == TitleParse.key(card.name)
                    if children.isEmpty {
                        draggable(row(chat, title: short ? taskTitle(chat) : untaggedTitle(chat), card: card.id), .chat(chat.id),
                                  in: .group(card.id))
                    } else {
                        draggable(familyCard(board.family(chat, children: children), short: short, card: card.id), .chat(chat.id),
                                  in: .group(card.id))
                    }
                case .group:
                    // Type-erased because a card's view holds another card's view.
                    AnyView(entryView(item, in: .group(card.id))).padding(.horizontal, 4)
                }
            }
        }
        .padding(.top, 4)
    }

    // While searching, every matching chat in one flat list, as before groups existed.
    @ViewBuilder
    private var results: some View {
        let shown = board.shown
        if shown.isEmpty {
            Text("No chats match.").font(.system(size: 14)).foregroundStyle(.secondary).padding(8)
        }
        ForEach(Array(shown.enumerated()), id: \.element.id) { index, chat in
            ChatRow(chat: chat, isCurrent: chat.id == board.currentId, isUnread: board.isUnread(chat),
                    isSelected: index == board.selected, scale: board.priority(of: .chat(chat.id)).scale,
                    shortcut: board.shortcutNumbers[chat.id], waitedTooLong: board.waitedTooLong(chat),
                    leftOff: board.leftOff(chat), mark: board.showing == .both ? chat.source : nil)
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: WindowFrames.self, value: [chat.id: geometry.frame(in: .global)])
                })
                .id(chat.id)
        }
    }

    private var boardHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Counts sit beside the title when there's room, under it when the window is narrow.
            // The selector keeps one spot whatever is listed, so switching never moves it from under the pointer.
            // At the narrowest width the three buttons get slimmer, so the title is never broken onto two lines.
            ViewThatFits(in: .horizontal) {
                titleRow(spacing: 8, button: 30)
                titleRow(spacing: 8, button: 30, usage: .bar)
                titleRow(spacing: 4, button: 24, usage: .bar)
                titleRow(spacing: 4, button: 24, usage: .number)
                titleRow(spacing: 4, button: 24, usage: nil)
            }
            HStack(alignment: .top, spacing: 6) {
                counts
                Spacer(minLength: 0)
                UndoButtons(history: board.history)
            }
            Flow(spacing: 12) {
                ForEach(legend, id: \.label) { item in
                    HStack(spacing: 3) {
                        Circle().fill(item.kind.color).frame(width: 10, height: 10)
                        Text(item.label).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
    }

    // What the colors mean for the chats listed. A regular chat has only two states.
    private var legend: [(kind: Kind, label: String)] {
        board.showing == .chat
            ? [(.yourMove, "New reply"), (.quiet, Kind.quiet.label)]
            : Kind.reported.map { ($0, $0.label) }
    }

    // Which chats the board lists: Claude's regular chats, Claude Code's, or both. The first two sit in the order
    // of Claude's own sidebar. Clicks arrive through the panel like every other click on the board (BoardModel.click).
    private func titleRow(spacing: CGFloat, button: CGFloat, usage detail: UsagePill.Detail? = .name) -> some View {
        HStack(alignment: .center, spacing: spacing) {
            Text("Chats").font(.system(size: 20, weight: .bold)).lineLimit(1).fixedSize()
            searchButton
            Spacer(minLength: 0)
            if let detail, let usage = board.usage { UsagePill(usage: usage, isOpen: board.usageOpen, detail: detail) }
            selector(button: button)
        }
    }

    private func selector(button: CGFloat) -> some View {
        HStack(spacing: 1) {
            ForEach(Showing.allCases, id: \.self) { which in
                Image(systemName: which.symbol)
                    .font(.system(size: which == .code ? 10.5 : 12, weight: .medium))
                    .foregroundStyle(board.showing == which ? Color.primary : Color.secondary)
                    .frame(width: button, height: 21)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(board.showing == which ? 0.18 : 0)))
                    .contentShape(Rectangle())
                    .background(reportHit("view:" + which.rawValue))
                    .background(reportFrame("view:" + which.rawValue))
                    .help(which.label)
                    .accessibilityLabel(which.label)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.07)))
        .fixedSize()
    }

    var body: some View {
        let card = board.isSearching ? nil : board.openCard
        VStack(alignment: .leading, spacing: 6) {
            // Pinned: everything above the scrolling list stays put while it scrolls.
            if let card {
                ProjectHeader(card: card, sectionName: board.openSectionName, parent: board.openParent, total: board.chats.count,
                              questionElsewhere: board.questionElsewhere, edit: groupEdit(card.id), history: board.history,
                              usage: board.usage, usageOpen: board.usageOpen)
                    .contextMenu { Button("Rename group") { board.renameGroup(card.id) } }
            } else {
                boardHeader
            }
            if board.isSearching { SearchField(board: board) }
            // A plain stack rather than a List: a List drops the first click in a window that isn't focused,
            // and the panel is never focused (Claude stays in front). Click and drag are handled here instead.
            ScrollViewReader { scroller in
            ScrollView {
                VStack(spacing: 2) {
                    Color.clear.frame(height: 0).id("top")
                    if board.isSearching { results } else if let card { page(card) } else { home }
                }
                .padding(.vertical, 2)
            }
            .coordinateSpace(name: "list")
            // The hovered row's last reply floats over the list here, above every row and card.
            .overlayPreferenceValue(HoverCards.self) { HoverCardLayer(cards: $0) }
            .onPreferenceChange(HoverCards.self) { board.hoverCardId = $0.last?.id }
            // A chat that just moved: bring its new spot into view.
            .onChange(of: board.scrollTarget) { _, target in
                guard let target else { return }
                withAnimation(.easeInOut(duration: 0.35)) { scroller.scrollTo(target, anchor: .center) }
                board.scrollTarget = nil
            }
            .onChange(of: board.selected) { _, index in
                let shown = board.shown
                if shown.indices.contains(index) { scroller.scrollTo(shown[index].id) }
            }
            // Opening a project, or going back, starts at the top of the list.
            .onChange(of: board.openGroupId) { _, _ in scroller.scrollTo("top", anchor: .top) }
            }
            .onPreferenceChange(DragSlots.self) { board.slots = $0 }
            .onPreferenceChange(WindowFrames.self) { board.rowsInWindow = $0 }
            // Every usage limit, floating over the top of the list so opening it moves nothing.
            .overlay(alignment: .top) { if board.usageOpen, let usage = board.usage { UsagePanel(usage: usage) } }
        }
        .onPreferenceChange(ControlFrames.self) { board.controlsInWindow = $0 }
        // Read here, above both the pinned header and the list, so the banner and breadcrumb report too.
        .onPreferenceChange(HitFrames.self) { board.hitsInWindow = $0 }
        .padding(10)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 240, alignment: .topLeading)
        // While dragging: where it will land, and the dragged thing under the pointer.
        .overlay(alignment: .topLeading) { DragOverlay(board: board) }
        // Notices float over the bottom of the board instead of pushing the list down.
        .overlay(alignment: .bottom) { NoticeBar(notice: board.notice).animation(.easeOut(duration: 0.2), value: board.notice.text) }
        // The whole board is framed while a project is open, so it never passes for the full list.
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.accentColor, lineWidth: 2)
                .opacity(card == nil ? 0 : 1)
                .allowsHitTesting(false)
        )
    }

    private var searchButton: some View {
        Button {
            board.startSearch()
        } label: {
            Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help("Search chats (Cmd+F)")
        .background(reportFrame("searchButton"))
    }

    private var counts: some View {
        // Wraps as far as it needs on a narrow board, beside the undo buttons, so the last count is never cut off.
        Text(ClaudeChats.countsLine(board.chats, showing: board.showing))
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: App

// The panel never becomes the active window, so without this the first click on it only focuses it.
final class FirstClickHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// Gives the keyboard back to Claude. Activating Claude alone isn't enough: once the board has held the keyboard,
// Claude can still be the front app while its window no longer has focus, and activating an app that is already in
// front does nothing. So the board lets go of the keyboard first, then Claude's window is raised through Accessibility.
@MainActor
func returnFocusToClaude(from panel: NSPanel?) {
    if let panel = panel as? ClickThroughPanel { panel.allowsKey = false }
    if let panel, panel.isKeyWindow { panel.resignKey() }
    if NSApp.isActive { NSApp.deactivate() }
    guard let claude = NSRunningApplication.runningApplications(withBundleIdentifier: AppDelegate.claude).first else { return }
    claude.activate()
    guard AXIsProcessTrusted() else { return }
    let app = AXUIElementCreateApplication(claude.processIdentifier)
    AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    var window: CFTypeRef?
    for attribute in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
        if AXUIElementCopyAttributeValue(app, attribute as CFString, &window) == .success, let window {
            AXUIElementPerformAction(window as! AXUIElement, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window as! AXUIElement, kAXMainAttribute as CFString, kCFBooleanTrue)
            return
        }
    }
}

// The board only takes the keyboard while you search: clicks and drags work without it, and typing stays in Claude.
final class ClickThroughPanel: NSPanel {
    var allowsKey = false
    override var canBecomeKey: Bool { allowsKey }

    // A window that isn't focused loses SwiftUI's first click, but every click still passes through here.
    // A press and release within a few points is a click; anything longer is a drag, left to the list.
    // onClick says whether the click opened a chat.
    var onClick: ((CGPoint) -> Bool)?
    // True while the search box is open, so a click in it keeps the keyboard here.
    var keepsKeyboard: () -> Bool = { false }
    private var pressedAt: CGPoint?

    // The board's drag handling: press, move and release, in the window's top-left space. A release returns true
    // when it ended a drag, so that it isn't also taken for a click.
    var onPress: ((CGPoint) -> Void)?
    // Any button going down on the board, before anything else hears of it.
    var onAnyPress: (() -> Void)?
    var onDrag: ((CGPoint) -> Void)?
    var onRelease: ((CGPoint) -> Bool)?

    private func topLeft(_ event: NSEvent) -> CGPoint {
        CGPoint(x: event.locationInWindow.x, y: frame.height - event.locationInWindow.y)
    }

    override func sendEvent(_ event: NSEvent) {
        if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) { onAnyPress?() }
        if event.type == .leftMouseDown { pressedAt = event.locationInWindow; onPress?(topLeft(event)) }
        if event.type == .leftMouseDragged { onDrag?(topLeft(event)) }
        if event.type == .leftMouseUp, onRelease?(topLeft(event)) == true {
            pressedAt = nil
            super.sendEvent(event)
            // A drop that made a group opens its name for typing, and that needs the keyboard here.
            if keepsKeyboard() { return }
            returnFocusToClaude(from: self)
            return
        }
        if event.type == .leftMouseUp, let start = pressedAt {
            let end = event.locationInWindow
            var openedChat = false
            if hypot(end.x - start.x, end.y - start.y) < 4 {
                // AppKit counts from the window's bottom; SwiftUI's window space counts from the top.
                openedChat = onClick?(CGPoint(x: end.x, y: frame.height - end.y)) ?? false
            }
            pressedAt = nil
            super.sendEvent(event)
            if !openedChat && keepsKeyboard() { return }
            // Whatever the click or drag did, the keyboard belongs to Claude afterwards.
            returnFocusToClaude(from: self)
            return
        }
        super.sendEvent(event)
    }

}

// Keeps the board pinned to the screen's left edge at full height and Claude's window filling the rest,
// so the two always add up to the screen's width. Resizing either one resizes the other.
// Moving Claude's window needs the Accessibility permission; without it only the board docks.
@MainActor
final class ClaudeDock: NSObject, NSWindowDelegate {
    private let panel: NSPanel
    private var observer: AXObserver?
    private var watchedWindow: AXUIElement?
    private var watchedPid: pid_t = 0
    // True only while the board is setting its own frame, so that change isn't taken for a drag.
    private var settingPanel = false
    // When the board last moved Claude's window. For a moment after that, news of Claude moving is our own move
    // coming back, and Claude may not have finished it, so it isn't acted on until that moment has passed.
    private var lastFit = Date.distantPast
    private static let echoTime = 0.3
    private var lookAgain: DispatchWorkItem?
    // Claude is squared up beside the board once it has stopped moving, not while it is being dragged.
    private var squareUp: DispatchWorkItem?
    private static let settleTime = 0.25
    private let geometry = DockGeometry(minPanelWidth: 200)

    init(panel: NSPanel) {
        self.panel = panel
        super.init()
        panel.delegate = self
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        if !AXIsProcessTrusted() {
            let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        }
    }

    // CHAT_BOARD_SCREEN=<name>: the screen to live on, by the name System Settings shows for it. The end-to-end
    // tests use it to run on a screen nobody is watching. Unset, or no such screen: the screen the board is on.
    static var namedScreen: NSScreen? {
        guard let name = ProcessInfo.processInfo.environment["CHAT_BOARD_SCREEN"], !name.isEmpty else { return nil }
        return NSScreen.screens.first { $0.localizedName == name }
    }

    private var area: NSRect { (Self.namedScreen ?? panel.screen ?? NSScreen.main)?.visibleFrame ?? .zero }

    // Pins the board to the left edge and fits Claude beside it.
    func dock() {
        setPanel(width: geometry.clampPanelWidth(panel.frame.width, area: area))
        attach()
        fitClaude()
    }

    private func setPanel(width: CGFloat) {
        let frame = geometry.panelFrame(width: width, area: area)
        if panel.frame != frame {
            settingPanel = true
            panel.setFrame(frame, display: true)
            settingPanel = false
        }
    }

    // The board only grows or shrinks from its right edge, and always stays full height.
    func windowWillResize(_ sender: NSWindow, to size: NSSize) -> NSSize {
        geometry.panelSizeForResize(to: size, area: area)
    }

    // Every step of a drag on the board's edge moves Claude too, the last step included.
    func windowDidResize(_ notification: Notification) {
        guard !settingPanel else { return }
        setPanel(width: panel.frame.width)
        fitClaude()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        fitClaude()
    }

    // MARK: Claude's window, through the Accessibility API

    private var claudeApp: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: AppDelegate.claude).first
    }

    private func claudeWindow() -> AXUIElement? {
        guard AXIsProcessTrusted(), let pid = claudeApp?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        for attribute in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
            if AXUIElementCopyAttributeValue(app, attribute as CFString, &value) == .success, let value {
                return (value as! AXUIElement)
            }
        }
        return nil
    }

    // The main screen's height, for turning Accessibility coordinates into AppKit ones.
    private var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    private func frame(of window: AXUIElement) -> NSRect? {
        var position: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &size) == .success else { return nil }
        var point = CGPoint.zero, extent = CGSize.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &point)
        AXValueGetValue(size as! AXValue, .cgSize, &extent)
        return DockGeometry.appKitFrame(axOrigin: point, size: extent, primaryHeight: primaryHeight)
    }

    private func isFullScreen(_ window: AXUIElement) -> Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &value) == .success && (value as? Bool) == true
    }

    func fitClaude() {
        guard panel.isVisible, let window = claudeWindow(), !isFullScreen(window) else { return }
        let target = geometry.claudeFrame(panelWidth: panel.frame.width, area: area)
        guard geometry.needsMove(frame(of: window), to: target) else { return }
        lastFit = Date()
        var point = DockGeometry.axOrigin(of: target, primaryHeight: primaryHeight)
        var size = CGSize(width: target.width, height: target.height)
        if let position = AXValueCreate(.cgPoint, &point) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position) }
        if let extent = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, extent) }
    }

    private func after(_ seconds: Double, replacing old: DispatchWorkItem?, _ work: @escaping @MainActor () -> Void) -> DispatchWorkItem {
        old?.cancel()
        let item = DispatchWorkItem { MainActor.assumeIsolated { work() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
        return item
    }

    // When you resize Claude, the board takes whatever width is left, then Claude is squared up beside it.
    fileprivate func claudeChanged() {
        attach()
        // While the board's own edge is being dragged the board leads, and Claude is moved at every step.
        guard panel.isVisible, !panel.inLiveResize else { return }
        let wait = Self.echoTime - Date().timeIntervalSince(lastFit)
        if wait > 0 {
            // Most likely our own move coming back. Look once it has landed, so a real change made in the
            // meantime is still picked up instead of being lost.
            lookAgain = after(wait + 0.02, replacing: lookAgain) { [weak self] in self?.claudeChanged() }
            return
        }
        guard let window = claudeWindow(), !isFullScreen(window), let now = frame(of: window) else { return }
        let width = geometry.panelWidth(afterClaudeMovedTo: now, area: area)
        if geometry.panelNeedsResize(current: panel.frame.width, wanted: width) { setPanel(width: width) }
        squareUp = after(Self.settleTime, replacing: squareUp) { [weak self] in self?.fitClaude() }
    }

    // What docking can see, written where it can be read back when docking misbehaves.
    func writeStatus() {
        let window = claudeWindow()
        let status: [String: Any] = [
            "at": Date().timeIntervalSince1970 * 1000,
            "accessibilityAllowed": AXIsProcessTrusted(),
            "claudeRunning": claudeApp != nil,
            "claudeWindowFound": window != nil,
            "claudeFrame": window.flatMap { frame(of: $0) }.map { "\(Int($0.minX)),\(Int($0.width))" } ?? "",
            "boardFrame": "\(Int(panel.frame.minX)),\(Int(panel.frame.width))",
            "watching": watchedWindow != nil,
            // Who has the keyboard, for when focus doesn't come back to Claude after a click on the board.
            "frontApp": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "",
            "boardAppActive": NSApp.isActive,
            "boardIsKey": panel.isKeyWindow,
            "boardAllowsKey": (panel as? ClickThroughPanel)?.allowsKey ?? false,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: status) {
            FileManager.default.createFile(atPath: shareDir + "/dock-status.json", contents: data)
        }
    }

    // Watches Claude's current window for moves and resizes, and the app for switching windows.
    func attach() {
        guard AXIsProcessTrusted(), let pid = claudeApp?.processIdentifier else { return }
        if pid != watchedPid {
            if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode) }
            observer = nil
            watchedWindow = nil
            var created: AXObserver?
            let callback: AXObserverCallback = { _, _, _, refcon in
                guard let refcon else { return }
                let dock = Unmanaged<ClaudeDock>.fromOpaque(refcon).takeUnretainedValue()
                MainActor.assumeIsolated { dock.claudeChanged() }
            }
            guard AXObserverCreate(pid, callback, &created) == .success, let created else { return }
            observer = created
            watchedPid = pid
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
            let app = AXUIElementCreateApplication(pid)
            let me = Unmanaged.passUnretained(self).toOpaque()
            AXObserverAddNotification(created, app, kAXMainWindowChangedNotification as CFString, me)
            AXObserverAddNotification(created, app, kAXFocusedWindowChangedNotification as CFString, me)
        }
        guard let observer, let window = claudeWindow() else { return }
        if let watchedWindow, CFEqual(watchedWindow, window) { return }
        let me = Unmanaged.passUnretained(self).toOpaque()
        if let watchedWindow {
            AXObserverRemoveNotification(observer, watchedWindow, kAXResizedNotification as CFString)
            AXObserverRemoveNotification(observer, watchedWindow, kAXMovedNotification as CFString)
        }
        AXObserverAddNotification(observer, window, kAXResizedNotification as CFString, me)
        AXObserverAddNotification(observer, window, kAXMovedNotification as CFString, me)
        watchedWindow = window
    }
}

// Cmd+D makes Claude's microphone toggle instead of hold-to-talk: while Claude or the board is in front,
// Chat Board brings Claude forward and clicks its microphone button (an accessibility press, the same as a
// mouse click), and holds back the original keystroke. No audio is touched. If the button isn't there,
// for example while Claude is replying and shows Stop instead, the keystroke passes through unchanged.
@MainActor
final class DictationToggle {
    private var tap: CFMachPort?
    private static let dKey: Int64 = 0x02
    private static let fKey: Int64 = 0x03
    // Cmd+F: set by the app. Taken only while Claude or the board is in front and the board is showing.
    var isBoardShowing: () -> Bool = { false }
    var onFind: () -> Void = {}
    // Cmd+1 to Cmd+9 (same conditions as Cmd+F): opens that chat on the board; false lets the key through.
    var onNumber: (Int) -> Bool = { _ in false }
    // Cmd held alone, or let go: the board shows or hides each chat's number.
    var onCommandHeld: (Bool) -> Void = { _ in }

    func wantsFind() -> Bool {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        return (front == AppDelegate.claude || front == Bundle.main.bundleIdentifier) && isBoardShowing()
    }

    // Clicks Claude's own Edit > Find, for searching inside the chat. False when the menu item isn't there.
    @discardableResult
    func openClaudeFind() -> Bool {
        guard let claude = NSRunningApplication.runningApplications(withBundleIdentifier: AppDelegate.claude).first,
              let item = DictationToggle.findMenuItem(in: claude) else { return false }
        claude.activate()
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
    }

    // Claude's Edit > Find menu item, matched by its shortcut. Also used by `ChatBoard --check-claude`.
    static func findMenuItem(in claude: NSRunningApplication) -> AXUIElement? {
        func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
            var result: CFTypeRef?
            AXUIElementCopyAttributeValue(element, attribute as CFString, &result)
            return result
        }
        func find(_ element: AXUIElement, depth: Int) -> AXUIElement? {
            guard depth < 6 else { return nil }
            // Cmd+F with no other modifier (0) is Find; Cmd+Shift+F is Show Files.
            if (value(element, "AXMenuItemCmdChar") as? String)?.uppercased() == "F",
               (value(element, "AXMenuItemCmdModifiers") as? Int) == 0 { return element }
            for child in (value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                if let found = find(child, depth: depth + 1) { return found }
            }
            return nil
        }
        let app = AXUIElementCreateApplication(claude.processIdentifier)
        guard let bar = value(app, kAXMenuBarAttribute) else { return nil }
        return find(bar as! AXUIElement, depth: 0)
    }

    init() {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.flagsChanged.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let toggle = Unmanaged<DictationToggle>.fromOpaque(refcon).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                MainActor.assumeIsolated { toggle.reenable() }
                return Unmanaged.passUnretained(event)
            }
            let flags = event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
            let key = event.getIntegerValueField(.keyboardEventKeycode)
            if type == .flagsChanged {
                // Cmd alone shows the numbers; any other modifier, or letting go, hides them. Never held back.
                let held = flags == .maskCommand
                DispatchQueue.main.async { MainActor.assumeIsolated { toggle.commandHeld(held) } }
                return Unmanaged.passUnretained(event)
            }
            if type == .keyDown {
                // Any key pressed with Cmd (Cmd+C, Cmd+Tab...) hides the numbers, as Claude's sidebar does.
                DispatchQueue.main.async { MainActor.assumeIsolated { toggle.commandHeld(false) } }
            }
            guard type == .keyDown, flags == .maskCommand,
                  event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return Unmanaged.passUnretained(event) }
            if let number = Shortcuts.number(forKeyCode: key) {
                guard MainActor.assumeIsolated({ toggle.wantsFind() && toggle.onNumber(number) }) else {
                    return Unmanaged.passUnretained(event)
                }
                return nil
            }
            if key == DictationToggle.fKey {
                // Answered at once and handled after, so the tap never waits on the window.
                guard MainActor.assumeIsolated({ toggle.wantsFind() }) else { return Unmanaged.passUnretained(event) }
                DispatchQueue.main.async { MainActor.assumeIsolated { toggle.onFind() } }
                return nil
            }
            guard key == DictationToggle.dKey else { return Unmanaged.passUnretained(event) }
            let handled = MainActor.assumeIsolated { toggle.clickMicrophone() }
            return handled ? nil : Unmanaged.passUnretained(event)
        }
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                eventsOfInterest: mask, callback: callback,
                                userInfo: Unmanaged.passUnretained(self).toOpaque())
        if let tap {
            CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }

    // The numbers show only after Cmd has been held a moment, so a quick Cmd+C never flashes them.
    private var holdTimer: Timer?
    func commandHeld(_ held: Bool) {
        holdTimer?.invalidate()
        holdTimer = nil
        guard held else { return onCommandHeld(false) }
        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.wantsFind() else { return }
                self.onCommandHeld(true)
            }
        }
    }

    func reenable() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    // Brings Claude forward and clicks the microphone button in its front window. False when it isn't there.
    func clickMicrophone() -> Bool {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        guard front == AppDelegate.claude || front == Bundle.main.bundleIdentifier,
              let claude = NSRunningApplication.runningApplications(withBundleIdentifier: AppDelegate.claude).first,
              let button = DictationToggle.microphoneButton(in: claude) else { return false }
        claude.activate()
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    // The microphone button in Claude's front window. Also used by `ChatBoard --check-claude`.
    static func microphoneButton(in claude: NSRunningApplication) -> AXUIElement? {
        let app = AXUIElementCreateApplication(claude.processIdentifier)
        // Claude is an Electron app: its page only shows up to accessibility once asked.
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window else { return nil }
        return microphone(in: window as! AXUIElement, depth: 0)
    }

    private static func microphone(in element: AXUIElement, depth: Int) -> AXUIElement? {
        guard depth < 60 else { return nil }
        func text(_ attribute: String) -> String {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
            return (value as? String) ?? ""
        }
        if text(kAXRoleAttribute) == kAXButtonRole as String {
            let shortcut = text("AXKeyShortcutsValue").lowercased()
            let label = (text(kAXDescriptionAttribute) + " " + text(kAXTitleAttribute)).lowercased()
            if shortcut == "meta+d" || label.contains("dictat") || label.contains("voice input") || label.contains("microphone") {
                return element
            }
        }
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success,
              let list = children as? [AXUIElement] else { return nil }
        for child in list.reversed() {  // the prompt box sits at the bottom of the window
            if let found = microphone(in: child, depth: depth + 1) { return found }
        }
        return nil
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var panel: NSPanel!
    private var statusItem: NSStatusItem!
    private var dock: ClaudeDock!
    private var dictation: DictationToggle!
    private var board: BoardModel!
    private var countWatch: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let board = BoardModel()
        panel = ClickThroughPanel(
            contentRect: NSRect(x: 40, y: 120, width: 400, height: 760),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "Chats"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        // A normal window, not a floating one: it comes forward with Claude, and any other app you
        // switch to can sit on top of it. It stays on screen behind them instead of hiding.
        panel.level = .normal
        panel.hidesOnDeactivate = false
        // Lives on one Space, the one Claude is on, and moves to the current Space only when it is brought
        // forward (followClaude, toggle). Not .canJoinAllSpaces: that put the board on every Space, including
        // another app's fullscreen Space, where it sat over a fullscreen browser video.
        // .fullScreenAuxiliary still lets it sit beside Claude when Claude itself is fullscreen.
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.contentView = FirstClickHostingView(rootView: AnyView(BoardView(board: board).background(.regularMaterial)))
        let clickPanel = panel as! ClickThroughPanel
        clickPanel.onClick = { [weak board] point in board?.click(at: point) ?? false }
        clickPanel.onAnyPress = { [weak board] in board?.pressed() }
        // Right-click menus are tracked by AppKit, so they are followed here rather than in the rows.
        for (name, opens) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak board] _ in
                MainActor.assumeIsolated { board?.menuChanged(open: opens) }
            }
        }
        clickPanel.onPress = { [weak board] point in board?.mousePressed(at: point) }
        clickPanel.onDrag = { [weak board] point in board?.mouseDragged(to: point) }
        clickPanel.onRelease = { [weak board] point in board?.mouseReleased(at: point) ?? false }
        clickPanel.keepsKeyboard = { [weak board] in (board?.isSearching ?? false) || board?.editingId != nil }
        // Editing a chat's title in place gives the board the keyboard; finishing gives it back to Claude.
        board.onEditChange = { [weak clickPanel] editing in
            guard let clickPanel else { return }
            if editing {
                clickPanel.allowsKey = true
                clickPanel.makeKeyAndOrderFront(nil)
            } else {
                returnFocusToClaude(from: clickPanel)
            }
        }
        // Searching gives the board the keyboard; closing the search gives it back to Claude.
        board.onSearchChange = { [weak clickPanel] searching in
            guard let clickPanel else { return }
            if searching {
                clickPanel.allowsKey = true
                clickPanel.makeKeyAndOrderFront(nil)
            } else {
                returnFocusToClaude(from: clickPanel)
            }
        }
        board.onSearchDropped = { [weak clickPanel] in clickPanel?.allowsKey = false }
        // Clicking anywhere else closes the search, so a leftover filter never sits there while you work.
        // The keyboard stays wherever you clicked, so another app you switched to keeps it.
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak board, weak clickPanel] _ in
            MainActor.assumeIsolated {
                board?.dropSearch()
                board?.dropRename()
                clickPanel?.allowsKey = false
            }
        }
        self.board = board
        board.isPointerHeld = { [weak panel] in
            guard let panel, panel.isVisible else { return false }
            return NSEvent.pressedMouseButtons & 1 != 0 && panel.frame.contains(NSEvent.mouseLocation)
        }
        panel.contentMinSize = NSSize(width: 200, height: 240)
        panel.setFrameAutosaveName("ChatBoardPanel")
        dock = ClaudeDock(panel: panel)
        // Until the Accessibility permission is granted, keep checking so docking starts the moment it is.
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.panel.isVisible == true { self?.dock.attach(); self?.dock.fitClaude() }
                self?.dock.writeStatus()
            }
        }
        // CHAT_BOARD_STATE=<file>: the end-to-end tests read what the board is showing from here (see e2e/).
        if let statePath = ProcessInfo.processInfo.environment["CHAT_BOARD_STATE"] {
            let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.writeState(to: statePath) }
            }
            RunLoop.main.add(timer, forMode: .common)   // keeps writing while a menu is open
        }
        followClaude(NSWorkspace.shared.frontmostApplication)
        // Launching can briefly put another app in front; look again once that settles.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.followClaude(NSWorkspace.shared.frontmostApplication)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.followClaude(app) }
        }
        // Swiping from another app's fullscreen Space back to Claude makes Claude active mid-animation, before the
        // Space has switched, so the board was ordered onto the old Space. Bring it forward again once the switch lands.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.followClaude(NSWorkspace.shared.frontmostApplication) }
        }
        // The board leaves only when Claude does: hidden with Cmd+H or quit. It comes back when Claude is shown again.
        for name in [NSWorkspace.didHideApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == Self.claude else { return }
                MainActor.assumeIsolated { self?.board?.dropSearch(); self?.panel.orderOut(nil) }
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didUnhideApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == Self.claude else { return }
            MainActor.assumeIsolated { self?.followClaude(app) }
        }

        dictation = DictationToggle()
        dictation.isBoardShowing = { [weak self] in self?.panel.isVisible ?? false }
        // Cmd+F searches the board. Pressed again while the search is open, it opens Claude's own Find instead.
        dictation.onNumber = { [weak self] number in self?.board.openShortcut(number) ?? false }
        dictation.onCommandHeld = { [weak self] held in self?.board.showShortcuts(held) }
        dictation.onFind = { [weak self] in
            guard let self else { return }
            if self.board.isSearching {
                self.board.endSearch()
                self.dictation.openClaudeFind()
            } else {
                self.board.startSearch()
            }
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "list.bullet.rectangle", accessibilityDescription: "Chat Board")
        let menu = NSMenu()
        // Opens Claude, which brings the board with it, so the chats the count is about are one click away.
        menu.addItem(withTitle: "Open Claude", action: #selector(openClaude), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show or hide Chat Board", action: #selector(toggle), keyEquivalent: "")
        menu.addItem(withTitle: "Chat Board sits with Claude; other apps can cover it", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Chat Board", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.items[1].target = self
        statusItem.menu = menu
        // The menu bar icon carries how many chats need the person: purple questions, then orange moves. It stays in
        // view when Claude and the board are hidden, so a waiting chat isn't missed (research 2026-12-10, complaint 5).
        countWatch = board.$chats.receive(on: RunLoop.main).sink { [weak self] chats in
            self?.showCounts(needsYou(chats))
        }
    }

    private func showCounts(_ counts: NeedsYou) {
        guard let button = statusItem.button else { return }
        let title = NSMutableAttributedString()
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        for (count, color) in [(counts.questions, NSColor.systemPurple), (counts.moves, NSColor.systemOrange)] where count > 0 {
            title.append(NSAttributedString(string: " \(count)", attributes: [.font: font, .foregroundColor: color]))
        }
        button.attributedTitle = title
        button.imagePosition = counts.total > 0 ? .imageLeft : .imageOnly
        button.toolTip = counts.total > 0
            ? "Chat Board: \(counts.questions) with a question for you, \(counts.moves) your move"
            : "Chat Board: nothing waiting on you"
    }

    // Comes forward with Claude and stays on screen when another app is in front, underneath that app's
    // windows (it is a normal-level window). It goes away only when Claude is hidden or quits.
    // The panel never takes focus itself, so clicking it keeps Claude in front.
    // The app the board docks beside. Tests point it at a stand-in app with CHAT_BOARD_TARGET (see e2e/).
    nonisolated static let claude = ProcessInfo.processInfo.environment["CHAT_BOARD_TARGET"] ?? "com.anthropic.claudefordesktop"
    private var isHiddenByPerson = false

    func followClaude(_ app: NSRunningApplication?) {
        if app?.bundleIdentifier == Self.claude, !isHiddenByPerson {
            panel.orderFrontRegardless()
            dock.dock()
        } else if app?.bundleIdentifier != Bundle.main.bundleIdentifier {
            // Another app came forward: its windows now cover the board. Close any search, keep the board where it is.
            board?.dropSearch()
        }
    }

    // Rows and controls in screen coordinates (top-left origin, the same space posted mouse events use).
    private func writeState(to path: String) {
        let top = (NSScreen.screens.first?.frame.height ?? 0) - panel.frame.maxY
        func screen(_ rect: CGRect) -> [Double] {
            [panel.frame.minX + rect.minX, top + rect.minY, rect.width, rect.height].map { Double($0) }
        }
        let shown = board.visibleChats
        let state: [String: Any] = [
            "at": Date().timeIntervalSince1970 * 1000,
            "visible": panel.isVisible,
            "windowNumber": panel.windowNumber,
            "panel": [panel.frame.minX, top, panel.frame.width, panel.frame.height].map { Double($0) },
            "isSearching": board.isSearching,
            "query": board.query,
            "selected": board.selected,
            "notice": board.notice.text ?? "",
            "panelIsKey": panel.isKeyWindow,
            "editText": board.editText,
            "typingInField": panel.firstResponder is NSText,
            "rows": shown.map { chat -> [String: Any] in
                ["id": chat.id, "localId": chat.localId, "title": chat.title, "depth": chat.depth,
                 "frame": board.rowsInWindow[chat.id].map(screen) ?? []]
            },
            "controls": board.controlsInWindow.mapValues(screen),
            "hits": board.hitsInWindow.mapValues(screen),
            "openGroup": board.openGroupId ?? "",
            "showing": board.showing.rawValue,
            "quiet": board.quietCount,
            "hoverCard": board.hoverCardId ?? "",
            "dragging": board.drag != nil,
            "menuOpen": board.isMenuOpen,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: state) {
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }

    @objc func openClaude() {
        isHiddenByPerson = false
        // A hidden app doesn't come back on activate alone.
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.claude).first?.unhide()
        returnFocusToClaude(from: panel)
    }

    @objc func toggle() {
        isHiddenByPerson = panel.isVisible
        if panel.isVisible { panel.orderOut(nil) } else { panel.orderFrontRegardless(); dock.dock() }
    }
}

// Debugging aid for the Cmd+D shortcut: prints every button in Claude's front window with its accessibility
// labels, so the microphone button can be found again if an app update renames it.
func listClaudeButtons() {
    guard AXIsProcessTrusted(),
          let claude = NSRunningApplication.runningApplications(withBundleIdentifier: AppDelegate.claude).first else {
        print("not allowed or Claude not running")
        return
    }
    func text(_ element: AXUIElement, _ attribute: String) -> String {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return (value as? String) ?? ""
    }
    var seen = 0
    var roles: [String: Int] = [:]
    func walk(_ element: AXUIElement, depth: Int) {
        guard depth < 60, seen < 4000 else { return }
        seen += 1
        roles[text(element, kAXRoleAttribute), default: 0] += 1
        if text(element, kAXRoleAttribute) == kAXButtonRole as String {
            var names: CFArray?
            AXUIElementCopyAttributeNames(element, &names)
            var parts: [String] = []
            for name in (names as? [String]) ?? [] {
                var value: CFTypeRef?
                AXUIElementCopyAttributeValue(element, name as CFString, &value)
                if let string = value as? String, !string.isEmpty { parts.append("\(name)=\(string.prefix(40))") }
                if let list = value as? [String], !list.isEmpty { parts.append("\(name)=\(list.joined(separator: ",").prefix(60))") }
            }
            print("button:", parts.joined(separator: " | "))
        }
        var children: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success,
           let list = children as? [AXUIElement] {
            for child in list { walk(child, depth: depth + 1) }
        }
    }
    let app = AXUIElementCreateApplication(claude.processIdentifier)
    // Electron apps only build their page's accessibility tree once asked to.
    AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    Thread.sleep(forTimeInterval: 1)
    var window: CFTypeRef?
    AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window)
    if let window { walk(window as! AXUIElement, depth: 0) } else { print("no window") }
    var windows: CFTypeRef?
    AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows)
    print("windows:", (windows as? [AXUIElement])?.count ?? 0, "| elements walked:", seen, "| roles:", roles.sorted { $0.value > $1.value }.prefix(12).map { "\($0.key)=\($0.value)" }.joined(separator: " "))
}

// Exit 0 when both are found, 1 when either is missing, 2 when it can't look (no permission, Claude not running).
@MainActor
func checkClaude() -> Int32 {
    guard AXIsProcessTrusted() else {
        print("Can't look: this program needs Accessibility (System Settings > Privacy & Security > Accessibility).")
        return 2
    }
    guard let claude = NSRunningApplication.runningApplications(withBundleIdentifier: AppDelegate.claude).first else {
        print("Can't look: \(AppDelegate.claude) isn't running.")
        return 2
    }
    // The page only appears to accessibility a moment after it's asked for, the first time.
    var mic = DictationToggle.microphoneButton(in: claude)
    for _ in 0..<10 where mic == nil {
        Thread.sleep(forTimeInterval: 0.3)
        mic = DictationToggle.microphoneButton(in: claude)
    }
    let find = DictationToggle.findMenuItem(in: claude)
    print("microphone button (Cmd+D): \(mic != nil ? "found" : "MISSING (the chat in front has to show its message box: not mid-reply, and no question or permission card open)")")
    print("Edit > Find menu item (second Cmd+F): \(find != nil ? "found" : "MISSING")")
    return mic != nil && find != nil ? 0 : 1
}

func checkClaudeChats() -> Int32 {
    let folder = home + "/Library/Application Support/Claude/IndexedDB/https_claude.ai_0.indexeddb.leveldb"
    let started = Date()
    guard let rows = ClaudeChatCache.chatRows(inFolder: folder) else {
        print("FAIL: Claude's chat cache couldn't be read at \(folder)")
        return 1
    }
    let chats = ClaudeChats.chats(rows: rows)
    let now = Date().timeIntervalSince1970 * 1000
    let merged = chats.filter { ClaudeChats.showsInMerged($0, layout: BoardLayout(), now: now) }
    let newest = chats.map(\.activeAt).max() ?? 0
    print("rows \(rows.count), chats \(chats.count), new replies \(chats.filter { $0.kind == .yourMove }.count), "
          + "voice \(chats.filter(\.isVoice).count), starred \(chats.filter(\.isStarred).count), "
          + "in a Claude project \(chats.filter { $0.claudeProject != nil }.count), with a summary \(chats.filter { !$0.summary.isEmpty }.count), "
          + "shown in the merged view \(merged.count)")
    print("newest chat active \(Int((now - newest) / 60000)) min ago; read in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
    return chats.isEmpty ? 1 : 0
}

@MainActor
private func snapshot(to path: String, width: Double, height: Double, search: String?, project: String? = nil,
                      expand: String? = nil, notice: String? = nil, closedOpen: Bool = false, hover: String? = nil,
                      moved: String? = nil, showing: Showing? = nil, click: String? = nil) {
    let board = BoardModel()
    // The regular chats are read in the background too.
    let checked = Date().addingTimeInterval(10)
    while !board.claudeChatsChecked, Date() < checked { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    if let showing { board.preview(showing) }
    board.closedOpen = closedOpen
    board.hoverPreview = hover
    if let moved { board.previewMoved(moved) }
    // The transcripts are read in the background: wait for the first read (up to 10 s) before drawing.
    let deadline = Date().addingTimeInterval(10)
    while board.transcripts.isEmpty, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    if let notice { board.notice.text = notice }
    if let expand, let card = board.cards.first(where: { $0.name == expand }), !board.isExpanded(card.id) {
        board.toggleExpanded(card.id)
    }
    if let search { board.startSearch(); board.query = search }
    if let project, let card = board.cards.first(where: { $0.name == project }) { board.openProject(card.id) }
    let view = NSHostingView(rootView: BoardView(board: board).background(Color(nsColor: .windowBackgroundColor)))
    view.frame = NSRect(x: 0, y: 0, width: width, height: height)
    let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = view
    // CHAT_BOARD_APPEARANCE=light or dark draws the snapshot in that mode whatever the Mac is set to.
    switch ProcessInfo.processInfo.environment["CHAT_BOARD_APPEARANCE"] {
    case "light": window.appearance = NSAppearance(named: .aqua)
    case "dark": window.appearance = NSAppearance(named: .darkAqua)
    default: break
    }
    view.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    // `--click <key>` clicks the middle of one of the board's own click targets (a selector segment "view:chat",
    // the quiet line "quiet:show", a card "group:<id>") the way the panel does, then draws what that left.
    if let click {
        if let frame = board.hitsInWindow[click] {
            board.click(at: CGPoint(x: frame.midX, y: frame.midY))
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        } else {
            print("no click target named \(click); the board has: \(board.hitsInWindow.keys.sorted().joined(separator: ", "))")
        }
    }
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}

@main
struct ChatBoardApp {
    static func main() {
        let app = NSApplication.shared
        // `ChatBoard --check-claude` checks, without pressing anything, that the real Claude app still has the
        // microphone button and the Find menu item the shortcuts press. Run it after a Claude update.
        if CommandLine.arguments.contains("--check-claude") {
            exit(MainActor.assumeIsolated { checkClaude() })
        }
        // `ChatBoard --check-chats` reads Claude's cache of the regular chat list once and prints counts only (no
        // titles), to check the reader still understands the cache after a Claude update.
        if CommandLine.arguments.contains("--check-chats") {
            exit(checkClaudeChats())
        }
        // `ChatBoard --find-buttons` lists Claude's buttons, to find the ones Chat Board presses.
        if CommandLine.arguments.contains("--find-buttons") {
            listClaudeButtons()
            return
        }
        // `ChatBoard --snapshot out.png` draws the board once to an image and exits, so it can be checked by eye.
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--snapshot"), arguments.indices.contains(flag + 1) {
            let width = arguments.firstIndex(of: "--width").flatMap { arguments.indices.contains($0 + 1) ? Double(arguments[$0 + 1]) : nil } ?? 400
            let height = arguments.firstIndex(of: "--height").flatMap { arguments.indices.contains($0 + 1) ? Double(arguments[$0 + 1]) : nil } ?? 760
            let search = arguments.firstIndex(of: "--search").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
            let project = arguments.firstIndex(of: "--project").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
            let expand = arguments.firstIndex(of: "--expand").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
            let notice = arguments.firstIndex(of: "--notice").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
            MainActor.assumeIsolated {
                snapshot(to: arguments[flag + 1], width: width, height: height, search: search, project: project, expand: expand,
                         notice: notice, closedOpen: arguments.contains("--closed"),
                         hover: arguments.firstIndex(of: "--hover").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil },
                         moved: arguments.firstIndex(of: "--moved").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil },
                         showing: arguments.firstIndex(of: "--view").flatMap { arguments.indices.contains($0 + 1) ? Showing(rawValue: arguments[$0 + 1]) : nil },
                         click: arguments.firstIndex(of: "--click").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil })
            }
            return
        }
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
