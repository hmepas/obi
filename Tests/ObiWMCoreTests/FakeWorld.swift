import Foundation
import XCTest
@testable import ObiWMCore

final class ManualClock: Clock, @unchecked Sendable {
    var now: Double = 100.0
    func nowSeconds() -> Double { now }
    func advance(by dt: Double) { now += dt }
}

final class FakeBorderPresenter: BorderPresenter {
    var lastTargetWindowID: Int?
    var lastFrame: Frame?
    var updateCount = 0

    func update(targetWindowID: Int?, frame: Frame?, config: BordersConfig) {
        lastTargetWindowID = targetWindowID
        lastFrame = frame
        updateCount += 1
    }
}

/// A small simulated macOS. It plays the part of WindowServer, Dock and the applications:
/// it holds the ground truth, answers the backend protocol, and produces the same kind of
/// asynchronous events the real event monitor delivers (AX, NSWorkspace, space changes).
///
/// What makes it useful is what the old synchronous fake hid:
/// - dock swipes complete later (on `pump`), or never (`gestureMode = .dropped`);
/// - setting a frame echoes a frame-changed event, and terminals snap to a character grid;
/// - focusing a window on a hidden space makes "macOS" switch spaces by itself;
/// - a swipe on a display without focus leaves focus where it was, and activating a display
///   (warp and click) moves focus later, without any space-changed event;
/// - an application can launch with windows that never produce a window-created event;
/// - focus events can arrive before the window-created event;
/// - every backend call is counted, so tests can assert that events stay incremental.
final class FakeWorld: SystemBackend {
    enum Event: Equatable {
        case created(Int)
        case destroyed(Int)
        case focused(Int)
        case frameChanged(Int)
        case minimized(Int, Bool)
        case titleChanged(Int)
        case appLaunched(Int32)
        case appTerminated(Int32)
        case appHidden(Int32, Bool)
        case appActivated(Int32)
        case spaceChanged
        case missionControl(Bool)
        case ordered(Int)
        case spaceSetChanged
        case displaysChanged
        /// Not delivered to the controller: the app adjusts its own frame a moment later.
        case appAdjusts(Int)
    }

    enum GestureMode {
        case async     // the space changes on the next pump
        case dropped   // Dock ignores the swipe
    }

    struct Calls {
        var listAllWindows = 0
        var listWindowsPID = 0
        var windowInfo = 0
        var windowIDsOnSpace = 0
        var setFrame: [(id: Int, frame: Frame)] = []
        var focusWindow: [Int] = []
        var focusSpace: [(spaceID: Int, steps: Int, towardHigher: Bool)] = []
        var moveWindow: [(id: Int, space: Int)] = []
        var activateDisplay: [String] = []
    }

    // Ground truth
    var displays: [SystemDisplay]
    var spaces: [SystemSpace]
    var activeSpace: Int
    var windows: [Int: SystemWindow] = [:]
    /// Front-most first.
    var zOrder: [Int] = []
    var focused: Int?
    var hiddenApps: Set<Int32> = []
    var cursor: (x: Double, y: Double)
    /// Windows that round their height down to a multiple of this (terminals).
    var cellHeight: [Int: Double] = [:]
    /// Like `cellHeight`, but the app snaps a moment after accepting the frame.
    var lateCellHeight: [Int: Double] = [:]
    /// Windows whose close button does nothing (unsaved-changes sheet).
    var refusesClose: Set<Int> = []
    /// Apps that ignore focus requests (the model must notice and follow the system).
    var refusesFocus: Set<Int32> = []
    /// Windows whose frame cannot be set (the backend call fails).
    var refusesFrame: Set<Int> = []
    /// Windows the focus call fails for (the backend reports an error).
    var failsFocus: Set<Int> = []
    /// Windows whose close button only hides them (the app keeps the window).
    var hidesOnClose: Set<Int> = []
    var gestureMode: GestureMode = .async

    var queue: [Event] = []
    private var pendingGestures: [(displayUUID: String, target: Int)] = []
    /// Displays clicked by `activateDisplay`: macOS handles the click later, silently.
    private var pendingActivations: [String] = []
    var calls = Calls()
    var mcOpenCount = 0
    var mcCloseCount = 0
    private var nextWindowID = 1000
    private var nextSpaceID = 1000

    init(
        displays: [SystemDisplay] = [SystemDisplay(id: 1, uuid: "D1", frame: Frame(x: 0, y: 0, w: 1440, h: 900))],
        spacesPerDisplay: [Int] = [3]
    ) {
        self.displays = displays
        var list: [SystemSpace] = []
        var sid = 10
        for (i, d) in displays.enumerated() {
            let count = i < spacesPerDisplay.count ? spacesPerDisplay[i] : 1
            for j in 0..<count {
                list.append(SystemSpace(id: sid, uuid: "SP-\(sid)", displayUUID: d.uuid, isCurrent: j == 0))
                sid += 1
            }
            sid = (sid / 10 + 1) * 10
        }
        spaces = list
        activeSpace = list[0].id
        cursor = (displays[0].frame.midX, displays[0].frame.midY)
    }

    // MARK: - Ground-truth helpers

    func spaceIDs(onDisplay uuid: String) -> [Int] { spaces.filter { $0.displayUUID == uuid }.map(\.id) }
    func displayUUID(ofSpace sid: Int) -> String? { spaces.first { $0.id == sid }?.displayUUID }
    func isVisible(_ sid: Int) -> Bool { spaces.first { $0.id == sid }?.isCurrent ?? false }
    func visibleSpace(onDisplay uuid: String) -> Int? { spaces.first { $0.displayUUID == uuid && $0.isCurrent }?.id }

    private func report(_ w: SystemWindow) -> SystemWindow {
        var r = w
        r.isHidden = hiddenApps.contains(w.pid)
        if axUnavailable.contains(w.pid) {
            r.role = "AXWindow"
            r.subrole = "AXStandardWindow"
            r.canMove = false
            r.canResize = false
            r.isAXDescribed = false
            if r.presence.spaceID == nil { r.presence = .offSpaceUnknown }
        }
        return r
    }

    private func raise(_ id: Int) {
        zOrder.removeAll { $0 == id }
        zOrder.insert(id, at: 0)
    }

    private func topWindow(onSpace sid: Int) -> Int? {
        zOrder.first { id in
            guard let w = windows[id] else { return false }
            return w.presence == .onSpace(sid) && !hiddenApps.contains(w.pid)
        }
    }

    /// Makes `sid` the visible space on its display, as Dock would.
    private func show(space sid: Int, activate: Bool = true, keepFocus: Bool = false) {
        guard let uuid = displayUUID(ofSpace: sid) else { return }
        for i in spaces.indices where spaces[i].displayUUID == uuid {
            spaces[i].isCurrent = spaces[i].id == sid
        }
        if activate {
            activeSpace = sid
            if !keepFocus { focused = topWindow(onSpace: sid) }
        }
        queue.append(.spaceChanged)
        if activate, !keepFocus, let f = focused { queue.append(.focused(f)) }
    }

    // MARK: - User and application actions

    /// A new window from a running app: created on the active space, focused.
    @discardableResult
    func openWindow(
        pid: Int32,
        app: String,
        title: String = "",
        space: Int? = nil,
        frame: Frame = Frame(x: 100, y: 100, w: 800, h: 600),
        subrole: String = "AXStandardWindow",
        focusEventFirst: Bool = false,
        cell: Double? = nil
    ) -> Int {
        nextWindowID += 1
        let id = nextWindowID
        let sid = space ?? activeSpace
        windows[id] = SystemWindow(id: id, pid: pid, app: app, title: title, subrole: subrole, frame: frame, presence: .onSpace(sid))
        cellHeight[id] = cell
        raise(id)
        let takesFocus = sid == activeSpace
        if takesFocus { unhide(pid) }
        if takesFocus { focused = id }
        if focusEventFirst && takesFocus { queue.append(.focused(id)) }
        queue.append(.created(id))
        if !focusEventFirst && takesFocus { queue.append(.focused(id)) }
        return id
    }

    /// Adds a window without any event, as if it existed before obi started.
    @discardableResult
    func addExistingWindow(
        pid: Int32,
        app: String,
        title: String = "",
        space: Int,
        frame: Frame = Frame(x: 100, y: 100, w: 800, h: 600),
        subrole: String = "AXStandardWindow",
        isRoot: Bool = true,
        layer: String = "normal"
    ) -> Int {
        nextWindowID += 1
        let id = nextWindowID
        windows[id] = SystemWindow(id: id, pid: pid, app: app, title: title, subrole: subrole, frame: frame,
                                   presence: .onSpace(space), layer: layer, isRoot: isRoot)
        zOrder.append(id)
        return id
    }

    /// An app starts with `count` windows created before its AX observer exists: no
    /// window-created events, only the launch notification.
    @discardableResult
    func launchApp(pid: Int32, app: String, count: Int = 1, title: String = "") -> [Int] {
        var ids: [Int] = []
        for _ in 0..<count {
            nextWindowID += 1
            let id = nextWindowID
            windows[id] = SystemWindow(id: id, pid: pid, app: app, title: title, presence: .onSpace(activeSpace))
            raise(id)
            ids.append(id)
        }
        focused = ids.first
        queue.append(.appLaunched(pid))
        if let f = focused { queue.append(.focused(f)) }
        return ids
    }

    func quitApp(pid: Int32) {
        let gone = windows.values.filter { $0.pid == pid }.map(\.id)
        for id in gone { windows[id] = nil; zOrder.removeAll { $0 == id } }
        queue.append(.appTerminated(pid))
        if let f = focused, gone.contains(f) { refocusActiveSpace() }
    }

    func userClose(_ id: Int) {
        guard windows[id] != nil else { return }
        windows[id] = nil
        zOrder.removeAll { $0 == id }
        queue.append(.destroyed(id))
        if focused == id { refocusActiveSpace() }
    }

    enum ShowHiddenMode {
        /// Normal delivery: SLS 815 plus AX focused and created.
        case orderedAndAX
        /// SLS 815 lost; AX focused arrives before AX created.
        case axFocusThenCreate
        /// SLS 815 lost; AX created arrives first (or without focus).
        case axCreateThenFocus
        /// SLS 815 and AX both lost (background restore); only WindowServer space list knows.
        case silent
    }

    /// The app shows a window it hid on close (Calendar after a Dock click): same window id, now
    /// on the active space (or `space` if given).
    func appShowsHiddenWindow(_ id: Int, space: Int? = nil, frame: Frame? = nil, mode: ShowHiddenMode) {
        guard windows[id] != nil else { return }
        let targetSpace = space ?? activeSpace
        windows[id]?.presence = .onSpace(targetSpace)
        windows[id]?.spaceHint = nil
        if let frame { windows[id]?.frame = frame }
        raise(id)
        if mode != .silent && targetSpace == activeSpace { focused = id }
        switch mode {
        case .orderedAndAX:
            queue.append(.ordered(id))
            queue.append(.focused(id))
            queue.append(.created(id))
        case .axFocusThenCreate:
            queue.append(.focused(id))
            queue.append(.created(id))
        case .axCreateThenFocus:
            queue.append(.created(id))
            if targetSpace == activeSpace { queue.append(.focused(id)) }
        case .silent:
            break
        }
    }

    func userFocus(_ id: Int) { _ = focusWindow(id: id, pid: windows[id]?.pid ?? 0) }

    /// Trackpad swipe or Mission Control click.
    func userSwitchSpace(to sid: Int) { show(space: sid) }

    func userMinimize(_ id: Int, _ minimized: Bool) {
        guard let w = windows[id] else { return }
        if minimized {
            guard !w.presence.isOrderedOut else { return }
            windows[id]?.spaceHint = w.presence.spaceID ?? w.spaceHint
            windows[id]?.presence = .minimized
        } else {
            guard w.presence.isMinimized else { return }
            windows[id]?.presence = .onSpace(w.spaceHint ?? activeSpace)
            windows[id]?.spaceHint = nil
        }
        queue.append(.minimized(id, minimized))
        if minimized && focused == id { refocusActiveSpace() }
    }

    func hideApp(pid: Int32, _ hidden: Bool) {
        if hidden { hiddenApps.insert(pid) } else { hiddenApps.remove(pid) }
        queue.append(.appHidden(pid, hidden))
        if hidden, let f = focused, windows[f]?.pid == pid { refocusActiveSpace() }
    }

    /// An app changes its own key window. AX reports it either way; it is a real focus change
    /// only when that app is frontmost and the window can take focus.
    func backgroundKeyWindowChange(_ id: Int) {
        guard let w = windows[id] else { return }
        if w.pid == frontmostPID(), let sid = w.presence.spaceID, isVisible(sid), !hiddenApps.contains(w.pid) {
            focused = id
            raise(id)
        }
        queue.append(.focused(id))
    }

    /// Unplugging a display, as macOS does it: its spaces move to the end of the main display.
    func disconnectDisplay(index: Int) {
        let uuid = displays[index - 1].uuid
        let mainUUID = displays[0].uuid
        let moved = spaces.filter { $0.displayUUID == uuid }
        spaces.removeAll { $0.displayUUID == uuid }
        for var sp in moved {
            sp.displayUUID = mainUUID
            sp.isCurrent = false
            spaces.append(sp)
        }
        displays.remove(at: index - 1)
        if !spaces.contains(where: { $0.id == activeSpace }) || displayUUID(ofSpace: activeSpace) != mainUUID {
            activeSpace = visibleSpace(onDisplay: mainUUID) ?? spaces[0].id
        }
        if !displays.contains(where: { $0.frame.contains(x: cursor.x, y: cursor.y) }) {
            cursor = (displays[0].frame.midX, displays[0].frame.midY)
        }
        queue.append(.displaysChanged)
    }

    /// The user (or macOS on a display change) adds an empty space at the end of a display.
    func userAddSpace(displayIndex: Int) {
        _ = addSpace(displayID: displays[displayIndex - 1].id)
        queue.append(.spaceSetChanged)
    }

    /// The app hides or shows a window without destroying it (WindowServer 815/816 event).
    func setOrderedOut(_ id: Int, _ out: Bool) {
        guard let w = windows[id] else { return }
        if out {
            guard !w.presence.isMinimized else { return }
            windows[id]?.spaceHint = w.presence.spaceID ?? w.spaceHint
            windows[id]?.presence = .orderedOut
        } else {
            guard w.presence.isOrderedOut else { return }
            windows[id]?.presence = .onSpace(w.spaceHint ?? activeSpace)
            windows[id]?.spaceHint = nil
        }
        queue.append(.ordered(id))
        if out && focused == id { refocusActiveSpace() }
    }

    func userSetFrame(_ id: Int, _ frame: Frame) {
        windows[id]?.frame = frame
        queue.append(.frameChanged(id))
    }

    func setTitle(_ id: Int, _ title: String) {
        windows[id]?.title = title
        queue.append(.titleChanged(id))
    }

    /// Activating a hidden app shows it again, as macOS does.
    private func unhide(_ pid: Int32) {
        guard hiddenApps.remove(pid) != nil else { return }
        queue.append(.appHidden(pid, false))
    }

    private func refocusActiveSpace() {
        focused = topWindow(onSpace: activeSpace)
        if let f = focused { queue.append(.focused(f)) }
    }

    // MARK: - Event delivery

    /// Delivers queued events (and pending dock swipes) to the controller until quiet.
    /// Fails the test if events keep generating events: a feedback loop.
    func pump(into wm: WMController, limit: Int = 500, file: StaticString = #filePath, line: UInt = #line) {
        var delivered = 0
        while !queue.isEmpty || !pendingGestures.isEmpty || !pendingActivations.isEmpty {
            if queue.isEmpty, !pendingActivations.isEmpty {
                // The click gives the display focus; macOS reports no space change for it.
                let uuid = pendingActivations.removeFirst()
                if let sid = visibleSpace(onDisplay: uuid) {
                    activeSpace = sid
                    focused = topWindow(onSpace: sid)
                }
                continue
            }
            if queue.isEmpty {
                // A synthetic dock swipe changes the space but leaves keyboard focus where it was,
                // and display focus too: swiping a display without focus does not give it focus.
                let g = pendingGestures.removeFirst()
                show(space: g.target, activate: displayUUID(ofSpace: activeSpace) == g.displayUUID, keepFocus: true)
                continue
            }
            let ev = queue.removeFirst()
            delivered += 1
            if delivered > limit {
                XCTFail("event storm: more than \(limit) events without settling", file: file, line: line)
                queue.removeAll()
                pendingGestures.removeAll()
                pendingActivations.removeAll()
                return
            }
            switch ev {
            case .created(let id): wm.windowCreated(id: id)
            case .destroyed(let id): wm.windowDestroyed(id: id)
            case .focused(let id): wm.windowFocused(id: id)
            case .frameChanged(let id): wm.windowFrameChanged(id: id)
            case .minimized(let id, let m): wm.windowMinimized(id: id, minimized: m)
            case .titleChanged(let id): wm.windowTitleChanged(id: id)
            case .appLaunched(let pid): wm.applicationLaunched(pid: pid)
            case .appTerminated(let pid): wm.applicationTerminated(pid: pid)
            case .appHidden(let pid, let h): wm.applicationHidden(pid: pid, hidden: h)
            case .appActivated(let pid): wm.applicationActivated(pid: pid)
            case .spaceChanged: wm.spaceChanged()
            case .missionControl(let a): wm.missionControlChanged(active: a)
            case .ordered(let id): wm.windowOrdered(id: id)
            case .spaceSetChanged: wm.spaceSetChanged()
            case .displaysChanged: wm.displaysChanged(setChanged: true)
            case .appAdjusts(let id):
                guard let cell = lateCellHeight[id], let f = windows[id]?.frame else { break }
                let snapped = (f.h / cell).rounded(.down) * cell
                if snapped != f.h {
                    windows[id]?.frame.h = snapped
                    queue.append(.frameChanged(id))
                }
            }
        }
    }

    // MARK: - SystemBackend

    func listDisplays() -> [SystemDisplay] { displays }
    func listSpaces() -> [SystemSpace] { spaces }
    func activeSpaceID() -> Int? { activeSpace }

    /// Apps whose AX does not answer (screen locked after wake, hung app): descriptions
    /// come without AX, like the real backend's fallback.
    var axUnavailable: Set<Int32> = []
    /// Windows whose `windowInfo` transiently fails (busy app, stale AXUIElement), while SkyLight
    /// space and bounds queries still answer.
    var windowInfoUnavailable: Set<Int> = []

    func listAllWindows(resolveHidden: Bool) -> [SystemWindow] {
        calls.listAllWindows += 1
        return windows.values.sorted { $0.id < $1.id }.map(report)
    }

    func listWindows(pid: Int32) -> [SystemWindow] {
        calls.listWindowsPID += 1
        return windows.values.filter { $0.pid == pid }.sorted { $0.id < $1.id }.map(report)
    }

    func windowInfo(id: Int) -> SystemWindow? {
        calls.windowInfo += 1
        if windowInfoUnavailable.contains(id) { return nil }
        return windows[id].map(report)
    }

    /// Matches SkyLight `0x7` ("include minimized"): lists windows on `spaceID` plus windows
    /// minimized from `spaceID`, excluding ordered-out windows.
    func windowIDs(onSpace spaceID: Int) -> [Int] {
        calls.windowIDsOnSpace += 1
        return zOrder.filter {
            guard let w = windows[$0] else { return false }
            switch w.presence {
            case .onSpace(let sid): return sid == spaceID
            case .minimized: return w.spaceHint == spaceID
            case .orderedOut, .offSpaceUnknown: return false
            }
        }
    }

    func windowSpaceID(id: Int) -> Int? { windows[id]?.presence.spaceID }

    func windowPresence(id: Int) -> SystemWindowPresence {
        guard let w = windows[id] else { return .offSpaceUnknown }
        switch w.presence {
        case .onSpace(let sid): return .onSpace(sid)
        case .minimized: return axUnavailable.contains(w.pid) ? .offSpaceUnknown : .minimized
        case .orderedOut: return axUnavailable.contains(w.pid) ? .offSpaceUnknown : .orderedOut
        case .offSpaceUnknown: return .offSpaceUnknown
        }
    }
    func focusedWindowID() -> Int? { focused }
    func frontmostPID() -> Int32? { focused.flatMap { windows[$0]?.pid } }
    func windowTitle(id: Int) -> String? { windows[id]?.title }
    func windowBounds(id: Int) -> Frame? { windows[id]?.frame }
    func cursorLocation() -> (x: Double, y: Double)? { cursor }

    func cursorDisplayUUID() -> String? {
        displays.first { $0.frame.contains(x: cursor.x, y: cursor.y) }?.uuid ?? displays.first?.uuid
    }

    func setWindowFrame(id: Int, frame: Frame) -> Bool {
        guard let w = windows[id], w.canMove, !refusesFrame.contains(id) else { return false }
        calls.setFrame.append((id, frame))
        var f = frame
        if !w.canResize { f.w = w.frame.w; f.h = w.frame.h }
        if let cell = cellHeight[id] { f.h = (f.h / cell).rounded(.down) * cell }
        windows[id]?.frame = f
        queue.append(.frameChanged(id)) // AX echoes our own move/resize
        if lateCellHeight[id] != nil { queue.append(.appAdjusts(id)) }
        return true
    }

    func focusWindow(id: Int, pid: Int32) -> Bool {
        guard let w = windows[id], let sid = w.presence.spaceID, !failsFocus.contains(id) else { return false }
        calls.focusWindow.append(id)
        if refusesFocus.contains(pid) { return true } // the call "succeeds", nothing happens
        unhide(pid)
        let previousPID = focused.flatMap { windows[$0]?.pid }
        if !isVisible(sid) {
            // macOS follows the activated window to its space.
            show(space: sid, activate: false)
        }
        activeSpace = sid
        focused = id
        raise(id)
        if previousPID != pid { queue.append(.appActivated(pid)) }
        queue.append(.focused(id))
        return true
    }

    func closeWindow(id: Int) -> Bool {
        guard windows[id] != nil else { return false }
        if refusesClose.contains(id) { return true }
        if hidesOnClose.contains(id) {
            setOrderedOut(id, true)
            return true
        }
        userClose(id)
        return true
    }

    func setWindowNativeFullscreen(id: Int, enabled: Bool) -> Bool {
        guard windows[id] != nil else { return false }
        windows[id]?.isNativeFullscreen = enabled
        return true
    }

    func moveWindow(id: Int, toSpaceID: Int) -> Bool {
        guard let w = windows[id], w.presence.spaceID != nil,
              spaces.contains(where: { $0.id == toSpaceID }) else { return false }
        calls.moveWindow.append((id, toSpaceID))
        windows[id]?.presence = .onSpace(toSpaceID)
        return true
    }

    func focusSpace(spaceID: Int, displayUUID: String, steps: Int, towardHigher: Bool) -> Bool {
        calls.focusSpace.append((spaceID, steps, towardHigher))
        // Dock swipes whatever display the cursor is on, starting from what it shows now.
        guard let uuid = cursorDisplayUUID() else { return false }
        let ids = spaceIDs(onDisplay: uuid)
        guard let cur = ids.firstIndex(where: { isVisible($0) }) else { return false }
        let to = min(max(cur + (towardHigher ? steps : -steps), 0), ids.count - 1)
        if gestureMode == .async {
            pendingGestures.append((uuid, ids[to]))
        }
        return true
    }

    func activateDisplay(uuid: String) {
        calls.activateDisplay.append(uuid)
        pendingActivations.append(uuid)
    }

    func warpMouse(x: Double, y: Double) { cursor = (x, y) }

    // MARK: - MissionControlBackend

    func openMissionControl() -> Bool { mcOpenCount += 1; return true }
    func closeMissionControl() -> Bool { mcCloseCount += 1; return true }

    func addSpace(displayID: Int) -> Bool {
        guard let d = displays.first(where: { $0.id == displayID }) else { return false }
        nextSpaceID += 1
        spaces.append(SystemSpace(id: nextSpaceID, uuid: "SP-\(nextSpaceID)", displayUUID: d.uuid, isCurrent: false))
        return true
    }

    func removeSpace(displayID: Int, indexOnDisplay: Int) -> Bool {
        guard let d = displays.first(where: { $0.id == displayID }) else { return false }
        let idx = spaces.indices.filter { spaces[$0].displayUUID == d.uuid }
        guard indexOnDisplay >= 1, indexOnDisplay <= idx.count, !spaces[idx[indexOnDisplay - 1]].isCurrent else { return false }
        spaces.remove(at: idx[indexOnDisplay - 1])
        return true
    }
}

/// World + controller + clock wired together, with the timer hook and invariant checks.
final class Harness {
    let world: FakeWorld
    let clock = ManualClock()
    let wm: WMController
    let border = FakeBorderPresenter()
    var logs: [String] = []
    private var timers: [Double] = []

    init(
        world: FakeWorld = FakeWorld(),
        config: WMConfig = WMConfig(spaces: SpacesConfig(rebalanceOnStart: false, applyRulesOnStart: false)),
        borders: BordersConfig = BordersConfig(),
        persistence: StatePersistence = InMemoryStatePersistence(),
        labels: [String] = []
    ) {
        self.world = world
        wm = WMController(wmConfig: config, bordersConfig: borders, backend: world, persistence: persistence,
                          borderPresenter: border, clock: clock)
        wm.logger = { [weak self] in self?.logs.append($0) }
        wm.scheduleTimer = { [weak self] delay in
            guard let self else { return }
            self.timers.append(self.clock.now + delay)
        }
        wm.start()
        for (i, label) in labels.enumerated() { wm.labelSpace(.index(i + 1), label: label) }
        pump()
    }

    func pump(file: StaticString = #filePath, line: UInt = #line) {
        world.pump(into: wm, file: file, line: line)
    }

    /// Moves time forward, firing due timers and pumping after each.
    func advance(by dt: Double) {
        clock.advance(by: dt)
        let due = timers.filter { $0 <= clock.now }
        timers.removeAll { $0 <= clock.now }
        for _ in due { wm.timerFired() }
        pump()
    }

    func spaceID(_ label: String) -> Int { wm.space(label: label)!.id }
    func label(ofWindow id: Int) -> String? { wm.window(id: id).flatMap { wm.space(index: $0.space)?.label } }

    /// Invariants that must hold whenever the system is quiet (after `pump`).
    func checkInvariants(file: StaticString = #filePath, line: UInt = #line) {
        let snap = wm.snapshot
        // The model knows every window and where it lives.
        for w in world.windows.values {
            let trackedP = wm.trackedPresence(id: w.id)
            XCTAssertNotNil(trackedP, "window \(w.id) (\(w.app)) is missing from tracked", file: file, line: line)
            switch (trackedP, w.presence) {
            case (.onSpace(let a)?, .onSpace(let b)):
                XCTAssertEqual(a, b, "window \(w.id) presence space", file: file, line: line)
            case (.minimized?, .minimized), (.orderedOut?, .orderedOut):
                break
            default:
                XCTFail("window \(w.id) presence mismatch: model=\(String(describing: trackedP)) world=\(w.presence)", file: file, line: line)
            }
            guard !w.presence.isOrderedOut else { continue }
            guard let known = snap.windows.first(where: { $0.id == w.id }) else {
                XCTFail("window \(w.id) (\(w.app)) is missing from the model", file: file, line: line)
                continue
            }
            if let expectedSpace = w.presence.spaceID ?? w.spaceHint {
                let worldIndex = world.spaces.firstIndex { $0.id == expectedSpace }.map { $0 + 1 }
                XCTAssertEqual(known.space, worldIndex, "window \(w.id) space", file: file, line: line)
            }
        }
        for w in snap.windows where world.windows[w.id] == nil || world.windows[w.id]?.presence.isOrderedOut == true {
            XCTFail("model shows window \(w.id) that no longer exists or is hidden", file: file, line: line)
        }
        // Focus and active space follow the system; focus never sits on an off-space window.
        XCTAssertEqual(wm.focusedWindowID, world.focused, "focused window", file: file, line: line)
        if let fid = wm.focusedWindowID {
            XCTAssertNotNil(wm.trackedPresence(id: fid)?.spaceID, "focused window \(fid) must be on a space", file: file, line: line)
        }
        XCTAssertEqual(snap.spaces.first(where: \.hasFocus)?.id, world.activeSpace, "active space", file: file, line: line)
        XCTAssertEqual(wm.switchState, .idle, "space switch left pending", file: file, line: line)

        // Trees hold exactly the windows that should be tiled; no off-space window is ever in a tree.
        let presences = wm.allTrackedPresences
        for sp in snap.spaces {
            let treeIDs = wm.viewWindowIDs(spaceID: sp.id)
            for wid in treeIDs {
                XCTAssertEqual(presences[wid]?.spaceID, sp.id, "tree of space \(sp.index) contains window \(wid) with presence \(String(describing: presences[wid]))", file: file, line: line)
            }
            let expected = Set(snap.windows.filter {
                $0.space == sp.index && !$0.isFloating && !$0.isMinimized && !$0.isHidden && !$0.isNativeFullscreen
                    && world.windows[$0.id]?.presence.isOrderedOut != true
            }.map(\.id))
            XCTAssertEqual(Set(treeIDs), expected, "tree of space \(sp.index)", file: file, line: line)

            // Visible tiled spaces are actually laid out, checked against the world, not the model.
            guard sp.isVisible, sp.type != "float", !expected.isEmpty, !wm.isSettling(spaceID: sp.id) else { continue }
            let box = wm.usableFrame(forDisplayIndex: sp.display)
            let frames = expected.compactMap { world.windows[$0]?.frame }
            for f in frames {
                XCTAssertTrue(f.x >= box.x - 1 && f.y >= box.y - 1 && f.maxX <= box.maxX + 1 && f.maxY <= box.maxY + 1,
                              "tiled frame \(f) outside \(box) on space \(sp.index)", file: file, line: line)
            }
            if sp.type == "stack" {
                for f in frames {
                    XCTAssertEqual(f.x, box.x, accuracy: 1, file: file, line: line)
                    XCTAssertEqual(f.w, box.w, accuracy: 1, file: file, line: line)
                }
            } else if sp.type == "bsp", wm.snapshot.windows.first(where: { expected.contains($0.id) && $0.hasFullscreenZoom }) == nil {
                for i in frames.indices {
                    for j in frames.indices where j > i {
                        let a = frames[i], b = frames[j]
                        let overlapW = min(a.maxX, b.maxX) - max(a.x, b.x)
                        let overlapH = min(a.maxY, b.maxY) - max(a.y, b.y)
                        XCTAssertFalse(overlapW > 1 && overlapH > 1, "bsp windows overlap: \(a) \(b)", file: file, line: line)
                    }
                }
            }
        }
    }
}

/// Deterministic generator for simulation runs (SplitMix64).
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
