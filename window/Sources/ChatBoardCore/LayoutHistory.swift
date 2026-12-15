import Foundation

// The steps the Undo and Redo buttons walk through (Mo, 2026-12-14). Each step keeps the whole layout from before the
// change. Only what the person did is a step: auto-filing isn't, and neither is folding a card, so undo never just
// flips cards open and shut. Kept in memory only, so a restart of the board starts with no steps.
public struct LayoutHistory: Equatable, Sendable {
    struct Step: Equatable, Sendable {
        var layout: BoardLayout
        var name: String   // what was done, for the notice: "Undid: move"
    }

    // Enough to feel endless, and a fixed ceiling on memory.
    public static let defaultLimit = 100
    public let limit: Int
    private(set) var undos: [Step] = []
    private(set) var redos: [Step] = []

    public init(limit: Int = LayoutHistory.defaultLimit) { self.limit = limit }

    public var canUndo: Bool { !undos.isEmpty }
    public var canRedo: Bool { !redos.isEmpty }
    public var undoName: String? { undos.last?.name }
    public var redoName: String? { redos.last?.name }

    // Called with the layout as it was just before a change. A new change ends the redo line.
    public mutating func record(_ before: BoardLayout, name: String) {
        undos.append(Step(layout: before, name: name))
        if undos.count > limit { undos.removeFirst(undos.count - limit) }
        redos = []
    }

    // `refile` is the board's own auto-filing, run on the step so chats that arrived, closed or were renamed since
    // it was taken still sit where they belong. A step that then changes nothing is passed over, so a press is never dead.
    public mutating func undo(_ current: BoardLayout, refile: (BoardLayout) -> BoardLayout = { $0 }) -> (layout: BoardLayout, name: String)? {
        Self.step(from: &undos, to: &redos, current: current, refile: refile)
    }

    public mutating func redo(_ current: BoardLayout, refile: (BoardLayout) -> BoardLayout = { $0 }) -> (layout: BoardLayout, name: String)? {
        Self.step(from: &redos, to: &undos, current: current, refile: refile)
    }

    private static func step(from: inout [Step], to: inout [Step], current: BoardLayout,
                             refile: (BoardLayout) -> BoardLayout) -> (layout: BoardLayout, name: String)? {
        while let step = from.popLast() {
            let next = refile(keepingFolds(of: current, in: step.layout))
            if next == current { continue }
            to.append(Step(layout: current, name: step.name))
            return (next, step.name)
        }
        return nil
    }

    // Cards, sections and side chats stay folded or open as they are now. A card that isn't on the board now
    // comes back the way it was.
    static func keepingFolds(of current: BoardLayout, in saved: BoardLayout) -> BoardLayout {
        var layout = saved
        layout.folded = saved.folded.filter { current.groups[$0] == nil }.union(current.folded)
        layout.families = current.families
        for (id, section) in current.sections { layout.sections[id]?.collapsed = section.collapsed }
        return layout
    }
}
