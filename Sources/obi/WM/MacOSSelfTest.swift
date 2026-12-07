import AppKit
import ApplicationServices
import Foundation
import ObiWMCore

/// Diagnostic smoke test (`obi wm selftest [--live-swipe]`) verifying private macOS APIs
/// and permissions after macOS updates without disrupting running windows or services.
enum MacOSSelfTest {
    static func run(liveSwipe: Bool) -> Int32 {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        print("obi-wm selftest on macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")

        var ok = true

        let axTrusted = AXIsProcessTrusted()
        let postAccess = CGPreflightPostEventAccess()
        let separateSpaces = SkyLightBridge.shared.displaysHaveSeparateSpaces()
        print("  accessibility trusted:       \(axTrusted)")
        print("  post-event access:           \(postAccess)")
        print("  displays separate spaces:    \(separateSpaces)")
        if !axTrusted { ok = false }

        print("  SkyLight / AX private symbols:")
        for item in SkyLightBridge.shared.diagnosticReport() {
            print("    [\(item.resolved ? "OK" : "MISSING")] \(item.symbol)")
            if !item.resolved { ok = false }
        }

        let log = Log(path: "/dev/null")
        let backend = MacOSSystemBackend(log: log)
        let displays = backend.listDisplays()
        let spaces = backend.listSpaces()
        let windows = backend.listAllWindows(resolveHidden: true)
        print("  displays detected:           \(displays.count)")
        for (i, d) in displays.enumerated() {
            let spCount = spaces.filter { $0.displayUUID == d.uuid }.count
            print("    display \(i + 1): id=\(d.id) uuid=\(d.uuid) \(Int(d.frame.w))x\(Int(d.frame.h)) spaces=\(spCount)")
        }
        print("  total spaces detected:       \(spaces.count)")
        print("  total windows detected:      \(windows.count)")
        let offSpace = windows.filter { w in w.presence.spaceID.map { sid in !spaces.contains { $0.id == sid && $0.isCurrent } } ?? false }
        let movable = offSpace.filter(\.canMove)
        print("  windows on hidden spaces:    \(offSpace.count) (with AX handle: \(movable.count))")
        print("  active space:                \(backend.activeSpaceID().map(String.init) ?? "nil")")
        let stuck = windows.filter { w in w.layer == "normal" && (SkyLightBridge.shared.windowSubLevel(UInt32(w.id)) ?? 0) != 0 }
        print("  windows stuck in a sub-layer: \(stuck.isEmpty ? "none" : stuck.map { "\($0.id) \($0.app)" }.joined(separator: ", "))\(stuck.isEmpty ? "" : " (left by yabai; reopen these windows)")")
        if displays.isEmpty || spaces.isEmpty { ok = false }

        if liveSwipe {
            if !axTrusted {
                print("  live-swipe: SKIPPED (accessibility not trusted)")
                return 1
            }
            let swipeOK = runLiveSwipeCheck(backend: backend)
            if !swipeOK { ok = false }
        }

        print(ok ? "selftest: PASS" : "selftest: FAIL")
        return ok ? 0 : 1
    }

    private static func runLiveSwipeCheck(backend: MacOSSystemBackend) -> Bool {
        guard let cursorUUID = backend.cursorDisplayUUID() else {
            print("  live-swipe: FAIL (no cursor display)")
            return false
        }
        let dispSpaces = backend.listSpaces().filter { $0.displayUUID == cursorUUID }
        guard dispSpaces.count >= 2,
              let curIdx = dispSpaces.firstIndex(where: { $0.isCurrent }) else {
            print("  live-swipe: SKIPPED (need at least 2 spaces on cursor display)")
            return true
        }

        let forward = curIdx + 1 < dispSpaces.count
        let targetIdx = forward ? curIdx + 1 : curIdx - 1
        let start = DispatchTime.now()
        guard GestureSpaceSwitcher.swipe(steps: 1, towardHigherIndex: forward) else {
            print("  live-swipe: FAIL (could not post synthetic gesture)")
            return false
        }

        let deadline = Date().addingTimeInterval(1.0)
        var landedIdx: Int?
        while Date() < deadline {
            let nowSpaces = backend.listSpaces().filter { $0.displayUUID == cursorUUID }
            landedIdx = nowSpaces.firstIndex(where: { $0.isCurrent })
            if landedIdx == targetIdx { break }
            usleep(10_000)
        }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
        let reached = (landedIdx == targetIdx)
        print(String(format: "  live-swipe step: %@ (index %d -> %d, %.0f ms)",
                     reached ? "OK" : "FAIL", curIdx + 1, (landedIdx ?? -1) + 1, ms))

        // Return to original space
        if reached {
            usleep(200_000)
            _ = GestureSpaceSwitcher.swipe(steps: 1, towardHigherIndex: !forward)
            usleep(200_000)
        }
        return reached
    }
}
