import XCTest
@testable import ObiWMCore

final class CommandDispatcherTests: XCTestCase {
    private struct Fixture {
        let h: Harness
        let disp: CommandDispatcher
        let ghostty, cursor, safari, telegram: Int
        var wm: WMController { h.wm }
    }

    private func makeFixture() -> Fixture {
        let world = FakeWorld(
            displays: [
                SystemDisplay(id: 1, uuid: "D1", frame: Frame(x: 0, y: 0, w: 1440, h: 900)),
                SystemDisplay(id: 2, uuid: "D2", frame: Frame(x: 0, y: -1080, w: 1920, h: 1080)),
            ],
            spacesPerDisplay: [2, 1]
        )
        let ghostty = world.addExistingWindow(pid: 1, app: "Ghostty", title: "term", space: 10)
        let cursor = world.addExistingWindow(pid: 2, app: "Cursor", title: "code", space: 10)
        let safari = world.addExistingWindow(pid: 3, app: "Safari", title: "web", space: 10)
        let telegram = world.addExistingWindow(pid: 4, app: "Telegram", title: "chat", space: 20)
        world.focused = ghostty
        let h = Harness(world: world, config: WMConfig(defaultLayout: .bsp, spaces: SpacesConfig(rebalanceOnStart: false, applyRulesOnStart: false)),
                        labels: ["s1", "s2", "s5"])
        return Fixture(h: h, disp: CommandDispatcher(controller: h.wm), ghostty: ghostty, cursor: cursor, safari: safari, telegram: telegram)
    }

    func testQueryFormatsSingleAndListJSON() throws {
        let f = makeFixture()
        let disp = f.disp

        // query --spaces -> JSON array
        let spacesRes = disp.execute(["-m", "query", "--spaces"])
        XCTAssertEqual(spacesRes.exitCode, 0)
        let spaces = try JSONDecoder().decode([Space].self, from: Data(spacesRes.stdout.utf8))
        XCTAssertEqual(spaces.count, 3)

        // query --spaces --space -> single JSON object
        let singleSpaceRes = disp.execute(["-m", "query", "--spaces", "--space"])
        XCTAssertEqual(singleSpaceRes.exitCode, 0)
        let singleSpace = try JSONDecoder().decode(Space.self, from: Data(singleSpaceRes.stdout.utf8))
        XCTAssertEqual(singleSpace.label, "s1")
        XCTAssertTrue(singleSpace.hasFocus)

        // window_insertion_point = focused (ghostty): cursor splits ghostty vertically, safari splits
        // ghostty horizontally, so the tree is vertical(horizontal(ghostty, safari), cursor).
        let singleWinRes = disp.execute(["-m", "query", "--windows", "--window"])
        XCTAssertEqual(singleWinRes.exitCode, 0)
        let singleWin = try JSONDecoder().decode(Window.self, from: Data(singleWinRes.stdout.utf8))
        XCTAssertEqual(singleWin.id, f.ghostty)
        XCTAssertEqual(singleWin.splitType, "horizontal")
        XCTAssertEqual(singleWin.splitChild, "first_child")
        XCTAssertFalse(singleWin.isFloating)

        // query --windows --window uncle: cursor, vertical second_child
        let uncleRes = disp.execute(["-m", "query", "--windows", "--window", "uncle"])
        XCTAssertEqual(uncleRes.exitCode, 0)
        let uncle = try JSONDecoder().decode(Window.self, from: Data(uncleRes.stdout.utf8))
        XCTAssertEqual(uncle.id, f.cursor)
        XCTAssertEqual(uncle.splitType, "vertical")
        XCTAssertEqual(uncle.splitChild, "second_child")

        // query --displays --display -> single JSON object
        let singleDispRes = disp.execute(["-m", "query", "--displays", "--display"])
        XCTAssertEqual(singleDispRes.exitCode, 0)
        let d = try JSONDecoder().decode(Display.self, from: Data(singleDispRes.stdout.utf8))
        XCTAssertEqual(d.index, 1)
    }

    func testHammerspoonTryCmdFallbackExitCodes() {
        let f = makeFixture()
        let disp = f.disp

        // alt-k: window --focus north fails at top edge -> falls back to display --focus north (display 2 is at y=-1080)
        XCTAssertNotEqual(disp.execute(["-m", "window", "--focus", "north"]).exitCode, 0)
        XCTAssertEqual(disp.execute(["-m", "display", "--focus", "north"]).exitCode, 0)
        f.h.pump()
        XCTAssertEqual(disp.execute(["-m", "display", "--focus", "recent"]).exitCode, 0)
        f.h.pump()

        // alt-/: switch to stack, alt-n wraps via stack.next failure -> stack.first
        XCTAssertEqual(disp.execute(["-m", "space", "--layout", "stack"]).exitCode, 0)
        XCTAssertEqual(disp.execute(["-m", "window", "--focus", "stack.last"]).exitCode, 0)
        f.h.pump()
        XCTAssertNotEqual(disp.execute(["-m", "window", "--focus", "stack.next"]).exitCode, 0)
        XCTAssertEqual(disp.execute(["-m", "window", "--focus", "stack.first"]).exitCode, 0)
        f.h.pump()

        // alt-,: space --rotate 90 fails in stack -> falls back to space --layout bsp
        XCTAssertNotEqual(disp.execute(["-m", "space", "--rotate", "90"]).exitCode, 0)
        XCTAssertEqual(disp.execute(["-m", "space", "--layout", "bsp"]).exitCode, 0)
        XCTAssertEqual(disp.execute(["-m", "space", "--rotate", "90"]).exitCode, 0)

        // hyper-h: float window -> swap fails -> falls back to --move rel:-100:0
        XCTAssertEqual(disp.execute(["-m", "window", "--toggle", "float"]).exitCode, 0)
        XCTAssertNotEqual(disp.execute(["-m", "window", "--swap", "west"]).exitCode, 0)
        XCTAssertEqual(disp.execute(["-m", "window", "--move", "rel:-100:0"]).exitCode, 0)
        f.h.pump()
        f.h.checkInvariants()
    }

    func testFocusOrDisplayCommand() {
        let f = makeFixture()
        let disp = f.disp

        // Ghostty is top-left on display 1, display 2 is above it.
        XCTAssertEqual(disp.execute(["-m", "window", "--focus-or-display", "north"]).exitCode, 0)
        f.h.pump()
        XCTAssertEqual(f.wm.focusedWindowID, f.telegram)
        let res = disp.execute(["-m", "window", "--focus-or-display", "west"])
        XCTAssertNotEqual(res.exitCode, 0, "display 1 is below, not west, even though its centre is further left")
        XCTAssertTrue(res.stderr.contains("nothing to focus west"))
        XCTAssertEqual(disp.execute(["-m", "window", "--focus-or-display", "south"]).exitCode, 0)
        f.h.pump()
        XCTAssertEqual(f.wm.focusedWindowID, f.ghostty)
        XCTAssertNotEqual(disp.execute(["-m", "window", "--focus-or-display", "up"]).exitCode, 0)
        XCTAssertNotEqual(disp.execute(["-m", "window", "--focus-or-display"]).exitCode, 0)
        f.h.checkInvariants()
    }

    func testMoveInDirectionCommand() {
        let f = makeFixture()
        let disp = f.disp

        for bad in ["east:0", "east:-5", "east:abc", "east:inf", "east:nan", "east:", "east:1:2", "up"] {
            XCTAssertNotEqual(disp.execute(["-m", "window", "--move", bad]).exitCode, 0, bad)
        }
        // Tiled in bsp: swaps, and fails at the edge.
        XCTAssertEqual(disp.execute(["-m", "window", "--move", "east"]).exitCode, 0)
        f.h.pump()
        XCTAssertEqual(f.wm.window(id: f.ghostty)?.splitChild, "second_child")
        XCTAssertNotEqual(disp.execute(["-m", "window", "--move", "east"]).exitCode, 0)

        // Floating: shifts by the step, 100 by default.
        XCTAssertEqual(disp.execute(["-m", "window", "--toggle", "float"]).exitCode, 0)
        f.h.pump()
        let start = f.h.world.windows[f.ghostty]!.frame
        XCTAssertEqual(disp.execute(["-m", "window", "--move", "east"]).exitCode, 0)
        XCTAssertEqual(disp.execute(["-m", "window", "--move", "north:30"]).exitCode, 0)
        XCTAssertEqual(disp.execute(["-m", "window", "--move", "rel:-5:0"]).exitCode, 0)
        f.h.pump()
        XCTAssertEqual(f.h.world.windows[f.ghostty]?.frame, Frame(x: start.x + 95, y: start.y - 30, w: start.w, h: start.h))
        f.h.checkInvariants()
    }

    func testRotateOrBSPCommand() {
        let f = makeFixture()
        let disp = f.disp

        XCTAssertNotEqual(disp.execute(["-m", "space", "--rotate-or-bsp", "45"]).exitCode, 0)
        XCTAssertEqual(disp.execute(["-m", "space", "--layout", "stack"]).exitCode, 0)
        XCTAssertNotEqual(disp.execute(["-m", "space", "--rotate-or-bsp", "45"]).exitCode, 0, "bad degrees fail on any layout")
        XCTAssertNotEqual(disp.execute(["-m", "space", "--rotate-or-bsp"]).exitCode, 0)
        XCTAssertNotEqual(disp.execute(["-m", "space", "--rotate", "90"]).exitCode, 0, "--rotate still fails outside bsp")
        XCTAssertEqual(f.wm.space(index: 1)?.type, "stack")
        XCTAssertEqual(disp.execute(["-m", "space", "--rotate-or-bsp", "90"]).exitCode, 0)
        XCTAssertEqual(f.wm.space(index: 1)?.type, "bsp")
        XCTAssertEqual(disp.execute(["-m", "space", "s1", "--rotate-or-bsp", "180"]).exitCode, 0)
        f.h.pump()
        f.h.checkInvariants()
    }

    func testToggleFloatCenterCommand() {
        let f = makeFixture()
        let disp = f.disp

        XCTAssertTrue(disp.execute(["-m", "window", "--toggle", "bogus"]).stderr.contains("float-center"))
        XCTAssertEqual(disp.execute(["-m", "window", "--toggle", "float-center"]).exitCode, 0)
        f.h.pump()
        XCTAssertEqual(f.wm.window(id: f.ghostty)?.isFloating, true)
        XCTAssertEqual(disp.execute(["-m", "window", "\(f.ghostty)", "--toggle", "float-center"]).exitCode, 0)
        f.h.pump()
        XCTAssertEqual(f.wm.window(id: f.ghostty)?.isFloating, false)
        f.h.checkInvariants()
    }

    func testChainedWindowFlagsAndRules() {
        let f = makeFixture()
        let disp = f.disp
        let wm = f.wm
        let tg = "\(f.telegram)"

        // new-ghostty-window.sh pattern: window <id> --space <sel> --focus <id>
        let res1 = disp.execute(["-m", "window", tg, "--space", "s2", "--focus", tg])
        XCTAssertEqual(res1.exitCode, 0)
        f.h.pump()
        XCTAssertEqual(wm.window(id: f.telegram)?.space, 2)
        XCTAssertEqual(wm.focusedWindowID, f.telegram)

        // window --display 1 --focus
        let res2 = disp.execute(["-m", "window", tg, "--display", "1", "--focus"])
        XCTAssertEqual(res2.exitCode, 0)
        f.h.pump()
        XCTAssertEqual(wm.window(id: f.telegram)?.display, 1)

        // rule --apply ad-hoc (rearrange_windows.sh pattern)
        let res3 = disp.execute(["-m", "rule", "--apply", "app=^Cursor$", "space=s5", "label=cursor_placement"])
        XCTAssertEqual(res3.exitCode, 0)
        XCTAssertEqual(wm.window(id: f.cursor)?.space, 3)

        // rule --add and --list
        XCTAssertEqual(disp.execute(["-m", "rule", "--add", "--one-shot", "app=^Safari$", "space=^s2", "label=safari_start"]).exitCode, 0)
        let listRes = disp.execute(["-m", "rule", "--list"])
        XCTAssertEqual(listRes.exitCode, 0)
        XCTAssertTrue(listRes.stdout.contains("safari_start"))
        f.h.pump()
        f.h.checkInvariants()
    }
}
