import AppKit
import ObiWMCore

/// `obi wm e2e [--spaces]`: a live end-to-end check of the running obi on real macOS.
///
/// The process opens its own test windows on the current space, drives the window manager
/// over the socket exactly like Hammerspoon does, and checks where the windows really are,
/// as AppKit reports their frames, not what obi believes. It only touches its own windows
/// and the layout of the current space (restored at the end), so run it on an empty space
/// with yabai stopped. `--spaces` also measures a space switch and switches back.
enum LiveE2E {
    private static var socketPath = ""
    private static var failures = 0
    private static var openWindows: [NSWindow] = []

    static func run(socketPath: String, withSpaceSwitch: Bool) -> Int32 {
        self.socketPath = socketPath
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.finishLaunching()
        app.activate(ignoringOtherApps: true)
        pump(0.5)

        guard let space: Space = query(["query", "--spaces", "--space"]) else {
            print("e2e: obi does not answer on \(socketPath)")
            return 2
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let tiled = (query(["query", "--windows", "--space"]) as [Window]? ?? [])
            .filter { $0.isVisible && !$0.isFloating && $0.pid != ownPID }
        guard tiled.isEmpty else {
            print("e2e: space \(space.index) has tiled windows (\(Set(tiled.map(\.app)).sorted().joined(separator: ", "))).")
            print("     Switch to an empty space and run again.")
            return 2
        }
        guard let display: Display = query(["query", "--displays", "--display"]) else { return 2 }
        print("e2e: space \(space.index) \(space.label.isEmpty ? "" : "(\(space.label)) ")layout=\(space.type), display \(display.index) \(Int(display.frame.w))x\(Int(display.frame.h))")

        defer {
            _ = cmd(["space", "\(space.index)", "--layout", space.type])
            for w in openWindows { w.close() }
            pump(0.3)
        }

        check("space --layout bsp", cmd(["space", "--layout", "bsp"]))

        // One window fills the space.
        let a = openWindow("A")
        let trackedMS = waitMS { model(a) != nil }
        check("window A known to obi", trackedMS != nil, trackedMS.map { "\($0) ms after open" })
        let filled = waitMS { frame(a).width > display.frame.w * 0.8 }
        check("window A tiled full width", filled != nil, "frame \(fmt(frame(a)))")
        let full = frame(a)

        // A second window splits it.
        let b = openWindow("B")
        let splitMS = waitMS {
            frame(a).width < full.width * 0.6 && abs(frame(a).width - frame(b).width) <= 2
                && !frame(a).insetBy(dx: 2, dy: 2).intersects(frame(b).insetBy(dx: 2, dy: 2))
        }
        check("opening B splits the space", splitMS != nil, splitMS.map { "\($0) ms after open" })
        check("A and B do not overlap", !frame(a).insetBy(dx: 2, dy: 2).intersects(frame(b).insetBy(dx: 2, dy: 2)),
              "\(fmt(frame(a))) \(fmt(frame(b)))")
        check("A and B have equal size", abs(frame(a).width - frame(b).width) <= 2 && abs(frame(a).height - frame(b).height) <= 2)
        for (name, w) in [("A", a), ("B", b)] {
            let m = model(w)?.frame
            let real = frame(w)
            let agrees = m.map { abs($0.x - real.minX) <= 2 && abs($0.y - real.minY) <= 2 && abs($0.w - real.width) <= 2 && abs($0.h - real.height) <= 2 } ?? false
            check("obi's frame of \(name) matches reality", agrees, "model \(m.map { "(\(Int($0.x)),\(Int($0.y)),\(Int($0.w))x\(Int($0.h)))" } ?? "nil") real \(fmt(real))")
        }

        // Swap.
        let aWasWest = frame(a).minX < frame(b).minX
        check("window --focus A", cmd(["window", "--focus", "\(a.windowNumber)"]))
        check("window --swap", cmd(["window", "\(a.windowNumber)", "--swap", aWasWest ? "east" : "west"]))
        check("A and B swapped places", waitMS { (frame(a).minX < frame(b).minX) != aWasWest } != nil)

        // Float and back.
        check("window --toggle float (B)", cmd(["window", "\(b.windowNumber)", "--toggle", "float"]))
        check("A expands when B floats", waitMS { abs(frame(a).width - full.width) <= 2 } != nil, "A \(fmt(frame(a)))")
        check("window --toggle float (B) again", cmd(["window", "\(b.windowNumber)", "--toggle", "float"]))
        check("B tiles again", waitMS { frame(a).width < full.width * 0.6 } != nil)

        // Stack.
        check("space --layout stack", cmd(["space", "--layout", "stack"]))
        check("stack puts A and B on the same frame",
              waitMS { abs(frame(a).minX - frame(b).minX) <= 2 && abs(frame(a).width - frame(b).width) <= 2 } != nil,
              "\(fmt(frame(a))) \(fmt(frame(b)))")
        check("window --focus B", cmd(["window", "--focus", "\(b.windowNumber)"]))
        check("B is the key window", waitMS { NSApp.keyWindow === b } != nil)
        check("stack.prev / stack.next move focus",
              cmd(["window", "--focus", "stack.prev"]) || cmd(["window", "--focus", "stack.next"]))

        // Close through obi; the survivor takes the space.
        check("space --layout bsp", cmd(["space", "--layout", "bsp"]))
        _ = waitMS { frame(a).width < full.width * 0.6 }
        // Move to another space through obi: the daemon moves a window of another process,
        // which is the case that needs SkyLight's bridged operation on macOS 15+.
        if let other = (query(["query", "--spaces", "--display"]) as [Space]?)?.first(where: { $0.index != space.index && !$0.isNativeFullscreen }) {
            let wid = UInt32(b.windowNumber)
            check("window --space \(other.label.isEmpty ? String(other.index) : other.label) (B)", cmd(["window", "\(b.windowNumber)", "--space", "\(other.index)"]))
            check("B really moved (WindowServer)", waitMS { SkyLightBridge.shared.copySpacesForWindow(wid).first == UInt64(other.id) } != nil)
            check("A expands when B leaves", waitMS { abs(frame(a).width - full.width) <= 2 } != nil)
            check("window --space back (B)", cmd(["window", "\(b.windowNumber)", "--space", "\(space.index)"]))
            check("B back on this space", waitMS { SkyLightBridge.shared.copySpacesForWindow(wid).first == UInt64(space.id) } != nil)
            check("B tiles again", waitMS { frame(a).width < full.width * 0.6 } != nil)
        }

        check("window --close (B)", cmd(["window", "\(b.windowNumber)", "--close"]))
        check("B closed", waitMS { !b.isVisible } != nil)
        let expandMS = waitMS { abs(frame(a).width - full.width) <= 2 }
        check("A expands when B closes", expandMS != nil, expandMS.map { "\($0) ms" })
        // Our test window is only hidden on close (it is kept), like many real apps do.
        check("B left the layout", waitMS { model(b).map { !$0.isVisible } ?? true } != nil)

        // Latency of a query round trip.
        let t0 = Date()
        for _ in 0..<20 { _ = query(["query", "--windows"]) as [Window]? }
        print(String(format: "  info: query --windows round trip %.1f ms", Date().timeIntervalSince(t0) * 1000 / 20))

        if withSpaceSwitch { spaceSwitch(from: space) }

        print(failures == 0 ? "e2e: PASS" : "e2e: FAIL (\(failures) checks)")
        return failures == 0 ? 0 : 1
    }

    private static func spaceSwitch(from space: Space) {
        guard let all: [Space] = query(["query", "--spaces", "--display"]), all.count >= 2 else {
            print("  skip: space switch needs two spaces on this display")
            return
        }
        let target = all.last?.index == space.index ? "prev" : "next"
        let t0 = Date()
        check("space --focus \(target)", cmd(["space", "--focus", target]))
        let moved = waitMS(timeout: 2) { (query(["query", "--spaces", "--space"]) as Space?)?.index != space.index }
        check("space switch confirmed", moved != nil, String(format: "%.0f ms", Date().timeIntervalSince(t0) * 1000))
        check("space --focus recent", cmd(["space", "--focus", "recent"]))
        check("back on the original space", waitMS(timeout: 2) { (query(["query", "--spaces", "--space"]) as Space?)?.index == space.index } != nil)
    }

    // MARK: - Helpers

    private static func openWindow(_ name: String) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 640, height: 480),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "obi-e2e \(name)"
        w.isReleasedWhenClosed = false
        w.makeKeyAndOrderFront(nil)
        openWindows.append(w)
        pump(0.05)
        return w
    }

    /// The window's real frame in top-left screen coordinates (what obi uses).
    private static func frame(_ w: NSWindow) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let f = w.frame
        return CGRect(x: f.minX, y: primaryHeight - f.maxY, width: f.width, height: f.height)
    }

    private static func model(_ w: NSWindow) -> Window? {
        query(["query", "--windows", "--window", "\(w.windowNumber)"])
    }

    private static func fmt(_ r: CGRect) -> String {
        "(\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width))x\(Int(r.height)))"
    }

    private static func check(_ name: String, _ ok: Bool, _ detail: String? = nil) {
        if !ok { failures += 1 }
        print("  \(ok ? "ok  " : "FAIL") \(name)\(detail.map { " — \($0)" } ?? "")")
    }

    /// Sends a command from a background thread while the main thread keeps serving AppKit:
    /// obi answers some commands by moving our windows through AX, which our main thread handles.
    private static func send(_ args: [String]) -> CommandResponse {
        var response = CommandResponse.fail("timeout")
        var done = false
        DispatchQueue.global(qos: .userInitiated).async {
            let r = WMSocketClient.send(args: ["-m"] + args, socketPath: socketPath)
            DispatchQueue.main.async {
                response = r
                done = true
            }
        }
        let deadline = Date().addingTimeInterval(6)
        while !done && Date() < deadline { pump(0.01) }
        return response
    }

    private static func cmd(_ args: [String]) -> Bool {
        let r = send(args)
        pump(0.05)
        return r.exitCode == 0
    }

    private static func query<T: Decodable>(_ args: [String]) -> T? {
        let r = send(args)
        guard r.exitCode == 0 else { return nil }
        return try? JSONDecoder().decode(T.self, from: Data(r.stdout.utf8))
    }

    /// Polls `condition` while serving AppKit; returns elapsed milliseconds or nil on timeout.
    private static func waitMS(timeout: Double = 3, _ condition: () -> Bool) -> Int? {
        let start = Date()
        while Date().timeIntervalSince(start) < timeout {
            if condition() { return Int(Date().timeIntervalSince(start) * 1000) }
            pump(0.02)
        }
        return condition() ? Int(timeout * 1000) : nil
    }

    private static func pump(_ seconds: Double) {
        let until = Date().addingTimeInterval(seconds)
        repeat {
            if let ev = NSApp.nextEvent(matching: .any, until: min(until, Date().addingTimeInterval(0.01)), inMode: .default, dequeue: true) {
                NSApp.sendEvent(ev)
            }
        } while Date() < until
    }
}
