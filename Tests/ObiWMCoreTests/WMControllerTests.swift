import XCTest
@testable import ObiWMCore

private func config(
    layout: LayoutType = .stack,
    rules: [WindowRule] = [],
    padding: Double? = nil,
    spaces: SpacesConfig = SpacesConfig(rebalanceOnStart: false, applyRulesOnStart: false)
) -> WMConfig {
    var c = WMConfig(defaultLayout: layout, spaces: spaces, rules: rules)
    if let p = padding {
        c.topPadding = p
        c.bottomPadding = p
        c.leftPadding = p
        c.rightPadding = p
    }
    return c
}

final class WMControllerTests: XCTestCase {
    // MARK: - Incremental model

    func testOnlyStartListsEveryWindow() {
        let world = FakeWorld()
        world.addExistingWindow(pid: 1, app: "Ghostty", space: 10)
        let h = Harness(world: world, labels: ["s1", "s2", "s3"])
        for _ in 0..<20 {
            let id = world.openWindow(pid: 2, app: "Safari")
            h.pump()
            world.userClose(id)
            h.pump()
        }
        h.wm.focusSpace(.label("s2"))
        h.pump()
        h.wm.focusSpace(.label("s1"))
        h.pump()
        XCTAssertEqual(world.calls.listAllWindows, 1)
        XCTAssertEqual(world.calls.listWindowsPID, 0)
        h.checkInvariants()
    }

    // MARK: - Rules

    func testWindowsPresentAtAppLaunchGetRules() {
        let rules = [
            WindowRule(label: "tg", app: "^Telegram$", space: "sG"),
            WindowRule(label: "finder", app: "^Finder$", manage: false),
        ]
        let h = Harness(config: config(layout: .bsp, rules: rules), labels: ["s1", "sG", "s3"])
        let tg = h.world.launchApp(pid: 5, app: "Telegram")[0]
        h.pump()
        XCTAssertEqual(h.label(ofWindow: tg), "sG")

        let finder = h.world.launchApp(pid: 6, app: "Finder")[0]
        h.pump()
        XCTAssertEqual(h.wm.window(id: finder)?.isFloating, true)
        XCTAssertFalse(h.world.calls.setFrame.contains { $0.id == finder })
        h.checkInvariants()
    }

    func testAccessoryAppWindowFloatsAndJoinsFocusCycle() {
        let world = FakeWorld()
        let term = world.addExistingWindow(pid: 1, app: "Ghostty", space: 10)
        let h = Harness(world: world, config: config(layout: .bsp))
        let dialog = world.openWindow(pid: 2, app: "OpenRamble", frame: Frame(x: 100, y: 100, w: 600, h: 600))
        world.windows[dialog]?.fromAccessoryApp = true
        h.pump()
        XCTAssertEqual(h.wm.window(id: dialog)?.isFloating, true)
        XCTAssertFalse(world.calls.setFrame.contains { $0.id == dialog })
        XCTAssertTrue(h.wm.focusWindow(.next))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, term)
        XCTAssertTrue(h.wm.focusWindow(.next))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, dialog)
        h.checkInvariants()
    }

    func testFocusCyclePicksUpWindowThatCameWithoutEvents() {
        let world = FakeWorld()
        let term = world.addExistingWindow(pid: 1, app: "Ghostty", space: 10)
        let h = Harness(world: world, config: config(layout: .bsp))
        let dialog = world.addExistingWindow(pid: 2, app: "OpenRamble", space: 10, subrole: "AXDialog")
        world.windows[dialog]?.fromAccessoryApp = true
        XCTAssertNil(h.wm.window(id: dialog))
        world.userFocus(term)
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, term)
        XCTAssertTrue(h.wm.focusWindow(.next))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, dialog)
        XCTAssertEqual(h.wm.window(id: dialog)?.isFloating, true)
        h.checkInvariants()
    }

    func testUnmanagedWindowNeverReflowsTiledWindows() {
        let world = FakeWorld()
        let term = world.addExistingWindow(pid: 1, app: "Ghostty", space: 10)
        let h = Harness(world: world, config: config(layout: .bsp, rules: [WindowRule(app: "^Raycast$", manage: false)]))
        let before = world.calls.setFrame.filter { $0.id == term }.count
        let raycast = world.openWindow(pid: 2, app: "Raycast")
        h.pump()
        XCTAssertEqual(world.calls.setFrame.filter { $0.id == term }.count, before)
        XCTAssertFalse(world.calls.setFrame.contains { $0.id == raycast })
        h.checkInvariants()
    }

    func testFocusEventBeforeCreatedEventStillAppliesRules() {
        let rules = [WindowRule(label: "tg", app: "^Telegram$", space: "sT")]
        let h = Harness(config: config(rules: rules), labels: ["s1", "s2", "sT"])
        let first = h.world.openWindow(pid: 3, app: "Telegram", focusEventFirst: true)
        h.pump()
        XCTAssertEqual(h.label(ofWindow: first), "sT")
        h.checkInvariants()
    }

    func testBackgroundFocusEventBeforeCreatedEventDoesNotStealFocus() {
        let world = FakeWorld()
        let h = Harness(world: world)
        XCTAssertNil(h.wm.focusedWindowID)

        // A background app (e.g. Safari created via AppleScript without `activate`) emits
        // AXFocusedWindowChanged before AXWindowCreated while the system has no focused window.
        let wid = world.addExistingWindow(pid: 2, app: "Safari", space: 10)
        world.focused = nil
        h.wm.windowFocused(id: wid)
        h.wm.windowCreated(id: wid)

        XCTAssertNil(h.wm.focusedWindowID, "background app must not steal model focus via lostFocus")
        XCTAssertNil(h.border.lastTargetWindowID, "no focus border on an unfocused background window")
        h.checkInvariants()
    }

    func testBackgroundFocusEventDoesNotOverwritePendingLostFocus() {
        let world = FakeWorld()
        let h = Harness(world: world)

        // Window A genuinely gets system focus before its AXWindowCreated event arrives.
        let a = world.addExistingWindow(pid: 1, app: "Ghostty", space: 10)
        let b = world.addExistingWindow(pid: 2, app: "Safari", space: 10)
        world.focused = a
        h.wm.windowFocused(id: a)

        // Untracked background window B emits a focus event while A remains system-focused;
        // it must not clobber A's pending lostFocus entry.
        h.wm.windowFocused(id: b)
        h.wm.windowCreated(id: a)
        XCTAssertEqual(h.wm.focusedWindowID, a, "pending lostFocus for A must survive a background focus event")

        h.wm.windowCreated(id: b)
        XCTAssertEqual(h.wm.focusedWindowID, a, "creating unfocused background window B must not steal focus from A")
        h.checkInvariants()
    }

    func testOneShotRuleAppliesToAppLaunchNotToNewWindowsOfARunningApp() {
        // Regression: cmd-n in an already running Ghostty sent the new window to sT because
        // the one-shot "Ghostty starts on sT" rule fired on the first window after obi started.
        let rules = [WindowRule(label: "ghostty_startup", app: "^Ghostty$", space: "sT", oneShot: true)]
        let world = FakeWorld()
        let term = world.addExistingWindow(pid: 3, app: "Ghostty", space: 10)
        world.focused = term
        let h = Harness(world: world, config: config(rules: rules), labels: ["s1", "s2", "sT"])
        let cmdN = world.openWindow(pid: 3, app: "Ghostty")
        h.pump()
        XCTAssertEqual(h.label(ofWindow: cmdN), "s1", "cmd-n stays where you are")
        world.quitApp(pid: 3)
        h.pump()
        let launched = world.launchApp(pid: 4, app: "Ghostty")[0]
        h.pump()
        XCTAssertEqual(h.label(ofWindow: launched), "sT", "the app's first window after launch")
        let again = world.openWindow(pid: 4, app: "Ghostty")
        h.pump()
        XCTAssertEqual(h.label(ofWindow: again), "s1", "one shot")
        h.checkInvariants()
    }

    func testTitleRuleAppliesOnlyShortlyAfterCreation() {
        let rules = [WindowRule(label: "cal", app: "^Outlook$", title: "^Calendar$", space: "sC")]
        let h = Harness(config: config(rules: rules), labels: ["s1", "sC", "s3"])
        let w = h.world.openWindow(pid: 4, app: "Outlook")
        h.pump()
        XCTAssertEqual(h.label(ofWindow: w), "s1")
        h.world.setTitle(w, "Calendar")
        h.pump()
        XCTAssertEqual(h.label(ofWindow: w), "sC")

        let old = h.world.openWindow(pid: 4, app: "Outlook", title: "Mail")
        h.pump()
        h.advance(by: 10)
        h.world.setTitle(old, "Calendar")
        h.pump()
        XCTAssertEqual(h.label(ofWindow: old), "s1")
        h.checkInvariants()
    }

    func testTitleChangesOfExistingWindowsNeverTriggerRules() {
        // Regression: a terminal spinner in the title re-ran all rules (one-shot ones too) for
        // windows present at start, and moved the user's terminal on every obi restart.
        let world = FakeWorld()
        let term = world.addExistingWindow(pid: 1, app: "Ghostty", title: "zsh", space: 11)
        world.focused = term
        let rules = [
            WindowRule(label: "ghostty_startup", app: "^Ghostty$", space: "s3", oneShot: true),
            WindowRule(label: "cal", app: "^Outlook$", title: "^Calendar$", space: "s3"),
        ]
        let h = Harness(world: world, config: config(rules: rules), labels: ["s1", "s2", "s3"])
        for t in ["◐ zsh", "◑ zsh", "◒ zsh"] {
            world.setTitle(term, t)
            h.pump()
        }
        XCTAssertEqual(h.label(ofWindow: term), "s2")
        // A new window whose title changes gets title rules only, not the one-shot rule.
        let next = world.openWindow(pid: 2, app: "Ghostty")
        h.pump()
        world.setTitle(next, "◐ build")
        h.pump()
        XCTAssertEqual(h.label(ofWindow: next), "s1", "title change does not re-run the one-shot rule")
    }

    func testWindowOpenedOnAnotherSpaceComesToTheFocusedSpace() {
        let h = Harness(labels: ["s1", "s2", "s3"])
        let w = h.world.openWindow(pid: 2, app: "Safari", space: 11)
        h.pump()
        XCTAssertEqual(h.label(ofWindow: w), "s1")
        h.checkInvariants()
    }

    // MARK: - Space switching

    func testSpaceFocusIsAsyncAndFocusesTheWindowUsedLastThere() {
        let world = FakeWorld()
        let a = world.addExistingWindow(pid: 1, app: "A", space: 10)
        world.addExistingWindow(pid: 2, app: "B", space: 11)
        let c = world.addExistingWindow(pid: 3, app: "C", space: 11)
        world.zOrder = [a, c] + world.zOrder.filter { $0 != a && $0 != c }
        world.focused = a
        let h = Harness(world: world, labels: ["s1", "s2", "s3"])

        XCTAssertTrue(h.wm.focusSpace(.label("s2")))
        XCTAssertEqual(world.calls.focusSpace.count, 1)
        XCTAssertEqual(world.calls.focusSpace[0].steps, 1)
        XCTAssertEqual(h.wm.focusedSpaceID, 10, "no optimistic state before the system confirms")
        h.pump()
        XCTAssertEqual(h.wm.focusedSpaceID, 11)
        XCTAssertEqual(h.wm.focusedWindowID, c, "the swipe leaves focus behind; obi gives it to the front window")
        XCTAssertEqual(world.calls.focusWindow, [c])
        XCTAssertEqual(h.wm.recentSpaceID, 10)
        h.checkInvariants()

        // Back and forth: each space gets back the window used last on it.
        world.userFocus(world.windows.keys.first { world.windows[$0]?.app == "B" }!)
        h.pump()
        let b = h.wm.focusedWindowID
        h.wm.focusSpace(.label("s1"))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, a)
        h.wm.focusSpace(.label("s2"))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, b)
        h.checkInvariants()
    }

    func testRapidSpaceRequestsAreQueuedNotDropped() {
        let h = Harness(world: FakeWorld(spacesPerDisplay: [5]), labels: ["s1", "s2", "s3", "s4", "s5"])
        XCTAssertTrue(h.wm.focusSpace(.label("s3")))
        XCTAssertTrue(h.wm.focusSpace(.label("s5")))
        XCTAssertEqual(h.world.calls.focusSpace.count, 1, "second request waits for the first swipe")
        h.pump()
        XCTAssertEqual(h.wm.focusedSpaceID, h.spaceID("s5"))
        XCTAssertEqual(h.world.calls.focusSpace.count, 2)
        XCTAssertEqual(h.world.calls.focusSpace[1].steps, 2, "steps counted from where the first swipe landed")
        h.checkInvariants()
    }

    func testQuickRelativeRequestsCountFromTheTarget() {
        let h = Harness(world: FakeWorld(spacesPerDisplay: [5]), labels: ["s1", "s2", "s3", "s4", "s5"])
        XCTAssertTrue(h.wm.focusSpace(.next))
        XCTAssertTrue(h.wm.focusSpace(.next))
        h.pump()
        XCTAssertEqual(h.wm.focusedSpaceID, h.spaceID("s3"))
        XCTAssertEqual(h.wm.recentSpaceID, h.spaceID("s2"))
        h.checkInvariants()
    }

    func testRecentAfterMultiStepSwipeIsTheOrigin() {
        let h = Harness(world: FakeWorld(spacesPerDisplay: [5]), labels: ["s1", "s2", "s3", "s4", "s5"])
        XCTAssertTrue(h.wm.focusSpace(.label("s4")))
        // Dock reports the spaces it passes on the way.
        h.world.userSwitchSpace(to: h.spaceID("s2"))
        h.world.userSwitchSpace(to: h.spaceID("s3"))
        h.pump()
        XCTAssertEqual(h.wm.focusedSpaceID, h.spaceID("s4"))
        XCTAssertEqual(h.wm.recentSpaceID, h.spaceID("s1"))
        h.checkInvariants()
    }

    func testAlreadyFocusedSpaceFailsAndRecentReturns() {
        let h = Harness(labels: ["s1", "s2", "s3"])
        XCTAssertFalse(h.wm.focusSpace(.label("s1")))
        XCTAssertTrue(h.wm.focusSpace(.label("s3")))
        h.pump()
        XCTAssertTrue(h.wm.focusSpace(.recent))
        h.pump()
        XCTAssertEqual(h.wm.focusedSpaceID, h.spaceID("s1"))
        XCTAssertEqual(h.wm.recentSpaceID, h.spaceID("s3"))
        h.checkInvariants()
    }

    func testLostSwipeTimesOutAndQueuedRequestStillRuns() {
        let h = Harness(labels: ["s1", "s2", "s3"])
        h.world.gestureMode = .dropped
        XCTAssertTrue(h.wm.focusSpace(.label("s2")))
        XCTAssertTrue(h.wm.focusSpace(.label("s3")))
        h.pump()
        XCTAssertNotEqual(h.wm.switchState, .idle)
        h.world.gestureMode = .async
        h.advance(by: 1.1)
        XCTAssertEqual(h.wm.focusedSpaceID, h.spaceID("s3"))
        h.checkInvariants()
    }

    func testUserSwipeUpdatesRecentSpace() {
        let h = Harness(labels: ["s1", "s2", "s3"])
        h.world.userSwitchSpace(to: h.spaceID("s2"))
        h.pump()
        XCTAssertEqual(h.wm.recentSpaceID, h.spaceID("s1"))
        h.checkInvariants()
    }

    private func twoDisplays() -> FakeWorld {
        FakeWorld(
            displays: [
                SystemDisplay(id: 1, uuid: "D1", frame: Frame(x: 0, y: 0, w: 1440, h: 900)),
                SystemDisplay(id: 2, uuid: "D2", frame: Frame(x: 1440, y: 0, w: 1920, h: 1080)),
            ],
            spacesPerDisplay: [3, 2]
        )
    }

    /// The target is already visible on the other display, and empty: obi clicks that display.
    /// macOS sends no space change for it, so obi confirms on a timer, without another command.
    func testFocusingEmptySpaceVisibleOnOtherDisplayIsConfirmed() {
        let world = twoDisplays()
        world.focused = world.addExistingWindow(pid: 1, app: "A", space: 10)
        let h = Harness(world: world, labels: ["s1", "s2", "s3", "s4", "s5"])
        var published: [Snapshot] = []
        h.wm.subscribe { published.append($0) }

        XCTAssertTrue(h.wm.focusSpace(.label("s4")))
        h.pump()
        h.advance(by: 0.5)
        XCTAssertEqual(world.calls.activateDisplay, ["D2"])
        XCTAssertEqual(world.activeSpace, 20)
        XCTAssertEqual(h.wm.focusedSpaceID, 20, "active space follows the display focus")
        XCTAssertEqual(published.last?.spaces.first(where: \.hasFocus)?.label, "s4", "bar updated without another command")
        XCTAssertEqual(h.wm.recentSpaceID, 10)
        XCTAssertFalse(h.wm.focusSpace(.label("s4")), "already focused")
        h.checkInvariants()
    }

    /// Swiping a display without focus leaves focus on the other display: obi gives it focus
    /// once the swipe lands, so one command is enough.
    func testSwipeOnDisplayWithoutFocusAlsoFocusesThatDisplay() {
        let world = twoDisplays()
        let a = world.addExistingWindow(pid: 1, app: "A", space: 10)
        world.focused = a
        let h = Harness(world: world, labels: ["s1", "s2", "s3", "s4", "s5"])
        world.userSwitchSpace(to: 12)
        h.pump()
        world.userSwitchSpace(to: 20)
        h.pump()
        XCTAssertEqual(h.wm.focusedSpaceID, 20)

        XCTAssertTrue(h.wm.focusSpace(.label("s1")))
        h.pump()
        XCTAssertEqual(world.calls.focusSpace.count, 1)
        XCTAssertEqual(world.activeSpace, 10)
        XCTAssertEqual(h.wm.focusedSpaceID, 10)
        XCTAssertEqual(h.wm.focusedWindowID, a)
        XCTAssertEqual(h.wm.recentSpaceID, 20)
        h.checkInvariants()

        // Same with an empty target: confirmed on the timer.
        world.userSwitchSpace(to: 11)
        h.pump()
        world.userSwitchSpace(to: 21)
        h.pump()
        XCTAssertTrue(h.wm.focusSpace(.label("s3")))
        h.pump()
        h.advance(by: 0.5)
        XCTAssertEqual(world.activeSpace, 12)
        XCTAssertEqual(h.wm.focusedSpaceID, 12)
        h.checkInvariants()
    }

    // MARK: - Layout

    func testHiddenSpacesAreLaidOutWhenShown() {
        let world = FakeWorld()
        let a = world.addExistingWindow(pid: 1, app: "A", space: 10)
        let b = world.addExistingWindow(pid: 2, app: "B", space: 10)
        let c = world.addExistingWindow(pid: 3, app: "C", space: 11)
        world.focused = a
        let h = Harness(world: world, config: config(layout: .bsp), labels: ["s1", "s2", "s3"])
        XCTAssertFalse(world.calls.setFrame.contains { $0.id == c }, "hidden space not touched at start")

        XCTAssertTrue(h.wm.moveWindowToSpace(.id(a), target: .label("s2")))
        h.pump()
        XCTAssertFalse(world.calls.setFrame.contains { $0.id == c })
        XCTAssertEqual(world.windows[b]?.frame.w, 1432, "remaining window on the visible space expands")

        h.wm.focusSpace(.label("s2"))
        h.pump()
        XCTAssertTrue(world.calls.setFrame.contains { $0.id == c })
        h.checkInvariants()
    }

    func testGridQuantizedTerminalIsNotFought() {
        let h = Harness(labels: ["s1", "s2", "s3"])
        let term = h.world.openWindow(pid: 1, app: "Ghostty", cell: 17)
        h.pump()
        let afterOpen = h.world.calls.setFrame.filter { $0.id == term }.count
        XCTAssertEqual(afterOpen, 1)
        for _ in 0..<5 {
            let other = h.world.openWindow(pid: 2, app: "Safari")
            h.pump()
            h.world.userClose(other)
            h.pump()
            h.world.setTitle(term, "spinner")
            h.pump()
        }
        XCTAssertEqual(h.world.calls.setFrame.filter { $0.id == term }.count, afterOpen)
        h.checkInvariants()
    }

    func testAppThatSnapsItsFrameLaterIsNotFoughtEither() {
        let h = Harness(labels: ["s1", "s2", "s3"])
        let term = h.world.openWindow(pid: 1, app: "iTerm2")
        h.world.lateCellHeight[term] = 17
        h.pump()
        let other = h.world.openWindow(pid: 2, app: "Safari")
        h.pump()
        h.world.userClose(other)
        h.pump()
        let calls = h.world.calls.setFrame.filter { $0.id == term }.count
        for _ in 0..<5 { h.advance(by: 1.0) }
        XCTAssertEqual(h.world.calls.setFrame.filter { $0.id == term }.count, calls, "no snap-back loop against the app")
        h.checkInvariants()
    }

    func testDraggedTiledWindowReturnsToItsTileOnlyAfterTheDrag() {
        let h = Harness(config: config(layout: .bsp))
        let a = h.world.openWindow(pid: 1, app: "A")
        h.pump()
        h.world.openWindow(pid: 2, app: "B")
        h.pump()
        let tile = h.world.windows[a]!.frame
        // A drag lasting well beyond the settle delay: move events every 0.1 s for 1.5 s.
        for step in 1...15 {
            h.world.userSetFrame(a, Frame(x: tile.x + Double(step) * 10, y: tile.y + 5, w: tile.w, h: tile.h))
            h.advance(by: 0.1)
            XCTAssertNotEqual(h.world.windows[a]?.frame, tile, "snapped back mid-drag at step \(step)")
        }
        h.advance(by: 0.5)
        XCTAssertEqual(h.world.windows[a]?.frame, tile)
        h.checkInvariants()
    }

    func testBackgroundAppKeyWindowChangeDoesNotStealFocus() {
        let h = Harness()
        let bg = h.world.openWindow(pid: 1, app: "Mail")
        h.pump()
        let fg = h.world.openWindow(pid: 2, app: "Safari")
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, fg)
        h.world.backgroundKeyWindowChange(bg)
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, fg)
        h.checkInvariants()
    }

    func testFocusThatTheAppIgnoresIsCorrectedFromTheSystem() {
        let h = Harness()
        let a = h.world.openWindow(pid: 1, app: "A")
        h.pump()
        let b = h.world.openWindow(pid: 2, app: "Bitwarden")
        h.pump()
        XCTAssertTrue(h.wm.focusWindow(.id(a)))
        h.pump()
        h.world.refusesFocus.insert(2)
        XCTAssertTrue(h.wm.focusWindow(.id(b)))
        XCTAssertEqual(h.wm.focusedWindowID, b, "optimistic for scripts that query right away")
        h.advance(by: 0.4)
        XCTAssertEqual(h.wm.focusedWindowID, a, "model follows the system")
        XCTAssertTrue(h.logs.contains { $0.contains("focus: asked for") })
        h.checkInvariants()
    }

    func testStaleLostFocusIsNotAppliedLater() {
        let h = Harness()
        let x = h.world.openWindow(pid: 1, app: "X", focusEventFirst: true)
        // Deliver only the focus event for X, keep its creation back.
        let created = h.world.queue.filter { $0 == .created(x) }
        h.world.queue.removeAll { $0 == .created(x) }
        h.pump()
        let y = h.world.openWindow(pid: 2, app: "Y")
        h.pump()
        h.world.queue.append(contentsOf: created)
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, y)
        h.checkInvariants()
    }

    func testStaleLostFocusDroppedWhenSystemFocusChangesSilently() {
        let world = FakeWorld()
        let existing = world.addExistingWindow(pid: 2, app: "Ghostty", space: 10)
        world.focused = existing
        let h = Harness(world: world)
        XCTAssertEqual(h.wm.focusedWindowID, existing)

        // X genuinely gets system focus before its creation event, so lostFocusWindowID holds X.
        let x = world.addExistingWindow(pid: 1, app: "Safari", space: 10)
        world.focused = x
        h.wm.windowFocused(id: x)

        // System focus moves back to `existing` without a focus notification, leaving
        // lostFocusWindowID pointing at X until X is created.
        world.focused = existing
        h.wm.windowCreated(id: x)

        XCTAssertEqual(h.wm.focusedWindowID, existing, "recoverLostFocus must recheck system focus before applying")
        h.checkInvariants()
    }

    func testClosingOneOfTwoBSPWindowsExpandsTheOther() {
        let world = FakeWorld()
        let w1 = world.addExistingWindow(pid: 1, app: "Ghostty", space: 10)
        let w2 = world.addExistingWindow(pid: 1, app: "Ghostty", space: 10)
        world.focused = w1
        let h = Harness(world: world, config: config(layout: .bsp))
        XCTAssertEqual(world.windows[w1]?.frame.w, 712)
        XCTAssertEqual(world.windows[w2]?.frame.w, 712)
        world.userClose(w2)
        h.pump()
        XCTAssertEqual(world.windows[w1]?.frame, Frame(x: 4, y: 4, w: 1432, h: 892))
        h.checkInvariants()
    }

    func testWindowHiddenOnCloseLeavesTheLayoutAndComesBack() {
        let h = Harness(config: config(layout: .bsp))
        let a = h.world.openWindow(pid: 1, app: "A")
        h.pump()
        let b = h.world.openWindow(pid: 2, app: "Telegram")
        h.pump()
        h.world.hidesOnClose.insert(b)
        XCTAssertTrue(h.wm.toggleWindow(.id(b), kind: .float))
        XCTAssertTrue(h.wm.toggleWindow(.id(b), kind: .float))
        XCTAssertTrue(h.wm.closeWindow(.id(b)))
        h.pump()
        XCTAssertEqual(h.world.windows[a]?.frame.w, 1432, "the survivor takes the space")
        XCTAssertNil(h.wm.window(id: b), "hidden windows are not shown to the bar or queries")
        XCTAssertEqual(h.wm.focusedWindowID, a)
        h.checkInvariants()
        h.world.setOrderedOut(b, false)
        h.pump()
        XCTAssertEqual(h.world.windows[a]?.frame.w, 712, "shown again: tiled again")
        h.checkInvariants()
    }

    /// Calendar closed with the red button keeps its window (ordered out); a Dock click shows the
    /// same window on the current space. Regression: obi missed the SLS 815, kept the window as
    /// ordered out, and it was neither tiled nor reachable by queries and window cycling.
    func testHiddenWindowShownOnAnotherSpaceComesBack() {
        let modes: [FakeWorld.ShowHiddenMode] = [.orderedAndAX, .axFocusThenCreate, .axCreateThenFocus]
        for mode in modes {
            let h = Harness(config: config(layout: .bsp), labels: ["sC", "sG"])
            let a = h.world.openWindow(pid: 1, app: "Safari")
            h.pump()
            let cal = h.world.openWindow(pid: 2, app: "Calendar")
            h.pump()
            h.world.hidesOnClose.insert(cal)
            XCTAssertTrue(h.wm.closeWindow(.id(cal)))
            h.pump()
            XCTAssertNil(h.wm.window(id: cal), "hidden: not shown to queries")

            h.world.userSwitchSpace(to: h.spaceID("sG"))
            h.pump()
            let g = h.world.openWindow(pid: 3, app: "Telegram")
            h.pump()
            h.world.appShowsHiddenWindow(cal, frame: Frame(x: 273, y: 53, w: 915, h: 1068), mode: mode)
            h.pump()

            let shown = h.wm.window(id: cal)
            XCTAssertNotNil(shown, "mode=\(mode): back in queries")
            XCTAssertEqual(shown?.space, 2, "mode=\(mode): on the space it was shown on")
            XCTAssertEqual(shown?.isVisible, true)
            XCTAssertEqual(h.wm.focusedWindowID, cal)
            XCTAssertEqual(h.world.windows[g]?.frame.w, 712, "mode=\(mode): tiled next to G's window")
            XCTAssertEqual(h.world.windows[a]?.frame.w, 1432, "C's survivor keeps the space")
            h.checkInvariants()
        }
    }

    func testHiddenWindowShownSilentlyRecoversOnSpaceValidation() {
        let h = Harness(config: config(layout: .bsp), labels: ["sC", "sG"])
        let a = h.world.openWindow(pid: 1, app: "Safari")
        h.pump()
        let cal = h.world.openWindow(pid: 2, app: "Calendar")
        h.pump()
        h.world.hidesOnClose.insert(cal)
        XCTAssertTrue(h.wm.closeWindow(.id(cal)))
        h.pump()

        // Shown on sG without SLS 815 or AX created/focused; visiting sG validates visible spaces.
        h.world.appShowsHiddenWindow(cal, space: h.spaceID("sG"), frame: Frame(x: 200, y: 80, w: 900, h: 700), mode: .silent)
        h.world.userSwitchSpace(to: h.spaceID("sG"))
        h.pump()

        let shown = h.wm.window(id: cal)
        XCTAssertNotNil(shown, "recovered by validateVisibleSpaces")
        XCTAssertEqual(shown?.space, 2)
        XCTAssertEqual(h.world.windows[cal]?.frame, Frame(x: 4, y: 4, w: 1432, h: 892))
        XCTAssertEqual(h.world.windows[a]?.frame.w, 1432)
        h.checkInvariants()
    }

    func testHiddenWindowReturningWhileWindowInfoFailsStillUpdatesSpace() {
        let h = Harness(config: config(layout: .bsp), labels: ["sC", "sG"])
        _ = h.world.openWindow(pid: 1, app: "Safari")
        h.pump()
        let cal = h.world.openWindow(pid: 2, app: "Calendar")
        h.pump()
        h.world.hidesOnClose.insert(cal)
        XCTAssertTrue(h.wm.closeWindow(.id(cal)))
        h.pump()

        h.world.userSwitchSpace(to: h.spaceID("sG"))
        h.pump()
        let g = h.world.openWindow(pid: 3, app: "Telegram")
        h.pump()

        // Simulate stale AXUIElement / busy app when 815 arrives: windowInfo returns nil, but
        // SkyLight space and bounds queries still answer.
        h.world.windowInfoUnavailable.insert(cal)
        h.world.appShowsHiddenWindow(cal, frame: Frame(x: 273, y: 53, w: 915, h: 1068), mode: .orderedAndAX)
        h.pump()
        h.world.windowInfoUnavailable.remove(cal)

        let shown = h.wm.window(id: cal)
        XCTAssertNotNil(shown)
        XCTAssertEqual(shown?.space, 2, "must not stay stuck on old space sC")
        XCTAssertEqual(h.world.windows[g]?.frame.w, 712)
        h.checkInvariants()
    }

    func testTrackedWindowsCallbackTracksHiddenLifecycleAndCleanup() {
        let h = Harness(config: config(layout: .bsp))
        var trackedEvents: [Set<Int>] = []
        var snapshotEvents = 0
        h.wm.onTrackedWindowsChanged = { trackedEvents.append(Set($0.map(\.id))) }
        _ = h.wm.subscribe { _ in snapshotEvents += 1 }

        let a = h.world.openWindow(pid: 1, app: "Safari")
        h.pump()
        let cal = h.world.openWindow(pid: 2, app: "Calendar")
        h.pump()
        XCTAssertEqual(trackedEvents.last, Set([a, cal]))

        h.world.hidesOnClose.insert(cal)
        XCTAssertTrue(h.wm.closeWindow(.id(cal)))
        h.pump()
        // Hidden window leaves the public snapshot, but stays in trackedWindows for SLS 815/804.
        XCTAssertNil(h.wm.window(id: cal))
        XCTAssertEqual(Set(h.wm.trackedWindows.map(\.id)), Set([a, cal]))

        // Destroying the hidden window does not change the public snapshot, yet must still notify
        // onTrackedWindowsChanged so platform subscriptions are cleaned up immediately.
        let snapsBeforeDestroy = snapshotEvents
        let trackedCountBeforeDestroy = trackedEvents.count
        h.world.userClose(cal)
        h.pump()
        XCTAssertEqual(snapshotEvents, snapsBeforeDestroy, "bar snapshot unchanged")
        XCTAssertEqual(trackedEvents.count, trackedCountBeforeDestroy + 1, "tracked callback fires")
        XCTAssertEqual(trackedEvents.last, Set([a]))
        h.checkInvariants()
    }

    func testFocusRecentAndDisplaySkipOrderedOutWindow() {
        let d1 = SystemDisplay(id: 1, uuid: "D1", frame: Frame(x: 0, y: 0, w: 1440, h: 900))
        let d2 = SystemDisplay(id: 2, uuid: "D2", frame: Frame(x: 1440, y: 0, w: 1440, h: 900))
        let world = FakeWorld(displays: [d1, d2], spacesPerDisplay: [1, 1])
        let h = Harness(world: world, config: config(layout: .bsp))
        let a = h.world.openWindow(pid: 1, app: "Safari")
        h.pump()
        let cal = h.world.openWindow(pid: 2, app: "Calendar")
        h.pump()
        // Move Calendar to display 2 so it becomes lastFocusedBySpace there, then hide it.
        XCTAssertTrue(h.wm.moveWindowToDisplay(.id(cal), target: .index(2), followFocus: true))
        h.pump()
        let d2Other = h.world.openWindow(pid: 3, app: "Notes", space: world.spaces[1].id)
        h.pump()
        h.world.userFocus(cal)
        h.pump()
        h.world.hidesOnClose.insert(cal)
        XCTAssertTrue(h.wm.closeWindow(.id(cal)))
        h.pump()
        XCTAssertEqual(h.wm.recentWindowID, cal)
        XCTAssertFalse(h.wm.focusWindow(.recent), "focus recent must skip hidden window")

        // Switch focus back to display 1 (Safari), so recentWindowID moves away from cal.
        XCTAssertTrue(h.wm.focusWindow(.id(a)))
        h.pump()
        XCTAssertFalse(h.wm.focusWindow(.id(cal)), "cannot focus hidden window by id")

        // Focusing display 2 must pick Notes, not the hidden Calendar window.
        XCTAssertTrue(h.wm.focusDisplay(.index(2)))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, d2Other)

        // If Calendar actually became visible again without obi noticing, explicit focus by id
        // rechecks ordered state instead of trusting a stale cache.
        h.world.appShowsHiddenWindow(cal, space: world.spaces[1].id, mode: .silent)
        XCTAssertTrue(h.wm.focusWindow(.id(cal)))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, cal)

        // Focusing display 2 also skips an app hidden via Cmd+H.
        XCTAssertTrue(h.wm.focusWindow(.id(a)))
        h.pump()
        h.world.hideApp(pid: 2, true)
        h.pump()
        XCTAssertTrue(h.wm.focusDisplay(.index(2)))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, d2Other)
        h.checkInvariants()
    }

    /// Regression from live check: closing a hidden-on-close window while it is on an inactive
    /// space does not always deliver SLS 816, so `isOrderedOut` stays false. When the app later
    /// shows that window on another space, 815 / AX events must still move it to the new space.
    func testHiddenWindowWithMissedOrderOutOnInactiveSpaceReopensOnAnotherSpace() {
        let modes: [FakeWorld.ShowHiddenMode] = [.orderedAndAX, .axFocusThenCreate, .axCreateThenFocus]
        for mode in modes {
            let h = Harness(config: config(layout: .bsp), labels: ["sC", "sG"])
            let a = h.world.openWindow(pid: 1, app: "Safari")
            h.pump()
            let cal = h.world.openWindow(pid: 2, app: "Calendar")
            h.pump()

            // Leave sC, then hide Calendar without delivering SLS 816.
            h.world.userSwitchSpace(to: h.spaceID("sG"))
            h.pump()
            let g = h.world.openWindow(pid: 3, app: "Telegram")
            h.pump()
            h.world.windows[cal]?.presence = .orderedOut
            h.world.windows[cal]?.spaceHint = h.spaceID("sC")

            // Reopen Calendar on sG: model still thinks cal is not ordered out and lives on sC.
            h.world.appShowsHiddenWindow(cal, frame: Frame(x: 273, y: 53, w: 915, h: 1068), mode: mode)
            h.pump()

            let shown = h.wm.window(id: cal)
            XCTAssertNotNil(shown, "mode=\(mode)")
            XCTAssertEqual(shown?.space, 2, "mode=\(mode): moved from stale sC to sG")
            XCTAssertEqual(h.world.windows[g]?.frame.w, 712, "mode=\(mode): tiled next to Telegram")
            h.checkInvariants()

            // Returning to sC flushes the dirty space so Safari expands to full width.
            h.world.userSwitchSpace(to: h.spaceID("sC"))
            h.pump()
            XCTAssertEqual(h.world.windows[a]?.frame.w, 1432, "mode=\(mode): sC survivor expands on return")
            h.checkInvariants()
        }
    }

    /// Regression from live check: AX window_created can fire while WindowServer still reports no
    /// space (`isOrderedOut == true`), and SLS 815 can fire before `onTrackedWindowsChanged`
    /// subscribes the new window. The post-subscribe check in `commit()` must recover it.
    func testNewWindowOrderedInBeforeSLSSubscriptionRecoversImmediately() {
        let h = Harness(config: config(layout: .bsp), labels: ["sC", "sG"])
        let g = h.world.openWindow(pid: 3, app: "Telegram")
        h.pump()

        // Create a window whose initial `describe()` reports isOrderedOut == true, and flip it to
        // ordered-in right as the platform subscribes (modeling 815 lost before subscribe).
        var calID: Int?
        h.wm.onTrackedWindowsChanged = { refs in
            if let id = calID, refs.contains(where: { $0.id == id }) {
                h.world.windows[id]?.presence = .onSpace(h.spaceID("sC"))
            }
        }
        let cal = h.world.openWindow(pid: 2, app: "Calendar")
        calID = cal
        h.world.windows[cal]?.presence = .orderedOut
        h.world.windows[cal]?.spaceHint = nil
        h.pump()

        let shown = h.wm.window(id: cal)
        XCTAssertNotNil(shown, "post-subscribe check must recover the window without waiting for another event")
        XCTAssertEqual(shown?.space, 1)
        XCTAssertEqual(h.world.windows[g]?.frame.w, 712)
        h.checkInvariants()
    }

    /// A minimized window whose AX element is missing reports `offSpaceUnknown` on a WindowServer
    /// presence probe. A stray SLS 816 or non-AX resync must keep it `.minimized`, not downgrade it
    /// to `.orderedOut`.
    func testMinimizedWindowWithoutAXIsNotDowngradedToOrderedOut() {
        let h = Harness(config: config(layout: .bsp), labels: ["sC", "sG"])
        let a = h.world.openWindow(pid: 1, app: "Safari")
        let b = h.world.openWindow(pid: 2, app: "Calendar")
        h.pump()
        h.world.userMinimize(b, true)
        h.pump()
        XCTAssertEqual(h.wm.trackedPresence(id: b), .minimized(lastSpaceID: h.spaceID("sC")))

        // AX disappears for Calendar; WindowServer probe now returns `.offSpaceUnknown`.
        h.world.axUnavailable.insert(2)
        h.wm.windowOrdered(id: b)
        XCTAssertEqual(h.wm.trackedPresence(id: b), .minimized(lastSpaceID: h.spaceID("sC")))
        XCTAssertTrue(h.logs.contains { $0.contains("presence: wid=\(b)") && $0.contains("kept minimized") && $0.contains("on offSpaceUnknown [sls]") })
        XCTAssertNotNil(h.wm.window(id: b), "minimized window stays in snapshot")
        XCTAssertEqual(h.wm.window(id: b)?.isMinimized, true)
        XCTAssertEqual(h.wm.focusedWindowID, a)

        // Deminimizing brings it back onto the space and into the layout tree.
        h.world.axUnavailable.remove(2)
        h.world.userMinimize(b, false)
        h.pump()
        XCTAssertEqual(h.wm.trackedPresence(id: b), .onSpace(h.spaceID("sC")))
        XCTAssertEqual(h.world.windows[a]?.frame.w, 712)
        h.checkInvariants()
    }

    /// When SLS 816 was missed while a window sat on an inactive space, returning to that space
    /// lets `validateVisibleSpaces` catch that WindowServer no longer lists it and transition it
    /// to `.orderedOut`.
    func testMissedOrderOutOnInactiveSpaceIsCaughtOnSpaceReturn() {
        let h = Harness(config: config(layout: .bsp), labels: ["sC", "sG"])
        let a = h.world.openWindow(pid: 1, app: "Safari")
        let cal = h.world.openWindow(pid: 2, app: "Calendar")
        h.pump()
        XCTAssertEqual(h.world.windows[a]?.frame.w, 712)

        h.world.userSwitchSpace(to: h.spaceID("sG"))
        h.pump()
        // Hide Calendar silently (no SLS 816 delivered).
        h.world.windows[cal]?.presence = .orderedOut
        h.world.windows[cal]?.spaceHint = nil

        // Return to sC: validateVisibleSpaces must detect the missing window and expand Safari.
        h.world.userSwitchSpace(to: h.spaceID("sC"))
        h.pump()
        XCTAssertEqual(h.wm.trackedPresence(id: cal), .orderedOut(lastSpaceID: h.spaceID("sC")))
        XCTAssertNil(h.wm.window(id: cal))
        XCTAssertEqual(h.world.windows[a]?.frame.w, 1432)
        XCTAssertTrue(h.logs.contains { $0.contains("presence: wid=\(cal)") && $0.contains("[validate]") })
        h.checkInvariants()
    }

    /// Presence transitions are logged with their source so logs distinguish SLS 815/816 from AX
    /// and validation fallbacks.
    func testPresenceTransitionsLogWithSource() {
        let h = Harness(config: config(layout: .bsp), labels: ["sC", "sG"])
        let cal = h.world.openWindow(pid: 2, app: "Calendar")
        h.pump()
        h.world.hidesOnClose.insert(cal)
        XCTAssertTrue(h.wm.closeWindow(.id(cal)))
        h.pump()
        XCTAssertTrue(h.logs.contains {
            $0.contains("presence: wid=\(cal) app=\"Calendar\" onSpace(sC(#1)) -> orderedOut(sC(#1)) [sls]")
        }, "expected sls transition log, got: \(h.logs)")

        h.world.userSwitchSpace(to: h.spaceID("sG"))
        h.pump()
        h.world.appShowsHiddenWindow(cal, mode: .axCreateThenFocus)
        h.pump()
        XCTAssertTrue(h.logs.contains {
            $0.contains("presence: wid=\(cal) app=\"Calendar\" orderedOut(sC(#1)) -> onSpace(sG(#2)) [ax_created]")
        }, "expected ax_created transition log, got: \(h.logs)")
        h.checkInvariants()
    }

    /// Destroying the space a minimized window came from clears its lastSpaceID hint without
    /// untracking the live window.
    func testDestroyedSpaceKeepsMinimizedWindowTracked() {
        let h = Harness(config: config(layout: .bsp), labels: ["s1", "s2"])
        let s1 = h.spaceID("s1")
        let s2 = h.spaceID("s2")
        h.world.userSwitchSpace(to: s2)
        h.pump()
        let w = h.world.openWindow(pid: 2, app: "Notes")
        h.pump()
        h.world.userMinimize(w, true)
        h.pump()
        XCTAssertEqual(h.wm.trackedPresence(id: w), .minimized(lastSpaceID: s2))
        h.world.userSwitchSpace(to: s1)
        h.pump()

        XCTAssertTrue(h.world.removeSpace(displayID: 1, indexOnDisplay: 2))
        h.world.windows[w]?.presence = .minimized
        h.world.windows[w]?.spaceHint = nil
        h.wm.spaceSetChanged()
        h.pump()

        XCTAssertEqual(h.wm.trackedPresence(id: w), .minimized(lastSpaceID: nil))
        XCTAssertNotNil(h.wm.window(id: w))
        h.checkInvariants()
    }

    /// `window --focus next/prev` checks WindowServer's current-space list so a window that
    /// returned without SLS 815 or AX events is recovered instead of skipped forever.
    func testFocusCycleRecoversSilentlyReturnedWindowOnFocusedSpace() {
        let h = Harness(config: config(layout: .bsp), labels: ["sC", "sG"])
        let a = h.world.openWindow(pid: 1, app: "Safari")
        let cal = h.world.openWindow(pid: 2, app: "Calendar")
        h.pump()
        h.world.hidesOnClose.insert(cal)
        XCTAssertTrue(h.wm.closeWindow(.id(cal)))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, a)
        XCTAssertNil(h.wm.window(id: cal))

        // Calendar reappears silently on sC without delivering SLS 815 or AX events.
        h.world.appShowsHiddenWindow(cal, space: h.spaceID("sC"), mode: .silent)
        XCTAssertTrue(h.wm.focusWindow(.next))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, cal)
        XCTAssertEqual(h.wm.trackedPresence(id: cal), .onSpace(h.spaceID("sC")))
        h.checkInvariants()
    }

    /// On resync, the backend's display-visible space hint for a minimized window must not
    /// overwrite the space obi already observed before minimization.
    func testResyncPreservesObservedMinimizedLastSpace() {
        let h = Harness(config: config(layout: .bsp), labels: ["s1", "s2"])
        let s1 = h.spaceID("s1")
        let s2 = h.spaceID("s2")
        let w = h.world.openWindow(pid: 2, app: "Notes")
        h.pump()
        h.world.userMinimize(w, true)
        h.pump()
        XCTAssertEqual(h.wm.trackedPresence(id: w), .minimized(lastSpaceID: s1))

        h.world.userSwitchSpace(to: s2)
        h.pump()
        // Simulate backend's displayVisibleSpaceID fallback reporting current space s2 on resync.
        h.world.windows[w]?.presence = .minimized
        h.world.windows[w]?.spaceHint = s2
        h.wm.resync(reason: "wake")
        h.pump()
        XCTAssertEqual(h.wm.trackedPresence(id: w), .minimized(lastSpaceID: s1))
        XCTAssertEqual(h.wm.window(id: w)?.space, 1)
    }

    /// When a focused window leaves its space and macOS reports an untracked window as focused,
    /// the model must still clear focus from the outgoing off-space window.
    func testOffSpaceTransitionClearsFocusWhenSystemFocusesUntrackedWindow() {
        let h = Harness(config: config(layout: .bsp), labels: ["s1", "s2"])
        let w = h.world.openWindow(pid: 2, app: "Notes")
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, w)

        // System focus jumps to an untracked window id before the minimize event lands.
        h.world.focused = 9999
        h.world.windows[w]?.presence = .minimized
        h.world.windows[w]?.spaceHint = h.spaceID("s1")
        h.wm.windowMinimized(id: w, minimized: true)
        XCTAssertNil(h.wm.focusedWindowID, "focus must not remain on a minimized window")
    }

    /// Regression: AX focused arrives before created, the window is created while still off-space,
    /// and `post_subscribe` moves it to `.onSpace`. `setPresence` must recover `lostFocusWindowID`.
    func testLostFocusRecoveredWhenOffSpaceWindowEntersFirstSpace() {
        let h = Harness(config: config(layout: .bsp), labels: ["sC", "sG"])
        let existing = h.world.openWindow(pid: 1, app: "Safari")
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, existing)

        var calID: Int?
        h.wm.onTrackedWindowsChanged = { refs in
            if let id = calID, refs.contains(where: { $0.id == id }) {
                h.world.windows[id]?.presence = .onSpace(h.spaceID("sC"))
            }
        }
        let cal = h.world.openWindow(pid: 2, app: "Calendar", focusEventFirst: true)
        calID = cal
        h.world.windows[cal]?.presence = .orderedOut
        h.world.windows[cal]?.spaceHint = nil
        h.pump()

        XCTAssertEqual(h.wm.trackedPresence(id: cal), .onSpace(h.spaceID("sC")))
        XCTAssertEqual(h.wm.focusedWindowID, cal)
        h.checkInvariants()
    }

    /// Regression: a new window created while still off-space defers rules until its first
    /// `.onSpace` transition so space rules apply instead of failing while off-space.
    func testDeferredRulesApplyWhenOffSpaceWindowGetsFirstSpace() {
        var cfg = config(layout: .bsp)
        cfg.rules = [WindowRule(label: "cal", app: "^Calendar$", space: "sG")]
        let h = Harness(config: cfg, labels: ["sC", "sG"])

        var calID: Int?
        h.wm.onTrackedWindowsChanged = { refs in
            if let id = calID, refs.contains(where: { $0.id == id }) {
                h.world.windows[id]?.presence = .onSpace(h.spaceID("sC"))
            }
        }
        let cal = h.world.openWindow(pid: 2, app: "Calendar")
        calID = cal
        h.world.windows[cal]?.presence = .orderedOut
        h.world.windows[cal]?.spaceHint = nil
        h.pump()

        XCTAssertEqual(h.wm.trackedPresence(id: cal), .onSpace(h.spaceID("sG")))
        XCTAssertEqual(h.label(ofWindow: cal), "sG")
        XCTAssertTrue(h.logs.contains { $0.contains("rule: wid=\(cal)") && $0.contains("deferred [off-space") })
        h.checkInvariants()
    }

    /// Regression: applying rules to existing windows must not invoke `backend.moveWindow` for
    /// minimized or ordered-out windows (which have no WindowServer space to move).
    func testApplyRulesDoesNotCallBackendMoveForOffSpaceWindows() {
        var cfg = config(layout: .bsp)
        cfg.rules = [
            WindowRule(label: "cal", app: "^Calendar$", space: "sG"),
            WindowRule(label: "notes", app: "^Notes$", space: "sG"),
        ]
        let h = Harness(config: cfg, labels: ["sC", "sG"])
        let cal = h.world.openWindow(pid: 2, app: "Calendar")
        let notes = h.world.openWindow(pid: 3, app: "Notes")
        h.pump()
        h.world.userSwitchSpace(to: h.spaceID("sG"))
        h.pump()
        h.world.hidesOnClose.insert(cal)
        XCTAssertTrue(h.wm.closeWindow(.id(cal)))
        h.world.userMinimize(notes, true)
        h.pump()

        let movesBefore = h.world.calls.moveWindow.count
        _ = h.wm.applyAllRulesToExistingWindows()
        _ = h.wm.applyAdHocRule(WindowRule(label: "adhoc", app: "^(Calendar|Notes)$", space: "sC"))
        XCTAssertEqual(h.world.calls.moveWindow.count, movesBefore, "must not call backend.moveWindow for off-space windows")
        h.checkInvariants()
    }

    /// Regression: `resync` with `handoffFocus: false` must clear model focus if the previously
    /// focused window went off-space and macOS reports an untracked window as focused.
    func testResyncClearsFocusWhenFocusedWindowIsNowMinimizedAndSystemFocusUntracked() {
        let h = Harness(config: config(layout: .bsp), labels: ["s1", "s2"])
        let w = h.world.openWindow(pid: 2, app: "Notes")
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, w)

        h.world.windows[w]?.presence = .minimized
        h.world.windows[w]?.spaceHint = h.spaceID("s1")
        h.world.focused = 9999
        h.wm.resync(reason: "wake")
        XCTAssertNil(h.wm.focusedWindowID, "resync must never leave focus on a minimized window")
    }

    /// `focusWindow(.next)` ignores minimized windows listed by SLS `0x7` without extra `windowInfo`
    /// IPC while still recovering an ordered-out window that returned silently.
    func testFocusCycleSkipsMinimizedWithoutExtraWindowInfoIPC() {
        let h = Harness(config: config(layout: .bsp), labels: ["s1", "s2"])
        let a = h.world.openWindow(pid: 1, app: "Safari")
        let b = h.world.openWindow(pid: 2, app: "Notes")
        let c = h.world.openWindow(pid: 3, app: "Terminal")
        h.pump()
        h.world.userMinimize(b, true)
        h.pump()

        let infoBefore = h.world.calls.windowInfo
        XCTAssertTrue(h.wm.focusWindow(.next))
        h.pump()
        XCTAssertEqual(h.world.calls.windowInfo, infoBefore, "minimized window in SLS 0x7 must not trigger windowInfo IPC")
        XCTAssertTrue(h.wm.focusedWindowID == a || h.wm.focusedWindowID == c)
        h.checkInvariants()
    }

    /// Cmd+H hidden apps keep their `.onSpace` presence (with `isHidden: true` in snapshot) even if
    /// WindowServer delivers an SLS 816 order-out event while the app is hidden.
    func testCmdHHiddenAppStaysOnSpaceInSnapshotAcrossSLSOrderOut() {
        let h = Harness(config: config(layout: .bsp), labels: ["s1", "s2"])
        let a = h.world.openWindow(pid: 1, app: "Safari")
        let notes = h.world.openWindow(pid: 2, app: "Notes")
        h.pump()

        h.world.hideApp(pid: 2, true)
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, a)
        // Simulate WindowServer ordering out the hidden app's window after Cmd+H.
        h.world.windows[notes]?.presence = .orderedOut
        h.world.windows[notes]?.spaceHint = h.spaceID("s1")
        h.wm.windowOrdered(id: notes)

        XCTAssertEqual(h.wm.trackedPresence(id: notes), .onSpace(h.spaceID("s1")))
        XCTAssertEqual(h.wm.window(id: notes)?.isHidden, true)
        XCTAssertEqual(h.wm.window(id: notes)?.isVisible, false)
        XCTAssertTrue(h.logs.contains { $0.contains("presence: wid=\(notes)") && $0.contains("kept onSpace") && $0.contains("[hidden, sls]") })
    }

    func testWakeWhileAXDoesNotAnswerKeepsWindowsTiled() {
        // Regression: after sleep, AX did not answer during the resync, the window was
        // described as "cannot move", became floating, and the next window took the screen.
        let h = Harness(config: config(layout: .bsp))
        let term = h.world.openWindow(pid: 1, app: "Ghostty")
        h.pump()
        h.world.axUnavailable.insert(1)
        h.wm.resync(reason: "wake")
        h.pump()
        XCTAssertEqual(h.wm.window(id: term)?.isFloating, false)
        h.world.axUnavailable.removeAll()
        let other = h.world.openWindow(pid: 1, app: "Ghostty")
        h.pump()
        XCTAssertEqual(h.world.windows[term]?.frame.w, 712)
        XCTAssertEqual(h.world.windows[other]?.frame.w, 712)
        h.checkInvariants()
    }

    func testCloseRefusedByTheAppKeepsTheWindowTiled() {
        let h = Harness()
        let w = h.world.openWindow(pid: 1, app: "TextEdit")
        h.pump()
        h.world.refusesClose.insert(w)
        XCTAssertTrue(h.wm.closeWindow(.id(w)))
        h.pump()
        XCTAssertNotNil(h.wm.window(id: w))
        h.checkInvariants()
    }

    func testNonStandardWindowsNeverSplitTheTree() {
        let world = FakeWorld(displays: [SystemDisplay(id: 1, uuid: "D1", frame: Frame(x: 0, y: 0, w: 3008, h: 1692))], spacesPerDisplay: [1])
        let left = world.addExistingWindow(pid: 1, app: "Ghostty", space: 10)
        world.addExistingWindow(pid: 2, app: "Chrome", space: 10)
        world.focused = left
        let h = Harness(world: world, config: config(layout: .bsp, padding: 0))
        let expected = world.windows[left]!.frame
        XCTAssertEqual(expected.h, 1692)

        var ids: [Int] = []
        ids.append(world.addExistingWindow(pid: 1, app: "Ghostty", space: 10, subrole: "AXDialog"))
        ids.append(world.addExistingWindow(pid: 1, app: "Ghostty", space: 10, subrole: "AXUnknown"))
        ids.append(world.addExistingWindow(pid: 1, app: "Ghostty", space: 10, layer: "above"))
        ids.append(world.addExistingWindow(pid: 1, app: "Ghostty", space: 10, isRoot: false))
        let sticky = world.addExistingWindow(pid: 1, app: "Ghostty", space: 10)
        world.windows[sticky]?.isSticky = true
        let fixed = world.addExistingWindow(pid: 1, app: "Ghostty", space: 10)
        world.windows[fixed]?.canMove = false
        let small = world.addExistingWindow(pid: 1, app: "Ghostty", space: 10, frame: Frame(x: 100, y: 100, w: 300, h: 200))
        world.windows[small]?.canResize = false
        ids += [sticky, fixed, small]
        for id in ids { world.queue.append(.created(id)) }
        h.pump()

        XCTAssertEqual(world.windows[left]?.frame, expected)
        for id in ids { XCTAssertEqual(h.wm.window(id: id)?.isFloating, true, "window \(id)") }
        XCTAssertTrue(h.logs.contains { $0.contains("tree-skip") })
        h.checkInvariants()
    }

    func testUsableFrameExcludesNotchAndMenuBar() {
        let world = FakeWorld(displays: [SystemDisplay(id: 1, uuid: "D1", frame: Frame(x: 0, y: 0, w: 1710, h: 1112),
                                                       usableFrame: Frame(x: 0, y: 38, w: 1710, h: 1074))], spacesPerDisplay: [1])
        let w = world.addExistingWindow(pid: 1, app: "Ghostty", space: 10)
        let h = Harness(world: world)
        XCTAssertEqual(world.windows[w]?.frame, Frame(x: 4, y: 40, w: 1702, h: 1068))
        XCTAssertEqual(h.wm.displays.first?.frame, Frame(x: 0, y: 0, w: 1710, h: 1112))
    }

    func testClippingTopKeepsBottomEdge() {
        // Notch display at 1280x832: menu bar 28 pt, obi bar 35 pt.
        let visible = Frame(x: 0, y: 28, w: 1280, h: 804)
        XCTAssertEqual(visible.clippingTop(to: 35), Frame(x: 0, y: 35, w: 1280, h: 797))
        // Menu bar taller than the bar (37.5 pt notch): unchanged.
        let native = Frame(x: 0, y: 37.5, w: 1710, h: 1074.5)
        XCTAssertEqual(native.clippingTop(to: 35), native)
        XCTAssertEqual(visible.clippingTop(to: 2000), Frame(x: 0, y: 832, w: 1280, h: 0))
    }

    func testFractionalUsableFrameSnapsEdgesInward() {
        // Real notch display: NSScreen.visibleFrame is 1074.5 pt tall (menu bar 37.5 pt).
        let world = FakeWorld(displays: [SystemDisplay(id: 1, uuid: "D1", frame: Frame(x: 0, y: 0, w: 1710, h: 1112),
                                                       usableFrame: Frame(x: 0, y: 37.5, w: 1710, h: 1074.5))], spacesPerDisplay: [1])
        let w1 = world.addExistingWindow(pid: 1, app: "Ghostty", space: 10)
        world.focused = w1
        let h = Harness(world: world, config: config(layout: .bsp))
        XCTAssertEqual(world.windows[w1]?.frame, Frame(x: 4, y: 40, w: 1702, h: 1068))

        let w2 = world.openWindow(pid: 1, app: "Ghostty")
        h.pump()
        world.focused = w2
        let w3 = world.openWindow(pid: 1, app: "Ghostty")
        h.pump()
        XCTAssertEqual(world.windows[w1]?.frame, Frame(x: 4, y: 40, w: 847, h: 1068))
        XCTAssertEqual(world.windows[w2]?.frame, Frame(x: 859, y: 40, w: 847, h: 530))
        XCTAssertEqual(world.windows[w3]?.frame, Frame(x: 859, y: 578, w: 847, h: 530))
        h.checkInvariants()
    }

    func testBarlessDisplayMatchesBottomPaddingAtTopWhileBarDisplayKeepsTopPadding() {
        let builtIn = SystemDisplay(
            id: 1, uuid: "D1",
            frame: Frame(x: 0, y: 0, w: 1710, h: 1112),
            usableFrame: Frame(x: 0, y: 37.5, w: 1710, h: 1074.5)
        )
        let upperExternal = SystemDisplay(
            id: 2, uuid: "D2",
            frame: Frame(x: 0, y: -1050, w: 1680, h: 1050),
            usableFrame: Frame(x: 0, y: -1050, w: 1680, h: 1050)
        )
        let world = FakeWorld(displays: [builtIn, upperExternal], spacesPerDisplay: [1, 1])
        let w1 = world.addExistingWindow(pid: 1, app: "Ghostty", space: 10)
        let w2 = world.addExistingWindow(pid: 2, app: "Safari", space: 20)
        let h = Harness(world: world)

        // Built-in display has a notch/obi bar at the top: keeps tuned top_padding = 2.
        XCTAssertEqual(world.windows[w1]?.frame, Frame(x: 4, y: 40, w: 1702, h: 1068))
        // Upper display has no bar/menu bar at the top: matches bottom_padding = 4 symmetrically.
        XCTAssertEqual(world.windows[w2]?.frame, Frame(x: 4, y: -1046, w: 1672, h: 1042))

        // Explicit top_padding larger than bottom_padding is never shrunk on a barless display.
        var tallerTop = config()
        tallerTop.topPadding = 10
        h.wm.reloadConfig(wm: tallerTop, borders: BordersConfig())
        XCTAssertEqual(h.wm.usableFrame(for: upperExternal), Frame(x: 4, y: -1040, w: 1672, h: 1036))

        // Explicit external_bar_top means the top is not a bare screen edge: keep top_padding = 2.
        var extBar = config()
        extBar.externalBarTop = 30
        h.wm.reloadConfig(wm: extBar, borders: BordersConfig())
        XCTAssertEqual(h.wm.usableFrame(for: upperExternal), Frame(x: 4, y: -1018, w: 1672, h: 1014))
        h.checkInvariants()
    }

    func testSmallOriginDriftAndSpawnOffsetAreRestoredWhileSizeAdjustmentStays() {
        let upperExternal = SystemDisplay(
            id: 2, uuid: "D2",
            frame: Frame(x: 0, y: -1050, w: 1680, h: 1050),
            usableFrame: Frame(x: 0, y: -1050, w: 1680, h: 1050)
        )
        let world = FakeWorld(displays: [upperExternal], spacesPerDisplay: [1])
        let tile = Frame(x: 4, y: -1046, w: 1672, h: 1042)
        // Window spawns 2 pt above target (like Yandex Disk at y = -1050 when target was -1048).
        let w1 = world.addExistingWindow(pid: 1, app: "Safari", space: 10, frame: Frame(x: 4, y: -1048, w: 1672, h: 1042))
        let h = Harness(world: world)
        XCTAssertEqual(world.windows[w1]?.frame, tile, "2 pt spawn offset must still be laid out")

        // 1 pt origin drift (like Safari shifting (4,-1046) -> (3,-1047)) must snap back after settleDelay.
        world.userSetFrame(w1, Frame(x: 3, y: -1047, w: 1672, h: 1042))
        h.pump()
        h.advance(by: 0.5)
        XCTAssertEqual(world.windows[w1]?.frame, tile, "1 pt origin drift must be snapped back")

        // Pure size adjustment keeping exact origin (terminal cell snapping) is still accepted.
        let snapped = Frame(x: 4, y: -1046, w: 1672, h: 1036)
        world.userSetFrame(w1, snapped)
        h.pump()
        h.advance(by: 0.5)
        XCTAssertEqual(world.windows[w1]?.frame, snapped, "in-place size snap must not be fought")
        h.checkInvariants()
    }

    func testMinimizeAndHideRemoveFromLayoutAndRestore() {
        let h = Harness(config: config(layout: .bsp))
        let a = h.world.openWindow(pid: 1, app: "A")
        h.pump()
        let b = h.world.openWindow(pid: 2, app: "B")
        h.pump()
        XCTAssertEqual(h.world.windows[a]?.frame.w, 712)
        h.world.userMinimize(b, true)
        h.pump()
        XCTAssertEqual(h.world.windows[a]?.frame.w, 1432)
        h.checkInvariants()
        h.world.userMinimize(b, false)
        h.pump()
        XCTAssertEqual(h.world.windows[a]?.frame.w, 712)
        h.world.hideApp(pid: 1, true)
        h.pump()
        XCTAssertEqual(h.world.windows[b]?.frame.w, 1432)
        h.checkInvariants()
    }

    // MARK: - Window commands

    func testFocusWindowOnHiddenSpaceSwitchesThenFocuses() {
        let world = FakeWorld()
        let a = world.addExistingWindow(pid: 1, app: "A", space: 10)
        let b = world.addExistingWindow(pid: 2, app: "B", space: 11)
        world.focused = a
        let h = Harness(world: world, labels: ["s1", "s2", "s3"])
        XCTAssertTrue(h.wm.focusWindow(.id(b)))
        XCTAssertEqual(world.calls.focusSpace.count, 1)
        XCTAssertTrue(world.calls.focusWindow.isEmpty)
        h.pump()
        XCTAssertEqual(world.calls.focusWindow, [b])
        XCTAssertEqual(h.wm.focusedWindowID, b)
        h.checkInvariants()
    }

    func testMovingTheFocusedWindowAwayKeepsFocusHere() {
        let h = Harness(labels: ["s1", "s2", "s3"])
        let a = h.world.openWindow(pid: 1, app: "A")
        h.pump()
        let b = h.world.openWindow(pid: 2, app: "B")
        h.pump()
        XCTAssertTrue(h.wm.moveWindowToSpace(.focused, target: .label("s2")))
        h.pump()
        XCTAssertEqual(h.label(ofWindow: b), "s2")
        XCTAssertEqual(h.wm.focusedWindowID, a)
        h.checkInvariants()
    }

    func testMoveWithFocusFollowsAfterTheSwitch() {
        let h = Harness(labels: ["s1", "s2", "s3"])
        h.world.openWindow(pid: 1, app: "A")
        h.pump()
        let b = h.world.openWindow(pid: 2, app: "B")
        h.pump()
        XCTAssertTrue(h.wm.moveWindowToSpace(.focused, target: .label("s3"), followFocus: true))
        h.pump()
        XCTAssertEqual(h.wm.focusedSpaceID, h.spaceID("s3"))
        XCTAssertEqual(h.wm.focusedWindowID, b)
        h.checkInvariants()
    }

    func testSwapFailsOnFloatAndRotateFailsOnStack() {
        let h = Harness()
        h.world.openWindow(pid: 1, app: "A")
        h.pump()
        h.world.openWindow(pid: 2, app: "B")
        h.pump()
        XCTAssertFalse(h.wm.rotateSpace(.focused, degrees: 90))
        XCTAssertTrue(h.wm.setSpaceLayout(.focused, layout: .bsp))
        XCTAssertTrue(h.wm.rotateSpace(.focused, degrees: 90))
        XCTAssertTrue(h.wm.toggleWindow(.focused, kind: .float))
        XCTAssertFalse(h.wm.swapWindow(.focused, direction: .east))
        XCTAssertTrue(h.wm.moveWindow(.focused, spec: .rel(dx: 100, dy: 0)))
        h.pump()
        h.checkInvariants()
    }

    func testFocusNextPrevCyclesSpaceWindowsAndWraps() {
        let world = FakeWorld()
        let a = world.addExistingWindow(pid: 1, app: "A", space: 10)
        let b = world.addExistingWindow(pid: 2, app: "B", space: 10)
        world.addExistingWindow(pid: 3, app: "Wispr Flow", space: 10)
        world.addExistingWindow(pid: 4, app: "C", space: 11)
        world.addExistingWindow(pid: 5, app: "Ghostty", space: 10, subrole: "AXFloatingWindow")
        let d = world.addExistingWindow(pid: 6, app: "D", space: 10)
        world.focused = b
        var c = config(layout: .bsp)
        c.focusCycleExclude = ["wispr flow"]
        let h = Harness(world: world, config: c, labels: ["s1", "s2", "s3"])
        XCTAssertTrue(h.wm.toggleWindow(.id(d), kind: .float))

        // Floating windows count, other spaces, panels and excluded apps do not; id order wraps.
        XCTAssertTrue(h.wm.focusWindow(.next))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, d)
        XCTAssertTrue(h.wm.focusWindow(.next))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, a)
        XCTAssertTrue(h.wm.focusWindow(.prev))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, d)
        h.checkInvariants()
    }

    func testSmallUnknownWindowIsAPanelAndNeverTakesFocus() {
        let world = FakeWorld()
        let page = world.addExistingWindow(pid: 1, app: "Safari", space: 10)
        let term = world.addExistingWindow(pid: 2, app: "Ghostty", space: 10)
        let onUsed = world.addExistingWindow(pid: 1, app: "Safari", space: 10,
                                             frame: Frame(x: 13, y: 1079, w: 1014, h: 20), subrole: "AXUnknown")
        let onEmpty = world.addExistingWindow(pid: 1, app: "Safari", space: 11,
                                              frame: Frame(x: 13, y: 1079, w: 585, h: 20), subrole: "AXUnknown")
        world.focused = page
        let h = Harness(world: world, config: config(layout: .stack), labels: ["s1", "s2", "s3"])
        XCTAssertEqual(h.wm.window(id: onUsed)?.isPanel, true)
        XCTAssertEqual(h.wm.window(id: onEmpty)?.isPanel, true)

        XCTAssertTrue(h.wm.focusWindow(.next))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, term)
        XCTAssertTrue(h.wm.focusWindow(.next))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, page, "the cycle skips the status bar")

        XCTAssertTrue(h.wm.focusSpace(.label("s2")))
        h.pump()
        XCTAssertEqual(h.wm.focusedSpaceID, 11)
        XCTAssertFalse(world.calls.focusWindow.contains(onUsed))
        XCTAssertFalse(world.calls.focusWindow.contains(onEmpty))
        h.checkInvariants()
    }

    func testSpaceWithOnlyASmallUnknownWindowOnOtherDisplayIsFocusedAsEmpty() {
        let world = twoDisplays()
        world.focused = world.addExistingWindow(pid: 1, app: "Safari", space: 10)
        let status = world.addExistingWindow(pid: 1, app: "Safari", space: 20,
                                             frame: Frame(x: 13, y: 1079, w: 585, h: 20), subrole: "AXUnknown")
        let h = Harness(world: world, labels: ["s1", "s2", "s3", "s4", "s5"])

        XCTAssertTrue(h.wm.focusSpace(.label("s4")))
        h.pump()
        h.advance(by: 0.5)
        XCTAssertEqual(world.calls.activateDisplay, ["D2"])
        XCTAssertFalse(world.calls.focusWindow.contains(status))
        XCTAssertEqual(h.wm.focusedSpaceID, 20)
        h.checkInvariants()
    }

    func testFullscreenUnknownWindowIsNotAPanel() {
        let world = FakeWorld()
        let page = world.addExistingWindow(pid: 1, app: "Safari", space: 10)
        let slides = world.addExistingWindow(pid: 2, app: "Microsoft PowerPoint", space: 11,
                                             frame: Frame(x: 0, y: 0, w: 1710, h: 1112), subrole: "AXUnknown")
        world.focused = page
        let h = Harness(world: world, config: config(layout: .stack), labels: ["s1", "s2", "s3"])
        XCTAssertEqual(h.wm.window(id: slides)?.isPanel, false)
        XCTAssertEqual(h.wm.window(id: slides)?.isFloating, true)

        XCTAssertTrue(h.wm.focusSpace(.label("s2")))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, slides)
        h.checkInvariants()
    }

    func testUnknownWindowGrowingOutOfAPanelIsPublished() {
        let world = FakeWorld()
        let game = world.addExistingWindow(pid: 1, app: "Game", space: 10,
                                           frame: Frame(x: 100, y: 100, w: 400, h: 300), subrole: "AXUnknown")
        let h = Harness(world: world, config: config(layout: .stack), labels: ["s1", "s2", "s3"])
        var published: [Snapshot] = []
        h.wm.subscribe { published.append($0) }
        published.removeAll()

        world.userSetFrame(game, Frame(x: 100, y: 100, w: 450, h: 300))
        h.pump()
        XCTAssertTrue(published.isEmpty, "a resize that keeps the kind stays off the bar")

        world.userSetFrame(game, Frame(x: 0, y: 0, w: 1710, h: 1112))
        h.pump()
        XCTAssertEqual(published.last?.windows.first { $0.id == game }?.isPanel, false)
        h.checkInvariants()
    }

    func testGrowAndShrinkFollowTheSplitSide() {
        let h = Harness(config: config(layout: .bsp))
        let a = h.world.openWindow(pid: 1, app: "A")
        h.pump()
        XCTAssertFalse(h.wm.resizeWindow(.focused, spec: .grow(50)), "the only window has no split")
        let b = h.world.openWindow(pid: 2, app: "B")
        h.pump()
        XCTAssertEqual(h.world.windows[b]?.frame.w, 712)

        // B is the second child: growing moves its left edge.
        XCTAssertTrue(h.wm.resizeWindow(.focused, spec: .grow(50)))
        h.pump()
        XCTAssertEqual(h.world.windows[b]!.frame.w, 762, accuracy: 2)
        XCTAssertEqual(h.world.windows[a]!.frame.w, 662, accuracy: 2)
        // A is the first child: shrinking moves its right edge.
        XCTAssertTrue(h.wm.resizeWindow(.id(a), spec: .grow(-50)))
        h.pump()
        XCTAssertEqual(h.world.windows[a]!.frame.w, 612, accuracy: 2)

        // Floating: both sides by twice the step, shrinking stops at 200x120.
        XCTAssertTrue(h.wm.toggleWindow(.focused, kind: .float))
        h.pump()
        let f = h.world.windows[b]!.frame
        XCTAssertTrue(h.wm.resizeWindow(.focused, spec: .grow(50)))
        h.pump()
        XCTAssertEqual(h.world.windows[b]?.frame, Frame(x: f.x, y: f.y, w: f.w + 100, h: f.h + 100))
        XCTAssertTrue(h.wm.resizeWindow(.focused, spec: .grow(-5000)))
        h.pump()
        XCTAssertEqual(h.world.windows[b]?.frame, Frame(x: f.x, y: f.y, w: 200, h: 120))

        XCTAssertTrue(h.wm.toggleWindow(.focused, kind: .float))
        XCTAssertTrue(h.wm.setSpaceLayout(.focused, layout: .stack))
        XCTAssertFalse(h.wm.resizeWindow(.focused, spec: .grow(50)), "stack has no split to move")
        h.checkInvariants()
    }

    func testDisplayFocusAndRecentDisplay() {
        let world = FakeWorld(
            displays: [
                SystemDisplay(id: 1, uuid: "D1", frame: Frame(x: 0, y: 0, w: 1440, h: 900)),
                SystemDisplay(id: 2, uuid: "D2", frame: Frame(x: 1440, y: 0, w: 1920, h: 1080)),
            ],
            spacesPerDisplay: [2, 2]
        )
        let a = world.addExistingWindow(pid: 1, app: "A", space: 10)
        let b = world.addExistingWindow(pid: 2, app: "B", space: 20)
        world.focused = a
        let h = Harness(world: world)
        XCTAssertTrue(h.wm.focusDisplay(.index(2)))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, b)
        XCTAssertEqual(h.wm.resolveDisplay(.focused)?.index, 2)
        XCTAssertTrue(h.wm.focusDisplay(.recent))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, a)
        XCTAssertFalse(h.wm.focusDisplay(.index(1)), "already focused")
        h.checkInvariants()

        // A display without windows gets focus through activateDisplay.
        world.userSwitchSpace(to: 21)
        h.pump()
        world.userFocus(a)
        h.pump()
        XCTAssertTrue(h.wm.focusDisplay(.index(2)))
        h.pump()
        h.advance(by: 0.5) // no event for a display focus change: confirmed on the timer
        XCTAssertEqual(world.calls.activateDisplay, ["D2"])
        XCTAssertNil(h.wm.focusedWindowID)
        h.checkInvariants()
    }

    // MARK: - Persistence, borders, rebalancing

    func testLabelsAndLayoutsSurviveRestart() {
        let persistence = InMemoryStatePersistence()
        let world = FakeWorld()
        let h1 = Harness(world: world, persistence: persistence)
        h1.wm.labelSpace(.index(1), label: "sC")
        h1.wm.setSpaceLayout(.index(1), layout: .bsp)
        let h2 = Harness(world: world, persistence: persistence)
        XCTAssertEqual(h2.wm.space(index: 1)?.label, "sC")
        XCTAssertEqual(h2.wm.space(index: 1)?.type, "bsp")
    }

    func testBorderFollowsFocusAndHides() {
        let world = FakeWorld()
        let g = world.addExistingWindow(pid: 1, app: "Ghostty", space: 10, frame: Frame(x: 10, y: 20, w: 600, h: 400))
        let r = world.addExistingWindow(pid: 2, app: "Raycast", space: 10, frame: Frame(x: 300, y: 200, w: 500, h: 300))
        world.focused = g
        let borders = BordersConfig(enabled: true, activeColor: 0xffe1e3e4, width: 5.0, hideInFullscreen: true, blacklist: ["raycast"])
        let h = Harness(world: world, config: config(layout: .float), borders: borders)
        XCTAssertEqual(h.border.lastTargetWindowID, g)
        XCTAssertEqual(h.border.lastFrame, Frame(x: 10, y: 20, w: 600, h: 400))

        h.wm.missionControlChanged(active: true)
        XCTAssertNil(h.border.lastFrame)
        h.wm.missionControlChanged(active: false)
        XCTAssertEqual(h.border.lastTargetWindowID, g)

        XCTAssertTrue(h.wm.focusWindow(.id(r)))
        h.pump()
        XCTAssertNil(h.border.lastFrame, "blacklisted app")

        XCTAssertTrue(h.wm.focusWindow(.id(g)))
        h.pump()
        XCTAssertNotNil(h.border.lastFrame)
        XCTAssertTrue(h.wm.toggleWindow(.id(g), kind: .nativeFullscreen))
        XCTAssertNil(h.border.lastFrame)
    }

    func testBorderHidesWhileTheFocusedWindowIsDragged() {
        let world = FakeWorld()
        let g = world.addExistingWindow(pid: 1, app: "Ghostty", space: 10, frame: Frame(x: 10, y: 20, w: 600, h: 400))
        world.focused = g
        let h = Harness(world: world, config: config(layout: .float), borders: BordersConfig(enabled: true))
        XCTAssertEqual(h.border.lastTargetWindowID, g)

        for step in 1...5 {
            h.world.userSetFrame(g, Frame(x: 10 + Double(step) * 20, y: 20, w: 600, h: 400))
            h.pump()
            XCTAssertNil(h.border.lastTargetWindowID, "border shown mid-drag at step \(step)")
            h.advance(by: 0.05)
            XCTAssertNil(h.border.lastTargetWindowID, "border back before the drag stopped, step \(step)")
        }
        h.advance(by: 0.2)
        XCTAssertEqual(h.border.lastTargetWindowID, g)
        XCTAssertEqual(h.border.lastFrame, Frame(x: 110, y: 20, w: 600, h: 400))
    }

    func testRebalancerOnStartWithTwoDisplays() {
        let world = FakeWorld(
            displays: [
                SystemDisplay(id: 1, uuid: "D1", frame: Frame(x: 0, y: 0, w: 1440, h: 900)),
                SystemDisplay(id: 2, uuid: "D2", frame: Frame(x: 1440, y: 0, w: 1920, h: 1080)),
            ],
            spacesPerDisplay: [2, 1]
        )
        let tg = world.addExistingWindow(pid: 50, app: "Telegram", space: 10)
        let cursor = world.addExistingWindow(pid: 51, app: "Cursor", space: 10)
        world.focused = tg
        let spaces = SpacesConfig(rebalanceOnStart: true, rebalanceOnDisplayChange: true, manageSpaceCount: true,
                                  applyRulesOnStart: true, layouts: ["s9": .float])
        let rules = [
            WindowRule(label: "tg", app: "^Telegram$", space: "sG"),
            WindowRule(label: "cursor", app: "^Cursor$", space: "sC"),
        ]
        let h = Harness(world: world, config: config(rules: rules, spaces: spaces))
        XCTAssertEqual(world.mcOpenCount, 1)
        XCTAssertEqual(world.mcCloseCount, 1)
        XCTAssertEqual(world.spaces.filter { $0.displayUUID == "D1" }.count, 11)
        XCTAssertEqual(world.spaces.filter { $0.displayUUID == "D2" }.count, 5)
        XCTAssertEqual(h.wm.space(label: "s9")?.type, "float")
        XCTAssertEqual(h.wm.space(label: "s5")?.display, 2)
        XCTAssertEqual(h.label(ofWindow: tg), "sG")
        XCTAssertEqual(h.label(ofWindow: cursor), "sC")
    }

    func testExtraSpaceCreatedBehindObisBackIsRemoved() {
        let world = FakeWorld(spacesPerDisplay: [3])
        let w = world.addExistingWindow(pid: 1, app: "Ghostty", space: 11)
        let spaces = SpacesConfig(rebalanceOnStart: true, rebalanceDebounceMs: 1000, manageSpaceCount: true,
                                  applyRulesOnStart: false, single: ["s1", "s2", "s3"])
        let h = Harness(world: world, config: config(spaces: spaces))
        XCTAssertEqual(world.spaces.count, 3)
        world.userAddSpace(displayIndex: 1)
        h.pump()
        XCTAssertEqual(world.spaces.count, 4, "not right away")
        h.advance(by: 1.2)
        XCTAssertEqual(world.spaces.count, 3)
        XCTAssertEqual(h.wm.spaces.map(\.label), ["s1", "s2", "s3"])
        XCTAssertEqual(h.label(ofWindow: w), "s2")
        h.checkInvariants()
    }

    func testUnpluggingADisplayMovesSpacesByLabelKeepingOrderTreesAndWindows() {
        let world = FakeWorld(
            displays: [
                SystemDisplay(id: 1, uuid: "D1", frame: Frame(x: 0, y: 0, w: 1440, h: 900)),
                SystemDisplay(id: 2, uuid: "D2", frame: Frame(x: 1440, y: 0, w: 1920, h: 1080)),
            ],
            spacesPerDisplay: [3, 1]
        )
        // sC (space 12) holds a bsp space with a custom tree; s3 (space 20) is on display 2.
        let c1 = world.addExistingWindow(pid: 1, app: "Code", space: 12)
        let c2 = world.addExistingWindow(pid: 2, app: "Term", space: 12)
        let c3 = world.addExistingWindow(pid: 3, app: "Docs", space: 12)
        let s3w = world.addExistingWindow(pid: 4, app: "Music", space: 20)
        world.focused = s3w
        let spaces = SpacesConfig(rebalanceOnStart: true, manageSpaceCount: true, applyRulesOnStart: false,
                                  single: ["s1", "s2", "s3", "sC"], dualPrimary: ["s1", "s2", "sC"], dualSecondary: ["s3"],
                                  layouts: ["sC": .bsp])
        let h = Harness(world: world, config: config(spaces: spaces))
        XCTAssertEqual(h.wm.spaces.map(\.label), ["s1", "s2", "sC", "s3"])
        // Shape the sC tree: visit it, warp a window, remember the frames.
        h.wm.focusSpace(.label("sC"))
        h.pump()
        world.userFocus(c3)
        h.pump()
        XCTAssertTrue(h.wm.warpWindow(.focused, direction: .west))
        h.pump()
        let shape = [c1, c2, c3].map { world.windows[$0]!.frame }

        world.disconnectDisplay(index: 2)
        h.pump()
        // Config order on one display: s1 s2 s3 sC. Labels follow positions, contents follow labels.
        XCTAssertEqual(h.wm.spaces.map(\.label), ["s1", "s2", "s3", "sC"])
        XCTAssertEqual(h.label(ofWindow: s3w), "s3")
        for w in [c1, c2, c3] { XCTAssertEqual(h.label(ofWindow: w), "sC") }
        XCTAssertEqual(h.wm.space(label: "sC")?.type, "bsp")
        h.wm.focusSpace(.label("sC"))
        h.pump()
        XCTAssertEqual([c1, c2, c3].map { world.windows[$0]!.frame }, shape, "the bsp tree moved with the label")
        h.checkInvariants()
    }

    func testNumericLabelsNeedTheLabelPrefixAndRulesUseLabels() {
        let world = FakeWorld(
            displays: [
                SystemDisplay(id: 1, uuid: "D1", frame: Frame(x: 0, y: 0, w: 1440, h: 900)),
                SystemDisplay(id: 2, uuid: "D2", frame: Frame(x: 1440, y: 0, w: 1920, h: 1080)),
            ],
            spacesPerDisplay: [3, 2]
        )
        let rules = [WindowRule(app: "^Music$", space: "5")]
        let h = Harness(world: world, config: config(rules: rules), labels: ["1", "2", "C", "4", "5"])
        let d = CommandDispatcher(controller: h.wm)
        // Plain numbers stay yabai indices: index 3 is "C".
        XCTAssertEqual(d.execute(["-m", "space", "--focus", "3"]).exitCode, 0)
        h.pump()
        XCTAssertEqual(h.wm.resolveSpace(.focused)?.label, "C")
        // label: picks the label, wherever it is (label "5" is index 5 on display 2, "4" is index 4).
        XCTAssertEqual(d.execute(["-m", "space", "--focus", "label:4"]).exitCode, 0)
        h.pump()
        h.advance(by: 0.5) // label 4 is visible on display 2: display focus, confirmed on the timer
        XCTAssertEqual(h.wm.resolveSpace(.focused)?.label, "4")
        let q = d.execute(["-m", "query", "--spaces", "--space", "label:C"])
        XCTAssertTrue(q.stdout.contains("\"label\" : \"C\""))
        // Rules always mean labels.
        let m = world.openWindow(pid: 9, app: "Music")
        h.pump()
        XCTAssertEqual(h.label(ofWindow: m), "5")
        XCTAssertEqual(d.execute(["-m", "window", "\(m)", "--space", "label:2"]).exitCode, 0)
        h.pump()
        XCTAssertEqual(h.label(ofWindow: m), "2")
    }

    func testQueryWindowsCoversAllSpaces() throws {
        let world = FakeWorld()
        let a = world.addExistingWindow(pid: 10, app: "Ghostty", space: 10)
        let b = world.addExistingWindow(pid: 20, app: "Chrome", space: 11)
        let c = world.addExistingWindow(pid: 30, app: "Telegram", space: 12)
        world.focused = a
        let h = Harness(world: world, config: config(layout: .bsp))
        let res = CommandDispatcher(controller: h.wm).execute(["query", "--windows"])
        XCTAssertEqual(res.exitCode, 0)
        let decoded = try JSONDecoder().decode([Window].self, from: Data(res.stdout.utf8))
        XCTAssertEqual(Set(decoded.map(\.id)), [a, b, c])
        XCTAssertEqual(decoded.first { $0.id == a }?.isVisible, true)
        XCTAssertEqual(decoded.first { $0.id == b }?.isVisible, false)
    }

    // MARK: - Combined commands

    func testFocusOrDisplayWithStackedDisplaysCrossesOnlyNorthAndSouth() {
        // D2 sits above D1 with its centre further left: the loose test calls it west of D1.
        let world = FakeWorld(
            displays: [
                SystemDisplay(id: 1, uuid: "D1", frame: Frame(x: 0, y: 0, w: 1440, h: 900)),
                SystemDisplay(id: 2, uuid: "D2", frame: Frame(x: -500, y: -1080, w: 1920, h: 1080)),
            ],
            spacesPerDisplay: [1, 1]
        )
        let a = world.addExistingWindow(pid: 1, app: "A", space: 10)
        let b = world.addExistingWindow(pid: 2, app: "B", space: 20)
        world.focused = a
        let h = Harness(world: world, config: config(layout: .bsp))
        XCTAssertEqual(h.wm.resolveDisplay(.direction(.west))?.index, 2, "display --focus keeps the loose test")

        XCTAssertFalse(h.wm.focusWindowOrDisplay(.west))
        XCTAssertFalse(h.wm.focusWindowOrDisplay(.east))
        XCTAssertFalse(h.wm.focusWindowOrDisplay(.south))
        XCTAssertTrue(h.wm.focusWindowOrDisplay(.north))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, b)
        XCTAssertEqual(h.wm.resolveDisplay(.focused)?.index, 2)

        XCTAssertFalse(h.wm.focusWindowOrDisplay(.east))
        XCTAssertFalse(h.wm.focusWindowOrDisplay(.west))
        XCTAssertFalse(h.wm.focusWindowOrDisplay(.north))
        XCTAssertTrue(h.wm.focusWindowOrDisplay(.south))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, a)
        h.checkInvariants()
    }

    func testFocusOrDisplayPrefersAWindowThenTheDisplayBeside() {
        let world = FakeWorld(
            displays: [
                SystemDisplay(id: 1, uuid: "D1", frame: Frame(x: 0, y: 0, w: 1440, h: 900)),
                SystemDisplay(id: 2, uuid: "D2", frame: Frame(x: 1440, y: 0, w: 1920, h: 1080)),
            ],
            spacesPerDisplay: [1, 1]
        )
        let a = world.addExistingWindow(pid: 1, app: "A", space: 10)
        let b = world.addExistingWindow(pid: 2, app: "B", space: 10)
        let c = world.addExistingWindow(pid: 3, app: "C", space: 20)
        world.focused = a
        let h = Harness(world: world, config: config(layout: .bsp))

        XCTAssertTrue(h.wm.focusWindowOrDisplay(.east))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, b, "a window in that direction wins")
        XCTAssertTrue(h.wm.focusWindowOrDisplay(.east))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, c)
        XCTAssertFalse(h.wm.focusWindowOrDisplay(.east))
        XCTAssertFalse(h.wm.focusWindowOrDisplay(.north))
        XCTAssertTrue(h.wm.focusWindowOrDisplay(.west))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, b)
        h.checkInvariants()
    }

    func testFocusOrDisplayDoesNotCrossWhenTheWindowInThatDirectionFailsToFocus() {
        let world = FakeWorld(
            displays: [
                SystemDisplay(id: 1, uuid: "D1", frame: Frame(x: 0, y: 0, w: 1440, h: 900)),
                SystemDisplay(id: 2, uuid: "D2", frame: Frame(x: 1440, y: 0, w: 1920, h: 1080)),
            ],
            spacesPerDisplay: [1, 1]
        )
        let a = world.addExistingWindow(pid: 1, app: "A", space: 10)
        let b = world.addExistingWindow(pid: 2, app: "B", space: 10)
        world.addExistingWindow(pid: 3, app: "C", space: 20)
        world.focused = a
        let h = Harness(world: world, config: config(layout: .bsp))
        world.failsFocus.insert(b)

        XCTAssertFalse(h.wm.focusWindowOrDisplay(.east))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, a)
        XCTAssertEqual(h.wm.resolveDisplay(.focused)?.index, 1)
        XCTAssertEqual(world.calls.activateDisplay, [])
        h.checkInvariants()
    }

    func testFocusOrDisplayFromAnEmptySpaceGoesToTheDisplay() {
        let world = FakeWorld(
            displays: [
                SystemDisplay(id: 1, uuid: "D1", frame: Frame(x: 0, y: 0, w: 1440, h: 900)),
                SystemDisplay(id: 2, uuid: "D2", frame: Frame(x: 1440, y: 0, w: 1920, h: 1080)),
            ],
            spacesPerDisplay: [1, 1]
        )
        let c = world.addExistingWindow(pid: 3, app: "C", space: 20)
        let h = Harness(world: world, config: config(layout: .bsp))
        XCTAssertNil(h.wm.focusedWindowID)
        XCTAssertFalse(h.wm.focusWindowOrDisplay(.west))
        XCTAssertTrue(h.wm.focusWindowOrDisplay(.east))
        h.pump()
        XCTAssertEqual(h.wm.focusedWindowID, c)
        h.checkInvariants()
    }

    func testMoveInDirectionSwapsInBSPAndNeverShiftsATiledWindow() {
        let h = Harness(config: config(layout: .bsp))
        let a = h.world.openWindow(pid: 1, app: "A")
        h.pump()
        let b = h.world.openWindow(pid: 2, app: "B")
        h.pump()
        let left = h.world.windows[a]!.frame
        let right = h.world.windows[b]!.frame

        XCTAssertTrue(h.wm.moveWindow(.focused, direction: .west, step: 100))
        h.pump()
        XCTAssertEqual(h.world.windows[b]?.frame, left)
        XCTAssertEqual(h.world.windows[a]?.frame, right)

        // At the edge there is no neighbour: no swap and no shift.
        var calls = h.world.calls.setFrame.count
        XCTAssertFalse(h.wm.moveWindow(.focused, direction: .west, step: 100))
        h.pump()
        h.advance(by: 1)
        XCTAssertEqual(h.world.windows[b]?.frame, left)
        XCTAssertEqual(h.world.calls.setFrame.count, calls)

        XCTAssertTrue(h.wm.setSpaceLayout(.focused, layout: .stack))
        h.pump()
        let stacked = h.world.windows[b]!.frame
        calls = h.world.calls.setFrame.count
        XCTAssertFalse(h.wm.moveWindow(.focused, direction: .east, step: 100))
        h.pump()
        h.advance(by: 1)
        XCTAssertEqual(h.world.windows[b]?.frame, stacked)
        XCTAssertEqual(h.world.calls.setFrame.count, calls)
        h.checkInvariants()
    }

    func testMoveInDirectionShiftsFloatingWindowsAndRefusesNativeFullscreen() {
        let h = Harness(config: config(layout: .bsp))
        let a = h.world.openWindow(pid: 1, app: "A")
        h.pump()
        let b = h.world.openWindow(pid: 2, app: "B")
        h.pump()

        XCTAssertTrue(h.wm.toggleWindow(.focused, kind: .float))
        h.pump()
        let f = h.world.windows[b]!.frame
        XCTAssertTrue(h.wm.moveWindow(.focused, direction: .west, step: 100))
        XCTAssertTrue(h.wm.moveWindow(.focused, direction: .south, step: 30))
        h.pump()
        h.advance(by: 1)
        XCTAssertEqual(h.world.windows[b]?.frame, Frame(x: f.x - 100, y: f.y + 30, w: f.w, h: f.h))

        XCTAssertTrue(h.wm.toggleWindow(.focused, kind: .float))
        XCTAssertTrue(h.wm.toggleWindow(.focused, kind: .nativeFullscreen))
        h.pump()
        let calls = h.world.calls.setFrame.count
        XCTAssertFalse(h.wm.moveWindow(.focused, direction: .east, step: 100))
        XCTAssertEqual(h.world.calls.setFrame.count, calls)

        // A float layout leaves every window floating.
        XCTAssertTrue(h.wm.setSpaceLayout(.focused, layout: .float))
        h.pump()
        let g = h.world.windows[a]!.frame
        XCTAssertTrue(h.wm.moveWindow(.id(a), direction: .north, step: 50))
        h.pump()
        XCTAssertEqual(h.world.windows[a]?.frame, Frame(x: g.x, y: g.y - 50, w: g.w, h: g.h))
        h.checkInvariants()
    }

    func testRotateOrBSPSwitchesToBSPFirstThenRotates() {
        let persistence = InMemoryStatePersistence()
        let h = Harness(config: config(layout: .stack), persistence: persistence)
        let a = h.world.openWindow(pid: 1, app: "A")
        h.pump()
        h.world.openWindow(pid: 2, app: "B")
        h.pump()
        let sid = h.wm.space(index: 1)!.id

        XCTAssertTrue(h.wm.rotateSpaceOrSetBSP(.focused, degrees: 90))
        h.pump()
        XCTAssertEqual(h.wm.space(index: 1)?.type, "bsp")
        XCTAssertEqual(persistence.state?.spaceLayouts[String(sid)], "bsp")
        XCTAssertEqual(h.wm.window(id: a)?.splitType, "vertical", "switched to bsp without rotating")

        XCTAssertTrue(h.wm.rotateSpaceOrSetBSP(.focused, degrees: 90))
        h.pump()
        XCTAssertEqual(h.wm.window(id: a)?.splitType, "horizontal")
        h.checkInvariants()
    }

    func testFloatCenterFrameMaths() {
        // 40 % of a wide area, 4:3.
        assertFrame(WMController.floatCenterFrame(in: Frame(x: 0, y: 0, w: 3000, h: 2000)),
                    Frame(x: 900, y: 550, w: 1200, h: 900))
        // At least 1000 pt wide.
        assertFrame(WMController.floatCenterFrame(in: Frame(x: 0, y: 0, w: 1440, h: 900)),
                    Frame(x: 220, y: 75, w: 1000, h: 750))
        // Never wider than 85 % of the area, centred in an area that does not start at 0.
        assertFrame(WMController.floatCenterFrame(in: Frame(x: 100, y: 50, w: 1100, h: 1000)),
                    Frame(x: 182.5, y: 199.375, w: 935, h: 701.25))
        // Never taller than 85 % of the area, keeping 4:3.
        assertFrame(WMController.floatCenterFrame(in: Frame(x: 0, y: 0, w: 1440, h: 800)),
                    Frame(x: 720 - 1360.0 / 3, y: 60, w: 2720.0 / 3, h: 680))
    }

    func testFloatCenterFloatsAndCentresThenTilesAgain() {
        let persistence = InMemoryStatePersistence()
        let h = Harness(config: config(layout: .bsp, padding: 0), persistence: persistence)
        let a = h.world.openWindow(pid: 1, app: "A")
        h.pump()
        let b = h.world.openWindow(pid: 2, app: "B")
        h.pump()
        XCTAssertEqual(h.wm.usableFrame(forDisplayIndex: 1), Frame(x: 0, y: 0, w: 1440, h: 900))

        let centred = Frame(x: 220, y: 75, w: 1000, h: 750)
        XCTAssertTrue(h.wm.toggleWindow(.focused, kind: .floatCenter))
        h.pump()
        XCTAssertEqual(h.world.windows[b]?.frame, centred)
        XCTAssertEqual(h.wm.window(id: b)?.isFloating, true)
        XCTAssertEqual(h.wm.viewWindowIDs(spaceID: h.world.activeSpace), [a])
        XCTAssertEqual(persistence.state?.floatingWindows, [b])
        h.advance(by: 1)
        XCTAssertEqual(h.world.windows[b]?.frame, centred, "its frame echo is not taken for a drag")

        XCTAssertTrue(h.wm.toggleWindow(.focused, kind: .floatCenter))
        h.pump()
        XCTAssertEqual(h.wm.window(id: b)?.isFloating, false)
        XCTAssertEqual(Set(h.wm.viewWindowIDs(spaceID: h.world.activeSpace)), [a, b])
        XCTAssertEqual(persistence.state?.floatingWindows, [])
        XCTAssertNotEqual(h.world.windows[b]?.frame, centred)
        h.checkInvariants()

        h.world.userMinimize(b, true)
        h.pump()
        XCTAssertFalse(h.wm.toggleWindow(.id(b), kind: .floatCenter), "a window without a space cannot be centred")
        h.checkInvariants()
    }

    func testFloatCenterOnAFloatLayoutSpaceOnlyCentresTheWindow() {
        let persistence = InMemoryStatePersistence()
        let h = Harness(config: config(layout: .bsp, padding: 0), persistence: persistence)
        let a = h.world.openWindow(pid: 1, app: "A")
        h.pump()
        let b = h.world.openWindow(pid: 2, app: "B")
        h.pump()
        XCTAssertTrue(h.wm.setSpaceLayout(.focused, layout: .float))
        h.pump()

        let saves = persistence.saveCount
        XCTAssertTrue(h.wm.toggleWindow(.focused, kind: .floatCenter))
        h.pump()
        XCTAssertEqual(h.world.windows[b]?.frame, Frame(x: 220, y: 75, w: 1000, h: 750))
        XCTAssertEqual(persistence.saveCount, saves)
        XCTAssertEqual(persistence.state?.floatingWindows, [])

        XCTAssertTrue(h.wm.setSpaceLayout(.focused, layout: .bsp))
        h.pump()
        XCTAssertEqual(h.wm.window(id: b)?.isFloating, false, "no float override was written")
        XCTAssertEqual(Set(h.wm.viewWindowIDs(spaceID: h.world.activeSpace)), [a, b])
        h.checkInvariants()
    }

    func testFloatCenterOnAFloatLayoutSpaceKeepsAFloatOverride() {
        let persistence = InMemoryStatePersistence()
        let h = Harness(config: config(layout: .bsp, padding: 0), persistence: persistence)
        let a = h.world.openWindow(pid: 1, app: "A")
        h.pump()
        let b = h.world.openWindow(pid: 2, app: "B")
        h.pump()
        XCTAssertTrue(h.wm.toggleWindow(.focused, kind: .float))
        XCTAssertTrue(h.wm.setSpaceLayout(.focused, layout: .float))
        h.pump()
        XCTAssertEqual(persistence.state?.floatingWindows, [b])

        let saves = persistence.saveCount
        XCTAssertTrue(h.wm.toggleWindow(.focused, kind: .floatCenter))
        h.pump()
        XCTAssertEqual(h.world.windows[b]?.frame, Frame(x: 220, y: 75, w: 1000, h: 750))
        XCTAssertEqual(persistence.saveCount, saves)

        XCTAssertTrue(h.wm.setSpaceLayout(.focused, layout: .bsp))
        h.pump()
        XCTAssertEqual(h.wm.window(id: b)?.isFloating, true, "its own float override is kept")
        XCTAssertEqual(persistence.state?.floatingWindows, [b])
        XCTAssertEqual(h.wm.viewWindowIDs(spaceID: h.world.activeSpace), [a])
        h.checkInvariants()
    }

    func testFloatCenterChangesNothingWhenTheFrameIsRefused() {
        let persistence = InMemoryStatePersistence()
        let h = Harness(config: config(layout: .bsp, padding: 0), persistence: persistence)
        let a = h.world.openWindow(pid: 1, app: "A")
        h.pump()
        let b = h.world.openWindow(pid: 2, app: "B")
        h.pump()
        let tile = h.world.windows[b]!.frame

        h.world.refusesFrame.insert(b)
        let saves = persistence.saveCount
        XCTAssertFalse(h.wm.toggleWindow(.focused, kind: .floatCenter))
        h.pump()
        XCTAssertEqual(h.wm.window(id: b)?.isFloating, false)
        XCTAssertEqual(Set(h.wm.viewWindowIDs(spaceID: h.world.activeSpace)), [a, b])
        XCTAssertEqual(persistence.saveCount, saves)
        XCTAssertEqual(h.world.windows[b]?.frame, tile)

        // A retry floats the window instead of tiling it back.
        h.world.refusesFrame.remove(b)
        XCTAssertTrue(h.wm.toggleWindow(.focused, kind: .floatCenter))
        h.pump()
        XCTAssertEqual(h.wm.window(id: b)?.isFloating, true)
        XCTAssertEqual(h.world.windows[b]?.frame, Frame(x: 220, y: 75, w: 1000, h: 750))
        h.checkInvariants()
    }
}

private func assertFrame(_ actual: Frame, _ expected: Frame, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(actual.x, expected.x, accuracy: 0.001, file: file, line: line)
    XCTAssertEqual(actual.y, expected.y, accuracy: 0.001, file: file, line: line)
    XCTAssertEqual(actual.w, expected.w, accuracy: 0.001, file: file, line: line)
    XCTAssertEqual(actual.h, expected.h, accuracy: 0.001, file: file, line: line)
}
