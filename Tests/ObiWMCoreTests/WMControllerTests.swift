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
}
