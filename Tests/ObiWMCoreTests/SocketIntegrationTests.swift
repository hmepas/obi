import XCTest
@testable import ObiWMCore

final class SocketIntegrationTests: XCTestCase {
    private var server: WMSocketServer?
    private var socketPath: String = ""

    override func tearDown() {
        server?.stop()
        server = nil
        if !socketPath.isEmpty {
            unlink(socketPath)
        }
        super.tearDown()
    }

    private struct Daemon {
        let h: Harness
        var wm: WMController { h.wm }
        var world: FakeWorld { h.world }
        let ghostty, cursor, safari, finder, telegram: Int
    }

    private func startMockDaemon(defaultLayout: LayoutType = .bsp) throws -> Daemon {
        let world = FakeWorld(
            displays: [
                SystemDisplay(id: 1, uuid: "D1", frame: Frame(x: 0, y: 0, w: 1440, h: 900)),
                SystemDisplay(id: 2, uuid: "D2", frame: Frame(x: 0, y: -1080, w: 1920, h: 1080)),
            ],
            spacesPerDisplay: [3, 1]
        )
        let ghostty = world.addExistingWindow(pid: 1, app: "Ghostty", title: "zsh", space: 10)
        let cursor = world.addExistingWindow(pid: 2, app: "Cursor", title: "obi-wm", space: 10)
        let safari = world.addExistingWindow(pid: 3, app: "Safari", title: "Docs", space: 10)
        let finder = world.addExistingWindow(pid: 4, app: "Finder", title: "Home", space: 11)
        let telegram = world.addExistingWindow(pid: 5, app: "Telegram", title: "Telegram", space: 20)
        world.focused = ghostty
        let cfg = WMConfig(
            defaultLayout: defaultLayout,
            spaces: SpacesConfig(rebalanceOnStart: false, applyRulesOnStart: false),
            rules: [
                WindowRule(label: "finder_float", app: "^Finder$", manage: false),
                WindowRule(label: "tg_space", app: "^Telegram$", space: "sG", followSpace: true),
            ]
        )
        let h = Harness(world: world, config: cfg, labels: ["s1", "sG", "sC", "s5"])

        let dispatcher = CommandDispatcher(controller: h.wm)
        let queue = DispatchQueue(label: "obi.wm.test.daemon")
        let path = "/tmp/obi-wm-test-\(UUID().uuidString.prefix(8)).sock"
        socketPath = path
        let srv = WMSocketServer(path: path, handlerQueue: queue) { args in
            dispatcher.execute(args)
        }
        try srv.start()
        server = srv
        return Daemon(h: h, ghostty: ghostty, cursor: cursor, safari: safari, finder: finder, telegram: telegram)
    }

    private func sendArgs(_ fullArgs: [String]) -> CommandResponse {
        // Prefer named Unix socket; if Seatbelt sandbox blocks AF_UNIX connect() with EPERM,
        // fall back to real AF_UNIX socketpair() exercising the exact same wire framing & handler.
        let direct = WMSocketClient.send(args: fullArgs, socketPath: socketPath)
        if direct.exitCode != 0 && direct.stderr.contains("Operation not permitted"), let srv = server {
            var fds: [Int32] = [-1, -1]
            XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
            let serverFD = fds[0]
            let clientFD = fds[1]
            DispatchQueue.global(qos: .userInitiated).async {
                srv.handleClient(fd: serverFD)
            }
            defer { Darwin.close(clientFD) }
            return WMSocketClient.exchange(fd: clientFD, args: fullArgs)
        }
        return direct
    }

    private func yabai(_ args: String...) -> CommandResponse {
        sendArgs(["-m"] + args)
    }

    /// Reproduces Hammerspoon's `yab.tryCmd(...)` helper over real Unix socket IPC.
    @discardableResult
    private func tryCmd(_ chains: [[String]]) -> CommandResponse {
        var last = CommandResponse.fail("empty")
        for chain in chains {
            last = sendArgs(["-m"] + chain)
            if last.exitCode == 0 { return last }
        }
        return last
    }

    func testHammerspoonTryCmdAndSeqFlowsOverUnixSocket() throws {
        let d = try startMockDaemon(defaultLayout: .bsp)

        // alt-k: window north -> display north -> window recent
        let rNorth = tryCmd([
            ["window", "--focus", "north"],
            ["display", "--focus", "north"],
            ["window", "--focus", "recent"],
        ])
        XCTAssertEqual(rNorth.exitCode, 0)
        d.h.pump()
        XCTAssertEqual(d.wm.displays.first(where: { $0.hasFocus })?.index, 2)
        XCTAssertEqual(d.wm.focusedWindowID, d.telegram)

        // alt-`: back to display 1
        XCTAssertEqual(yabai("display", "--focus", "recent").exitCode, 0)
        d.h.pump()
        XCTAssertEqual(d.wm.displays.first(where: { $0.hasFocus })?.index, 1)

        // alt-g from apps.lua: move Telegram to sG, focus sG, focus Telegram, issued back to back
        XCTAssertEqual(yabai("window", "\(d.telegram)", "--space", "sG").exitCode, 0)
        XCTAssertEqual(yabai("space", "--focus", "sG").exitCode, 0)
        XCTAssertEqual(yabai("window", "--focus", "\(d.telegram)").exitCode, 0)
        d.h.pump()
        XCTAssertEqual(d.wm.focusedWindowID, d.telegram)
        XCTAssertEqual(d.h.label(ofWindow: d.telegram), "sG")
        XCTAssertEqual(d.wm.space(label: "sG")?.hasFocus, true)
        d.h.checkInvariants()
    }

    func testCycleSpaceWindowsScriptContractOverSocket() throws {
        let d = try startMockDaemon(defaultLayout: .stack)

        // cycle-space-windows.sh: query --windows --space, sort by id, focus the next one
        let resp = yabai("query", "--windows", "--space")
        XCTAssertEqual(resp.exitCode, 0, "stderr: \(resp.stderr)")
        let wins = try JSONDecoder().decode([Window].self, from: Data(resp.stdout.utf8))
            .filter { $0.isVisible }
            .sorted { $0.id < $1.id }
        XCTAssertEqual(wins.map(\.id), [d.ghostty, d.cursor, d.safari])

        let cur = try JSONDecoder().decode(Window.self, from: Data(yabai("query", "--windows", "--window").stdout.utf8))
        XCTAssertEqual(cur.id, d.ghostty)

        XCTAssertEqual(yabai("window", "--focus", "\(d.cursor)").exitCode, 0)
        d.h.pump()
        let cur2 = try JSONDecoder().decode(Window.self, from: Data(yabai("query", "--windows", "--window").stdout.utf8))
        XCTAssertEqual(cur2.id, d.cursor)
    }

    func testSmartResizeScriptContractIncludingUncleOverSocket() throws {
        let d = try startMockDaemon(defaultLayout: .bsp)

        // smart-resize.sh grow on the focused window (horizontal first_child)
        let win = try JSONDecoder().decode(Window.self, from: Data(yabai("query", "--windows", "--window").stdout.utf8))
        XCTAssertFalse(win.isFloating)
        XCTAssertEqual(win.splitType, "horizontal")
        XCTAssertEqual(win.splitChild, "first_child")
        let beforeH = win.frame.h
        XCTAssertEqual(yabai("window", "--resize", "bottom:0:50").exitCode, 0)
        d.h.pump()
        XCTAssertGreaterThan(d.world.windows[d.ghostty]!.frame.h, beforeH + 40)

        // shrink through the uncle (perpendicular split)
        let uncleJSON = yabai("query", "--windows", "--window", "uncle")
        XCTAssertEqual(uncleJSON.exitCode, 0)
        let uncle = try JSONDecoder().decode(Window.self, from: Data(uncleJSON.stdout.utf8))
        XCTAssertEqual(uncle.id, d.cursor)
        XCTAssertEqual(uncle.splitType, "vertical")
        XCTAssertEqual(uncle.splitChild, "second_child")
        XCTAssertEqual(yabai("window", "uncle", "--resize", "left:50:0").exitCode, 0)
        d.h.pump()
        XCTAssertLessThan(d.world.windows[d.cursor]!.frame.w, uncle.frame.w - 40)

        // floating window: abs:W:H
        XCTAssertEqual(yabai("window", "--toggle", "float").exitCode, 0)
        d.h.pump()
        let flt = try JSONDecoder().decode(Window.self, from: Data(yabai("query", "--windows", "--window").stdout.utf8))
        XCTAssertTrue(flt.isFloating)
        XCTAssertEqual(yabai("window", "--resize", "abs:900:600").exitCode, 0)
        d.h.pump()
        XCTAssertEqual(d.world.windows[d.ghostty]!.frame.w, 900)
        XCTAssertEqual(d.world.windows[d.ghostty]!.frame.h, 600)
        d.h.checkInvariants()
    }

    func testFinderToggleAndNewGhosttyWindowContractsOverSocket() throws {
        let d = try startMockDaemon(defaultLayout: .stack)

        // finder-toggle.sh: Finder lives on space 2; bring it to the current space and focus it
        let curSpace = try JSONDecoder().decode(Space.self, from: Data(yabai("query", "--spaces", "--space").stdout.utf8))
        XCTAssertEqual(curSpace.index, 1)
        XCTAssertEqual(yabai("window", "\(d.finder)", "--space", "\(curSpace.index)", "--focus").exitCode, 0)
        d.h.pump()
        XCTAssertEqual(d.wm.window(id: d.finder)?.space, 1)
        XCTAssertEqual(d.wm.focusedWindowID, d.finder)

        // new-ghostty-window.sh: a new window appears, script moves it to the mouse space and focuses it
        let id = d.world.openWindow(pid: 1, app: "Ghostty", title: "new", space: 11)
        d.h.pump()
        let resp = yabai("window", "\(id)", "--space", "mouse", "--focus", "\(id)")
        XCTAssertEqual(resp.exitCode, 0)
        d.h.pump()
        XCTAssertEqual(d.wm.window(id: id)?.space, 1)
        XCTAssertEqual(d.wm.focusedWindowID, id)
        d.h.checkInvariants()
    }
}
