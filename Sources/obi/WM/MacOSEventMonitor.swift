import AppKit
import ApplicationServices
import Foundation
import ObiWMCore

/// Turns macOS notifications into `WMController` events, one window or one app at a time.
/// Sources: per-app AXObserver (on the WM thread's run loop), NSWorkspace, display
/// reconfiguration, and SkyLight WindowServer notifications. Everything is delivered on
/// the WM thread; nothing here re-lists all windows except wake and display changes.
final class MacOSEventMonitor {
    private let controller: WMController
    private let backend: MacOSSystemBackend
    private let wmThread: WMThread
    private let log: Log
    private var observers: [pid_t: AXObserver] = [:]
    /// Apps observed only once one of their windows is tracked (accessory apps): one attempt
    /// per process, so an app that refuses AX is not retried on every model change.
    private var lazyObserverTried: Set<pid_t> = []
    /// Per-window destroy subscriptions: AX reports a dead element, so keep it to match.
    private var observedWindows: [Int: (pid: pid_t, element: AXUIElement)] = [:]
    private var slsSubscribed: Set<UInt32> = []
    private var skipLogged: Set<Int> = []
    private var workspaceTokens: [NSObjectProtocol] = []
    private var missionControlSpaceID: UInt64 = 0
    private var started = false

    // Main-thread state for debouncing display reconfiguration.
    /// Set from the main thread (start and config reload).
    var displayDebounceMs = 3000
    private var displayDebounce: DispatchWorkItem?
    private var displaySetChanged = false

    private static let appNotifications: [String] = [
        kAXWindowCreatedNotification,
        kAXFocusedWindowChangedNotification,
        kAXWindowMovedNotification,
        kAXWindowResizedNotification,
        kAXTitleChangedNotification,
        kAXWindowMiniaturizedNotification,
        kAXWindowDeminiaturizedNotification,
    ]

    init(controller: WMController, backend: MacOSSystemBackend, wmThread: WMThread, log: Log) {
        self.controller = controller
        self.backend = backend
        self.wmThread = wmThread
        self.log = log
    }

    /// Call on the WM thread, before `controller.start()` so no window slips between.
    func start() {
        guard !started else { return }
        started = true
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            attachObserver(pid: app.processIdentifier, attempt: 0, onReady: nil)
        }
        // Subscribe by tracked windows, not by bar snapshot: hidden windows are absent from the
        // snapshot, so relying on snapshot diffs would drop them on hide and miss cleanup when a
        // hidden window is destroyed.
        controller.onTrackedWindowsChanged = { [weak self] windows in
            self?.syncWindowSubscriptions(windows)
        }

        let nc = NSWorkspace.shared.notificationCenter
        func on(_ name: NSNotification.Name, _ block: @escaping (NSRunningApplication?) -> Void) {
            let token = nc.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                self?.wmThread.async { block(app) }
            }
            workspaceTokens.append(token)
        }
        on(NSWorkspace.didLaunchApplicationNotification) { [weak self] app in
            guard let self, let app, app.activationPolicy == .regular else { return }
            let pid = app.processIdentifier
            self.log.info("wm: ev ws.launched pid=\(pid) app=\"\(app.localizedName ?? "")\"")
            self.attachObserver(pid: pid, attempt: 0) { [weak self] in
                guard let self else { return }
                self.controller.applicationLaunched(pid: pid)
                // Slow starters create their first window after the launch notification.
                for delay in [0.5, 1.5] {
                    self.wmThread.after(delay) { [weak self] in self?.controller.applicationLaunched(pid: pid) }
                }
            }
        }
        on(NSWorkspace.didTerminateApplicationNotification) { [weak self] app in
            guard let self, let pid = app?.processIdentifier else { return }
            self.detachObserver(pid: pid)
            self.backend.forget(pid: pid)
            self.controller.applicationTerminated(pid: pid)
        }
        on(NSWorkspace.didActivateApplicationNotification) { [weak self] app in
            guard let self, let app else { return }
            let pid = app.processIdentifier
            // Apps that become regular after launch (CLI tools opening windows, some Electron
            // and Java apps) never had an observer: pick them up now, as yabai does. Accessory
            // apps activate when they show a window (updaters, settings).
            if self.observers[pid] == nil, MacOSSystemBackend.ownsTrackedWindows(app) {
                self.attachObserver(pid: pid, attempt: 0) { [weak self] in self?.controller.applicationLaunched(pid: pid) }
            }
            self.controller.applicationActivated(pid: pid)
        }
        on(NSWorkspace.didHideApplicationNotification) { [weak self] app in
            guard let pid = app?.processIdentifier else { return }
            self?.controller.applicationHidden(pid: pid, hidden: true)
        }
        on(NSWorkspace.didUnhideApplicationNotification) { [weak self] app in
            guard let pid = app?.processIdentifier else { return }
            self?.controller.applicationHidden(pid: pid, hidden: false)
        }
        on(NSWorkspace.activeSpaceDidChangeNotification) { [weak self] _ in
            self?.controller.spaceChanged()
        }
        on(NSWorkspace.didWakeNotification) { [weak self] _ in
            self?.controller.resync(reason: "wake")
        }

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        DispatchQueue.main.async {
            CGDisplayRegisterReconfigurationCallback(Self.displayReconfigCallback, selfPtr)
        }
        // 804: window destroyed (also for windows on hidden spaces). 815/816: window ordered
        // in/out, which is all an app sends when it hides a window instead of destroying it
        // (checked on macOS 27.2). 1327/1328: space created/destroyed, used to detect Mission
        // Control on macOS 27 (asmvik/yabai b96339d).
        for event: UInt32 in [804, 815, 816, 1327, 1328] {
            _ = SkyLightBridge.shared.registerNotifyProc(event: event, context: selfPtr, handler: Self.slsCallback)
        }
    }

    // MARK: - AXObserver

    /// Some apps refuse AX for a moment after launch; retry like yabai (100 ms, up to 2 s).
    private func attachObserver(pid: pid_t, attempt: Int, onReady: (() -> Void)?) {
        guard observers[pid] == nil else { onReady?(); return }
        var observer: AXObserver?
        guard AXObserverCreate(pid, Self.axCallback, &observer) == .success, let obs = observer else { return }
        let appEl = AXUIElementCreateApplication(pid)
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        var notReady = false
        for name in Self.appNotifications {
            let err = AXObserverAddNotification(obs, appEl, name as CFString, selfPtr)
            if err == .cannotComplete { notReady = true }
        }
        if notReady {
            if attempt < 20 {
                wmThread.after(0.1) { [weak self] in self?.attachObserver(pid: pid, attempt: attempt + 1, onReady: onReady) }
            } else {
                log.error("wm: could not observe pid=\(pid) after \(attempt) attempts")
            }
            return
        }
        CFRunLoopAddSource(wmThread.cfRunLoop, AXObserverGetRunLoopSource(obs), .defaultMode)
        observers[pid] = obs
        syncWindowSubscriptions(controller.trackedWindows)
        onReady?()
    }

    private func detachObserver(pid: pid_t) {
        observedWindows = observedWindows.filter { $0.value.pid != pid }
        lazyObserverTried.remove(pid)
        guard let obs = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(wmThread.cfRunLoop, AXObserverGetRunLoopSource(obs), .defaultMode)
    }

    /// Keeps per-window notifications (AX destroyed and SkyLight 804/815/816) in step with the model.
    private func syncWindowSubscriptions(_ windows: [TrackedWindowRef]) {
        // Accessory apps get no observer at start or launch; observe them once they own a tracked window.
        for pid in Set(windows.map(\.pid)) where observers[pid] == nil && lazyObserverTried.insert(pid).inserted {
            attachObserver(pid: pid, attempt: 0, onReady: nil)
        }
        let ids = Set(windows.map(\.id))
        let sls = Set(ids.filter { $0 > 0 }.map { UInt32($0) })
        if sls != slsSubscribed {
            slsSubscribed = sls
            SkyLightBridge.shared.requestNotificationsForWindows(Array(sls))
        }
        skipLogged.formIntersection(ids)
        for wid in Array(observedWindows.keys) where !ids.contains(wid) {
            if let entry = observedWindows.removeValue(forKey: wid), let obs = observers[entry.pid] {
                _ = AXObserverRemoveNotification(obs, entry.element, kAXUIElementDestroyedNotification as CFString)
            }
        }
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        for w in windows {
            guard let obs = observers[w.pid], let el = backend.cachedElement(for: w.id) else {
                if observedWindows[w.id] == nil, skipLogged.insert(w.id).inserted {
                    log.info("wm: no destroy subscription wid=\(w.id) app=\"\(w.app)\" observer=\(observers[w.pid] != nil) element=\(backend.cachedElement(for: w.id) != nil)")
                }
                continue
            }
            let existing = observedWindows[w.id]
            if let existing, CFEqual(existing.element, el) { continue }
            let err = AXObserverAddNotification(obs, el, kAXUIElementDestroyedNotification as CFString, selfPtr)
            if err == .success || err == .notificationAlreadyRegistered {
                if let existing, let oldObs = observers[existing.pid] {
                    _ = AXObserverRemoveNotification(oldObs, existing.element, kAXUIElementDestroyedNotification as CFString)
                }
                observedWindows[w.id] = (w.pid, el)
                skipLogged.remove(w.id)
            } else {
                log.info("wm: destroy subscription failed wid=\(w.id) app=\"\(w.app)\" err=\(err.rawValue)")
            }
        }
    }

    private static let axCallback: AXObserverCallback = { _, element, notification, refcon in
        guard let refcon else { return }
        let monitor = Unmanaged<MacOSEventMonitor>.fromOpaque(refcon).takeUnretainedValue()
        monitor.handleAX(name: notification as String, element: element)
    }

    private func handleAX(name: String, element: AXUIElement) {
        if name == kAXUIElementDestroyedNotification {
            // The element is dead: match it against the windows we subscribed.
            guard let wid = observedWindows.first(where: { CFEqual($0.value.element, element) })?.key else {
                log.info("wm: ax.destroyed for an element we do not track")
                return
            }
            observedWindows[wid] = nil
            backend.forget(windowID: wid)
            controller.windowDestroyed(id: wid)
            return
        }
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        // Created and focused events carry the window element itself; title, move and resize
        // can come from a child element, so only take the window id from those (as yabai does).
        let carriesWindow = name == kAXWindowCreatedNotification || name == kAXFocusedWindowChangedNotification
        let resolved: Int? = carriesWindow
            ? backend.register(element: element, pid: pid)
            : SkyLightBridge.shared.axWindowID(element).map(Int.init)
        guard let wid = resolved else {
            if name == kAXFocusedWindowChangedNotification { controller.applicationActivated(pid: pid) }
            return
        }
        switch name {
        case kAXWindowCreatedNotification:
            controller.windowCreated(id: wid)
        case kAXFocusedWindowChangedNotification:
            controller.windowFocused(id: wid)
        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            controller.windowFrameChanged(id: wid)
        case kAXTitleChangedNotification:
            controller.windowTitleChanged(id: wid)
        case kAXWindowMiniaturizedNotification:
            controller.windowMinimized(id: wid, minimized: true)
        case kAXWindowDeminiaturizedNotification:
            controller.windowMinimized(id: wid, minimized: false)
        default:
            break
        }
        if carriesWindow {
            let needsSync = observedWindows[wid].map { !CFEqual($0.element, element) }
                ?? controller.trackedWindows.contains { $0.id == wid }
            if needsSync { syncWindowSubscriptions(controller.trackedWindows) }
        }
    }

    // MARK: - Displays (main thread, debounced)

    private static let displayReconfigCallback: CGDisplayReconfigurationCallBack = { _, flags, userInfo in
        guard let userInfo, !flags.contains(.beginConfigurationFlag) else { return }
        let relevant: CGDisplayChangeSummaryFlags = [.addFlag, .removeFlag, .movedFlag, .setModeFlag]
        guard !flags.intersection(relevant).isEmpty else { return }
        let setChanged = !flags.intersection([.addFlag, .removeFlag]).isEmpty
        let monitor = Unmanaged<MacOSEventMonitor>.fromOpaque(userInfo).takeUnretainedValue()
        DispatchQueue.main.async { monitor.scheduleDisplayChange(setChanged: setChanged) }
    }

    private func scheduleDisplayChange(setChanged: Bool) {
        displaySetChanged = displaySetChanged || setChanged
        displayDebounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let changed = self.displaySetChanged
            self.displaySetChanged = false
            self.backend.refreshDisplays()
            self.wmThread.async { self.controller.displaysChanged(setChanged: changed) }
        }
        displayDebounce = work
        let delay = Double(max(200, displayDebounceMs)) / 1000.0
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: - SkyLight

    private static let slsCallback: SkyLightBridge.SLSConnectionCallback = { type, data, length, context, _ in
        guard let context, let data else { return }
        let monitor = Unmanaged<MacOSEventMonitor>.fromOpaque(context).takeUnretainedValue()
        if type == 804, length >= MemoryLayout<UInt32>.size {
            let wid = Int(data.assumingMemoryBound(to: UInt32.self).pointee)
            monitor.wmThread.async {
                monitor.backend.forget(windowID: wid)
                monitor.controller.windowDestroyed(id: wid)
            }
            return
        }
        if type == 815 || type == 816, length >= MemoryLayout<UInt32>.size {
            let wid = Int(data.assumingMemoryBound(to: UInt32.self).pointee)
            monitor.wmThread.async { monitor.controller.windowOrdered(id: wid) }
            return
        }
        guard length >= MemoryLayout<UInt64>.size else { return }
        let sid = data.assumingMemoryBound(to: UInt64.self).pointee
        if type == 1327, SkyLightBridge.shared.spaceGetType(sid) == 3,
           SkyLightBridge.shared.spaceCopyName(sid) == "SpacesBarWindowController" {
            monitor.wmThread.async {
                monitor.missionControlSpaceID = sid
                monitor.controller.missionControlChanged(active: true)
            }
        } else if type == 1328, sid == monitor.missionControlSpaceID, sid != 0 {
            monitor.wmThread.async {
                monitor.missionControlSpaceID = 0
                monitor.controller.missionControlChanged(active: false)
            }
        } else if type == 1327 || type == 1328 {
            // A user space was created or destroyed (Mission Control, display changes).
            monitor.wmThread.async { monitor.controller.spaceSetChanged() }
        }
    }
}
