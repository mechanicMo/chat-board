// End-to-end tests for Chat Board. This app starts the board on made-up demo chats beside a stand-in for Claude
// (Sources/StandIn), then presses real keys and clicks the real mouse, and checks what happened:
// where keystrokes landed (the stand-in's log), what the board shows (its CHAT_BOARD_STATE file), which links it
// opened (CHAT_BOARD_OPEN_LOG), and where both windows sit on screen.
//
// It takes over the keyboard and mouse while it runs, so it runs on a machine nobody is using. Every posted event
// first checks that the stand-in or the board is in front, and every click that one of their windows is the top one
// under the pointer, so keystrokes and clicks can never land in some other app. Run it through scripts/e2e.sh, which builds the three apps.
//
//   E2E_DIR=<folder> with demo/, board.app, standin.app inside; results go to <folder>/results.txt, then DONE.

import AppKit
import ApplicationServices
import AVFoundation
import ScreenCaptureKit

// MARK: Setup

let env = ProcessInfo.processInfo.environment
let dir = env["E2E_DIR"] ?? FileManager.default.currentDirectoryPath
let demoDir = dir + "/demo"
let shareDir = demoDir + "/share"
let statePath = dir + "/board-state.json"
let openLog = dir + "/opened.txt"
let standInLog = dir + "/standin.log"
let boardApp = URL(fileURLWithPath: dir + "/Chat Board Test.app")
let standInApp = URL(fileURLWithPath: dir + "/Stand-in Claude.app")
let boardId = "com.mo.chat-board.test"
let standInId = "com.mo.chat-board.standin"
// E2E_ONLY=search,focus runs just those groups; unset or empty runs everything.
let only = env["E2E_ONLY"].flatMap { $0.isEmpty ? nil : Set($0.split(separator: ",").map(String.init)) }

var report: [String] = []
func say(_ line: String) {
    report.append(line)
    print(line)
    try? (report.joined(separator: "\n") + "\n").write(toFile: dir + "/results.txt", atomically: true, encoding: .utf8)
}

struct Failure: Error { let message: String }
// Stops the whole run: the machine isn't in a state where any later test could mean anything.
struct Abort: Error { let message: String }
// Another app took the front, so the next key or click would have gone to it. Nothing was sent.
struct Interrupted: Error { let app: String }

func check(_ condition: Bool, _ message: @autoclosure () -> String) throws {
    if !condition { throw Failure(message: message()) }
}

// Waits while letting this app's run loop turn, so NSWorkspace's idea of the front app stays current.
func pause(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

// Polls until the condition holds, up to `timeout` seconds.
@discardableResult
func waitFor(_ timeout: Double = 3, _ condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
        if condition() { return true }
        pause(0.1)
    }
    return condition()
}

// MARK: Reading the apps

func json(_ path: String) -> [String: Any]? {
    guard let data = FileManager.default.contents(atPath: path) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

struct Row { let id: String; let localId: String; let title: String; let depth: Int; let frame: CGRect }

struct BoardState {
    let raw: [String: Any]
    var visible: Bool { raw["visible"] as? Bool ?? false }
    var isSearching: Bool { raw["isSearching"] as? Bool ?? false }
    var query: String { raw["query"] as? String ?? "" }
    var selected: Int { raw["selected"] as? Int ?? -1 }
    var notice: String { raw["notice"] as? String ?? "" }
    var panel: CGRect { rect(raw["panel"]) }
    var rows: [Row] {
        ((raw["rows"] as? [[String: Any]]) ?? []).map {
            Row(id: $0["id"] as? String ?? "", localId: $0["localId"] as? String ?? "", title: $0["title"] as? String ?? "",
                depth: $0["depth"] as? Int ?? 0, frame: rect($0["frame"]))
        }
    }
    func control(_ name: String) -> CGRect? {
        (raw["controls"] as? [String: Any])?[name].map(rect)
    }
    // Cards ("group:<id>"), their right arrows ("open:<id>"), section headers ("section:<id>") and the ways home ("home:<name>").
    var hits: [String: CGRect] { ((raw["hits"] as? [String: Any]) ?? [:]).mapValues(rect) }
    func hit(_ prefix: String) -> (key: String, frame: CGRect)? {
        hits.filter { $0.key.hasPrefix(prefix) && !$0.value.isNull }.sorted { $0.value.minY < $1.value.minY }.first.map { ($0.key, $0.value) }
    }
    var editText: String { raw["editText"] as? String ?? "" }
    var typingInField: Bool { raw["typingInField"] as? Bool ?? false }
    var panelIsKey: Bool { raw["panelIsKey"] as? Bool ?? false }
    var openGroup: String { raw["openGroup"] as? String ?? "" }
    // Which chats the board lists: "chat", "code" or "both"; and how many regular chats the merged view leaves out.
    var showing: String { raw["showing"] as? String ?? "" }
    var quiet: Int { raw["quiet"] as? Int ?? -1 }
    // The chat whose last reply is open as a card over the list, and whether something is being dragged.
    var hoverCard: String { raw["hoverCard"] as? String ?? "" }
    var menuOpen: Bool { raw["menuOpen"] as? Bool ?? false }
    var dragging: Bool { raw["dragging"] as? Bool ?? false }
}

func rect(_ value: Any?) -> CGRect {
    guard let list = value as? [NSNumber], list.count == 4 else { return .null }
    return CGRect(x: list[0].doubleValue, y: list[1].doubleValue, width: list[2].doubleValue, height: list[3].doubleValue)
}

// The board's state as of a fresh write (it writes every 0.2 s).
func board() -> BoardState {
    let asked = Date().timeIntervalSince1970 * 1000
    _ = waitFor(2) { ((json(statePath)?["at"] as? NSNumber)?.doubleValue ?? 0) > asked }
    return BoardState(raw: json(statePath) ?? [:])
}

struct Logged { let event: String; let value: String }

func standInEvents() -> [Logged] {
    guard let text = try? String(contentsOfFile: standInLog, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").compactMap { line in
        guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { return nil }
        return Logged(event: object["event"] as? String ?? "", value: object["value"] as? String ?? "")
    }
}

// What the stand-in logged after a mark taken with `standInMark()`.
func standInMark() -> Int { standInEvents().count }
func standInSince(_ mark: Int) -> [Logged] { Array(standInEvents().dropFirst(mark)) }
func typedSince(_ mark: Int) -> String {
    standInSince(mark).filter { $0.event == "key" && !$0.value.hasPrefix("cmd+") && $0.value.count == 1 }.map(\.value).joined()
}

func openedLinks() -> [String] {
    ((try? String(contentsOfFile: openLog, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
}

// The board's saved layout (layout.json), flattened to chat ids in board order, with where each chat sits.
// Nodes are encoded like {"chat": {"_0": "<id>"}}.
func savedLayout() -> (order: [String], containers: [String: String]) {
    guard let data = FileManager.default.contents(atPath: shareDir + "/layout.json"),
          let layout = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return ([], [:]) }
    let sections = layout["sections"] as? [String: [String: Any]] ?? [:]
    let groups = layout["groups"] as? [String: [String: Any]] ?? [:]
    var order: [String] = [], containers: [String: String] = [:]
    func walk(_ nodes: [[String: Any]], in container: String) {
        for node in nodes {
            if let chat = (node["chat"] as? [String: Any])?["_0"] as? String {
                order.append(chat); containers[chat] = container
            } else if let id = (node["group"] as? [String: Any])?["_0"] as? String {
                // A parent card saves everything it holds under "items"; any other card only its "chats".
                if let items = groups[id]?["items"] as? [[String: Any]] { walk(items, in: "group:" + id); continue }
                for chat in groups[id]?["chats"] as? [String] ?? [] { order.append(chat); containers[chat] = "group:" + id }
            } else if let id = (node["section"] as? [String: Any])?["_0"] as? String {
                walk(sections[id]?["items"] as? [[String: Any]] ?? [], in: "section:" + id)
            }
        }
    }
    walk(layout["top"] as? [[String: Any]] ?? [], in: "top")
    return (order, containers)
}

func savedOrder() -> [String] { savedLayout().order }

// Project cards the person folded on the board (layout.json "folded").
func savedFolded() -> Set<String> {
    guard let data = FileManager.default.contents(atPath: shareDir + "/layout.json"),
          let layout = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
    return Set(layout["folded"] as? [String] ?? [])
}

// MARK: Apps and windows

func running(_ id: String) -> NSRunningApplication? {
    NSRunningApplication.runningApplications(withBundleIdentifier: id).first
}

func frontId() -> String? { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }

func launch(_ url: URL, environment: [String: String]) throws {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.environment = environment
    configuration.activates = true
    configuration.createsNewApplicationInstance = true
    var failure: Error?
    var done = false
    NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
        failure = error
        done = true
    }
    _ = waitFor(15) { done }
    if let failure { throw Abort(message: "could not open \(url.lastPathComponent): \(failure.localizedDescription)") }
}

func quit(_ id: String) {
    for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) { app.terminate() }
    if !waitFor(5, { running(id) == nil }) {
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) { app.forceTerminate() }
        _ = waitFor(3) { running(id) == nil }
    }
}

func startStandIn(mic: Bool = true, chats: [String] = [], chatsOnOpen: [String] = []) throws {
    quit(standInId)
    var environment = ["STANDIN_LOG": standInLog, "STANDIN_OPEN_LOG": openLog]
    if let screenName { environment["STANDIN_SCREEN"] = screenName }
    if !mic { environment["STANDIN_NO_MIC"] = "1" }
    if !chats.isEmpty, let data = try? JSONSerialization.data(withJSONObject: chats) {
        environment["STANDIN_CHATS"] = String(decoding: data, as: UTF8.self)
    }
    if !chatsOnOpen.isEmpty, let data = try? JSONSerialization.data(withJSONObject: chatsOnOpen) {
        environment["STANDIN_CHATS_ON_OPEN"] = String(decoding: data, as: UTF8.self)
    }
    let mark = standInMark()
    try launch(standInApp, environment: environment)
    guard waitFor(10, { standInSince(mark).contains { $0.event == "ready" } }) else {
        throw Abort(message: "the stand-in never said it was ready")
    }
    try focusStandIn()
}

func startBoard() throws {
    quit(boardId)
    var environment = [
        "CHAT_BOARD_DEMO": demoDir, "CHAT_BOARD_TARGET": standInId,
        "CHAT_BOARD_STATE": statePath, "CHAT_BOARD_OPEN_LOG": openLog,
    ]
    if let screenName { environment["CHAT_BOARD_SCREEN"] = screenName }
    try launch(boardApp, environment: environment)
    guard waitFor(10, { running(boardId) != nil && board().visible }) else {
        throw Abort(message: "the board never showed beside the stand-in")
    }
    _ = waitFor(5) { board().rows.allSatisfy { !$0.frame.isNull } && !board().rows.isEmpty }
    // A freshly started app only lists its menus to accessibility after its tree has been read once. Without this
    // the first right-click menu after a restart was on screen but unreadable (measured: 1 menu window, no items).
    if let app = appElement(boardId) { _ = attribute(app, kAXChildrenAttribute) }
}

func appElement(_ id: String) -> AXUIElement? {
    running(id).map { AXUIElementCreateApplication($0.processIdentifier) }
}

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(element, name as CFString, &value)
    return value
}

// Brings the stand-in to the front through Accessibility, the same way a click on its window would.
func focusStandIn() throws {
    guard let app = appElement(standInId) else { throw Abort(message: "the stand-in isn't running") }
    AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    if let window = attribute(app, kAXMainWindowAttribute) {
        AXUIElementPerformAction(window as! AXUIElement, kAXRaiseAction as CFString)
    }
    guard waitFor(3, { frontId() == standInId }) else {
        throw Abort(message: "the stand-in couldn't be brought to the front (front: \(frontId() ?? "none"))")
    }
}

// The stand-in's window in screen coordinates (top-left origin).
func standInWindow() -> CGRect {
    guard let app = appElement(standInId), let window = attribute(app, kAXMainWindowAttribute) ?? attribute(app, kAXFocusedWindowAttribute)
    else { return .null }
    let element = window as! AXUIElement
    guard let position = attribute(element, kAXPositionAttribute), let size = attribute(element, kAXSizeAttribute) else { return .null }
    var point = CGPoint.zero, extent = CGSize.zero
    AXValueGetValue(position as! AXValue, .cgPoint, &point)
    AXValueGetValue(size as! AXValue, .cgSize, &extent)
    return CGRect(origin: point, size: extent)
}

// E2E_SCREEN=<name>: the screen the run happens on, by the name System Settings shows for it (on the test Mac, a
// virtual screen, so the run stays off the screen someone is watching). Unset: the main screen.
let screenName = env["E2E_SCREEN"].flatMap { $0.isEmpty ? nil : $0 }
func testScreen() -> NSScreen? {
    guard let screenName else { return NSScreen.screens.first }
    return NSScreen.screens.first { $0.localizedName == screenName }
}

// The test screen's usable area (no menu bar or Dock) in top-left coordinates, which count from the main screen's top.
func usableArea() -> CGRect {
    guard let screen = testScreen(), let primary = NSScreen.screens.first else { return .null }
    let visible = screen.visibleFrame
    return CGRect(x: visible.minX, y: primary.frame.height - visible.maxY, width: visible.width, height: visible.height)
}

// MARK: Posting input, guarded

var allowedFront: Set<String> = [standInId, boardId]

// The last app outside the test that came to the front, however briefly: a browser another job opens and closes
// takes the front for a second and hands it back, and a click or drag in that second goes nowhere.
var disturbedBy: String?
let frontWatch = NSWorkspace.shared.notificationCenter.addObserver(
    forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
    let app = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier ?? "none"
    if !allowedFront.contains(app) { disturbedBy = app }
}

func guardFront() throws {
    let front = frontId() ?? "none"
    guard allowedFront.contains(front) else { throw Interrupted(app: front) }
}

// The name of whatever other than the two test apps is on top at this point of the screen, if anything is. On a shared machine
// another job's browser can open over the board while the stand-in is still the front app, and a click there would
// land in that browser.
func strangerAt(_ point: CGPoint) -> String? {
    let ours = Set([running(standInId), running(boardId)].compactMap { $0?.processIdentifier })
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    // Front to back. Ordinary app windows are layer 0; the menu bar, the Dock and overlays sit on other layers.
    for window in windows {
        guard let bounds = window[kCGWindowBounds as String] as? [String: Any],
              let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary), frame.contains(point),
              let owner = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { continue }
        if ours.contains(owner) { return nil }
        if (window[kCGWindowLayer as String] as? Int) == 0 { return window[kCGWindowOwnerName as String] as? String ?? "another app" }
    }
    // Neither test window is there at all: the desktop, which belongs to Finder (a row below the fold reports a
    // frame past the bottom of the board, and a press there brings Finder forward).
    return "the desktop"
}

// Before any click, drag or scroll: the point has one of the two test windows on top, and (in the tests) one of the
// two apps is in front. The tour only moves the mouse, so it asks for the first alone.
var pointerOnly = false
func guardPointer(_ point: CGPoint) throws {
    if !pointerOnly { try guardFront() }
    if let other = strangerAt(point) { throw Interrupted(app: other + " (its window is over that spot)") }
}

let source = CGEventSource(stateID: .hidSystemState)

let keyCodes: [Character: CGKeyCode] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
    "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45,
    "m": 46, " ": 49,
]
enum Key: CGKeyCode { case returnKey = 36, escape = 53, down = 125, up = 126 }

func post(_ code: CGKeyCode, command: Bool = false) throws {
    try guardFront()
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
        event?.flags = command ? .maskCommand : []
        event?.post(tap: .cghidEventTap)
        pause(0.03)
    }
    pause(0.15)
}

func press(_ key: Key) throws { try post(key.rawValue) }
func command(_ letter: Character) throws { try post(keyCodes[letter]!, command: true) }
func type(_ text: String) throws {
    for letter in text { try post(keyCodes[letter]!) }
    pause(0.2)
}

func mouse(_ type: CGEventType, _ point: CGPoint, button: CGMouseButton = .left) {
    CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)?.post(tap: .cghidEventTap)
}

func click(_ point: CGPoint) throws {
    try guardPointer(point)
    mouse(.mouseMoved, point)
    pause(0.05)
    mouse(.leftMouseDown, point)
    pause(0.05)
    mouse(.leftMouseUp, point)
    pause(0.4)
}

func rightClick(_ point: CGPoint) throws {
    try guardPointer(point)
    mouse(.mouseMoved, point)
    pause(0.05)
    mouse(.rightMouseDown, point, button: .right)
    pause(0.05)
    mouse(.rightMouseUp, point, button: .right)
    pause(0.5)
}

// `steps` moves, `stepPause` apart, then the button stays down for `hold` before it is let go.
func drag(from start: CGPoint, to end: CGPoint, steps: Int = 12, stepPause: Double = 0.03, hold: Double = 0.1) throws {
    try guardPointer(start)
    mouse(.mouseMoved, start)
    pause(0.05)
    mouse(.leftMouseDown, start)
    pause(0.1)
    for step in 1...steps {
        let t = Double(step) / Double(steps)
        mouse(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
        pause(stepPause)
    }
    pause(hold)
    mouse(.leftMouseUp, end)
    pause(0.6)
}

// Presses at `start`, drags to `hold` and keeps the button down there for `seconds`, then drags to wherever `then`
// says (asked only after the hold, since the board may have changed under the pointer) and lets go.
func dragHolding(from start: CGPoint, hold: CGPoint, seconds: Double, then: () throws -> CGPoint) throws {
    try guardPointer(start)
    mouse(.mouseMoved, start)
    pause(0.05)
    mouse(.leftMouseDown, start)
    pause(0.1)
    for step in 1...10 {
        let t = Double(step) / 10
        mouse(.leftMouseDragged, CGPoint(x: start.x + (hold.x - start.x) * t, y: start.y + (hold.y - start.y) * t))
        pause(0.03)
    }
    let until = Date().addingTimeInterval(seconds)
    while Date() < until { mouse(.leftMouseDragged, hold); pause(0.1) }
    let end = try then()
    for step in 1...10 {
        let t = Double(step) / 10
        mouse(.leftMouseDragged, CGPoint(x: hold.x + (end.x - hold.x) * t, y: hold.y + (end.y - hold.y) * t))
        pause(0.03)
    }
    pause(0.1)
    mouse(.leftMouseUp, end)
    pause(0.6)
}

func center(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }

// Where the list ends.
func listBottom() -> CGFloat { board().panel.maxY }

// A spot on the board with no row or control under it.
func blankSpot() -> CGPoint {
    CGPoint(x: board().panel.midX, y: listBottom() - 25)
}

// A spot on the board that no row, card or button covers, for dropping something "outside everything". Below the
// list when the list ends above the bottom of the board; on a short screen the list runs to the bottom, so the
// counts line under the title is used instead (found 2026-12-12 on a 1080-point screen: the old spot had a row on it).
func emptySpot() -> CGPoint {
    let state = board()
    let below = blankSpot()
    let taken = state.rows.contains { $0.frame.contains(below) } || state.hits.values.contains { $0.contains(below) }
    guard taken, let selector = state.hits["view:code"], !selector.isNull else { return below }
    return CGPoint(x: state.panel.midX, y: selector.maxY + 14)
}

// Types a short word and checks it reached the stand-in's message box and nothing reached the board.
func assertTypingGoesToStandIn(_ context: String) throws {
    let word = ["kiwi", "lemon", "mango", "plum"].randomElement()!
    let mark = standInMark()
    let queryBefore = board().query
    try type(word)
    _ = waitFor(2) { typedSince(mark).contains(word) }
    try check(typedSince(mark).contains(word), "\(context): typed \"\(word)\" but the stand-in got \"\(typedSince(mark))\"")
    try check(board().query == queryBefore, "\(context): the board's search box took the typing (\"\(board().query)\")")
}

// MARK: Tests

struct Test { let group: String; let name: String; let body: () throws -> Void }
var tests: [Test] = []
func test(_ group: String, _ name: String, _ body: @escaping () throws -> Void) { tests.append(Test(group: group, name: name, body: body)) }

// Scrolls the board's list back to its top if a test left it scrolled, then takes the pointer off the board.
func scrollBoardToTop() throws {
    let state = board()
    guard let header = state.hits["view:code"], !header.isNull,
          state.rows.contains(where: { !$0.frame.isNull && $0.frame.minY < header.maxY }) else { return }
    let middle = CGPoint(x: state.panel.midX, y: state.panel.midY)
    try guardPointer(middle)
    mouse(.mouseMoved, middle)
    for _ in 0..<6 {
        CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: 2000, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
        pause(0.08)
    }
    mouse(.mouseMoved, CGPoint(x: standInWindow().midX, y: standInWindow().midY))
    pause(0.4)
}

// Puts both apps back to a known state between tests: search closed, stand-in in front, board showing.
func reset() throws {
    allowedFront = [standInId, boardId]
    if running(standInId) == nil { try startStandIn() }
    if running(boardId) == nil { try startBoard() }
    try focusStandIn()
    if board().isSearching { try press(.escape) }
    _ = waitFor(2) { !board().isSearching && board().visible }
    // A test cut short by another app can leave a project page open; every test starts on the full list.
    if !board().openGroup.isEmpty, let banner = board().hit("home:banner") {
        try click(center(banner.frame))
        _ = waitFor(3) { board().openGroup.isEmpty }
    }
    try scrollBoardToTop()
    // Every test starts on the Claude Code chats, whatever the one before left showing.
    if board().showing != "code", let code = board().hits["view:code"] {
        try click(center(code))
        _ = waitFor(3) { board().showing == "code" }
    }
    try focusStandIn()
}

// Docking and resizing

test("docking", "the board sits at the left edge and the stand-in fills the rest") {
    let area = usableArea()
    _ = waitFor(3) { abs(board().panel.width + standInWindow().width - area.width) <= 2 }
    let panel = board().panel, other = standInWindow()
    try check(abs(panel.minX - area.minX) <= 1, "board left edge \(panel.minX), screen starts at \(area.minX)")
    try check(abs(panel.height - area.height) <= 2, "board height \(panel.height), screen \(area.height)")
    try check(abs(other.minX - panel.maxX) <= 2, "stand-in starts at \(other.minX), board ends at \(panel.maxX)")
    try check(abs(panel.width + other.width - area.width) <= 2, "widths \(panel.width) + \(other.width) != \(area.width)")
    try check(abs(other.height - area.height) <= 2, "stand-in height \(other.height), screen \(area.height)")
}

test("docking", "dragging the board wider makes the stand-in narrower, and opens no chat") {
    let area = usableArea()
    let before = board().panel
    let y = before.midY
    let opened = openedLinks().count
    try drag(from: CGPoint(x: before.maxX - 1, y: y), to: CGPoint(x: before.maxX + 119, y: y))
    _ = waitFor(3) { abs(board().panel.width + standInWindow().width - area.width) <= 2 && board().panel.width > before.width + 60 }
    let after = board().panel, other = standInWindow()
    try check(after.width > before.width + 60, "board width went \(before.width) -> \(after.width) after a 120 pt drag")
    // The press that starts the resize lands on a row; it must not count as a click on it.
    pause(0.5)
    try check(openedLinks().count == opened, "resizing by the edge opened \(openedLinks().last ?? "a chat")")
    try check(abs(after.width + other.width - area.width) <= 2, "widths \(after.width) + \(other.width) != \(area.width)")
    try check(abs(other.minX - after.maxX) <= 2, "stand-in starts at \(other.minX), board ends at \(after.maxX)")
}

test("docking", "dragging the stand-in's left edge makes the board narrower") {
    let area = usableArea()
    let before = board().panel
    let other = standInWindow()
    try drag(from: CGPoint(x: other.minX + 1, y: other.midY), to: CGPoint(x: other.minX - 99, y: other.midY))
    _ = waitFor(3) { abs(board().panel.width + standInWindow().width - area.width) <= 2 && board().panel.width < before.width - 50 }
    let after = board().panel, now = standInWindow()
    try check(after.width < before.width - 50, "board width went \(before.width) -> \(after.width) after the stand-in grew 100 pt")
    try check(abs(after.width + now.width - area.width) <= 2, "widths \(after.width) + \(now.width) != \(area.width)")
}

// A drag can be over in a tenth of a second, or stop and be held. Each of these once left the two windows apart,
// because the board stopped listening for a fixed 0.3 s after it moved the other window.
func boardEdgeDrag(_ name: String, by distance: CGFloat, steps: Int, stepPause: Double, hold: Double) {
    test("docking", name) {
        let area = usableArea()
        let before = board().panel
        try drag(from: CGPoint(x: before.maxX - 1, y: before.midY), to: CGPoint(x: before.maxX - 1 + distance, y: before.midY),
                 steps: steps, stepPause: stepPause, hold: hold)
        _ = waitFor(3) { abs(board().panel.width - before.width - distance) <= 4 && abs(board().panel.width + standInWindow().width - area.width) <= 2 }
        let after = board().panel, other = standInWindow()
        try check(abs(after.width - before.width - distance) <= 4, "board width went \(before.width) -> \(after.width) after a \(distance) pt drag")
        try check(abs(after.width + other.width - area.width) <= 2, "widths \(after.width) + \(other.width) != \(area.width)")
        try check(abs(other.minX - after.maxX) <= 2, "stand-in starts at \(other.minX), board ends at \(after.maxX)")
    }
}
boardEdgeDrag("a quick drag of the board's edge, let go at once, takes the stand-in with it", by: 90, steps: 4, stepPause: 0.02, hold: 0.02)
boardEdgeDrag("a quick drag of the board's edge, then held, stays where it was dragged", by: -90, steps: 4, stepPause: 0.02, hold: 0.7)

func standInEdgeDrag(_ name: String, by distance: CGFloat, steps: Int, stepPause: Double, hold: Double) {
    test("docking", name) {
        let area = usableArea()
        let before = board().panel
        let other = standInWindow()
        try drag(from: CGPoint(x: other.minX + 1, y: other.midY), to: CGPoint(x: other.minX + 1 + distance, y: other.midY),
                 steps: steps, stepPause: stepPause, hold: hold)
        _ = waitFor(3) { abs(board().panel.width - before.width - distance) <= 4 && abs(board().panel.width + standInWindow().width - area.width) <= 2 }
        let after = board().panel, now = standInWindow()
        try check(abs(after.width - before.width - distance) <= 4, "board width went \(before.width) -> \(after.width) after the stand-in's edge moved \(distance) pt")
        try check(abs(after.width + now.width - area.width) <= 2, "widths \(after.width) + \(now.width) != \(area.width)")
        try check(abs(now.minX - after.maxX) <= 2, "stand-in starts at \(now.minX), board ends at \(after.maxX)")
    }
}
standInEdgeDrag("a quick drag of the stand-in's left edge, let go at once, takes the board with it", by: 90, steps: 4, stepPause: 0.02, hold: 0.02)
standInEdgeDrag("a quick drag of the stand-in's left edge, then held, takes the board with it", by: -90, steps: 4, stepPause: 0.02, hold: 0.7)

// Front-to-back position of a window among normal-layer windows on screen (0 = frontmost), or nil.
func stackIndex(_ match: ([String: Any]) -> Bool) -> Int? {
    let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    return list.filter { ($0[kCGWindowLayer as String] as? Int) == 0 }.firstIndex(where: match)
}

test("docking", "another app in front covers the board without hiding it, and the stand-in brings it back on top") {
    allowedFront.insert("com.apple.finder")
    // Opening a folder brings Finder forward with a window, which works even when Finder had none open.
    NSWorkspace.shared.open(URL(fileURLWithPath: demoDir))
    try check(waitFor(3) { frontId() == "com.apple.finder" }, "Finder never came to the front")
    let number = board().raw["windowNumber"] as? Int ?? -1
    func boardIndex() -> Int? { stackIndex { ($0[kCGWindowNumber as String] as? Int) == number } }
    func finderIndex() -> Int? { stackIndex { ($0[kCGWindowOwnerName as String] as? String) == "Finder" } }
    try check(waitFor(3) { board().visible && boardIndex() != nil }, "the board left the screen when Finder came forward")
    try check(waitFor(3) { (finderIndex() ?? Int.max) < (boardIndex() ?? -1) },
              "Finder's window is not above the board (finder \(String(describing: finderIndex())), board \(String(describing: boardIndex())))")
    try focusStandIn()
    try check(waitFor(3) { board().visible }, "the board wasn't showing with the stand-in")
    try check(waitFor(3) { (boardIndex() ?? Int.max) < (finderIndex() ?? Int.max) }, "the board stayed under Finder after the stand-in came back")
}

// Clicking and where the keyboard goes

test("focus", "clicking a chat opens it and the keyboard stays with the stand-in") {
    let row = board().rows[min(2, board().rows.count - 1)]
    let opened = openedLinks().count
    try click(center(row.frame))
    try check(waitFor(2) { openedLinks().count > opened }, "no link was opened for \(row.title)")
    try check(openedLinks().last?.hasSuffix(row.localId) == true, "opened \(openedLinks().last ?? "") for \(row.localId)")
    try assertTypingGoesToStandIn("after clicking a chat")
}

test("focus", "clicking an empty spot on the board leaves the keyboard with the stand-in") {
    try click(blankSpot())
    try assertTypingGoesToStandIn("after clicking an empty spot")
}

// The bug Mo found on 2026-11-06: after a search, a click on the board kept the keyboard.
test("focus", "after a search, a click on an empty spot gives the keyboard back") {
    try command("f")
    try check(waitFor(2) { board().isSearching }, "Cmd+F didn't open the search")
    try press(.escape)
    try check(waitFor(2) { !board().isSearching }, "Escape didn't close the search")
    try click(blankSpot())
    try assertTypingGoesToStandIn("after a search and a click on the board")
}

test("focus", "a click inside the open search box keeps the keyboard on the board") {
    try command("f")
    try check(waitFor(2) { board().isSearching }, "Cmd+F didn't open the search")
    guard let field = board().control("searchField") else { throw Failure(message: "the board didn't report its search box") }
    let mark = standInMark()
    try click(center(field))
    try check(board().isSearching, "clicking the search box closed the search")
    try type("bak")
    try check(waitFor(2) { board().query == "bak" }, "the search box has \"\(board().query)\" after typing bak")
    try check(typedSince(mark).isEmpty, "the stand-in also got \"\(typedSince(mark))\"")
}

// Search

test("search", "Cmd+F opens the board's search, not the stand-in's Find") {
    let mark = standInMark()
    try command("f")
    try check(waitFor(2) { board().isSearching }, "the search didn't open")
    try check(!standInSince(mark).contains { $0.event == "find" || $0.value == "cmd+f" }, "the stand-in saw Cmd+F too")
}

test("search", "typing filters to the matching chats only") {
    let all = board().rows
    let expected = all.filter { $0.title.lowercased().contains("client") }.map(\.id)
    try check(expected.count >= 2 && expected.count < all.count, "demo data should have some, not all, client chats")
    try command("f")
    try type("client")
    try check(waitFor(2) { board().query == "client" }, "the search box has \"\(board().query)\"")
    let shown = board().rows
    try check(Set(shown.map(\.id)) == Set(expected), "showing \(shown.map(\.title)), expected \(expected.count) client chats")
    try check(shown.allSatisfy { $0.depth == 0 }, "matches should be drawn flat")
}

test("search", "down arrow and Return open the second match, then the keyboard goes back") {
    try command("f")
    try type("client")
    _ = waitFor(2) { board().query == "client" }
    let shown = board().rows
    try check(shown.count >= 2, "need two matches, got \(shown.count)")
    try check(board().selected == 0, "the first match should start selected, got \(board().selected)")
    try press(.down)
    try check(waitFor(2) { board().selected == 1 }, "down arrow left the selection at \(board().selected)")
    let opened = openedLinks().count
    try press(.returnKey)
    try check(waitFor(2) { openedLinks().count > opened }, "Return opened nothing")
    try check(openedLinks().last?.hasSuffix(shown[1].localId) == true, "opened \(openedLinks().last ?? "") instead of \(shown[1].localId)")
    try check(waitFor(2) { !board().isSearching }, "the search stayed open after opening a chat")
    try assertTypingGoesToStandIn("after opening a chat from the search")
}

test("search", "Escape closes the search and gives the keyboard back") {
    try command("f")
    try type("dog")
    _ = waitFor(2) { board().query == "dog" }
    try press(.escape)
    try check(waitFor(2) { !board().isSearching }, "Escape left the search open")
    try check(board().rows.count > 2, "the full list didn't come back")
    try assertTypingGoesToStandIn("after Escape")
}

test("search", "Cmd+F a second time opens the stand-in's own Find") {
    try command("f")
    try check(waitFor(2) { board().isSearching }, "the first Cmd+F didn't open the search")
    let mark = standInMark()
    try command("f")
    try check(waitFor(3) { standInSince(mark).contains { $0.event == "find" } }, "the stand-in's Find never opened")
    try check(!board().isSearching, "the board's search stayed open")
}

test("search", "a search that matches nothing shows no chats") {
    try command("f")
    try type("zzqq")
    try check(waitFor(2) { board().query == "zzqq" }, "the search box has \"\(board().query)\"")
    try check(board().rows.isEmpty, "showing \(board().rows.map(\.title)) for zzqq")
}

test("search", "the magnifier opens the search and typing goes into it") {
    guard let button = board().control("searchButton") else { throw Failure(message: "the board didn't report its search button") }
    let mark = standInMark()
    try click(center(button))
    try check(waitFor(2) { board().isSearching }, "clicking the magnifier didn't open the search")
    try type("yoga")
    try check(waitFor(2) { board().query == "yoga" }, "the search box has \"\(board().query)\" after typing yoga")
    try check(typedSince(mark).isEmpty, "the stand-in also got \"\(typedSince(mark))\"")
}

test("search", "rows can't be dragged into a new order while searching") {
    let order = savedOrder()
    try command("f")
    try check(waitFor(2) { board().isSearching }, "the search didn't open")
    let rows = board().rows.filter { $0.depth == 0 }
    try check(rows.count >= 3, "need three chats on screen")
    try drag(from: center(rows[0].frame), to: CGPoint(x: rows[2].frame.midX, y: rows[2].frame.maxY + 3))
    try check(savedOrder() == order, "the saved order changed during a search")
}

test("search", "with the board hidden from its menu, Cmd+F goes to the stand-in") {
    try toggleBoardFromMenu()
    try check(waitFor(3) { !board().visible }, "the menu's Show or hide didn't hide the board")
    defer { try? toggleBoardFromMenu(); _ = waitFor(3) { board().visible } }
    try focusStandIn()
    let mark = standInMark()
    try command("f")
    try check(waitFor(2) { standInSince(mark).contains { $0.event == "find" } }, "the stand-in's Find didn't open")
    try check(!board().isSearching, "the hidden board opened its search")
    try focusStandIn()
    try check(!board().visible, "the board came back on its own after being hidden from the menu")
}

// Presses the board's menu bar item, then its "Show or hide Chat Board" entry.
func toggleBoardFromMenu() throws {
    guard let app = appElement(boardId), let extras = attribute(app, "AXExtrasMenuBar"),
          let items = attribute(extras as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement], let item = items.first
    else { throw Failure(message: "the board's menu bar item wasn't found") }
    AXUIElementPerformAction(item, kAXPressAction as CFString)
    pause(0.4)
    func find(_ element: AXUIElement, _ depth: Int) -> AXUIElement? {
        if depth > 4 { return nil }
        if (attribute(element, kAXTitleAttribute) as? String) == "Show or hide Chat Board" { return element }
        for child in (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
            if let found = find(child, depth + 1) { return found }
        }
        return nil
    }
    guard let entry = find(item, 0) else {
        AXUIElementPerformAction(item, kAXCancelAction as CFString)
        throw Failure(message: "the menu's Show or hide entry wasn't found")
    }
    AXUIElementPerformAction(entry, kAXPressAction as CFString)
    pause(0.4)
}

// Cmd+D

test("dictation", "Cmd+D presses the stand-in's microphone instead of passing through") {
    let mark = standInMark()
    try command("d")
    try check(waitFor(2) { standInSince(mark).contains { $0.event == "mic" } }, "the microphone wasn't pressed")
    try check(!standInSince(mark).contains { $0.value == "cmd+d" }, "Cmd+D also reached the stand-in")
}

test("dictation", "with no microphone button, Cmd+D passes through to the stand-in") {
    try startStandIn(mic: false)
    defer { try? startStandIn(mic: true) }
    _ = waitFor(3) { board().visible }
    let mark = standInMark()
    try command("d")
    try check(waitFor(2) { standInSince(mark).contains { $0.value == "cmd+d" } }, "Cmd+D never reached the stand-in")
    try check(!standInSince(mark).contains { $0.event == "mic" }, "a microphone that isn't there was pressed")
}

// Ordering

test("order", "dragging a chat down moves it, and the order survives a restart") {
    // Dragging reorders within one section, so pick three loose chats that share one.
    let containers = savedLayout().containers
    let parents = board().rows.filter { $0.depth == 0 }
    let shared = Dictionary(grouping: parents) { containers[$0.id] ?? "" }.values.first { $0.count >= 3 }
    guard let shared else { throw Failure(message: "need three loose chats in one section") }
    let moving = shared[0], below = shared[2]
    try drag(from: center(moving.frame), to: CGPoint(x: below.frame.midX, y: below.frame.maxY + 4))
    let order = savedOrder()
    guard let moved = order.firstIndex(of: moving.id), let anchor = order.firstIndex(of: below.id) else {
        throw Failure(message: "the saved order is missing the dragged chats")
    }
    try check(moved > anchor, "\(moving.title) should now be after \(below.title)")
    let shownBefore = board().rows.map(\.id)
    try startBoard()
    try focusStandIn()
    try check(waitFor(3) { board().rows.map(\.id) == shownBefore }, "the order changed after restarting the board")
}

// Rests the pointer down each row until one opens its last reply; only the line under a title does.
func restUntilCardOpens() throws -> (row: Row, at: CGPoint) {
    // Off every row first: a clicked row stays quiet until the pointer has left it.
    mouse(.mouseMoved, center(standInWindow()))
    pause(0.3)
    let list = board().panel
    for row in board().rows where list.contains(row.frame) {
        for part in [0.5, 0.65, 0.8] {
            let spot = CGPoint(x: row.frame.minX + row.frame.width * 0.3, y: row.frame.minY + row.frame.height * part)
            try guardPointer(spot)
            mouse(.mouseMoved, CGPoint(x: spot.x - 2, y: spot.y))
            pause(0.05)
            mouse(.mouseMoved, spot)
            if waitFor(0.9, { board().hoverCard == row.id }) { return (row, spot) }
        }
    }
    throw Failure(message: "no row opened its last reply when the pointer rested on it")
}

test("order", "the last reply card goes away while a chat is dragged, and opens again after") {
    let (row, spot) = try restUntilCardOpens()
    var during: [String] = []
    var wasDragging = false
    // Down over the rows below, held there, then back to where it started so the order stays.
    try dragHolding(from: spot, hold: CGPoint(x: spot.x, y: spot.y + 90), seconds: 1.0) {
        for _ in 0..<4 {
            let now = board()
            wasDragging = wasDragging || now.dragging
            if !now.hoverCard.isEmpty { during.append(now.hoverCard) }
        }
        return spot
    }
    try check(wasDragging, "dragging \(row.title) never started a drag")
    try check(during.isEmpty, "the last reply stayed open while \(row.title) was dragged")
    try check(!board().dragging, "the drag never ended")
    _ = try restUntilCardOpens()
}

test("order", "a click closes the last reply card, and it stays closed until the pointer leaves the row") {
    let (row, spot) = try restUntilCardOpens()
    try click(spot)
    try check(!waitFor(1.5) { !board().hoverCard.isEmpty }, "the last reply was open after clicking \(row.title)")
    // A small move on the same row is not a new visit.
    mouse(.mouseMoved, CGPoint(x: spot.x + 12, y: spot.y))
    try check(!waitFor(1.2) { !board().hoverCard.isEmpty }, "the last reply came back without leaving \(row.title)")
    _ = try restUntilCardOpens()
}

test("order", "the right-click menu closes the last reply card, and it stays closed while the menu is open") {
    let (row, spot) = try restUntilCardOpens()
    try rightClick(spot)
    try check(waitFor(2) { board().menuOpen }, "right-clicking \(row.title) opened no menu")
    var seen = ""
    for _ in 0..<6 { let now = board().hoverCard; if !now.isEmpty { seen = now }; pause(0.1) }
    try press(.escape)
    try check(waitFor(2) { !board().menuOpen }, "Escape didn't close the menu")
    try check(seen.isEmpty, "the last reply was open behind the menu of \(row.title)")
    try check(!waitFor(1.2) { !board().hoverCard.isEmpty }, "the last reply popped open when the menu closed")
    _ = try restUntilCardOpens()
}

// Archive and notices

// Changes a made-up chat's record the way Claude does once it has carried something out, and puts it back after.
func editRecord(_ localId: String, _ change: (inout [String: Any]) -> Void) throws {
    let path = demoDir + "/records/demo/\(localId).json"
    guard var record = json(path) else { throw Failure(message: "no record for \(localId)") }
    change(&record)
    try JSONSerialization.data(withJSONObject: record).write(to: URL(fileURLWithPath: path), options: .atomic)
}
func setArchived(_ row: Row, _ archived: Bool) throws { try editRecord(row.localId) { $0["isArchived"] = archived } }
func isListed(_ row: Row) -> Bool { board().rows.contains { $0.id == row.id } }
// Lists made-up chats again, but only after the board's 3-second refresh has seen them archived. Put back sooner, the
// board never learns the archive worked and says so 15 seconds later, in the middle of another test.
func unarchive(_ rows: [Row]) {
    pause(4)
    for row in rows { try? setArchived(row, false) }
    _ = waitFor(6) { rows.allSatisfy(isListed) }
}

// Archiving goes through Claude's own window: its "More options for <title>" button, then Archive in that menu.
test("archive", "Archive from the right-click menu presses Archive in Claude's menu for that chat and says so") {
    let row = board().rows.first { $0.depth == 0 }!
    try startStandIn(chats: [row.title])
    defer { try? startStandIn() }
    try focusStandIn()
    let logged = standInEvents().count
    try rightClick(center(board().rows.first { $0.id == row.id }!.frame))
    try pressMenuItem("Archive")
    try check(waitFor(8) { standInEvents().dropFirst(logged).contains { $0.event == "archive" && $0.value == row.title } },
              "the stand-in's Archive item was never pressed for \(row.title)")
    try setArchived(row, true)
    defer { unarchive([row]) }
    try check(waitFor(3) { board().notice == "Archived \(row.title)." }, "the notice says \"\(board().notice)\"")
    try check(!waitFor(17) { isListed(row) || board().notice.hasPrefix("Claude didn't") }, "the archived chat came back")
}

test("archive", "two chats archived one right after the other both leave at once, and both are archived in Claude") {
    let rows = Array(board().rows.filter { $0.depth == 0 }.prefix(2))
    try startStandIn(chats: rows.map(\.title))
    defer { try? startStandIn() }
    try focusStandIn()
    let logged = standInEvents().count
    defer { unarchive(rows) }
    for row in rows {
        try rightClick(center(board().rows.first { $0.id == row.id }!.frame))
        try pressMenuItem("Archive")
        try check(waitFor(1) { !isListed(row) }, "\(row.title) was still listed a second after Archive")
    }
    for row in rows {
        try check(waitFor(10) { standInEvents().dropFirst(logged).contains { $0.event == "archive" && $0.value == row.title } },
                  "the Archive item was never pressed for \(row.title)")
        try setArchived(row, true)
    }
}

test("archive", "a chat Claude says it archived but still lists comes back after 15 seconds, and the board says so") {
    let row = board().rows.first { $0.depth == 0 }!
    let order = board().rows.map(\.id)
    try startStandIn(chats: [row.title])
    defer { try? startStandIn() }
    try focusStandIn()
    try rightClick(center(board().rows.first { $0.id == row.id }!.frame))
    try pressMenuItem("Archive")
    try check(waitFor(1) { !isListed(row) }, "\(row.title) was still listed a second after Archive")
    try check(waitFor(24) { isListed(row) }, "\(row.title) never came back")
    try check(board().notice == "Claude didn't archive \(row.title). Try it from Claude's sidebar.", "the notice says \"\(board().notice)\"")
    try check(board().rows.map(\.id) == order, "it came back somewhere else")
}

// Mo, 2026-12-14: archiving a regular chat left Claude on it. A chat missing from Claude's sidebar is opened to
// reach its header's menu, and after a good archive the board goes back to the chat that was open before.
test("archive", "a chat that has to be opened to archive it goes back to the chat that was open before") {
    let rows = board().rows.filter { $0.depth == 0 }
    let (was, row) = (rows[0], rows[1])
    let before = openedLinks().count
    try click(center(was.frame))
    try check(waitFor(2) { openedLinks().count > before }, "clicking \(was.title) opened nothing")
    let wasLink = openedLinks().last!
    try startStandIn(chatsOnOpen: [row.title])
    defer { try? startStandIn() }
    let logged = standInEvents().count
    let opened = openedLinks().count
    try rightClick(center(board().rows.first { $0.id == row.id }!.frame))
    try pressMenuItem("Archive")
    try check(waitFor(12) { standInEvents().dropFirst(logged).contains { $0.event == "archive" && $0.value == row.title } },
              "the Archive item was never pressed for \(row.title)")
    try setArchived(row, true)
    defer { unarchive([row]) }
    try check(waitFor(3) { board().notice == "Archived \(row.title)." }, "the notice says \"\(board().notice)\"")
    try check(waitFor(3) { openedLinks().count >= opened + 2 }, "links opened: \(openedLinks().dropFirst(opened))")
    let links = Array(openedLinks().dropFirst(opened))
    try check(links.first != wasLink, "it never opened \(row.title) to archive it: \(links)")
    try check(links.last == wasLink, "it didn't go back to \(was.title) (\(wasLink)): \(links)")
}

test("archive", "a chat Claude doesn't show is not archived, and the board says so") {
    let order = board().rows.map(\.id)
    let row = board().rows.filter { $0.depth == 0 }[1]
    let logged = standInEvents().count
    try rightClick(center(row.frame))
    try pressMenuItem("Archive")
    try check(waitFor(1) { !isListed(row) }, "\(row.title) was still listed a second after Archive")
    try check(waitFor(12) { board().notice == "Couldn't archive \(row.title): Claude doesn't show that chat." },
              "after 12 s the notice says \"\(board().notice)\"")
    try check(!standInEvents().dropFirst(logged).contains { $0.event == "archive" }, "something was archived anyway")
    try check(waitFor(1) { board().rows.map(\.id) == order }, "its row didn't come back to the same place")
}

// "Detach to top level" is carried out by an open chat's mod; here the test answers the board's request itself.
func detachSideChat() throws -> (row: Row, order: [String]) {
    let order = board().rows.map(\.id)
    guard let row = board().rows.first(where: { $0.depth > 0 }) else { throw Failure(message: "no side chat on the board") }
    _ = try scrollIntoView(row.title) { board().rows.first { $0.id == row.id }?.frame }
    try rightClick(center(board().rows.first { $0.id == row.id }!.frame))
    try pressMenuItem("Detach to top level")
    try check(waitFor(1) { board().rows.first { $0.id == row.id }?.depth == 0 }, "\(row.title) was still under its parent a second later")
    return (row, order)
}
func answerDetach(_ row: Row, _ text: String) throws {
    let base = shareDir + "/requests/detach-\(row.localId)"
    try check(FileManager.default.fileExists(atPath: base + ".json"), "the board left no request for \(row.title)")
    try JSONSerialization.data(withJSONObject: ["text": text]).write(to: URL(fileURLWithPath: base + ".result.json"), options: .atomic)
}

test("archive", "a side chat Claude refuses to detach moves out at once, then goes back under its parent") {
    let (row, order) = try detachSideChat()
    try answerDetach(row, "Couldn't detach \(row.title): no.")
    try check(waitFor(6) { board().notice == "Couldn't detach \(row.title): no." }, "the notice says \"\(board().notice)\"")
    try check(waitFor(1) { board().rows.map(\.id) == order }, "the board didn't go back to how it was")
    try check(board().rows.first { $0.id == row.id }?.depth == row.depth, "\(row.title) isn't back under its parent")
}

test("archive", "a detached side chat moves out at once and stays out") {
    let (row, _) = try detachSideChat()
    try answerDetach(row, "Detached.")
    try editRecord(row.localId) { $0["lineageDetached"] = true }
    defer { try? editRecord(row.localId) { $0["lineageDetached"] = nil }; pause(4) }
    try check(!waitFor(20) { board().rows.first { $0.id == row.id }?.depth != 0 }, "\(row.title) went back under its parent")
}

// How many menu windows the board has on screen, read from the window server rather than accessibility, so a
// menu that is up but not yet readable can be told apart from no menu at all.
func boardMenuWindows() -> Int {
    guard let pid = running(boardId)?.processIdentifier,
          let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return -1 }
    return windows.filter {
        ($0[kCGWindowOwnerPID as String] as? Int32) == pid && (($0[kCGWindowLayer as String] as? Int) ?? 0) >= Int(CGWindowLevelForKey(.popUpMenuWindow))
    }.count
}

// Presses an item of the context menu the board has open.
func pressMenuItem(_ title: String) throws {
    guard let app = appElement(boardId) else { throw Failure(message: "the board isn't running") }
    func find(_ element: AXUIElement, _ depth: Int) -> AXUIElement? {
        if depth > 6 { return nil }
        if (attribute(element, kAXRoleAttribute) as? String) == (kAXMenuItemRole as String),
           (attribute(element, kAXTitleAttribute) as? String) == title { return element }
        for child in (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
            if let found = find(child, depth + 1) { return found }
        }
        return nil
    }
    var item: AXUIElement?
    _ = waitFor(2) { item = find(app, 0); return item != nil }
    guard let item else {
        throw Failure(message: "the right-click menu has no \(title) item (\(boardMenuWindows()) menu windows of the board on screen)")
    }
    AXUIElementPerformAction(item, kAXPressAction as CFString)
    pause(0.5)
}

// Sections and project groups

func openFirstCard() throws -> String {
    guard let arrow = board().hit("open:") else { throw Failure(message: "no project card with a right arrow on the board") }
    try click(center(arrow.frame))
    let id = String(arrow.key.dropFirst(5))
    try check(waitFor(3) { board().openGroup == id }, "clicking the right arrow didn't open its project")
    return id
}

// A click on the card itself (its name, away from the chats inside) folds it in place and never opens the page.
test("groups", "clicking a card folds it and opens it again, without leaving the board") {
    guard let card = board().hit("group:") else { throw Failure(message: "no project card on the board") }
    let id = String(card.key.dropFirst(6))
    let wasFolded = savedFolded().contains(id)
    try click(onName(card.frame))
    try check(waitFor(3) { savedFolded().contains(id) != wasFolded }, "clicking the card didn't fold or open it")
    try check(board().openGroup.isEmpty, "clicking the card opened its project page")
    guard let again = board().hit("group:" + id) else { throw Failure(message: "the card left the board") }
    try click(onName(again.frame))
    try check(waitFor(3) { savedFolded().contains(id) == wasFolded }, "a second click didn't put the card back")
}

test("groups", "clicking the title of a chat with side chats opens and folds them, and going to it never folds them") {
    // Which side chats show: the depth 1 rows right under the parent's row.
    func kids(_ id: String) -> Int {
        let rows = board().rows
        guard let at = rows.firstIndex(where: { $0.id == id }) else { return -1 }
        return rows[(at + 1)...].prefix { $0.depth > 0 }.count
    }
    func clickRow(_ id: String) throws {
        let opened = openedLinks().count
        guard let row = board().rows.first(where: { $0.id == id }) else { throw Failure(message: "the chat left the board") }
        try click(center(try scrollIntoView(row.title) { board().rows.first { $0.id == id }?.frame }))
        try check(waitFor(2) { openedLinks().count > opened }, "clicking \(row.title) didn't open it")
        try check(openedLinks().last?.hasSuffix(row.localId) == true, "opened \(openedLinks().last ?? "") for \(row.title)")
        pause(0.5)
    }
    guard let family = board().hit("family:") else { throw Failure(message: "no chat with side chats on the board") }
    let id = String(family.key.dropFirst(7))
    guard let other = board().rows.first(where: { $0.depth == 0 && board().hits["family:" + $0.id] == nil }) else {
        throw Failure(message: "no chat without side chats on the board")
    }
    let shownBefore = kids(id) > 0
    try clickRow(other.id)
    if !shownBefore { try clickRow(id); try check(kids(id) > 0, "clicking the title didn't show the side chats"); try clickRow(other.id) }
    try clickRow(id)
    try check(kids(id) > 0, "going to the chat folded its side chats")
    try clickRow(id)
    try check(kids(id) == 0, "a click on the title of the open chat didn't fold its side chats")
    try clickRow(id)
    try check(kids(id) > 0, "another click didn't show them again")
    try clickRow(id)
    try clickRow(other.id)
    try clickRow(id)
    try check(kids(id) > 0, "going to a folded chat didn't show its side chats")
    if !shownBefore { try clickRow(id) }
}

test("groups", "the right arrow opens its project, and the banner goes back") {
    let before = board().rows.count
    _ = try openFirstCard()
    try check(board().rows.count != before, "the rows didn't change when the project opened")
    try check(board().rows.allSatisfy { !$0.frame.isNull }, "a row of the project has no frame")
    guard let banner = board().hit("home:banner") else { throw Failure(message: "no banner on the project page") }
    try click(center(banner.frame))
    try check(waitFor(3) { board().openGroup.isEmpty }, "the banner didn't go back to all chats")
}

test("groups", "a breadcrumb part also goes back") {
    _ = try openFirstCard()
    guard let crumb = board().hit("home:crumb-all") else { throw Failure(message: "no breadcrumb on the project page") }
    try click(center(crumb.frame))
    try check(waitFor(3) { board().openGroup.isEmpty }, "the breadcrumb didn't go back to all chats")
}

// The board has no tag sections since 5765673 (Mo, 2026-11-14: "just projects"): chats sit loose on the board or in a
// project card. These tests use that shape.

// A point on a card's name line: inside the card, away from the chats shown in it and its right arrow.
func onName(_ card: CGRect) -> CGPoint { CGPoint(x: card.minX + 50, y: card.minY + 14) }

func groupName(_ id: String) -> String {
    ((json(shareDir + "/layout.json")?["groups"] as? [String: [String: Any]])?[id]?["name"] as? String) ?? ""
}

// The middle of what a drop on this chat is measured against. A chat with side chats is one card with them, and the
// middle of its own row sits right on the line between joining it and going above it.
func dropCenter(_ row: Row) -> CGPoint { center(board().hits["family:" + row.id] ?? row.frame) }

// Chats loose on the board (not in a card), top to bottom.
func looseOnBoard() -> [Row] {
    let containers = savedLayout().containers
    return board().rows.filter { $0.depth == 0 && containers[$0.id] == "top" }
}

// The pencil beside a card's name shows while the pointer is on the card, so the pointer goes there first.
test("groups", "the pencil on a card edits its name in place, and the keyboard goes back to Claude") {
    guard let card = board().hit("group:") else { throw Failure(message: "no project card on the board") }
    let id = String(card.key.dropFirst(6)), old = groupName(id), wasFolded = savedFolded().contains(id)
    let titles = Set(board().rows.map(\.title))
    mouse(.mouseMoved, onName(card.frame)); pause(0.4)
    guard let pencil = board().hit("rename:" + id) else { throw Failure(message: "no pencil on the card") }
    try click(center(pencil.frame))
    try check(waitFor(3) { board().hit("editing:group:" + id) != nil && board().typingInField }, "the card's name didn't turn into a field")
    let before = board(); let start = "at first key=\(before.panelIsKey) field=\(before.typingInField) text=\(before.editText)"
    try type("zz"); pause(0.3)
    let after = board(); let seen = start + ", after typing key=\(after.panelIsKey) field=\(after.typingInField) text=\(after.editText)"
    // A click in the field stays in the field.
    if let field = board().hit("editing:group:" + id) { try click(center(field.frame)) }
    try check(board().hit("editing:group:" + id) != nil, "a click in the field closed it")
    try press(.returnKey)
    try check(waitFor(3) { groupName(id) != old && groupName(id).contains("zz") }, "the name is still \(groupName(id)); \(seen)")
    try check(savedFolded().contains(id) == wasFolded, "renaming folded or opened the card")
    try check(Set(board().rows.map(\.title)) == titles, "renaming the group changed its chats' titles")
    try assertTypingGoesToStandIn("after renaming a group")
}

test("groups", "Rename group from the right-click menu, then Esc, changes nothing") {
    guard let card = board().hit("group:") else { throw Failure(message: "no project card on the board") }
    let id = String(card.key.dropFirst(6)), old = groupName(id)
    try rightClick(onName(card.frame))
    try pressMenuItem("Rename group")
    try check(waitFor(3) { board().hit("editing:group:" + id) != nil && board().typingInField }, "the card's name didn't turn into a field")
    let before = board(); let start = "at first key=\(before.panelIsKey) field=\(before.typingInField) text=\(before.editText)"
    try type("zz"); pause(0.3)
    let after = board(); let seen = start + ", after typing key=\(after.panelIsKey) field=\(after.typingInField) text=\(after.editText)"
    try press(.escape)
    try check(waitFor(3) { board().hit("editing:group:" + id) == nil }, "Esc didn't close the field")
    try check(groupName(id) == old, "Esc saved \(groupName(id)); \(seen)")
    try assertTypingGoesToStandIn("after cancelling a rename")
}

test("groups", "Rename chat puts the cursor in the chat's title, and Esc leaves it alone") {
    guard let row = board().rows.first else { throw Failure(message: "no chat on the board") }
    try rightClick(center(row.frame))
    try pressMenuItem("Rename chat")
    try check(waitFor(3) { board().typingInField }, "the title never got the cursor")
    try type("zz")
    try check(waitFor(2) { board().editText.contains("zz") }, "typing didn't reach the title")
    try press(.escape)
    try check(waitFor(3) { board().editText.isEmpty }, "Esc didn't close the field")
    try assertTypingGoesToStandIn("after cancelling a chat rename")
}

test("groups", "a project's own page renames it too") {
    let id = try openFirstCard()
    let old = groupName(id)
    guard let pencil = board().hit("rename:" + id) else { throw Failure(message: "no pencil on the project page") }
    mouse(.mouseMoved, center(pencil.frame)); pause(0.4)
    try click(center(pencil.frame))
    try check(waitFor(3) { board().hit("editing:group:" + id) != nil && board().typingInField }, "the name didn't turn into a field")
    let before = board(); let start = "at first key=\(before.panelIsKey) field=\(before.typingInField) text=\(before.editText)"
    try type("dd"); pause(0.3)
    let after = board(); let seen = start + ", after typing key=\(after.panelIsKey) field=\(after.typingInField) text=\(after.editText)"
    try press(.returnKey)
    try check(waitFor(3) { groupName(id) != old && groupName(id).contains("dd") }, "the name is still \(groupName(id)); \(seen)")
}

test("groups", "a folded card hides its chats, and opening it brings them back") {
    guard let card = board().hit("group:") else { throw Failure(message: "no project card on the board") }
    let id = String(card.key.dropFirst(6))
    let group = "group:" + id
    // Start from the card open, so its chats are on screen to count.
    if savedFolded().contains(id) {
        try click(onName(card.frame))
        guard waitFor(3, { !savedFolded().contains(id) }) else { throw Failure(message: "couldn't open the card to start") }
    }
    let rows = board().rows.count
    let inside = board().rows.filter { savedLayout().containers[$0.id] == group }.count
    try check(inside > 0, "the open card shows none of its chats")
    guard let open = board().hit(group) else { throw Failure(message: "the card left the board") }
    try click(onName(open.frame))
    try check(waitFor(3) { board().rows.count == rows - inside }, "the card's chats still show after folding it")
    guard let folded = board().hit(group) else { throw Failure(message: "the folded card left the board") }
    try click(onName(folded.frame))
    try check(waitFor(3) { board().rows.count == rows }, "the card's chats didn't come back")
}

test("groups", "Move to from the right-click menu moves a loose chat into a project") {
    guard let row = looseOnBoard().first, let card = board().hit("group:") else {
        throw Failure(message: "need a loose chat and a card")
    }
    let id = String(card.key.dropFirst(6))
    try rightClick(center(row.frame))
    try pressMenuItem("Move to")
    try pressMenuItem(groupName(id))
    try check(waitFor(3) { savedLayout().containers[row.id] == "group:" + id }, "\(row.title) is in \(savedLayout().containers[row.id] ?? "nothing"), not the card")
}

test("groups", "dropping a loose chat on a card adds it to that project") {
    guard let card = board().hit("group:"), let row = looseOnBoard().first else { throw Failure(message: "need a card and a loose chat") }
    // An open card's join zone is its middle, over its chats; its name line places the chat beside the card instead.
    try drag(from: center(row.frame), to: center(card.frame))
    let group = "group:" + card.key.dropFirst(6)
    try check(waitFor(3) { savedLayout().containers[row.id] == group }, "\(row.title) is in \(savedLayout().containers[row.id] ?? "nothing"), not the card")
}

test("groups", "dropping a loose chat on another loose chat makes a new group of the two") {
    guard looseOnBoard().count >= 2 else { throw Failure(message: "need two loose chats on the board") }
    // On a short screen the loose chats sit below the fold.
    _ = try scrollIntoView("the two loose chats") {
        let loose = looseOnBoard()
        return loose.count >= 2 ? loose[0].frame.union(loose[1].frame) : nil
    }
    let loose = looseOnBoard()
    let pair = [loose[0], loose[1]]
    try drag(from: center(pair[1].frame), to: dropCenter(pair[0]))
    try check(waitFor(3) {
        let now = savedLayout().containers
        return (now[pair[0].id] ?? "").hasPrefix("group:") && now[pair[0].id] == now[pair[1].id]
    }, "the two chats aren't in one new group (dragged \(pair[1].frame) to \(pair[0].frame), list ends at \(listBottom()); "
        + "now \(board().rows.filter { row in pair.contains { $0.id == row.id } }.map(\.frame)), in \(pair.map { savedLayout().containers[$0.id] ?? "-" }))")
}

test("groups", "dragging a chat out of its card to a spot outside everything takes it out of its project") {
    let containers = savedLayout().containers
    guard let row = board().rows.first(where: { $0.depth == 0 && (containers[$0.id] ?? "").hasPrefix("group:") }) else {
        throw Failure(message: "no chat showing inside a card")
    }
    let spot = emptySpot()
    try drag(from: center(row.frame), to: spot)
    try check(waitFor(3) { savedLayout().containers[row.id] == "top" }, "\(row.title) is in \(savedLayout().containers[row.id] ?? "nothing"), not the top level")
}

test("groups", "holding a dragged chat on the banner goes back to all chats, and the drop lands there") {
    _ = try openFirstCard()
    guard let row = board().rows.first(where: { $0.depth == 0 }), let banner = board().hit("home:banner") else {
        throw Failure(message: "need a chat and the banner on the project page")
    }
    try dragHolding(from: center(row.frame), hold: center(banner.frame), seconds: 1.2) {
        guard waitFor(2, { board().openGroup.isEmpty }) else { throw Failure(message: "holding on the banner didn't go back to all chats") }
        guard let anchor = looseOnBoard().first else { throw Failure(message: "no loose chat on the board to drop beside") }
        return CGPoint(x: anchor.frame.midX, y: anchor.frame.minY + 3)
    }
    try check(waitFor(3) { savedLayout().containers[row.id] == "top" }, "\(row.title) is in \(savedLayout().containers[row.id] ?? "nothing"), not the top level")
}

// The layout file as saved, for comparing the whole arrangement before and after.
func arrangement() -> String {
    let saved = savedLayout()
    return "\(saved.order) \(saved.containers.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })"
}

func pressHit(_ name: String) throws {
    guard let button = board().hits[name], !button.isNull else { throw Failure(message: "the board didn't report its \(name) button") }
    try click(center(button))
}

test("undo", "undo puts a dragged chat back, redo moves it again, and neither opens a chat or takes the keyboard") {
    guard let card = board().hit("group:"), let row = looseOnBoard().first else { throw Failure(message: "need a card and a loose chat") }
    let before = arrangement()
    let links = openedLinks().count
    try drag(from: center(row.frame), to: center(card.frame))
    let group = "group:" + card.key.dropFirst(6)
    try check(waitFor(3) { savedLayout().containers[row.id] == group }, "the drag itself didn't land")
    let after = arrangement()
    try pressHit("undo")
    try check(waitFor(3) { arrangement() == before }, "undo left \(arrangement()), not \(before)")
    try pressHit("redo")
    try check(waitFor(3) { arrangement() == after }, "redo left \(arrangement()), not \(after)")
    try pressHit("undo")
    try check(waitFor(3) { arrangement() == before }, "the second undo left \(arrangement())")
    try check(openedLinks().count == links, "pressing undo or redo opened a chat")
    try assertTypingGoesToStandIn("after undo")
}

test("undo", "folding a card isn't a step: undo reverses the move before it and leaves the card folded") {
    guard let card = board().hit("group:"), let row = looseOnBoard().first else { throw Failure(message: "need a card and a loose chat") }
    let id = String(card.key.dropFirst(6))
    let before = arrangement()
    try drag(from: center(row.frame), to: center(card.frame))
    try check(waitFor(3) { savedLayout().containers[row.id] == "group:" + id }, "the drag itself didn't land")
    guard let now = board().hits["group:" + id] else { throw Failure(message: "the card is gone") }
    let wasFolded = savedFolded().contains(id)
    try click(onName(now))
    try check(waitFor(3) { savedFolded().contains(id) != wasFolded }, "the card didn't fold")
    try pressHit("undo")
    try check(waitFor(3) { arrangement() == before }, "undo didn't reverse the move")
    try check(savedFolded().contains(id) != wasFolded, "undo changed the fold")
    guard let again = board().hits["group:" + id] else { throw Failure(message: "the card is gone") }
    try click(onName(again))
}

// Everything undo covers, as saved: where things sit, the pins, the priorities and the groups with their names.
func wholeLayout() -> String {
    guard let saved = json(shareDir + "/layout.json") else { return "" }
    let parts = ["top", "pinned", "priorities", "groups"].reduce(into: [String: Any]()) { $0[$1] = saved[$1] }
    let data = try? JSONSerialization.data(withJSONObject: parts, options: .sortedKeys)
    return data.map { String(decoding: $0, as: UTF8.self) } ?? ""
}

// Makes one change, then undoes, redoes and undoes it with the buttons, comparing the whole saved layout each time.
func undoRoundTrip(_ what: String, _ change: () throws -> Void) throws {
    let before = wholeLayout()
    try change()
    try check(waitFor(3) { wholeLayout() != before }, "\(what): nothing changed")
    pause(0.5)
    let after = wholeLayout()
    try pressHit("undo")
    try check(waitFor(3) { wholeLayout() == before }, "\(what): undo left something different")
    try pressHit("redo")
    try check(waitFor(3) { wholeLayout() == after }, "\(what): redo left something different")
    try pressHit("undo")
    try check(waitFor(3) { wholeLayout() == before }, "\(what): the second undo left something different")
}

func firstCard() throws -> (id: String, name: CGPoint) {
    guard let card = board().hit("group:") else { throw Failure(message: "no project card on the board") }
    return (String(card.key.dropFirst(6)), onName(card.frame))
}

test("undo", "pinning a card, from its menu") {
    try undoRoundTrip("pin") { try rightClick(try firstCard().name); try pressMenuItem("Pin to top") }
}

test("undo", "setting a card's priority, from its menu") {
    try undoRoundTrip("priority") { try rightClick(try firstCard().name); try pressMenuItem("Priority"); try pressMenuItem("High") }
}

test("undo", "ungrouping a card, from its menu") {
    try undoRoundTrip("ungroup") { try rightClick(try firstCard().name); try pressMenuItem("Ungroup") }
}

test("undo", "renaming a group in place") {
    try undoRoundTrip("rename group") {
        let card = try firstCard()
        try rightClick(card.name)
        try pressMenuItem("Rename group")
        try check(waitFor(3) { board().hit("editing:group:" + card.id) != nil && board().typingInField }, "the name didn't turn into a field")
        try type("zz"); pause(0.3)
        try press(.returnKey)
    }
}

// Cards inside a card (Mo, 2026-12-14). These run in order: the first makes the parent, the last breaks it up again.

// The cards inside a card, as saved.
func cardsIn(_ id: String) -> [String] {
    let group = (json(shareDir + "/layout.json")?["groups"] as? [String: [String: Any]])?[id]
    return (group?["items"] as? [[String: Any]] ?? []).compactMap { ($0["group"] as? [String: Any])?["_0"] as? String }
}
func parentCard() -> String? {
    ((json(shareDir + "/layout.json")?["groups"] as? [String: Any])?.keys).flatMap { $0.first { !cardsIn($0).isEmpty } }
}
// Cards on screen, top to bottom.
func cardHits() -> [(id: String, frame: CGRect)] {
    board().hits.filter { $0.key.hasPrefix("group:") && !$0.value.isNull }
        .map { (id: String($0.key.dropFirst(6)), frame: $0.value) }.sorted { $0.frame.minY < $1.frame.minY }
}
// A card's name line, scrolled into view. Not the whole card: an open one can be taller than the screen.
func cardFrame(_ id: String) throws -> CGRect {
    try scrollBoardToTop()
    return try scrollIntoView("the card \(groupName(id))") {
        board().hits["group:" + id].map { CGRect(x: $0.minX, y: $0.minY, width: $0.width, height: 28) }
    }
}
func setFolded(_ id: String, _ folded: Bool) throws {
    guard savedFolded().contains(id) != folded else { return }
    try click(onName(try cardFrame(id)))
    try check(waitFor(3) { savedFolded().contains(id) == folded }, "\(groupName(id)) didn't fold or open")
    pause(0.3)
}

test("nested", "dropping a card on the middle of another makes a parent card, and its name is ready to type") {
    // The later tests need a third card, and the made-up chats come with two: two loose chats make one.
    if cardHits().count < 3 {
        _ = try scrollIntoView("two loose chats") {
            let loose = looseOnBoard()
            return loose.count >= 2 ? loose[0].frame.union(loose[1].frame) : nil
        }
        let loose = looseOnBoard()
        try drag(from: center(loose[1].frame), to: dropCenter(loose[0]))
        try check(waitFor(3) { cardHits().count >= 3 }, "two loose chats didn't make a third card")
        try scrollBoardToTop()
    }
    let ids = cardHits().map(\.id)
    guard ids.count >= 3 else { throw Failure(message: "need three cards on the board, there are \(ids.count)") }
    let onto = ids[0], moved = ids[1]
    try setFolded(onto, true); try setFolded(moved, true)
    let chats = Set(savedOrder())
    guard let from = board().hits["group:" + moved], let to = board().hits["group:" + onto] else { throw Failure(message: "a card left the board") }
    try drag(from: onName(from), to: center(to))
    try check(waitFor(3) { parentCard().map(cardsIn) == [onto, moved] }, "no parent card holds the two cards")
    let parent = parentCard()!
    try check(waitFor(3) { board().hit("editing:group:" + parent) != nil && board().typingInField }, "the new card's name isn't ready to type")
    try type("pair"); try press(.returnKey)
    try check(waitFor(3) { groupName(parent).contains("pair") }, "the new card is called \(groupName(parent))")
    try check(Set(savedOrder()) == chats, "a chat got lost")
    try assertTypingGoesToStandIn("after naming the parent card")
}

test("nested", "the parent card outlives the board's next refreshes and a restart") {
    guard let parent = parentCard() else { throw Failure(message: "no parent card") }
    let inside = cardsIn(parent)
    pause(7)
    try check(cardsIn(parent) == inside, "the parent card changed on its own")
    quit(boardId)
    try startBoard()
    try check(waitFor(5) { board().hits["group:" + parent] != nil && cardsIn(parent) == inside }, "the parent card didn't come back")
}

test("nested", "a card inside the parent folds by itself, and folding the parent hides everything in it") {
    guard let parent = parentCard(), let inner = cardsIn(parent).first else { throw Failure(message: "no parent card") }
    try setFolded(inner, false)
    let chats = savedLayout().containers.filter { $0.value == "group:" + inner }.keys
    try check(waitFor(3) { board().rows.contains { chats.contains($0.id) } }, "the opened card shows none of its chats")
    try check(!savedFolded().contains(parent), "opening the inner card folded its parent")
    try setFolded(parent, true)
    try check(waitFor(3) { board().hits["group:" + inner] == nil && !board().rows.contains { chats.contains($0.id) } },
              "the folded parent still shows what it holds")
    try setFolded(parent, false); try setFolded(inner, true)
}

test("nested", "a card inside the parent opens its own page, and the path leads back to the parent") {
    guard let parent = parentCard(), let inner = cardsIn(parent).first else { throw Failure(message: "no parent card") }
    _ = try cardFrame(inner)
    guard let arrow = board().hits["open:" + inner] else { throw Failure(message: "no right arrow on the inner card") }
    try click(center(arrow))
    try check(waitFor(3) { board().openGroup == inner }, "the arrow didn't open the inner card's page")
    guard let crumb = board().hits["open:" + parent] else { throw Failure(message: "the path doesn't name the parent") }
    try click(center(crumb))
    try check(waitFor(3) { board().openGroup == parent }, "the path didn't lead to the parent's page")
}

test("nested", "a parent card dropped on another card never goes inside it") {
    guard let parent = parentCard() else { throw Failure(message: "no parent card") }
    let inside = cardsIn(parent)
    try setFolded(parent, true)
    guard let other = cardHits().first(where: { $0.id != parent }) else { throw Failure(message: "need a card outside the parent") }
    try setFolded(other.id, true)
    guard let from = board().hits["group:" + parent], let to = board().hits["group:" + other.id] else { throw Failure(message: "a card left the board") }
    try drag(from: onName(from), to: center(to))
    pause(0.5)
    try check(cardsIn(other.id).isEmpty && cardsIn(parent) == inside, "the parent went inside another card")
    try setFolded(parent, false)
}

test("nested", "a card dragged into the parent joins it, and dragged to a blank spot leaves it") {
    guard let parent = parentCard(), let inner = cardsIn(parent).first,
          let other = cardHits().map(\.id).first(where: { $0 != parent && !cardsIn(parent).contains($0) }) else {
        throw Failure(message: "need a parent and a card outside it")
    }
    for id in cardsIn(parent) + [other] { try setFolded(id, true) }
    try scrollBoardToTop()
    guard let from = board().hits["group:" + other], let to = board().hits["group:" + inner] else { throw Failure(message: "a card left the board") }
    try drag(from: onName(from), to: CGPoint(x: to.midX, y: to.minY + to.height * 0.75))
    try check(waitFor(3) { cardsIn(parent).contains(other) }, "the card didn't join the parent")
    let joined = try cardFrame(other)
    try drag(from: onName(joined), to: emptySpot())
    try check(waitFor(3) { !cardsIn(parent).contains(other) }, "the card didn't leave the parent")
}

test("nested", "dropping a chat on another in the same card makes a card inside it, and Ungroup undoes it") {
    guard let parent = parentCard() else { throw Failure(message: "no parent card") }
    // A card outside the parent with two chats or more showing.
    let containers = savedLayout().containers
    guard let holder = cardHits().map(\.id).first(where: { id in
        id != parent && !cardsIn(parent).contains(id) && containers.values.filter { $0 == "group:" + id }.count >= 2
    }) else { throw Failure(message: "need a card of two chats outside the parent") }
    try setFolded(holder, false)
    func inHolder() -> [Row] { board().rows.filter { $0.depth == 0 && containers[$0.id] == "group:" + holder } }
    _ = try scrollIntoView("two chats of the card") {
        let rows = inHolder()
        return rows.count >= 2 ? rows[0].frame.union(rows[1].frame) : nil
    }
    let rows = inHolder()
    try drag(from: center(rows[1].frame), to: dropCenter(rows[0]))
    try check(waitFor(3) { cardsIn(holder).count == 1 }, "no card was made inside the card")
    let inner = cardsIn(holder)[0]
    try check(waitFor(3) { board().hit("editing:group:" + inner) != nil && board().typingInField }, "the inner card's name isn't ready to type")
    try press(.escape)
    let now = savedLayout().containers
    try check(now[rows[0].id] == "group:" + inner && now[rows[1].id] == "group:" + inner, "the two chats aren't in the inner card")
    try rightClick(onName(try cardFrame(inner)))
    try pressMenuItem("Ungroup")
    try check(waitFor(3) { cardsIn(holder).isEmpty && savedLayout().containers[rows[0].id] == "group:" + holder }, "the chats didn't go back to the card")
}

test("nested", "Ungroup on the parent puts its cards back on the board, whole") {
    guard let parent = parentCard() else { throw Failure(message: "no parent card") }
    let inside = cardsIn(parent), containers = savedLayout().containers
    try rightClick(onName(try cardFrame(parent)))
    try pressMenuItem("Ungroup")
    try check(waitFor(3) { parentCard() == nil }, "the parent card is still there")
    try check(inside.allSatisfy { board().hits["group:" + $0] != nil }, "a card inside it left the board")
    for (chat, place) in containers where inside.contains(String(place.dropFirst(6))) {
        try check(savedLayout().containers[chat] == place, "a chat left its card")
    }
}

test("nested", "undo takes a new parent card apart, and redo makes it again") {
    try scrollBoardToTop()
    let ids = cardHits().map(\.id)
    guard ids.count >= 2 else { throw Failure(message: "need two cards on the board") }
    try setFolded(ids[0], true); try setFolded(ids[1], true)
    try scrollBoardToTop()
    try undoRoundTrip("combine cards") {
        guard let from = board().hits["group:" + ids[1]], let to = board().hits["group:" + ids[0]] else { throw Failure(message: "a card left the board") }
        try drag(from: onName(from), to: center(to))
        try check(waitFor(3) { parentCard().map(cardsIn) == [ids[0], ids[1]] }, "no parent card holds the two cards")
        try press(.escape)
    }
    try check(parentCard() == nil, "the parent card is still there after undo")
    // Open again, so the tests after these get back a list longer than the panel.
    for id in ids { try setFolded(id, false) }
}

test("config", "an unreadable config.json hides every chat and says so, and fixing it brings them back") {
    let path = shareDir + "/config.json"
    try "{ not json".write(toFile: path, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(atPath: path) }
    try check(waitFor(5) { board().rows.isEmpty }, "chats still showing with a broken config")
    try check(board().notice.contains("config.json can't be read"), "the notice says \"\(board().notice)\"")
    try FileManager.default.removeItem(atPath: path)
    try check(waitFor(5) { !board().rows.isEmpty }, "chats didn't come back once the config was fixed")
}

// Regular Claude chats and the selector (Chat / Code / Both). The made-up regular chats come from demo/make-demo.py.

func regularRows() -> [Row] { board().rows.filter { $0.id.hasPrefix("chat:") } }
func codeRows() -> [Row] { board().rows.filter { !$0.id.hasPrefix("chat:") } }

// How many regular chats the demo holds.
func demoRegularCount() -> Int {
    guard let data = FileManager.default.contents(atPath: demoDir + "/claude-chats.json"),
          let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return 0 }
    return rows.count
}

func show(_ which: String) throws {
    guard let segment = board().hits["view:" + which], !segment.isNull else {
        throw Failure(message: "the board didn't report its \(which) selector button")
    }
    try click(center(segment))
    try check(waitFor(3) { board().showing == which }, "clicking the \(which) button left the board showing \(board().showing)")
}

// Turns the scroll wheel over the board until `frame()` is inside the panel, for things below the fold.
func scrollIntoView(_ what: String, _ frame: () -> CGRect?) throws -> CGRect {
    let panel = board().panel
    for _ in 0..<40 {
        if let found = frame(), !found.isNull, found.minY > panel.minY + 90, found.maxY < listBottom() - 10 { return found }
        try guardPointer(CGPoint(x: panel.midX, y: panel.midY))
        mouse(.mouseMoved, CGPoint(x: panel.midX, y: panel.midY))
        CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: -240, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
        pause(0.25)
    }
    throw Failure(message: "\(what) never scrolled into view")
}

test("views", "the board starts on Claude Code chats and lists no regular chat") {
    try check(board().showing == "code", "a fresh board shows \(board().showing)")
    try check(regularRows().isEmpty, "regular chats listed in the Claude Code view: \(regularRows().map(\.title))")
    try check(!codeRows().isEmpty, "no Claude Code chats listed")
    try check(demoRegularCount() > 0, "the demo has no regular chats, so these tests would prove nothing")
}

test("views", "the Chat button lists every regular chat and only those, and the keyboard stays with the stand-in") {
    try show("chat")
    try check(waitFor(3) { regularRows().count == demoRegularCount() },
              "the Chat view lists \(regularRows().count) regular chats of \(demoRegularCount())")
    try check(codeRows().isEmpty, "Claude Code chats listed in the Chat view: \(codeRows().map(\.title))")
    try assertTypingGoesToStandIn("after clicking the Chat button")
}

test("views", "the Both button lists Claude Code chats plus only the regular chats that need you or are fresh") {
    let code = codeRows().count
    try show("both")
    try check(waitFor(3) { !regularRows().isEmpty }, "no regular chat in the merged view")
    let titles = Set(regularRows().map(\.title))
    try check(titles.contains("Gift ideas for a ten year old"), "a regular chat from the last hour is missing: \(titles.sorted())")
    try check(titles.contains("Sourdough starter keeps collapsing"), "a regular chat with a new reply is missing: \(titles.sorted())")
    try check(!titles.contains("Fixing a squeaky door"), "a read regular chat from two weeks ago is listed")
    try check(!titles.contains("Explain compound interest simply"), "a new reply older than three days is listed")
    try check(codeRows().count == code, "the merged view lists \(codeRows().count) Claude Code chats, the Claude Code view \(code)")
    try check(board().quiet == demoRegularCount() - regularRows().count,
              "the board says \(board().quiet) are hidden; \(demoRegularCount()) regular chats, \(regularRows().count) listed")
    try check(board().quiet > 0, "nothing was left out of the merged view")
}

test("views", "clicking a regular chat opens it at Claude's address for a chat, and a Claude Code chat at its session's") {
    try show("both")
    guard let regular = regularRows().first(where: { !$0.frame.isNull && board().panel.contains($0.frame) }) else {
        throw Failure(message: "no regular chat on screen in the merged view")
    }
    var opened = openedLinks().count
    try click(center(regular.frame))
    try check(waitFor(2) { openedLinks().count > opened }, "no link was opened for \(regular.title)")
    try check(openedLinks().last == "claude://claude.ai/chat/" + regular.localId, "opened \(openedLinks().last ?? "") for \(regular.title)")
    try check(!regular.localId.hasPrefix("chat:"), "the link would carry the board's own id: \(regular.localId)")
    guard let coded = codeRows().first(where: { !$0.frame.isNull && board().panel.contains($0.frame) }) else {
        throw Failure(message: "no Claude Code chat on screen in the merged view")
    }
    opened = openedLinks().count
    try click(center(coded.frame))
    try check(waitFor(2) { openedLinks().count > opened }, "no link was opened for \(coded.title)")
    try check(openedLinks().last == "claude://claude.ai/epitaxy/" + coded.localId, "opened \(openedLinks().last ?? "") for \(coded.title)")
    try assertTypingGoesToStandIn("after opening a regular chat")
}

test("views", "the quiet line at the bottom of the merged view lists every regular chat when clicked") {
    try show("both")
    let line = try scrollIntoView("the quiet chats line") { board().hits["quiet:show"] }
    try click(center(line))
    try check(waitFor(3) { board().showing == "chat" }, "clicking the quiet line left the board showing \(board().showing)")
    try check(waitFor(3) { regularRows().count == demoRegularCount() }, "lists \(regularRows().count) regular chats of \(demoRegularCount())")
}

test("views", "the view chosen survives a restart, and the Code button puts the board back") {
    try show("both")
    try startBoard()
    try check(waitFor(5) { board().showing == "both" }, "after a restart the board shows \(board().showing)")
    try check(waitFor(5) { !regularRows().isEmpty }, "after a restart the merged view lists no regular chat")
    try focusStandIn()
    try show("code")
    try check(waitFor(3) { regularRows().isEmpty }, "regular chats still listed after the Code button: \(regularRows().map(\.title))")
}

// MARK: Usage limits

func usagePill() throws -> CGRect {
    guard let pill = board().hits["usage:toggle"], !pill.isNull else { throw Failure(message: "no usage readout on the board") }
    return pill
}

func usagePanel() -> CGRect? { board().hits["usage:panel"].flatMap { $0.isNull ? nil : $0 } }

test("usage", "the usage readout shares the title's line, and opening it moves no chat") {
    try scrollBoardToTop()
    let pill = try usagePill()
    guard let selector = board().hits["view:code"], !selector.isNull else { throw Failure(message: "no view buttons") }
    try check(abs(pill.midY - selector.midY) < 3 && pill.height <= selector.height + 4, "readout \(pill) isn't on the line of \(selector)")
    let before = Dictionary(uniqueKeysWithValues: board().rows.map { ($0.id, $0.frame) })
    try click(center(pill))
    try check(waitFor(3) { usagePanel() != nil }, "the limits didn't open")
    let after = Dictionary(uniqueKeysWithValues: board().rows.map { ($0.id, $0.frame) })
    try check(before == after, "opening the limits moved the list")
    try click(center(pill))
    try check(waitFor(3) { usagePanel() == nil }, "a second click didn't close the limits")
}

test("usage", "a click on the readout or the open limits opens no chat behind them, and closes the limits") {
    let pill = try usagePill()
    // Rows scrolled up behind the header still report their place. Nudge the list until one lies behind the readout,
    // so the clicks below prove the readout comes first.
    func rowBehind(_ point: CGPoint) -> Bool { board().rows.contains { $0.frame.contains(point) } }
    try scrollBoardToTop()
    let middle = CGPoint(x: board().panel.midX, y: board().panel.midY)
    for _ in 0..<30 where !rowBehind(center(pill)) {
        try guardPointer(middle)
        mouse(.mouseMoved, middle)
        CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: -15, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
        pause(0.25)
    }
    try check(rowBehind(center(pill)), "no hidden row lies behind the readout, so this proves nothing")
    let links = openedLinks().count
    try click(center(pill))
    try check(waitFor(3) { usagePanel() != nil }, "the limits didn't open")
    guard let panel = usagePanel(), let row = board().rows.first(where: { panel.contains(center($0.frame)) }) else {
        throw Failure(message: "no row lies behind the open limits, so this proves nothing")
    }
    try click(center(row.frame))
    try check(waitFor(3) { usagePanel() == nil }, "a click on the limits didn't close them")
    try check(openedLinks().count == links, "a click on the limits opened a chat")
    try assertTypingGoesToStandIn("after clicking the usage limits")
    try scrollBoardToTop()
}

test("usage", "a click outside the open limits closes them and still opens the chat it was on") {
    try scrollBoardToTop()
    try click(center(try usagePill()))
    try check(waitFor(3) { usagePanel() != nil }, "the limits didn't open")
    guard let panel = usagePanel(), let row = board().rows.first(where: { $0.frame.minY > panel.maxY + 4 && $0.frame.maxY < listBottom() - 10 }) else {
        throw Failure(message: "no row below the open limits")
    }
    let links = openedLinks().count
    try click(center(row.frame))
    try check(waitFor(3) { usagePanel() == nil }, "the limits stayed open")
    try check(waitFor(3) { openedLinks().count == links + 1 }, "the click didn't open the chat")
}

test("usage", "a drag that starts on the open limits moves no chat") {
    try scrollBoardToTop()
    try click(center(try usagePill()))
    try check(waitFor(3) { usagePanel() != nil }, "the limits didn't open")
    guard let panel = usagePanel() else { return }
    let before = savedOrder()
    try drag(from: center(panel), to: CGPoint(x: panel.midX, y: panel.maxY + 120))
    pause(0.5)
    try check(savedOrder() == before, "the order changed")
    if usagePanel() != nil { try click(center(try usagePill())) }
    try check(waitFor(3) { usagePanel() == nil }, "the limits stayed open")
}

// MARK: Run

func preflight() throws {
    // Asking with the prompt option also puts this app in the Accessibility list, ready to be switched on.
    let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
    guard AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary) else {
        throw Abort(message: "this runner doesn't have Accessibility (System Settings > Privacy & Security > Accessibility)")
    }
    // A Mac whose lock asks for no password still sits behind the lock screen after a restart (the test Mac does,
    // after its nightly reboot). What a person would do there is move the mouse, tap a key or click, so the runner
    // does the same: a mouse move, a tap of Shift, then a click on the empty middle of the menu bar. None of it
    // types anything, so where a password really is required the screen stays locked and the run stops as before.
    func isLocked() -> Bool {
        let session = (CGSessionCopyCurrentDictionary() as? [String: Any]) ?? [:]
        return (session["CGSSessionScreenIsLocked"] as? Bool) == true || (session["CGSSessionScreenIsLocked"] as? Int) == 1
    }
    if isLocked() {
        say("the screen is locked: trying a mouse move, a Shift tap and a click to wake it")
        let screen = CGDisplayBounds(CGMainDisplayID())
        let spot = CGPoint(x: screen.midX, y: screen.minY + 3)
        for attempt in 0..<3 where isLocked() {
            mouse(.mouseMoved, CGPoint(x: spot.x + CGFloat(attempt * 20), y: spot.y + 40))
            pause(0.3)
            CGEvent(keyboardEventSource: source, virtualKey: 56, keyDown: true)?.post(tap: .cghidEventTap)
            pause(0.05)
            CGEvent(keyboardEventSource: source, virtualKey: 56, keyDown: false)?.post(tap: .cghidEventTap)
            if waitFor(3, { !isLocked() }) { break }
            mouse(.mouseMoved, spot)
            pause(0.1)
            mouse(.leftMouseDown, spot)
            pause(0.05)
            mouse(.leftMouseUp, spot)
            _ = waitFor(4) { !isLocked() }
        }
        guard !isLocked() else {
            throw Abort(message: "the screen is locked, and a mouse move, a Shift tap and a click didn't clear it, so no key or click can reach an app")
        }
        say("the screen woke")
        pause(1.5)
    }
    // A named screen that isn't there stops the run: it must never fall back onto the screen someone is watching.
    if let screenName {
        guard let screen = testScreen() else {
            throw Abort(message: "no screen named \(screenName) is attached (have: \(NSScreen.screens.map(\.localizedName).joined(separator: ", "))), so the run didn't start on another one")
        }
        say("running on \(screenName) (\(Int(screen.frame.width))x\(Int(screen.frame.height)) at x=\(Int(screen.frame.minX)))")
    }
    for path in [boardApp.path, standInApp.path, demoDir + "/records"] where !FileManager.default.fileExists(atPath: path) {
        throw Abort(message: "missing \(path)")
    }
    try startStandIn()
    let started = Date().timeIntervalSince1970 * 1000
    try startBoard()
    // The board rewrites this every 2 s, so wait for a copy written after it started.
    let status = { json(shareDir + "/dock-status.json") ?? [:] }
    _ = waitFor(6) { ((status()["at"] as? NSNumber)?.doubleValue ?? 0) > started }
    guard (status()["accessibilityAllowed"] as? Bool) == true else {
        throw Abort(message: "the test board doesn't have Accessibility, so docking and the shortcuts can't work")
    }
    // A key posted by this runner has to land: if it doesn't, every test after would fail for the same reason.
    try focusStandIn()
    let mark = standInMark()
    try type("zq")
    guard waitFor(2, { typedSince(mark).contains("zq") }) else {
        throw Abort(message: "a typed test word never reached the stand-in (got \"\(typedSince(mark))\"), so posted keys are dropped")
    }
}

// MARK: Tour: screenshots and recordings of the board at work (E2E_TOUR=1)
//
// The same apps and made-up chats as the tests, on the same screen, with a slower hand: stills of each view and of
// the board docked beside the stand-in, and recordings of the selector and of the board being resized. Files land in
// <E2E_DIR>/tour. Every picture holds the two test apps' windows and nothing else from the screen (ScreenCaptureKit
// leaves the rest out), since the machine is shared and another job's browser can open on this screen at any time.
// Needs Screen Recording allowed for "Chat Board E2E".

let tourDir = dir + "/tour"

// A still of the test screen with only the two test apps' windows in it, like the recordings.
func shot(_ name: String) throws {
    let path = "\(tourDir)/\(name).png"
    try? FileManager.default.removeItem(atPath: path)
    let (filter, settings) = try twoAppsOnly()
    var image: CGImage?
    var failure: Error?
    var done = false
    SCScreenshotManager.captureImage(contentFilter: filter, configuration: settings) { made, error in
        image = made
        failure = error
        done = true
    }
    _ = waitFor(10) { done }
    guard let image, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        throw Failure(message: "no picture for \(name).png (\(failure?.localizedDescription ?? "no answer"))")
    }
    try png.write(to: URL(fileURLWithPath: path))
    say("shot  \(name).png (\(png.count / 1024) KB)")
}

// Writes what ScreenCaptureKit sends into an .mp4. Only frames with new content arrive, so the file keeps each
// frame's own time and the last one is held until the recording is stopped.
final class Recorder: NSObject, SCStreamOutput {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    let queue = DispatchQueue(label: "chat-board.tour.recorder")
    var stream: SCStream?
    var frames = 0

    init(path: String, width: Int, height: Int) throws {
        writer = try AVAssetWriter(outputURL: URL(fileURLWithPath: path), fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 6_000_000],
        ])
        input.expectsMediaDataInRealTime = true
        writer.add(input)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, buffer.isValid,
              let info = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let status = info[.status] as? Int, status == SCFrameStatus.complete.rawValue else { return }
        if frames == 0 {
            guard writer.startWriting() else { return }
            writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(buffer))
        }
        if input.isReadyForMoreMediaData, input.append(buffer) { frames += 1 }
    }

    // Stops and closes the file; false if nothing usable was written.
    func finish() -> Bool {
        var stopped = false
        stream?.stopCapture { _ in stopped = true }
        _ = waitFor(8) { stopped }
        var written = false
        queue.sync {
            guard frames > 0 else { return }
            input.markAsFinished()
            writer.endSession(atSourceTime: CMClockGetTime(CMClockGetHostTimeClock()))
            written = true
        }
        guard written else { return false }
        var closed = false
        writer.finishWriting { closed = true }
        _ = waitFor(15) { closed }
        return closed && writer.status == .completed
    }
}

// What shows where neither window is. Kept for the whole run: the recording settings don't hold on to their color.
let recordingBackdrop = CGColor(red: 0.13, green: 0.15, blue: 0.19, alpha: 1)

// The test screen with only the two test apps' windows in it. Whatever else is on that screen, the menu bar, the
// Dock and any other app's window included, is left out by macOS itself, so it cannot end up in a picture.
func twoAppsOnly() throws -> (SCContentFilter, SCStreamConfiguration) {
    guard let screen = testScreen(),
          let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
        throw Abort(message: "the test screen has no display number to record")
    }
    var content: SCShareableContent?
    var failure: Error?
    var asked = false
    SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { found, error in
        content = found
        failure = error
        asked = true
    }
    _ = waitFor(10) { asked }
    guard let content else {
        throw Abort(message: "macOS wouldn't list the screen for recording (\(failure?.localizedDescription ?? "no answer")); Screen Recording has to be allowed for Chat Board E2E")
    }
    guard let display = content.displays.first(where: { $0.displayID == number.uint32Value }) else {
        throw Abort(message: "the test screen isn't among the displays macOS offers for recording")
    }
    let apps = content.applications.filter { [standInId, boardId].contains($0.bundleIdentifier) }
    guard apps.count == 2 else { throw Failure(message: "macOS offered \(apps.count) of the two test apps for recording") }
    let settings = SCStreamConfiguration()
    settings.width = Int(screen.frame.width)
    settings.height = Int(screen.frame.height)
    settings.minimumFrameInterval = CMTime(value: 1, timescale: 30)
    settings.showsCursor = true
    settings.pixelFormat = kCVPixelFormatType_32BGRA
    settings.backgroundColor = recordingBackdrop
    return (SCContentFilter(display: display, including: apps, exceptingWindows: []), settings)
}

func startRecording(_ path: String) throws -> Recorder {
    let (filter, settings) = try twoAppsOnly()
    let recorder = try Recorder(path: path, width: settings.width, height: settings.height)
    let stream = SCStream(filter: filter, configuration: settings, delegate: nil)
    try stream.addStreamOutput(recorder, type: .screen, sampleHandlerQueue: recorder.queue)
    recorder.stream = stream
    var started = false
    var refused: Error?
    stream.startCapture { error in
        refused = error
        started = true
    }
    _ = waitFor(10) { started }
    if let refused { throw Abort(message: "the recording wouldn't start: \(refused.localizedDescription)") }
    return recorder
}

// Records the two test apps on the test screen while `body` runs. If the moves were cut short, the file is deleted.
func record(_ name: String, _ body: () throws -> Void) throws {
    let path = "\(tourDir)/\(name).mp4"
    try? FileManager.default.removeItem(atPath: path)
    let recorder = try startRecording(path)
    pause(1)
    let started = Date()
    do { try body() } catch {
        _ = recorder.finish()
        try? FileManager.default.removeItem(atPath: path)
        say("      dropped \(name).mp4")
        throw error
    }
    guard recorder.finish() else {
        try? FileManager.default.removeItem(atPath: path)
        throw Failure(message: "\(name).mp4 wasn't written (\(recorder.frames) frames, \(recorder.writer.error?.localizedDescription ?? "no error given"))")
    }
    let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.intValue ?? 0
    say("video \(name).mp4 (\(size / 1024) KB, \(recorder.frames) frames, \(Int(Date().timeIntervalSince(started))) s)")
}

// A drag slow enough to follow on a recording, easing in and out.
func slowDrag(from start: CGPoint, to end: CGPoint, seconds: Double) throws {
    try guardPointer(start)
    mouse(.mouseMoved, start)
    pause(0.3)
    mouse(.leftMouseDown, start)
    pause(0.2)
    let steps = max(12, Int(seconds * 30))
    for step in 1...steps {
        let linear = Double(step) / Double(steps)
        let t = linear * linear * (3 - 2 * linear)
        mouse(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
        pause(seconds / Double(steps))
    }
    pause(0.2)
    mouse(.leftMouseUp, end)
    pause(0.8)
}

// The pointer rests on the stand-in, off the board, so no row is drawn hovered.
func restPointer() { mouse(.mouseMoved, CGPoint(x: standInWindow().midX, y: standInWindow().midY)); pause(0.6) }

// Drags the board's right edge by `change` points, slowly.
func resizeBoard(by change: CGFloat, seconds: Double) throws {
    let panel = board().panel
    try slowDrag(from: CGPoint(x: panel.maxX - 1, y: panel.midY), to: CGPoint(x: panel.maxX - 1 + change, y: panel.midY), seconds: seconds)
    restPointer()
}

// The board keeps its width from one run to the next, and its list stays where the last part scrolled it. Every
// part starts at the same width, at the top of the list.
let tourWidth: CGFloat = 380
func settleBoard() throws {
    for _ in 0..<3 where abs(board().panel.width - tourWidth) > 2 {
        // Out, then back: a drag of a few points would be taken for a click on the row under the pointer.
        try resizeBoard(by: tourWidth + 60 - board().panel.width, seconds: 0.4)
        try resizeBoard(by: -60, seconds: 0.4)
    }
    try check(abs(board().panel.width - tourWidth) <= 2, "the board is \(Int(board().panel.width)) wide, not \(Int(tourWidth))")
    try scrollBoardToTop()
}

// Every part starts from the same clean state and stands alone, so one spoiled by another app is made again by
// itself. The short parts come first: the less time a part takes, the less often another app lands in it.
let tourParts: [(name: String, body: () throws -> Void)] = [
    ("stills of the three views", {
        try shot("01-code-view-docked")
        try show("chat")
        restPointer()
        try shot("02-chat-view-docked")
        try show("both")
        restPointer()
        try shot("03-both-view-docked")
        _ = try scrollIntoView("the quiet chats line") { board().hits["quiet:show"] }
        restPointer()
        try shot("04-both-view-quiet-line")
    }),
    ("stills of three widths", {
        try show("both")
        try resizeBoard(by: 280, seconds: 0.8)
        try shot("05-both-view-wide")
        try resizeBoard(by: -440, seconds: 1)
        try shot("06-both-view-narrow")
        try resizeBoard(by: tourWidth - board().panel.width, seconds: 0.8)
    }),
    ("recording of the selector", {
        try record("selector") {
            pause(1.2)
            try show("chat")
            restPointer()
            pause(2)
            try show("both")
            restPointer()
            pause(2.2)
            let line = try scrollIntoView("the quiet chats line") { board().hits["quiet:show"] }
            pause(1.2)
            try click(center(line))
            _ = waitFor(3) { board().showing == "chat" }
            restPointer()
            pause(1.8)
            try show("code")
            restPointer()
            pause(1.2)
        }
    }),
    ("recording of the board being resized", {
        try show("both")
        try record("resize") {
            pause(1)
            try resizeBoard(by: 280, seconds: 2.5)
            pause(1)
            try resizeBoard(by: -440, seconds: 3)
            pause(1)
            try resizeBoard(by: tourWidth - board().panel.width, seconds: 2)
            pause(1)
        }
    }),
]

func tour() throws {
    try? FileManager.default.createDirectory(atPath: tourDir, withIntermediateDirectories: true)
    pointerOnly = true
    var missed: [String] = []
    for part in tourParts {
        var tries = 0
        while true {
            do {
                try reset()
                // The preflight's two test letters come out of the stand-in (51 is the delete key), so its window is clean.
                for _ in 1...2 { try post(51) }
                try settleBoard()
                restPointer()
                disturbedBy = nil
                try part.body()
                say("done  \(part.name)")
                break
            } catch let interrupted as Interrupted {
                tries += 1
                guard tries <= 8 else { missed.append(part.name); say("GAVE UP  \(part.name): \(interrupted.app) kept showing up"); break }
                say("      \(interrupted.app) showed up during \(part.name); making it again (\(tries) of 8)")
                pause(5)
            } catch let failure as Failure {
                tries += 1
                guard tries <= 8 else { missed.append(part.name); say("GAVE UP  \(part.name): \(failure.message)"); break }
                say("      \(part.name) went wrong (\(failure.message)); making it again (\(tries) of 8)")
                pause(5)
            } catch let abort as Abort {
                // Another app holding the front keeps the stand-in from coming forward; that passes.
                tries += 1
                guard tries <= 8, abort.message.contains("brought to the front") else { throw abort }
                say("      \(abort.message); making \(part.name) again (\(tries) of 8)")
                pause(5)
            }
        }
    }
    say("board width at the end: \(Int(board().panel.width)); stand-in \(Int(standInWindow().width)); screen \(Int(usableArea().width))")
    try? reset()
    if !missed.isEmpty { throw Abort(message: "not made: " + missed.joined(separator: "; ")) }
}

func main() -> Int32 {
    try? FileManager.default.removeItem(atPath: dir + "/DONE")
    for path in [standInLog, openLog, statePath, dir + "/results.txt"] { try? FileManager.default.removeItem(atPath: path) }
    say("Chat Board end-to-end run, \(Date())")
    // Where the pointer and the keyboard were, to hand both back when the run ends.
    let pointerBefore = CGEvent(source: nil)?.location
    let frontBefore = NSWorkspace.shared.frontmostApplication
    var passed = 0, failed = 0, skipped = 0
    do {
        // On a shared machine another app can take the front while the two apps start; that is tried again.
        var starts = 0
        while true {
            do { try preflight(); break } catch let abort as Abort {
                starts += 1
                let front = frontId() ?? "none"
                guard starts <= 3, !allowedFront.contains(front) || abort.message.contains("never showed") else { throw abort }
                say("      preflight stopped (\(abort.message)) with \(front) in front; starting again (\(starts) of 3)")
                pause(6)
            } catch let interrupted as Interrupted {
                starts += 1
                guard starts <= 3 else { throw interrupted }
                say("      \(interrupted.app) took the front during preflight; starting again (\(starts) of 3)")
                pause(6)
            }
        }
        say("preflight: ok")
        if env["E2E_TOUR"] == "1" {
            try tour()
            passed = 1
        }
        for test in env["E2E_TOUR"] == "1" ? [] : tests {
            if let only, !only.contains(test.group) { skipped += 1; continue }
            // On a shared machine another app can take the front mid-test (a browser some other job drives). Every key
            // and click checks the front app first, so nothing is ever sent to it; the test is simply run again from a
            // clean start, up to three more times. A test that failed while another app was in front is run again too,
            // since its clicks went nowhere.
            var interruptions = 0
            while true {
                do {
                    try reset()
                    disturbedBy = nil
                    try test.body()
                    passed += 1
                    say("PASS  [\(test.group)] \(test.name)")
                    break
                } catch let failure as Failure {
                    let front = frontId() ?? "none"
                    if let other = allowedFront.contains(front) ? disturbedBy : front, interruptions < 3 {
                        interruptions += 1
                        say("      \(other) took the front during this test (it said: \(failure.message)); running it again (\(interruptions) of 3)")
                        pause(4)
                        continue
                    }
                    failed += 1
                    say("FAIL  [\(test.group)] \(test.name): \(failure.message)")
                    break
                } catch let interrupted as Interrupted {
                    interruptions += 1
                    guard interruptions <= 3 else {
                        throw Abort(message: "\(interrupted.app) took the front four times during \"\(test.name)\", so the run stopped")
                    }
                    say("      \(interrupted.app) took the front, nothing was sent to it; running this test again (\(interruptions) of 3)")
                    pause(4)
                }
            }
        }
    } catch let abort as Abort {
        say("STOPPED: \(abort.message)")
        failed += 1
    } catch let interrupted as Interrupted {
        say("STOPPED: \(interrupted.app) came to the front before the tests began, so the run stopped before typing into it")
        failed += 1
    } catch {
        say("STOPPED: \(error)")
        failed += 1
    }
    quit(boardId)
    quit(standInId)
    if let pointerBefore { mouse(.mouseMoved, pointerBefore) }
    if let frontBefore, frontBefore.bundleIdentifier != standInId, frontBefore.bundleIdentifier != boardId { frontBefore.activate() }
    say("\(passed) passed, \(failed) failed, \(skipped) skipped")
    FileManager.default.createFile(atPath: dir + "/DONE", contents: Data((failed == 0 && passed > 0 ? "pass" : "fail").utf8))
    return failed == 0 && passed > 0 ? 0 : 1
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
exit(main())
