import AppKit
import ApplicationServices
import Foundation
import ObiWMCore

/// Live macOS implementation of `SystemBackend`: SkyLight for spaces and window lists,
/// Accessibility for window attributes and mutations, Mission Control AX for adding and
/// removing spaces (the hs.spaces technique). No Dock injection.
///
/// Called from the WM thread, except `refreshDisplays()` (main thread, NSScreen).
/// AX calls time out after 1 s (global messaging timeout) so a hung app cannot stall
/// the window manager for the default 6 s.
final class MacOSSystemBackend: SystemBackend {
    private let sls = SkyLightBridge.shared
    private let log: Log
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private let systemWide = AXUIElementCreateSystemWide()
    var mcWaitMs: Int = 250

    /// Height of the obi bar strip at the top of the main display (bar height + offset).
    /// The menu bar can be shorter than the bar (a notch display at a scaled resolution), so the
    /// usable area of the main display starts below whichever is lower. Main thread only.
    private(set) var barReserve: CGFloat

    private let displayLock = NSLock()
    private var displayCache: [SystemDisplay] = []

    /// AX handles by window id, including windows on inactive spaces found by remote token.
    private var elements: [Int: AXUIElement] = [:]
    private var elementPID: [Int: pid_t] = [:]
    private var appElements: [pid_t: AXUIElement] = [:]
    /// Windows the remote-token search could not find; not searched again.
    private var unresolvable: Set<Int> = []

    init(log: Log, barReserve: CGFloat = 0) {
        self.log = log
        self.barReserve = barReserve
        // On the system-wide element this sets the global timeout for every AX call we make.
        AXUIElementSetMessagingTimeout(systemWide, 1.0)
        refreshDisplays()
    }

    // MARK: - Displays & spaces

    /// Main thread only: reads NSScreen for the visible frame (menu bar, notch, Dock).
    func refreshDisplays() {
        let screens = NSScreen.screens
        let primaryHeight = screens.first?.frame.height ?? 0
        var visibleByID: [CGDirectDisplayID: Frame] = [:]
        for screen in screens {
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let vf = screen.visibleFrame
            var usable = Frame(x: vf.origin.x, y: primaryHeight - (vf.origin.y + vf.size.height), w: vf.size.width, h: vf.size.height)
            if screen == screens.first {
                usable = usable.clippingTop(to: primaryHeight - screen.frame.maxY + Double(barReserve))
            }
            visibleByID[CGDirectDisplayID(num.uint32Value)] = usable
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        if CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) != .success || count == 0 {
            _ = CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count)
        }
        var out: [SystemDisplay] = []
        for did in ids.prefix(Int(count)) {
            let b = CGDisplayBounds(did)
            let full = Frame(x: b.origin.x, y: b.origin.y, w: b.size.width, h: b.size.height)
            out.append(SystemDisplay(id: Int(did), uuid: Self.uuid(of: did), frame: full, usableFrame: visibleByID[did] ?? full))
        }
        displayLock.lock()
        displayCache = out
        displayLock.unlock()
    }

    /// Main thread only. Returns true when the reserve changed and the displays were re-read.
    @discardableResult
    func setBarReserve(_ reserve: CGFloat) -> Bool {
        guard reserve != barReserve else { return false }
        barReserve = reserve
        refreshDisplays()
        return true
    }

    private static func uuid(of did: CGDirectDisplayID) -> String {
        guard let cf = CGDisplayCreateUUIDFromDisplayID(did)?.takeRetainedValue() else { return "\(did)" }
        return (CFUUIDCreateString(nil, cf) as String?) ?? "\(did)"
    }

    func listDisplays() -> [SystemDisplay] {
        displayLock.lock()
        defer { displayLock.unlock() }
        return displayCache
    }

    func listSpaces() -> [SystemSpace] {
        var out: [SystemSpace] = []
        for displayDict in sls.copyManagedDisplaySpaces() {
            guard let uuid = displayDict["Display Identifier"] as? String,
                  let spaceDicts = displayDict["Spaces"] as? [[String: Any]] else { continue }
            let currentID = (displayDict["Current Space"] as? [String: Any]).flatMap(Self.extractSpaceID)
            for sdict in spaceDicts {
                guard let sid = Self.extractSpaceID(sdict) else { continue }
                let type = (sdict["type"] as? NSNumber)?.intValue ?? Int(sls.spaceGetType(sid))
                out.append(SystemSpace(id: Int(sid), uuid: (sdict["uuid"] as? String) ?? "", displayUUID: uuid,
                                       isNativeFullscreen: type == 4, isCurrent: sid == currentID))
            }
        }
        return out
    }

    func activeSpaceID() -> Int? { sls.activeSpace().map(Int.init) }

    private static func extractSpaceID(_ dict: [String: Any]) -> UInt64? {
        if let n = dict["ManagedSpaceID"] as? NSNumber { return n.uint64Value }
        if let n = dict["id64"] as? NSNumber { return n.uint64Value }
        return nil
    }

    private func allSpaceIDs() -> (ids: [UInt64], fullscreen: Set<Int>, visible: Set<Int>) {
        var ids: [UInt64] = []
        var fullscreen = Set<Int>()
        var visible = Set<Int>()
        for sp in listSpaces() {
            ids.append(UInt64(sp.id))
            if sp.isNativeFullscreen { fullscreen.insert(sp.id) }
            if sp.isCurrent { visible.insert(sp.id) }
        }
        return (ids, fullscreen, visible)
    }

    // MARK: - Windows

    private static func layerString(for level: Int32) -> String {
        if level == 0 { return "normal" }
        if level < 0 { return "below" }
        if level <= 20 { return "above" }
        return "unknown"
    }

    /// macOS's own accessory processes: desktop, Dock, menu bar, system UI, web content.
    private static let systemAccessoryBundlePrefixes = [
        "com.apple.dock", "com.apple.WindowManager", "com.apple.loginwindow", "com.apple.systemuiserver",
        "com.apple.controlcenter", "com.apple.notificationcenterui", "com.apple.wallpaper", "com.apple.Spotlight",
        "com.apple.TextInputMenuAgent", "com.apple.TextInputSwitcher", "com.apple.MenuBarAgent", "com.apple.WebKit.",
    ]

    /// Apps whose windows obi tracks: regular apps, and accessory apps (no Dock icon) so their
    /// windows and dialogs can be focused, though never tiled.
    static func ownsTrackedWindows(_ app: NSRunningApplication) -> Bool {
        switch app.activationPolicy {
        case .regular:
            return true
        case .accessory:
            let bid = app.bundleIdentifier ?? ""
            return !systemAccessoryBundlePrefixes.contains { bid.hasPrefix($0) }
        default:
            return false
        }
    }

    private func trackedApp(_ pid: pid_t) -> NSRunningApplication? {
        guard pid != ownPID, let app = NSRunningApplication(processIdentifier: pid), Self.ownsTrackedWindows(app) else { return nil }
        return app
    }

    /// Accessory apps keep helper windows (strips, offscreen canvases) at the normal level too:
    /// only top-level standard windows and dialogs that AX describes count.
    private static func isAccessoryAppWindow(_ sw: SystemWindow) -> Bool {
        sw.isAXDescribed && sw.isRoot && sw.role == "AXWindow" && sw.layer == "normal"
            && (sw.subrole == "AXStandardWindow" || sw.subrole == "AXDialog")
    }

    private func appElement(_ pid: pid_t) -> AXUIElement {
        if let el = appElements[pid] { return el }
        let el = AXUIElementCreateApplication(pid)
        appElements[pid] = el
        return el
    }

    func listAllWindows(resolveHidden: Bool) -> [SystemWindow] {
        let (spaceIDs, fullscreen, visible) = allSpaceIDs()
        var apps: [pid_t: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications where Self.ownsTrackedWindows(app) && app.processIdentifier != ownPID {
            apps[app.processIdentifier] = app
        }
        var byPID: [pid_t: [SkyLightBridge.SLSWindowInfo]] = [:]
        for info in sls.copyAllSpaceWindows(spaceIDs: spaceIDs, knownWIDs: Set(elements.keys.map { UInt32($0) })) {
            if let pid = sls.windowOwnerPID(info.wid), apps[pid] != nil { byPID[pid, default: []].append(info) }
        }
        var out: [SystemWindow] = []
        // Most accessory processes have no window on any space: do not ask them over AX.
        for (pid, app) in apps where app.activationPolicy == .regular || byPID[pid] != nil {
            out += windows(of: pid, app: app, slsInfos: byPID[pid] ?? [], fullscreen: fullscreen, visible: visible,
                           resolveHidden: resolveHidden)
        }
        return out
    }

    func listWindows(pid: Int32) -> [SystemWindow] {
        guard let app = trackedApp(pid) else { return [] }
        let (spaceIDs, fullscreen, visible) = allSpaceIDs()
        let infos = sls.copyAllSpaceWindows(spaceIDs: spaceIDs, knownWIDs: Set(elements.keys.map { UInt32($0) }))
            .filter { sls.windowOwnerPID($0.wid) == pid }
        return windows(of: pid, app: app, slsInfos: infos, fullscreen: fullscreen, visible: visible)
    }

    private func windows(of pid: pid_t, app: NSRunningApplication, slsInfos: [SkyLightBridge.SLSWindowInfo],
                         fullscreen: Set<Int>, visible: Set<Int>, resolveHidden: Bool = true) -> [SystemWindow] {
        var out: [SystemWindow] = []
        var seen = Set<Int>()
        let infoByWID = Dictionary(slsInfos.map { (Int($0.wid), $0) }, uniquingKeysWith: { a, _ in a })

        // Windows on visible spaces: AX lists them.
        for el in axWindows(of: pid) {
            guard let wid = register(element: el, pid: pid), !seen.contains(wid),
                  let sw = describe(wid: wid, element: el, pid: pid, app: app, info: infoByWID[wid], fullscreen: fullscreen)
            else { continue }
            seen.insert(wid)
            out.append(sw)
        }
        // Windows on inactive spaces: find their AX element by remote token. A window on a
        // visible space that AX does not list yet is still being set up; its creation event
        // will bring the element, so it is not searched for.
        let missing = slsInfos.map { Int($0.wid) }.filter { wid in
            !seen.contains(wid) && elements[wid] == nil && !unresolvable.contains(wid)
                && !(sls.copySpacesForWindow(UInt32(wid)).first.map { visible.contains(Int($0)) } ?? true)
        }
        if resolveHidden && !missing.isEmpty { resolveByRemoteToken(pid: pid, wanted: missing) }
        for info in slsInfos {
            let wid = Int(info.wid)
            guard seen.insert(wid).inserted else { continue }
            let sw = elements[wid].flatMap { describe(wid: wid, element: $0, pid: pid, app: app, info: info, fullscreen: fullscreen) }
                ?? describeWithoutAX(info: info, pid: pid, app: app, fullscreen: fullscreen)
            if let sw { out.append(sw) }
        }
        return out
    }

    func windowInfo(id: Int) -> SystemWindow? {
        guard id > 0 else { return nil }
        let wid = UInt32(id)
        guard let pid = elementPID[id] ?? sls.windowOwnerPID(wid), let app = trackedApp(pid) else { return nil }
        guard sls.getWindowBounds(wid) != nil else { return nil } // gone
        let fullscreen = allSpaceIDs().fullscreen
        if let el = element(for: id, pid: pid) {
            // With an element, a failed read means a busy app: report nothing rather than a
            // degraded window the model would then stop tiling.
            return describe(wid: id, element: el, pid: pid, app: app, info: nil, fullscreen: fullscreen)
        }
        let level = sls.getWindowLevel(wid) ?? 0
        let info = SkyLightBridge.SLSWindowInfo(wid: wid, parentID: sls.windowParentID(wid), level: level, tags: 0, attributes: 0, isMinimizedHint: false)
        return describeWithoutAX(info: info, pid: pid, app: app, fullscreen: fullscreen)
    }

    func windowIDs(onSpace spaceID: Int) -> [Int] {
        sls.copyAllSpaceWindows(spaceIDs: [UInt64(spaceID)], knownWIDs: Set(elements.keys.map { UInt32($0) })).map { Int($0.wid) }
    }

    func windowSpaceID(id: Int) -> Int? {
        guard id > 0 else { return nil }
        return assignedSpaceID(UInt32(id))
    }

    /// Cheap presence probe: WindowServer space list first, then cached AX minimized attribute
    /// when WindowServer reports no space. Never fabricates a space for off-space windows.
    func windowPresence(id: Int) -> SystemWindowPresence {
        guard id > 0 else { return .offSpaceUnknown }
        if let sid = assignedSpaceID(UInt32(id)) { return .onSpace(sid) }
        if let el = elements[id], let minimized = axBool(el, kAXMinimizedAttribute) {
            return minimized ? .minimized : .orderedOut
        }
        return .offSpaceUnknown
    }

    private func assignedSpaceID(_ wid: UInt32) -> Int? {
        guard let first = sls.copySpacesForWindow(wid).first, first != 0 else { return nil }
        return Int(first)
    }

    /// Fallback space hint for windows already minimized at discovery time (WindowServer reports
    /// no space for minimized windows).
    private func displayVisibleSpaceID(_ wid: UInt32) -> Int? {
        guard let b = sls.getWindowBounds(wid) else { return nil }
        let center = (x: Double(b.midX), y: Double(b.midY))
        let display = listDisplays().first { $0.frame.contains(x: center.x, y: center.y) } ?? listDisplays().first
        guard let uuid = display?.uuid else { return nil }
        return listSpaces().first { $0.displayUUID == uuid && $0.isCurrent }?.id
    }

    func windowTitle(id: Int) -> String? {
        if let el = elements[id], let t = axString(el, kAXTitleAttribute) { return t }
        return sls.windowPropertyTitle(UInt32(id))
    }

    func focusedWindowID() -> Int? {
        var appRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedApplicationAttribute as CFString, &appRef) == .success,
              let appRef else { return nil }
        let appEl = appRef as! AXUIElement
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
              let winRef else { return nil }
        var pid: pid_t = 0
        AXUIElementGetPid(appEl, &pid)
        return register(element: winRef as! AXUIElement, pid: pid)
    }

    /// The app's own view of the frame (AX) when we have the element: WindowServer bounds lag
    /// behind right after a move or resize, which made the model one step stale.
    func windowBounds(id: Int) -> Frame? {
        if let el = elements[id], let pos = axPoint(el, kAXPositionAttribute), let size = axSize(el, kAXSizeAttribute) {
            return Frame(x: pos.x, y: pos.y, w: size.width, h: size.height)
        }
        guard id > 0, let r = sls.getWindowBounds(UInt32(id)) else { return nil }
        return Frame(x: r.origin.x, y: r.origin.y, w: r.size.width, h: r.size.height)
    }

    func cursorLocation() -> (x: Double, y: Double)? {
        guard let pt = CGEvent(source: nil)?.location else { return nil }
        return (Double(pt.x), Double(pt.y))
    }

    func cursorDisplayUUID() -> String? {
        guard let loc = CGEvent(source: nil)?.location else { return nil }
        var did = CGDirectDisplayID(0)
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(loc, 1, &did, &count) == .success, count > 0 else { return nil }
        return Self.uuid(of: did)
    }

    // MARK: - AX element bookkeeping (also used by the event monitor)

    /// Remembers an AX window element and returns its window id.
    @discardableResult
    func register(element: AXUIElement, pid: pid_t) -> Int? {
        guard let wid = sls.axWindowID(element).map(Int.init) else { return nil }
        elements[wid] = element
        elementPID[wid] = pid
        unresolvable.remove(wid)
        return wid
    }

    func cachedElement(for wid: Int) -> AXUIElement? { elements[wid] }

    func forget(windowID wid: Int) {
        elements[wid] = nil
        elementPID[wid] = nil
        unresolvable.remove(wid)
    }

    func forget(pid: pid_t) {
        appElements[pid] = nil
        for (wid, p) in elementPID where p == pid { forget(windowID: wid) }
    }

    private func element(for wid: Int, pid: pid_t) -> AXUIElement? {
        if let el = elements[wid] { return el }
        for el in axWindows(of: pid) { register(element: el, pid: pid) }
        // Only windows on hidden spaces are missing from AX by design; anything else is a
        // window AX does not know (yet), and walking element ids would not help.
        if elements[wid] == nil && !unresolvable.contains(wid),
           let sid = sls.copySpacesForWindow(UInt32(wid)).first, !allSpaceIDs().visible.contains(Int(sid)) {
            resolveByRemoteToken(pid: pid, wanted: [wid])
        }
        return elements[wid]
    }

    private func axWindows(of pid: pid_t) -> [AXUIElement] {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement(pid), kAXWindowsAttribute as CFString, &val) == .success else { return [] }
        return val as? [AXUIElement] ?? []
    }

    /// AX does not list windows on inactive spaces; walk the app's element ids instead.
    /// Bounded: stops when all wanted windows are found, when the app stops answering,
    /// or after 2 seconds.
    private func resolveByRemoteToken(pid: pid_t, wanted: [Int]) {
        // Accessory windows on hidden spaces are picked up once their space is visible.
        guard NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular else { return }
        var remaining = Set(wanted)
        let started = Date()
        var probed: UInt64 = 0
        for eid in UInt64(0)..<0x7fff where !remaining.isEmpty {
            probed = eid
            if eid % 256 == 0 && Date().timeIntervalSince(started) > 2.0 { break }
            guard let el = sls.axRemoteElement(pid: pid, elementID: eid) else { continue }
            var role: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &role)
            if err == .cannotComplete { break } // the app is not answering
            guard err == .success, (role as? String) == (kAXWindowRole as String),
                  let wid = sls.axWindowID(el).map(Int.init), remaining.contains(wid) else { continue }
            elements[wid] = el
            elementPID[wid] = pid
            remaining.remove(wid)
        }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        if !remaining.isEmpty || ms > 200 {
            log.info("wm: remote-token search pid=\(pid) wanted=\(wanted.count) unresolved=\(remaining.count) probed=\(probed) \(ms)ms")
        }
        unresolvable.formUnion(remaining)
    }

    private func describe(wid: Int, element el: AXUIElement, pid: pid_t, app: NSRunningApplication,
                          info: SkyLightBridge.SLSWindowInfo?, fullscreen: Set<Int>) -> SystemWindow? {
        var roleRef: CFTypeRef?
        let roleErr = AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &roleRef)
        guard roleErr == .success, let role = roleRef as? String else {
            // Dead element: forget it. A timeout (busy app) is not a reason to degrade the window.
            if roleErr == .invalidUIElement { forget(windowID: wid) }
            return nil
        }
        let widU32 = UInt32(wid)
        let spaces = sls.copySpacesForWindow(widU32)
        let assignedSpace = spaces.first.flatMap { $0 != 0 ? Int($0) : nil }
        let axMinimized = axBool(el, kAXMinimizedAttribute)
        let presence: SystemWindowPresence
        let spaceHint: Int?
        if axMinimized == true || (axMinimized == nil && info?.isMinimizedHint == true) {
            presence = .minimized
            spaceHint = assignedSpace ?? displayVisibleSpaceID(widU32)
        } else if let sid = assignedSpace {
            presence = .onSpace(sid)
            spaceHint = nil
        } else if axMinimized == false {
            presence = .orderedOut
            spaceHint = nil
        } else {
            presence = .offSpaceUnknown
            spaceHint = nil
        }
        let isRoot = (info?.parentID ?? sls.windowParentID(widU32)) == 0 && axIsRootWindow(el, appElement: appElement(pid))
        let frame: Frame
        if let pos = axPoint(el, kAXPositionAttribute), let size = axSize(el, kAXSizeAttribute) {
            frame = Frame(x: pos.x, y: pos.y, w: size.width, h: size.height)
        } else if let b = sls.getWindowBounds(widU32) {
            frame = Frame(x: b.origin.x, y: b.origin.y, w: b.size.width, h: b.size.height)
        } else {
            frame = Frame(x: 0, y: 0, w: 0, h: 0)
        }
        let sw = SystemWindow(
            id: wid,
            pid: pid,
            app: app.localizedName ?? "",
            title: axString(el, kAXTitleAttribute) ?? "",
            role: role,
            subrole: axString(el, kAXSubroleAttribute) ?? "",
            frame: frame,
            presence: presence,
            spaceHint: spaceHint,
            isHidden: app.isHidden,
            isNativeFullscreen: (axBool(el, "AXFullScreen") ?? false) || (assignedSpace.map { fullscreen.contains($0) } ?? false),
            layer: Self.layerString(for: info?.level ?? sls.getWindowLevel(widU32) ?? 0),
            isRoot: isRoot,
            isSticky: spaces.count > 1,
            canMove: axIsSettable(el, kAXPositionAttribute),
            canResize: axIsSettable(el, kAXSizeAttribute),
            fromAccessoryApp: app.activationPolicy == .accessory
        )
        if sw.fromAccessoryApp && !Self.isAccessoryAppWindow(sw) {
            forget(windowID: wid) // never tracked, so no destroy event would clear it
            return nil
        }
        return sw
    }

    /// A window we have no AX handle for: listed, but never tiled (it cannot be moved).
    private func describeWithoutAX(info: SkyLightBridge.SLSWindowInfo, pid: pid_t, app: NSRunningApplication,
                                   fullscreen: Set<Int>) -> SystemWindow? {
        // Without AX an accessory app's window cannot be told from its helper windows.
        guard app.activationPolicy == .regular else { return nil }
        let spaces = sls.copySpacesForWindow(info.wid)
        let assignedSpace = spaces.first.flatMap { $0 != 0 ? Int($0) : nil }
        let presence: SystemWindowPresence
        let spaceHint: Int?
        if info.isMinimizedHint {
            presence = .minimized
            spaceHint = assignedSpace ?? displayVisibleSpaceID(info.wid)
        } else if let sid = assignedSpace {
            presence = .onSpace(sid)
            spaceHint = nil
        } else {
            presence = .offSpaceUnknown
            spaceHint = nil
        }
        let frame = sls.getWindowBounds(info.wid).map { Frame(x: $0.origin.x, y: $0.origin.y, w: $0.size.width, h: $0.size.height) }
            ?? Frame(x: 0, y: 0, w: 0, h: 0)
        return SystemWindow(
            id: Int(info.wid),
            pid: pid,
            app: app.localizedName ?? "",
            title: sls.windowPropertyTitle(info.wid) ?? "",
            role: "AXWindow",
            subrole: info.level == 0 ? "AXStandardWindow" : "AXFloatingWindow",
            frame: frame,
            presence: presence,
            spaceHint: spaceHint,
            isHidden: app.isHidden,
            isNativeFullscreen: assignedSpace.map { fullscreen.contains($0) } ?? false,
            layer: Self.layerString(for: info.level),
            isRoot: info.parentID == 0,
            isSticky: spaces.count > 1,
            canMove: false,
            canResize: false,
            isAXDescribed: false
        )
    }

    // MARK: - Mutations

    func setWindowFrame(id: Int, frame: Frame) -> Bool {
        guard let pid = elementPID[id] ?? sls.windowOwnerPID(UInt32(id)), let el = element(for: id, pid: pid) else { return false }
        var pt = CGPoint(x: frame.x, y: frame.y)
        var sz = CGSize(width: frame.w, height: frame.h)
        guard let posVal = AXValueCreate(.cgPoint, &pt), let sizeVal = AXValueCreate(.cgSize, &sz) else { return false }

        // Apps with AXEnhancedUserInterface on (set by any assistive client) animate and
        // throttle AX geometry changes; switch it off around the change, as yabai does.
        let appEl = appElement(pid)
        let enhanced = axBool(appEl, "AXEnhancedUserInterface") ?? false
        if enhanced { AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse) }
        defer { if enhanced { AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) } }

        // Size, position, size: the screen's visible area may clamp one or the other.
        let r1 = AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, sizeVal)
        let r2 = AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, posVal)
        _ = AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, sizeVal)

        // AppKit silently ignores small AX size reductions when the shrunk edge stays within ~24 pt
        // of a shared display seam (e.g. a full-height window created on an upper display being
        // trimmed by padding). Stepping clearly past the seam and growing back to `frame` works.
        if let actual = axSize(el, kAXSizeAttribute) {
            let seam = nearSharedDisplaySeam(frame: frame)
            let stuckW = seam.right && actual.width > frame.w + 1 && frame.w > 100
            let stuckH = seam.bottom && actual.height > frame.h + 1 && frame.h > 100
            if stuckW || stuckH {
                var stepSz = CGSize(
                    width: stuckW ? max(100, frame.w - 64) : frame.w,
                    height: stuckH ? max(100, frame.h - 64) : frame.h
                )
                if let stepVal = AXValueCreate(.cgSize, &stepSz) {
                    _ = AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, stepVal)
                    _ = AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, posVal)
                    let finalRes = AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, sizeVal)
                    let after = axSize(el, kAXSizeAttribute)
                    let stayedAtStep = after.map {
                        (stuckW && $0.width <= stepSz.width + 1) || (stuckH && $0.height <= stepSz.height + 1)
                    } ?? false
                    if finalRes != .success || stayedAtStep {
                        var prevSz = actual
                        if let prevVal = AXValueCreate(.cgSize, &prevSz) {
                            _ = AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, prevVal)
                        }
                        return false
                    }
                }
            }
        }
        return r1 == .success || r2 == .success
    }

    private func nearSharedDisplaySeam(frame: Frame) -> (right: Bool, bottom: Bool) {
        let displays = listDisplays()
        guard displays.count > 1,
              let current = displays.first(where: { $0.frame.contains(x: frame.midX, y: frame.midY) }) else {
            return (false, false)
        }
        let seamZone = 32.0
        var right = false
        var bottom = false
        for other in displays where other.id != current.id {
            let overlapsY = min(current.frame.maxY, other.frame.maxY) > max(current.frame.minY, other.frame.minY)
            if overlapsY && abs(other.frame.minX - current.frame.maxX) <= 1
                && abs(current.frame.maxX - frame.maxX) <= seamZone {
                right = true
            }
            let overlapsX = min(current.frame.maxX, other.frame.maxX) > max(current.frame.minX, other.frame.minX)
            if overlapsX && abs(other.frame.minY - current.frame.maxY) <= 1
                && abs(current.frame.maxY - frame.maxY) <= seamZone {
                bottom = true
            }
        }
        return (right, bottom)
    }

    func focusWindow(id: Int, pid: Int32) -> Bool {
        let psnOK = sls.focusWindowPSN(pid: pid, wid: UInt32(id))
        guard let el = element(for: id, pid: pid) else { return psnOK }
        _ = AXUIElementPerformAction(el, kAXRaiseAction as CFString)
        if !psnOK { NSRunningApplication(processIdentifier: pid)?.activate(options: []) }
        return true
    }

    func closeWindow(id: Int) -> Bool {
        guard let pid = elementPID[id] ?? sls.windowOwnerPID(UInt32(id)), let el = element(for: id, pid: pid) else { return false }
        var btnRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXCloseButtonAttribute as CFString, &btnRef) == .success, let btnRef else { return false }
        return AXUIElementPerformAction(btnRef as! AXUIElement, kAXPressAction as CFString) == .success
    }

    func setWindowNativeFullscreen(id: Int, enabled: Bool) -> Bool {
        guard let pid = elementPID[id] ?? sls.windowOwnerPID(UInt32(id)), let el = element(for: id, pid: pid) else { return false }
        return AXUIElementSetAttributeValue(el, "AXFullScreen" as CFString, enabled ? kCFBooleanTrue : kCFBooleanFalse) == .success
    }

    /// Same order as yabai without the scripting addition: the bridged SkyLight operation
    /// (macOS 15+, asynchronous), then `SLSMoveWindowsToManagedSpace`, then the compat-id
    /// workaround. The bridged move lands a moment later, so it is polled for up to 300 ms.
    func moveWindow(id: Int, toSpaceID: Int) -> Bool {
        let wid = UInt32(id)
        let sid = UInt64(toSpaceID)
        if sls.moveWindowsBridged([wid], spaceID: sid) {
            for _ in 0..<30 {
                if assignedSpaceID(wid) == toSpaceID { return true }
                usleep(10_000)
            }
            log.info("wm: bridged move of \(id) to space \(toSpaceID) not confirmed after 300 ms")
        }
        _ = sls.moveWindowsToManagedSpace([wid], spaceID: sid)
        if assignedSpaceID(wid) == toSpaceID { return true }
        if sls.moveWindowsViaCompatID([wid], spaceID: sid), assignedSpaceID(wid) == toSpaceID { return true }
        log.error("wm: could not move window \(id) to space \(toSpaceID)")
        return false
    }

    func focusSpace(spaceID: Int, displayUUID: String, steps: Int, towardHigher: Bool) -> Bool {
        GestureSpaceSwitcher.swipe(steps: steps, towardHigherIndex: towardHigher)
    }

    func activateDisplay(uuid: String) {
        guard let d = listDisplays().first(where: { $0.uuid == uuid }) else { return }
        let pt = CGPoint(x: d.frame.midX, y: d.frame.midY)
        warpMouse(x: pt.x, y: pt.y)

        // Make Finder frontmost with kCPSNoWindows before clicking the empty desktop: when this
        // runs from an Option hotkey (e.g. alt-j), a click on Finder while another app is still
        // frontmost is handled by macOS as Option+click and hides that app. Waiting briefly for
        // Finder to become frontmost keeps the click from racing ahead of activation.
        if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first {
            let finderPID = finder.processIdentifier
            if sls.focusProcessNoWindows(pid: finderPID) {
                let deadline = DispatchTime.now() + .milliseconds(200)
                while frontmostAppPID() != finderPID, DispatchTime.now() < deadline {
                    usleep(5_000)
                }
            }
        }

        // Also post the click from a private event source with cleared flags so held hotkey
        // modifiers do not leak into the synthetic mouse events.
        let src = CGEventSource(stateID: .privateState)
        guard let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left),
              let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left) else {
            return
        }
        down.flags = []
        up.flags = []
        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
    }

    private func frontmostAppPID() -> pid_t? {
        var appRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedApplicationAttribute as CFString, &appRef) == .success,
              let appRef else { return nil }
        var pid: pid_t = 0
        AXUIElementGetPid(appRef as! AXUIElement, &pid)
        return pid > 0 ? pid : nil
    }

    func warpMouse(x: Double, y: Double) {
        CGWarpMouseCursorPosition(CGPoint(x: x, y: y))
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    // MARK: - Mission Control AX (ported from hs.spaces)

    func openMissionControl() -> Bool {
        if !missionControlDisplays().isEmpty { return true }
        guard sls.sendCoreDockNotification("com.apple.expose.awake") else {
            log.error("mission control: CoreDockSendNotification(com.apple.expose.awake) failed")
            return false
        }
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            if !missionControlDisplays().isEmpty {
                usleep(UInt32(max(50, mcWaitMs)) * 1000)
                return true
            }
            usleep(20_000)
        }
        log.error("mission control: timed out waiting for its AX tree (WindowManager / Dock)")
        return false
    }

    func closeMissionControl() -> Bool {
        guard !missionControlDisplays().isEmpty else { return true }
        let ok = sls.sendCoreDockNotification("com.apple.expose.awake")
        usleep(UInt32(max(50, mcWaitMs)) * 1000)
        return ok
    }

    func addSpace(displayID: Int) -> Bool {
        guard let addButton = missionControlSpaces(displayID: displayID)?.first(where: { axString($0, "AXIdentifier") == "mc.spaces.add" }) else {
            log.error("mission control: could not find mc.spaces.add for display \(displayID)")
            return false
        }
        let ok = AXUIElementPerformAction(addButton, kAXPressAction as CFString) == .success
        usleep(80_000)
        return ok
    }

    func removeSpace(displayID: Int, indexOnDisplay: Int) -> Bool {
        guard let list = missionControlSpaces(displayID: displayID)?.first(where: { axString($0, "AXIdentifier") == "mc.spaces.list" }),
              let children = axChildren(list), indexOnDisplay >= 1, indexOnDisplay <= children.count else {
            log.error("mission control: could not locate space #\(indexOnDisplay) on display \(displayID)")
            return false
        }
        let ok = AXUIElementPerformAction(children[indexOnDisplay - 1], "AXRemoveDesktop" as CFString) == .success
        usleep(80_000)
        return ok
    }

    /// The per-display groups (`mc.display`) of Mission Control while it is open. On macOS 27
    /// they are children of the WindowManager process; before that, of Dock's `mc` group
    /// (the hs.spaces layout). Checked live on 27.2.
    private func missionControlDisplays() -> [AXUIElement] {
        for bundleID in ["com.apple.WindowManager", "com.apple.dock"] {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
                  let children = axChildren(AXUIElementCreateApplication(app.processIdentifier)) else { continue }
            let direct = children.filter { axString($0, "AXIdentifier") == "mc.display" }
            if !direct.isEmpty { return direct }
            if let mc = children.first(where: { axString($0, "AXIdentifier") == "mc" }),
               let displays = axChildren(mc)?.filter({ axString($0, "AXIdentifier") == "mc.display" }), !displays.isEmpty {
                return displays
            }
        }
        return []
    }

    /// Children of the `mc.spaces` group (the list and the add button) for one display.
    private func missionControlSpaces(displayID: Int) -> [AXUIElement]? {
        guard let display = missionControlDisplays().first(where: { axInt($0, "AXDisplayID") == displayID }),
              let mcSpaces = axChildren(display)?.first(where: { axString($0, "AXIdentifier") == "mc.spaces" }) else { return nil }
        return axChildren(mcSpaces)
    }

    // MARK: - AX helpers

    private func axChildren(_ el: AXUIElement) -> [AXUIElement]? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &val) == .success else { return nil }
        return val as? [AXUIElement]
    }

    private func axString(_ el: AXUIElement, _ attr: String) -> String? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &val) == .success else { return nil }
        return val as? String
    }

    private func axBool(_ el: AXUIElement, _ attr: String) -> Bool? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &val) == .success else { return nil }
        return (val as? NSNumber)?.boolValue
    }

    private func axInt(_ el: AXUIElement, _ attr: String) -> Int? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &val) == .success else { return nil }
        return (val as? NSNumber)?.intValue
    }

    private func axPoint(_ el: AXUIElement, _ attr: String) -> CGPoint? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &val) == .success, let v = val else { return nil }
        var pt = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &pt) ? pt : nil
    }

    private func axSize(_ el: AXUIElement, _ attr: String) -> CGSize? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &val) == .success, let v = val else { return nil }
        var sz = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &sz) ? sz : nil
    }

    private func axIsSettable(_ el: AXUIElement, _ attr: String) -> Bool {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(el, attr as CFString, &settable) == .success else { return false }
        return settable.boolValue
    }

    private func axIsRootWindow(_ el: AXUIElement, appElement: AXUIElement) -> Bool {
        var parentRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parentRef) == .success,
              let parent = parentRef else { return true }
        return CFEqual(parent, appElement)
    }
}
