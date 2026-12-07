import XCTest
@testable import ObiWMCore

/// Seeded random sessions against the simulated macOS: users, apps and CLI commands
/// interleaved, invariants checked after every step. A failure prints the seed and the
/// actions so far; rerun that seed to reproduce.
final class SimulationTests: XCTestCase {
    /// `OBI_SIM_SEEDS=500 swift test --filter SimulationTests` for a longer soak.
    func testRandomSessionsKeepInvariants() {
        let seeds = UInt64(ProcessInfo.processInfo.environment["OBI_SIM_SEEDS"] ?? "") ?? 24
        for seed in UInt64(1)...seeds {
            run(seed: seed, layout: seed % 2 == 0 ? .bsp : .stack, steps: 250)
        }
    }

    private func run(seed: UInt64, layout: LayoutType, steps: Int) {
        let world = FakeWorld(
            displays: [
                SystemDisplay(id: 1, uuid: "D1", frame: Frame(x: 0, y: 0, w: 1440, h: 900)),
                SystemDisplay(id: 2, uuid: "D2", frame: Frame(x: 1440, y: 0, w: 1920, h: 1080)),
            ],
            spacesPerDisplay: [3, 2]
        )
        let rules = [
            WindowRule(label: "finder", app: "^Finder$", manage: false),
            WindowRule(label: "tg", app: "^Telegram$", space: "s3"),
        ]
        var cfg = WMConfig(defaultLayout: layout, spaces: SpacesConfig(rebalanceOnStart: false, applyRulesOnStart: false), rules: rules)
        cfg.mouseFollowsFocus = true
        let h = Harness(world: world, config: cfg, labels: ["s1", "s2", "s3", "s4", "s5"])
        var rng = SeededRandom(seed: seed)
        var apps: [(pid: Int32, name: String)] = [(2, "Safari"), (3, "Ghostty"), (4, "Finder"), (5, "Telegram"), (6, "Notes")]
        var nextPID: Int32 = 100
        var actions: [String] = []
        let labels = ["s1", "s2", "s3", "s4", "s5"]

        func visibleWindows() -> [Int] {
            world.windows.values.filter { w in
                w.presence.spaceID.map(world.isVisible) == true && !world.hiddenApps.contains(w.pid)
            }.map(\.id).sorted()
        }
        func any<T>(_ list: [T]) -> T? { list.isEmpty ? nil : list[Int(rng.next() % UInt64(list.count))] }

        let failuresBefore = testRun?.failureCount ?? 0
        for step in 0..<steps {
            let roll = Int(rng.next() % 100)
            var action = ""
            switch roll {
            case 0..<16:
                if let app = any(apps) {
                    let id = world.openWindow(pid: app.pid, app: app.name, focusEventFirst: rng.next() % 4 == 0,
                                              cell: app.name == "Ghostty" ? 17 : nil)
                    action = "open \(app.name) -> \(id)"
                }
            case 16..<26:
                if let id = any(world.windows.keys.sorted()) { world.userClose(id); action = "close \(id)" }
            case 26..<34:
                if let id = any(visibleWindows()) { world.userFocus(id); action = "click \(id)" }
            case 34..<40:
                if let sid = any(world.spaces.map(\.id)) { world.userSwitchSpace(to: sid); action = "swipe to \(sid)" }
            case 40..<50:
                if let l = any(labels) { action = "space --focus \(l) -> \(h.wm.focusSpace(.label(l)))" }
            case 50..<54:
                action = "space --focus recent -> \(h.wm.focusSpace(.recent))"
            case 54..<60:
                if let id = any(world.windows.values.filter { $0.presence.spaceID != nil && !world.hiddenApps.contains($0.pid) }.map(\.id).sorted()) {
                    action = "window --focus \(id) -> \(h.wm.focusWindow(.id(id)))"
                }
            case 60..<66:
                if let l = any(labels) {
                    let follow = rng.next() % 2 == 0
                    action = "window --space \(l)\(follow ? " --focus" : "") -> \(h.wm.moveWindowToSpace(.focused, target: .label(l), followFocus: follow))"
                }
            case 66..<70:
                action = "window --toggle float -> \(h.wm.toggleWindow(.focused, kind: .float))"
            case 70..<73:
                if let l = any([LayoutType.bsp, .stack, .float]) {
                    action = "space --layout \(l) -> \(h.wm.setSpaceLayout(.focused, layout: l))"
                }
            case 73..<77:
                let eligible = world.windows.values.filter { !$0.presence.isOrderedOut }.map(\.id).sorted()
                if let id = any(eligible) {
                    let m = !(world.windows[id]?.presence.isMinimized ?? false)
                    world.userMinimize(id, m)
                    action = "minimize \(id) \(m)"
                }
            case 77..<80:
                if let app = any(apps) {
                    let hide = !world.hiddenApps.contains(app.pid)
                    world.hideApp(pid: app.pid, hide)
                    action = "hide \(app.name) \(hide)"
                }
            case 80..<84:
                nextPID += 1
                let name = rng.next() % 3 == 0 ? "Telegram" : "App\(nextPID)"
                apps.append((nextPID, name))
                let ids = world.launchApp(pid: nextPID, app: name, count: 1 + Int(rng.next() % 2))
                action = "launch \(name) pid=\(nextPID) -> \(ids)"
            case 84..<86:
                if apps.count > 3, let app = any(Array(apps.dropFirst(5))) {
                    world.quitApp(pid: app.pid)
                    apps.removeAll { $0.pid == app.pid }
                    action = "quit \(app.name)"
                }
            case 86..<88:
                if let id = any(visibleWindows()), let f = world.windows[id]?.frame {
                    let moves = 1 + Int(rng.next() % 8)
                    for i in 1...moves {
                        world.userSetFrame(id, Frame(x: f.x + Double(i) * 15, y: f.y + 10, w: f.w, h: f.h))
                        h.advance(by: 0.1)
                    }
                    action = "drag \(id) x\(moves)"
                }
            case 88..<89:
                if rng.next() % 2 == 0 {
                    if let id = any(world.windows.keys.sorted()) {
                        world.backgroundKeyWindowChange(id)
                        action = "background key window \(id)"
                    }
                } else {
                    let eligible = world.windows.values.filter {
                        !$0.presence.isMinimized && !world.hiddenApps.contains($0.pid)
                    }.map(\.id).sorted()
                    if let id = any(eligible) {
                        let out = !(world.windows[id]?.presence.isOrderedOut ?? false)
                        world.setOrderedOut(id, out)
                        action = "app \(out ? "hides" : "shows") window \(id)"
                    }
                }
            case 89..<93:
                if let d = any(Direction.allCases) { action = "window --focus \(d) -> \(h.wm.focusWindow(.direction(d)))" }
            case 93..<96:
                if let d = any(Direction.allCases) { action = "window --swap \(d) -> \(h.wm.swapWindow(.focused, direction: d))" }
            default:
                if let i = any([1, 2]) { action = "display --focus \(i) -> \(h.wm.focusDisplay(.index(i)))" }
            }
            actions.append("\(step): \(action)")
            h.pump()
            if rng.next() % 3 == 0 { h.advance(by: 0.5) } // sometimes let timers (drag settle, switch timeout) fire
            // Display focus has no event: it is confirmed (or given up) on a timer.
            for _ in 0..<20 where h.wm.switchState != .idle { h.advance(by: 0.1) }
            h.checkInvariants()
            if (testRun?.failureCount ?? 0) > failuresBefore {
                print("simulation seed=\(seed) layout=\(layout) failed after:\n" + actions.suffix(25).joined(separator: "\n"))
                return
            }
        }
        XCTAssertEqual(world.calls.listAllWindows, 1, "seed \(seed): events must not re-list every window")
    }
}
