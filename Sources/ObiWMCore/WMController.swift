import Foundation

public enum WindowSelector: Equatable, Sendable {
    case focused
    case id(Int)
    case uncle
}

public enum WindowFocusTarget: Equatable, Sendable {
    case direction(Direction)
    case recent
    case stackNext
    case stackPrev
    case stackFirst
    case stackLast
    /// Every window on the focused space, tiled and floating, in id order, wrapping around.
    case next
    case prev
    case id(Int)
}

public enum SpaceSelector: Equatable, Sendable {
    case focused
    case recent
    case prev
    case next
    case first
    case last
    case mouse
    case index(Int)
    case label(String)
}

public enum DisplaySelector: Equatable, Sendable {
    case focused
    case recent
    case direction(Direction)
    case index(Int)
    case mouse
}

public enum WindowResizeSpec: Equatable, Sendable {
    case abs(w: Double, h: Double)
    case edge(Direction, dx: Double, dy: Double)
    /// Grows the window by `step` (shrinks when negative) whatever side its split is on:
    /// a tiled window moves its own split, a floating one changes both sides by `2 * step`.
    case grow(Double)
}

public enum WindowMoveSpec: Equatable, Sendable {
    case abs(x: Double, y: Double)
    case rel(dx: Double, dy: Double)
}

public enum WindowToggleKind: String, Equatable, Sendable {
    case float
    case floatCenter = "float-center"
    case split
    case zoomFullscreen = "zoom-fullscreen"
    case nativeFullscreen = "native-fullscreen"
}

/// Core window manager. Keeps its own model of displays, spaces and windows and changes it
/// incrementally from events (one window or one application at a time), the way yabai does.
/// Only `start()` and `resync()` enumerate every window.
///
/// Every public entry point ends in `commit()`:
/// 1. `reconcileViews()` makes each space's layout tree hold exactly the windows that should
///    be tiled there. This is the single place where windows enter or leave a tree.
/// 2. `flush()` applies frames for changed spaces that are visible. Hidden spaces stay dirty
///    until they are shown.
/// 3. The snapshot for the bar and queries is rebuilt and published if it changed.
///
/// Not thread-safe: the app calls it from one WM thread only.
public final class WMController {
    public let backend: SystemBackend
    public let persistence: StatePersistence
    public let clock: Clock
    public weak var borderPresenter: BorderPresenter?

    public private(set) var wmConfig: WMConfig
    public private(set) var bordersConfig: BordersConfig
    public let ruleEngine: RuleEngine

    /// Diagnostic log sink (~/Library/Logs/obi.log in the app).
    public var logger: ((String) -> Void)?
    /// Asks the host to call `timerFired()` after the given number of seconds.
    public var scheduleTimer: ((Double) -> Void)?
    /// Called whenever the tracked window set or any window's AX-described status changes,
    /// independently of the public bar snapshot (hidden windows are absent from the snapshot).
    public var onTrackedWindowsChanged: (([TrackedWindowRef]) -> Void)?

    /// A dock swipe that has not produced a space-changed event by then is given up.
    public var spaceSwitchTimeout: Double = 1.0
    /// How often a display focus change is re-checked (macOS sends no event for it).
    public var displayFocusCheckDelay: Double = 0.1
    /// Title rules re-run on title changes only this long after a window appears
    /// (apps often create a window first and set its title a moment later).
    public var titleRuleGrace: Double = 5.0
    /// Quiet time after an external move of a tiled window before it is put back.
    public var settleDelay: Double = 0.4
    /// Quiet time after the user moves or resizes the focused window before its border returns:
    /// a border chasing a dragged window lags behind it, so it is hidden for the drag.
    public var borderDragQuiet: Double = 0.15

    // Model
    private(set) var topology = Topology()
    private var tracked: [Int: TrackedWindow] = [:]
    private var hiddenPIDs: Set<Int32> = []
    private var spaceLabels: [Int: String] = [:]
    private var views: [Int: SpaceView] = [:]
    private var persistedFloating: Set<Int> = []
    private var dirtySpaces: Set<Int> = []
    /// Spaces whose relayout waits until a user drag has settled.
    private var settleUntil: [Int: Double] = [:]
    private var borderHiddenUntil: Double = 0
    private var applied: [Int: AppliedFrame] = [:]
    /// Window ids WindowServer reports but the backend cannot describe (not a regular app).
    private var ignoredWindowIDs: [Int: Double] = [:]
    private var loggedSkips: Set<Int> = []
    /// A focus event for a window that was not tracked yet (yabai: "lost focused event").
    private var lostFocusWindowID: Int?
    private var lastFocusedBySpace: [Int: Int] = [:]
    /// Window moves to check against WindowServer shortly after (the move can be async).
    private var pendingMoves: [Int: Int] = [:]
    /// Windows tracked while still off-space whose initial rules wait for their first `.onSpace`.
    private var pendingRules: [Int: WindowOrigin] = [:]
    private var pendingFocusCheck: Int?
    /// Set while SpaceRebalancer runs, so its own space changes do not schedule another run.
    internal var isRebalancing = false
    /// When the space set changed behind obi's back, a rebalance runs at this time.
    private var pendingRebalanceAt: Double?
    public var focusCheckDelay: Double = 0.3

    public private(set) var focusedWindowID: Int?
    public private(set) var recentWindowID: Int?
    public private(set) var recentSpaceID: Int?
    private var recentDisplayUUID: String?
    public private(set) var switchState: SpaceSwitchState = .idle
    /// The space a running swipe started from: `recent` after it lands, even if the swipe
    /// passed through other spaces on the way.
    private var switchOrigin: Int?
    public private(set) var missionControlActive = false
    private var missionControlSince: Double = 0
    /// A missed "Mission Control closed" event must not stop layout for good.
    public var missionControlTimeout: Double = 60

    // Derived
    private var derivedCache: Snapshot?
    private var lastEmitted: Snapshot?
    private var trackedDirty = false
    private var newlyTrackedIDs: Set<Int> = []
    private var lastBorder: (wid: Int?, frame: Frame?, config: BordersConfig)?
    private var snapshotHandlers: [Int: (Snapshot) -> Void] = [:]
    private var nextSubID = 0

    public init(
        wmConfig: WMConfig,
        bordersConfig: BordersConfig = BordersConfig(),
        backend: SystemBackend,
        persistence: StatePersistence? = nil,
        borderPresenter: BorderPresenter? = nil,
        clock: Clock = SystemClock()
    ) {
        self.wmConfig = wmConfig
        self.bordersConfig = bordersConfig
        self.backend = backend
        self.persistence = persistence ?? FileStatePersistence(path: wmConfig.statePath)
        self.borderPresenter = borderPresenter
        self.clock = clock
        self.ruleEngine = RuleEngine(configRules: wmConfig.rules)
        loadPersistedState()
    }

    public func logInfo(_ message: String) {
        logger?(message)
    }

    // MARK: - Snapshot & subscriptions

    public var snapshot: Snapshot { derive() }
    public var spaces: [Space] { derive().spaces }
    public var windows: [Window] { derive().windows }
    /// Every window obi tracks, including hidden (ordered-out) ones that `windows` leaves out,
    /// so the platform layer keeps event subscriptions for them.
    public var trackedWindows: [TrackedWindowRef] {
        tracked.values.map { TrackedWindowRef(id: $0.id, pid: $0.pid, app: $0.app) }
    }
    public var displays: [Display] { derive().displays }

    public var focusedSpaceID: Int? { topology.activeSpaceID }
    public var focusedDisplayID: Int? { topology.activeDisplayUUID.flatMap { topology.display(uuid: $0)?.id } }
    public var recentDisplayID: Int? { recentDisplayUUID.flatMap { topology.display(uuid: $0)?.id } }

    @discardableResult
    public func subscribe(_ handler: @escaping (Snapshot) -> Void) -> () -> Void {
        let id = nextSubID
        nextSubID += 1
        snapshotHandlers[id] = handler
        return { [weak self] in self?.snapshotHandlers[id] = nil }
    }

    // MARK: - Config & persistence

    public func reloadConfig(wm: WMConfig, borders: BordersConfig) {
        wmConfig = wm
        bordersConfig = borders
        ruleEngine.reload(configRules: wm.rules)
        for (sid, label) in spaceLabels {
            if let layout = wm.spaces.layouts[label] {
                viewFor(spaceID: sid).setLayout(layout, container: container(forSpace: sid), gap: wm.windowGap)
            }
        }
        markAllDirty()
        commit()
    }

    private func loadPersistedState() {
        guard let saved = persistence.load() else { return }
        for (k, v) in saved.spaceLabels {
            if let sid = Int(k), !v.isEmpty { spaceLabels[sid] = v }
        }
        for (k, v) in saved.spaceLayouts {
            if let sid = Int(k), let layout = LayoutType(rawValue: v) { views[sid] = SpaceView(layout: layout) }
        }
        persistedFloating = Set(saved.floatingWindows)
    }

    public func persistState() {
        var labels: [String: String] = [:]
        for (sid, label) in spaceLabels where !label.isEmpty { labels[String(sid)] = label }
        var layouts: [String: String] = [:]
        for (sid, view) in views { layouts[String(sid)] = view.layout.rawValue }
        let floating = tracked.values.filter { $0.manage == .float }.map(\.id).sorted()
        persistence.save(PersistedWMState(spaceLabels: labels, spaceLayouts: layouts, floatingWindows: floating))
    }

    // MARK: - Lifecycle

    /// Builds the model from scratch. The only place besides `resync()` that lists every window.
    public func start() {
        refreshTopology()
        let all = backend.listAllWindows(resolveHidden: true)
        hiddenPIDs = Set(all.filter(\.isHidden).map(\.pid))
        for sw in all { track(sw, origin: .bootstrap) }
        if let fid = backend.focusedWindowID() { setFocused(fid) }
        logInfo("start: displays=\(topology.displays.count) spaces=\(topology.spaces.count) windows=\(tracked.count)")
        markAllDirty()
        if wmConfig.spaces.rebalanceOnStart {
            SpaceRebalancer.rebalance(controller: self, applyRules: wmConfig.spaces.applyRulesOnStart)
        } else if wmConfig.spaces.applyRulesOnStart {
            _ = applyAllRulesToExistingWindows()
        } else {
            commit()
        }
    }

    /// Re-lists everything (wake, display reconfiguration). Unknown windows count as discovered.
    public func resync(reason: String) {
        ev("resync reason=\(reason)")
        refreshTopology()
        let all = backend.listAllWindows(resolveHidden: false)
        let alive = Set(all.map(\.id))
        for id in Array(tracked.keys) where !alive.contains(id) { untrack(id, reason: "resync") }
        hiddenPIDs = Set(all.filter(\.isHidden).map(\.pid))
        for sw in all {
            if tracked[sw.id] != nil {
                updateTracked(sw, source: "resync", handoffFocus: false)
            } else {
                track(sw, origin: .discovered)
            }
        }
        if let fid = backend.focusedWindowID(), tracked[fid]?.spaceID != nil {
            setFocused(fid)
        } else if let cur = focusedWindowID, tracked[cur]?.spaceID == nil {
            refreshFocusFromSystem()
            if focusedWindowID == cur {
                clearFocused(reason: "resync: window off-space")
            }
        }
        logInfo("resync(\(reason)): windows=\(tracked.count)")
        markAllDirty()
        commit()
    }

    // MARK: - Events

    public func applicationLaunched(pid: Int32) {
        ev("app_launched pid=\(pid)")
        let list = backend.listWindows(pid: pid)
        for sw in list {
            if tracked[sw.id] != nil { updateTracked(sw, source: "app_launched") } else { track(sw, origin: .launched) }
        }
        logInfo("ev: app_launched pid=\(pid) windows=\(list.count)")
        refreshFocusFromSystem()
        commit()
    }

    public func applicationTerminated(pid: Int32) {
        ev("app_terminated pid=\(pid) windows=\(tracked.values.filter { $0.pid == pid }.map(\.id))")
        for w in tracked.values where w.pid == pid { untrack(w.id, reason: "app_terminated") }
        hiddenPIDs.remove(pid)
        refreshFocusFromSystem()
        commit()
    }

    public func applicationHidden(pid: Int32, hidden: Bool) {
        ev("app_\(hidden ? "hidden" : "unhidden") pid=\(pid)")
        if hidden {
            hiddenPIDs.insert(pid)
        } else {
            hiddenPIDs.remove(pid)
            // Reconcile non-minimized windows on unhide (covers SLS 816 racing ahead of
            // `app_hidden` or windows that closed/moved while the app was hidden).
            for w in Array(tracked.values) where w.pid == pid && !w.presence.isMinimized {
                recheckPresence(id: w.id, source: "app_unhidden")
            }
        }
        for w in tracked.values where w.pid == pid {
            if let sid = w.spaceID { dirtySpaces.insert(sid) }
        }
        invalidate()
        refreshFocusFromSystem()
        commit()
    }

    public func applicationActivated(pid: Int32) {
        ev("app_activated pid=\(pid) app=\"\(tracked.values.first { $0.pid == pid }?.app ?? "?")\"")
        refreshTopology()
        refreshFocusFromSystem()
        commit()
    }

    public func windowCreated(id: Int) {
        guard tracked[id] == nil else {
            ev("window_created wid=\(id) (already tracked)")
            // An app showing a window it hid on close (Calendar from the Dock) sends this; do not
            // rely on SLS 815 (or 816) alone to keep its state and space current.
            if recheckPresence(id: id, source: "ax_created") { commit() }
            return
        }
        guard let sw = backend.windowInfo(id: id) else { ev("window_created wid=\(id) (no info, ignored)"); return }
        ev("window_created wid=\(id) app=\"\(sw.app)\" title=\"\(sw.title.prefix(30))\" presence=\(describe(sw.presence)) role=\(sw.role)/\(sw.subrole) layer=\(sw.layer) frame=\(fmt(sw.frame))")
        track(sw, origin: .created)
        commit()
    }

    public func windowDestroyed(id: Int) {
        ignoredWindowIDs[id] = nil
        guard tracked[id] != nil else { return }
        ev("window_destroyed wid=\(w(id))")
        let wasFocused = focusedWindowID == id
        untrack(id, reason: "destroyed")
        if wasFocused { refreshFocusFromSystem() }
        commit()
    }

    /// AX reports key-window changes of background apps too. Like yabai, only a change that
    /// gives the window keyboard focus counts: the system's focused window must agree.
    public func windowFocused(id: Int) {
        refreshTopology()
        if tracked[id] != nil { recheckPresence(id: id, source: "ax_focused") }
        if let t = tracked[id], !t.isAXDescribed, let sw = backend.windowInfo(id: id) {
            updateTracked(sw, source: "ax_focused")
        }
        let system = backend.focusedWindowID()
        if let t = tracked[id] {
            if t.spaceID != nil, system == id {
                ev("window_focused wid=\(w(id))")
                setFocused(id, reason: "ax_focus_event")
            } else {
                ev("window_focused wid=\(w(id)) ignored (system focus=\(w(system)), presence=\(describe(t.presence)))")
            }
        } else if system == id {
            ev("window_focused wid=\(id) not tracked yet, remembered")
            lostFocusWindowID = id
        } else {
            ev("window_focused wid=\(id) not tracked yet, ignored (system focus=\(w(system)))")
        }
        // Focusing a window on another display is how display focus usually lands.
        if case .focusingDisplay = switchState { advanceSpaceSwitch() }
        commit()
    }

    /// AX moved / resized. Frame-only changes do not republish the bar snapshot.
    ///
    /// For a tiled window there are two kinds of change we did not ask for:
    /// - only the size differs from what we set, origin kept: the app adjusted it (terminals
    ///   snapping to a character grid, minimum sizes). Accepted, or we would fight it forever;
    /// - the origin moved: the user is dragging it. It goes back to its tile once the frame has
    ///   stopped changing for `settleDelay`; every move event pushes that deadline out.
    public func windowFrameChanged(id: Int) {
        guard var w = tracked[id] else { return }
        let before = w.frame
        let wasPanel = w.isPanel
        if let bounds = backend.windowBounds(id: id) { w.frame = bounds }
        if !nearlyEqual(before, w.frame, tolerance: 0.5) {
            logInfo("ev: frame wid=\(id)(\(w.app)) \(fmt(before))->\(fmt(w.frame))")
        }
        var appAdjusted = false
        if let sid = w.spaceID, var a = applied[id], views[sid]?.contains(windowID: id) == true, !nearlyEqual(a.result, w.frame) {
            if abs(a.result.x - w.frame.x) <= 0.5 && abs(a.result.y - w.frame.y) <= 0.5 {
                logInfo("frame: wid=\(id) app adjusted its size to \(fmt(w.frame)), accepted")
                appAdjusted = true
                a.result = w.frame
                applied[id] = a
            } else {
                logInfo("frame: wid=\(id) moved by the user, back to its tile after \(settleDelay)s of quiet")
                dirtySpaces.insert(sid)
                settleUntil[sid] = clock.nowSeconds() + settleDelay
                scheduleTimer?(settleDelay + 0.05)
            }
        }
        // Our own frame changes land in `tracked` before their echo arrives, so a change here is
        // the user (or the app) moving the window: hide the border until the frame is quiet.
        if id == focusedWindowID, !appAdjusted, !nearlyEqual(before, w.frame, tolerance: 0.5) {
            borderHiddenUntil = clock.nowSeconds() + borderDragQuiet
            scheduleTimer?(borderDragQuiet + 0.02)
        }
        tracked[id] = w
        // Dragging a window onto another display moves it to that display's space.
        // Only relocate windows already on a space so a queued frame echo during minimize does
        // not promote an off-space window back to `.onSpace`.
        if let currentSpace = w.spaceID, let sid = backend.windowSpaceID(id: id), sid != currentSpace,
           topology.space(id: sid) != nil {
            setPresence(.onSpace(sid), for: id, source: "ax_moved", handoffFocus: false)
        }
        invalidate()
        commit(publish: w.isPanel != wasPanel)
    }

    /// WindowServer ordered a window in or out (SLS 815/816). Catches windows an app hides without
    /// destroying them (close that keeps the window, `orderOut`) and their return.
    public func windowOrdered(id: Int) {
        guard recheckPresence(id: id, source: "sls") else { return }
        commit()
    }

    @discardableResult
    private func recheckPresence(id: Int, source: String) -> Bool {
        guard let w = tracked[id] else { return false }
        let started = clock.nowSeconds()
        defer {
            let elapsedMs = Int(((clock.nowSeconds() - started) * 1000).rounded())
            if elapsedMs >= 20 {
                logInfo("presence: slow recheck wid=\(id) app=\"\(w.app)\" \(elapsedMs)ms [\(source)]")
            }
        }
        let probe = backend.windowPresence(id: id)
        if case .onSpace(let sid) = probe {
            guard topology.space(id: sid) != nil else {
                logInfo("presence: wid=\(id) app=\"\(w.app)\" kept \(describe(w.presence)) on unknown space(id=\(sid)) [\(source)]")
                return false
            }
            if w.presence == .onSpace(sid) { return false }
            // Shown again (from orderedOut or minimized), or silently moved across spaces when an
            // earlier SLS 816 on an inactive space was missed. Refresh full attributes if AX can
            // describe it; otherwise fall back to SkyLight space and bounds.
            if let sw = backend.windowInfo(id: id) {
                guard sw.presence.spaceID != nil else { return false }
                return updateTracked(sw, source: source)
            }
            if let bounds = backend.windowBounds(id: id) {
                tracked[id]?.frame = bounds
            }
            return setPresence(.onSpace(sid), for: id, source: source)
        }
        guard let next = resolvePresence(
            probe,
            old: w.presence,
            isHidden: hiddenPIDs.contains(w.pid),
            id: id,
            app: w.app,
            source: source
        ) else {
            return false
        }
        return setPresence(next, for: id, source: source)
    }

    public func windowMinimized(id: Int, minimized: Bool) {
        ev("window_\(minimized ? "minimized" : "deminimized") wid=\(w(id))")
        if !minimized, let sw = backend.windowInfo(id: id) {
            // macOS may restore the window onto the current space; re-read it like yabai does.
            if tracked[id] != nil {
                updateTracked(sw, source: "ax_deminimized")
            } else {
                track(sw, origin: .discovered)
            }
        }
        guard let current = tracked[id] else { return }
        if minimized {
            setPresence(.minimized(lastSpaceID: current.presence.lastOrCurrentSpaceID), for: id, source: "ax_minimized")
        } else if current.presence.isMinimized {
            if let sid = backend.windowSpaceID(id: id) ?? current.presence.lastOrCurrentSpaceID,
               topology.space(id: sid) != nil {
                setPresence(.onSpace(sid), for: id, source: "ax_deminimized")
            }
        }
        commit()
    }

    /// Terminals change titles constantly: one AX read, and rules only for young windows.
    public func windowTitleChanged(id: Int) {
        guard let old = tracked[id], let title = backend.windowTitle(id: id), title != old.title else { return }
        tracked[id]?.title = title
        invalidate()
        // Apps often set the title a moment after creating the window, so title rules get a
        // second chance, but only for windows created while obi runs, only shortly after, and
        // only rules that look at the title (never one-shot startup rules).
        let young = clock.nowSeconds() - old.trackedAt < titleRuleGrace
        guard young, old.createdLive, ruleEngine.hasTitleRules, let w = tracked[id], !w.isPanel else {
            commit(publish: false)
            return
        }
        let sw = w
        let effect = ruleEngine.evaluate(window: publicWindow(w), includeOneShot: false, onlyTitleRules: true)
        if !effect.isEmpty {
            logInfo("rule: title \"\(sw.title.prefix(40))\" wid=\(id) -> \(describe(effect))")
            applyRuleEffect(effect, to: id, allowFollow: false)
        }
        commit()
    }

    public func spaceChanged() {
        ev("space_changed (system)")
        refreshTopology()
        validateVisibleSpaces()
        refreshFocusFromSystem()
        logInfo("ev: space_changed active=\(topology.activeSpaceID.map(spaceTag) ?? "nil")")
        advanceSpaceSwitch()
        focusSomethingOnActiveSpace()
        commit()
    }

    /// `added`/`removed` mean the set of displays changed; otherwise only arrangement or mode.
    public func displaysChanged(setChanged: Bool) {
        ev("displays_changed set_changed=\(setChanged)")
        if setChanged && wmConfig.spaces.rebalanceOnDisplayChange {
            refreshTopology()
            SpaceRebalancer.rebalance(controller: self, applyRules: false)
            resync(reason: "display_set_changed")
        } else {
            resync(reason: "display_reconfigured")
        }
    }

    public func missionControlChanged(active: Bool) {
        ev("mission_control \(active ? "opened" : "closed")")
        missionControlActive = active
        missionControlSince = clock.nowSeconds()
        if !active {
            refreshTopology()
            validateVisibleSpaces()
        }
        commit()
    }

    public func timerFired() {
        advanceSpaceSwitch()
        verifyPendingMoves()
        verifyPendingFocus()
        runPendingRebalance()
        commit()
    }

    /// Spaces were created or destroyed (Mission Control, or macOS when a display comes and
    /// goes). Not delivered as a space change, so the monitor reports it separately.
    public func spaceSetChanged() {
        ev("space_set_changed")
        refreshTopology()
        commit()
    }

    /// Keeps the space layout from the config: when spaces appear or disappear behind obi's
    /// back, rebalance once things are quiet. Only with manage_space_count.
    private func scheduleRebalanceIfNeeded() {
        guard !isRebalancing, wmConfig.spaces.manageSpaceCount else { return }
        let delay = Double(max(500, wmConfig.spaces.rebalanceDebounceMs)) / 1000.0
        pendingRebalanceAt = clock.nowSeconds() + delay
        logInfo("rebalance: space set changed outside obi, rebalancing in \(delay)s")
        scheduleTimer?(delay + 0.05)
    }

    private func runPendingRebalance() {
        guard let at = pendingRebalanceAt, clock.nowSeconds() >= at else { return }
        guard !missionControlActive, case .idle = switchState else {
            pendingRebalanceAt = clock.nowSeconds() + 1
            scheduleTimer?(1.05)
            return
        }
        pendingRebalanceAt = nil
        SpaceRebalancer.rebalance(controller: self, applyRules: false)
    }

    private func verifyPendingMoves() {
        for (wid, expected) in pendingMoves {
            guard let w = tracked[wid] else { continue }
            if w.presence.isOrderedOut { recheckPresence(id: wid, source: "pending_move") }
            if let actual = backend.windowSpaceID(id: wid), actual != expected, topology.space(id: actual) != nil {
                logInfo("move wid=\(wid): WindowServer kept it on \(spaceTag(actual)), expected \(spaceTag(expected))")
                setPresence(.onSpace(actual), for: wid, source: "pending_move", handoffFocus: false)
            }
        }
        pendingMoves.removeAll()
    }

    // MARK: - Lookup helpers

    public func display(index: Int) -> Display? { displays.first { $0.index == index } }
    public func display(id: Int) -> Display? { displays.first { $0.id == id } }
    public func space(index: Int) -> Space? { spaces.first { $0.index == index } }
    public func space(id: Int) -> Space? { spaces.first { $0.id == id } }
    public func space(label: String) -> Space? { spaces.first { $0.label == label } }
    public func window(id: Int) -> Window? { windows.first { $0.id == id } }

    public func usableFrame(forDisplayIndex displayIndex: Int) -> Frame {
        guard displayIndex >= 1, displayIndex <= topology.displays.count else {
            return usableFrame(forDisplayFrame: Frame(x: 0, y: 0, w: 1440, h: 900))
        }
        return usableFrame(for: topology.displays[displayIndex - 1])
    }

    public func usableFrame(for display: SystemDisplay) -> Frame {
        // Displays without a menu bar or obi bar at the top start at the physical screen edge,
        // just like the bottom edge: match bottomPadding so the outer gap and focus border stay
        // consistent around all four sides, while keeping topPadding tight under a bar.
        let bareTopEdge = display.usableFrame.minY <= display.frame.minY && wmConfig.externalBarTop <= 0
        return usableFrame(forDisplayFrame: display.usableFrame, bareTopEdge: bareTopEdge)
    }

    public func usableFrame(forDisplayFrame base: Frame, bareTopEdge: Bool = false) -> Frame {
        let topPad = bareTopEdge ? max(wmConfig.topPadding, wmConfig.bottomPadding) : wmConfig.topPadding
        let f = base.inset(
            top: topPad + wmConfig.externalBarTop,
            bottom: wmConfig.bottomPadding + wmConfig.externalBarBottom,
            left: wmConfig.leftPadding,
            right: wmConfig.rightPadding
        )
        // NSScreen.visibleFrame can be fractional (notch menu bar is 37.5 pt). The system snaps a
        // window's origin to whole points but keeps its size, so a fractional container pushes the
        // bottom edge past the usable area. Snap the edges inward to whole points; sizes follow.
        let minX = f.x.rounded(.up), minY = f.y.rounded(.up)
        let maxX = max(minX, (f.x + f.w).rounded(.down)), maxY = max(minY, (f.y + f.h).rounded(.down))
        return Frame(x: minX, y: minY, w: maxX - minX, h: maxY - minY)
    }

    private func container(forSpace sid: Int) -> Frame {
        usableFrame(forDisplayIndex: topology.displayIndex(forSpace: sid) ?? 1)
    }

    private func viewFor(spaceID: Int) -> SpaceView {
        if let v = views[spaceID] { return v }
        let label = spaceLabels[spaceID] ?? ""
        let v = SpaceView(layout: wmConfig.spaces.layouts[label] ?? wmConfig.defaultLayout)
        views[spaceID] = v
        return v
    }

    // MARK: - Selectors

    /// yabai selectors: a number is a Mission Control index, other words are keywords or labels.
    /// `label:<name>` always means a label, so numeric labels ("1".."9") can be addressed.
    public func parseSpaceSelector(_ raw: String) -> SpaceSelector {
        if raw.hasPrefix("label:") { return .label(String(raw.dropFirst("label:".count))) }
        switch raw {
        case "recent": return .recent
        case "prev": return .prev
        case "next": return .next
        case "first": return .first
        case "last": return .last
        case "mouse": return .mouse
        default:
            if let idx = Int(raw) { return .index(idx) }
            return .label(raw)
        }
    }

    public func resolveSpace(_ selector: SpaceSelector) -> Space? {
        switch selector {
        case .focused:
            return focusedSpaceID.flatMap { space(id: $0) }
        case .recent:
            return recentSpaceID.flatMap { space(id: $0) }
        case .first:
            return spaces.first
        case .last:
            return spaces.last
        case .prev, .next:
            guard let cur = resolveSpace(.focused) else { return nil }
            let sameDisp = spaces.filter { $0.display == cur.display }
            guard let pos = sameDisp.firstIndex(where: { $0.id == cur.id }) else { return nil }
            let target = selector == .prev ? pos - 1 : pos + 1
            return sameDisp.indices.contains(target) ? sameDisp[target] : nil
        case .mouse:
            guard let uuid = backend.cursorDisplayUUID(),
                  let sp = topology.visibleSpace(onDisplay: uuid) else { return resolveSpace(.focused) }
            return space(id: sp.id)
        case .index(let idx):
            return space(index: idx)
        case .label(let lbl):
            return space(label: lbl)
        }
    }

    public func resolveDisplay(_ selector: DisplaySelector) -> Display? {
        switch selector {
        case .focused:
            return focusedDisplayID.flatMap { display(id: $0) }
        case .recent:
            return recentDisplayID.flatMap { display(id: $0) }
        case .index(let idx):
            return display(index: idx)
        case .mouse:
            guard let uuid = backend.cursorDisplayUUID() else { return resolveDisplay(.focused) }
            return displays.first { $0.uuid == uuid }
        case .direction(let dir):
            guard let cur = resolveDisplay(.focused) else { return nil }
            return displayNeighbor(of: cur, direction: dir)
        }
    }

    public func resolveWindow(_ selector: WindowSelector) -> Window? {
        switch selector {
        case .focused:
            return focusedWindowID.flatMap { window(id: $0) }
        case .id(let wid):
            return window(id: wid)
        case .uncle:
            guard let fid = focusedWindowID, let w = tracked[fid], let sid = w.spaceID,
                  let uncle = views[sid]?.uncleWindowID(for: fid) else { return nil }
            return window(id: uncle)
        }
    }

    private func displayNeighbor(of src: Display, direction: Direction) -> Display? {
        var best: Display?
        var bestDist = Double.greatestFiniteMagnitude
        for candidate in displays where candidate.id != src.id {
            let dx = candidate.frame.midX - src.frame.midX
            let dy = candidate.frame.midY - src.frame.midY
            let valid: Bool
            let dist: Double
            switch direction {
            case .west:
                valid = candidate.frame.maxX <= src.frame.minX + 1.0 || dx < -10
                dist = abs(dx) + abs(dy) * 0.25
            case .east:
                valid = candidate.frame.minX >= src.frame.maxX - 1.0 || dx > 10
                dist = abs(dx) + abs(dy) * 0.25
            case .north:
                valid = candidate.frame.maxY <= src.frame.minY + 1.0 || dy < -10
                dist = abs(dy) + abs(dx) * 0.25
            case .south:
                valid = candidate.frame.minY >= src.frame.maxY - 1.0 || dy > 10
                dist = abs(dy) + abs(dx) * 0.25
            }
            if valid && dist < bestDist {
                bestDist = dist
                best = candidate
            }
        }
        return best
    }

    /// Owner's decision: unlike `displayNeighbor`, a display counts only when it lies entirely
    /// beyond the source's edge. With one display above the other, the loose test also calls the
    /// upper one "west" of the lower when its centre is further left; west/east must cross only
    /// to a display that really is on that side.
    private func strictDisplayNeighbor(of src: Display, direction: Direction) -> Display? {
        var best: Display?
        var bestDist = Double.greatestFiniteMagnitude
        for candidate in displays where candidate.id != src.id {
            let dx = candidate.frame.midX - src.frame.midX
            let dy = candidate.frame.midY - src.frame.midY
            let valid: Bool
            let dist: Double
            switch direction {
            case .west:
                valid = candidate.frame.maxX <= src.frame.minX + 1.0
                dist = abs(dx) + abs(dy) * 0.25
            case .east:
                valid = candidate.frame.minX >= src.frame.maxX - 1.0
                dist = abs(dx) + abs(dy) * 0.25
            case .north:
                valid = candidate.frame.maxY <= src.frame.minY + 1.0
                dist = abs(dy) + abs(dx) * 0.25
            case .south:
                valid = candidate.frame.minY >= src.frame.maxY - 1.0
                dist = abs(dy) + abs(dx) * 0.25
            }
            if valid && dist < bestDist {
                bestDist = dist
                best = candidate
            }
        }
        return best
    }

    // MARK: - Space actions

    @discardableResult
    public func focusSpace(_ selector: SpaceSelector) -> Bool {
        refreshTopology()
        guard let target = resolveSpaceForFocus(selector) else { return false }
        let ok = requestSpaceFocus(target.id, focusAfter: nil)
        commit()
        return ok
    }

    @discardableResult
    public func labelSpace(_ selector: SpaceSelector, label: String) -> Bool {
        guard let sp = resolveSpace(selector) else { return false }
        setSpaceLabelDirect(spaceID: sp.id, label: label)
        persistState()
        commit()
        return true
    }

    internal func setSpaceLabelDirect(spaceID: Int, label: String) {
        if label.isEmpty {
            spaceLabels.removeValue(forKey: spaceID)
        } else {
            for (other, l) in spaceLabels where l == label && other != spaceID { spaceLabels.removeValue(forKey: other) }
            spaceLabels[spaceID] = label
        }
        invalidate()
    }

    @discardableResult
    public func setSpaceLayout(_ selector: SpaceSelector, layout: LayoutType) -> Bool {
        guard let sp = resolveSpace(selector) else { return false }
        setSpaceLayoutDirect(spaceID: sp.id, layout: layout)
        persistState()
        commit()
        return true
    }

    /// Moves per-space state (layout tree with its split ratios, last focused window) from one
    /// space to another, all at once so swaps work. Used when a label moves to another space
    /// during a rebalance; the rebalancer moves the windows themselves.
    internal func carrySpaceState(_ moves: [(from: Int, to: Int)]) {
        let taken = moves.map { (to: $0.to, view: views[$0.from], last: lastFocusedBySpace[$0.from]) }
        for m in moves {
            views[m.from] = nil
            lastFocusedBySpace[m.from] = nil
            dirtySpaces.formUnion([m.from, m.to])
        }
        for t in taken {
            views[t.to] = t.view
            lastFocusedBySpace[t.to] = t.last
        }
        logInfo("rebalance: carried space state \(moves.map { "\(spaceTag($0.from))->\(spaceTag($0.to))" }.joined(separator: " "))")
        invalidate()
    }

    internal func setSpaceLayoutDirect(spaceID: Int, layout: LayoutType) {
        viewFor(spaceID: spaceID).setLayout(layout, container: container(forSpace: spaceID), gap: wmConfig.windowGap)
        dirtySpaces.insert(spaceID)
        invalidate()
    }

    @discardableResult
    public func rotateSpace(_ selector: SpaceSelector, degrees: Int) -> Bool {
        guard let sp = resolveSpace(selector), let view = views[sp.id], view.layout == .bsp else {
            return false // non-zero exit triggers the `space --layout bsp` fallback in windows.lua
        }
        guard view.rotate(degrees: degrees) else { return false }
        dirtySpaces.insert(sp.id)
        commit()
        return true
    }

    @discardableResult
    public func rotateSpaceOrSetBSP(_ selector: SpaceSelector, degrees: Int) -> Bool {
        guard let sp = resolveSpace(selector) else { return false }
        if views[sp.id]?.layout == .bsp {
            return rotateSpace(.index(sp.index), degrees: degrees)
        }
        return setSpaceLayout(.index(sp.index), layout: .bsp)
    }

    /// During a swipe, relative selectors count from where the user is heading, not from the
    /// space being left: two quick `--focus next` presses move two spaces, and `recent` goes
    /// back to where the swipe started.
    private func resolveSpaceForFocus(_ selector: SpaceSelector) -> Space? {
        guard case let (current, _, queued)? = switchState.inFlight else { return resolveSpace(selector) }
        let heading = queued?.space ?? current.space
        switch selector {
        case .focused:
            return space(id: heading)
        case .recent:
            return (switchOrigin ?? topology.activeSpaceID).flatMap { space(id: $0) }
        case .prev, .next:
            guard let cur = space(id: heading) else { return nil }
            let sameDisp = spaces.filter { $0.display == cur.display }
            guard let pos = sameDisp.firstIndex(where: { $0.id == heading }) else { return nil }
            let target = selector == .prev ? pos - 1 : pos + 1
            return sameDisp.indices.contains(target) ? sameDisp[target] : nil
        default:
            return resolveSpace(selector)
        }
    }

    // MARK: - Display actions

    @discardableResult
    public func focusDisplay(_ selector: DisplaySelector) -> Bool {
        refreshTopology()
        guard let target = resolveDisplay(selector), !target.hasFocus,
              let sp = topology.visibleSpace(onDisplay: target.uuid) else { return false }
        let ok = requestSpaceFocus(sp.id, focusAfter: nil)
        commit()
        return ok
    }

    // MARK: - Window actions

    @discardableResult
    public func focusWindow(_ target: WindowFocusTarget) -> Bool {
        guard let destID = resolveFocusTarget(target), let dest = tracked[destID],
              let destSpace = dest.spaceID else {
            commit() // next/prev may have tracked windows it found on the space
            return false
        }
        let ok: Bool
        if topology.isVisible(spaceID: destSpace) {
            ok = focusWindowNow(destID)
        } else {
            ok = requestSpaceFocus(destSpace, focusAfter: destID)
        }
        refreshTopology()
        commit()
        return ok
    }

    @discardableResult
    public func focusWindowOrDisplay(_ direction: Direction) -> Bool {
        if let target = resolveFocusTarget(.direction(direction)) {
            return focusWindow(.id(target))
        }
        refreshTopology()
        guard let src = resolveDisplay(.focused),
              let target = strictDisplayNeighbor(of: src, direction: direction) else { return false }
        return focusDisplay(.index(target.index))
    }

    private func resolveFocusTarget(_ target: WindowFocusTarget) -> Int? {
        switch target {
        case .id(let wid):
            if tracked[wid]?.spaceID == nil { recheckPresence(id: wid, source: "focus_id") }
            return tracked[wid].flatMap { $0.spaceID != nil ? wid : nil }
        case .recent:
            return recentWindowID.flatMap { id in tracked[id].flatMap { activeSpaceID(of: $0) != nil ? id : nil } }
        case .stackNext, .stackPrev, .stackFirst, .stackLast:
            guard let fid = focusedWindowID, let w = tracked[fid], let sid = w.spaceID,
                  let view = views[sid] else { return nil }
            switch target {
            case .stackNext: return view.stackNext(from: fid)
            case .stackPrev: return view.stackPrev(from: fid)
            case .stackFirst: return view.stackFirst
            default: return view.stackLast
            }
        case .next, .prev:
            guard let sid = focusedSpaceID else { return nil }
            // Single WindowServer space query catches ordered-out windows that returned to this
            // space without delivering SLS 815 / AX (skips minimized windows, which SLS 0x7 lists),
            // and windows of apps we do not observe (accessory apps) that appeared on it.
            let onSpace = backend.windowIDs(onSpace: sid)
            discoverUntracked(onSpace)
            for id in onSpace where tracked[id]?.presence.isOrderedOut == true {
                recheckPresence(id: id, source: "focus_cycle")
            }
            let exclude = wmConfig.focusCycleExclude
            let ids = tracked.values.filter {
                isFocusable($0, onSpace: sid) && !exclude.contains($0.app.lowercased())
            }.map(\.id).sorted()
            guard !ids.isEmpty else { return nil }
            let step = target == .next ? 1 : -1
            guard let pos = focusedWindowID.flatMap({ ids.firstIndex(of: $0) }) else {
                return step > 0 ? ids.first : ids.last
            }
            return ids[(pos + step + ids.count) % ids.count]
        case .direction(let dir):
            guard let fid = focusedWindowID, let w = tracked[fid], let sid = w.spaceID else { return nil }
            if let view = views[sid], view.layout == .bsp, view.contains(windowID: fid) {
                return view.neighbor(of: fid, direction: dir, container: container(forSpace: sid), gap: wmConfig.windowGap)
            }
            return geometricNeighbor(of: w, direction: dir)
        }
    }

    @discardableResult
    public func warpWindow(_ selector: WindowSelector, direction: Direction) -> Bool {
        guard let (w, sid, view) = tiledBSP(selector) else { return false }
        let box = container(forSpace: sid)
        guard let neighbor = view.neighbor(of: w.id, direction: direction, container: box, gap: wmConfig.windowGap),
              view.warp(windowID: w.id, onto: neighbor, placement: wmConfig.windowPlacement, container: box, gap: wmConfig.windowGap)
        else { return false }
        dirtySpaces.insert(sid)
        commit()
        return true
    }

    @discardableResult
    public func swapWindow(_ selector: WindowSelector, direction: Direction) -> Bool {
        // Fails for floating windows so that hyper-hjkl falls back to `--move rel:`.
        guard let (w, sid, view) = tiledBSP(selector) else { return false }
        let box = container(forSpace: sid)
        guard let neighbor = view.neighbor(of: w.id, direction: direction, container: box, gap: wmConfig.windowGap),
              view.swap(windowID: w.id, with: neighbor) else { return false }
        dirtySpaces.insert(sid)
        commit()
        return true
    }

    private func tiledBSP(_ selector: WindowSelector) -> (TrackedWindow, Int, SpaceView)? {
        guard let id = resolveWindow(selector)?.id, let w = tracked[id], let sid = w.spaceID,
              let view = views[sid], view.layout == .bsp, view.contains(windowID: id) else { return nil }
        return (w, sid, view)
    }

    @discardableResult
    public func moveWindow(_ selector: WindowSelector, spec: WindowMoveSpec) -> Bool {
        guard let id = resolveWindow(selector)?.id, let w = tracked[id] else { return false }
        let f: Frame
        switch spec {
        case .abs(let x, let y): f = Frame(x: x, y: y, w: w.frame.w, h: w.frame.h)
        case .rel(let dx, let dy): f = Frame(x: w.frame.x + dx, y: w.frame.y + dy, w: w.frame.w, h: w.frame.h)
        }
        guard setFrame(id, f) else { return false }
        commit()
        return true
    }

    private enum DirectionalMoveState {
        case tiledBSP
        case tiledStack
        case nativeFullscreen
        case floating
    }

    private func directionalMoveState(of w: TrackedWindow) -> DirectionalMoveState {
        if let sid = w.spaceID, let view = views[sid], view.contains(windowID: w.id) {
            return view.layout == .bsp ? .tiledBSP : .tiledStack
        }
        if w.isNativeFullscreen || w.spaceID.flatMap({ topology.space(id: $0) })?.isNativeFullscreen == true {
            return .nativeFullscreen
        }
        return .floating
    }

    @discardableResult
    public func moveWindow(_ selector: WindowSelector, direction: Direction, step: Double) -> Bool {
        guard let id = resolveWindow(selector)?.id, let w = tracked[id] else { return false }
        switch directionalMoveState(of: w) {
        case .tiledBSP:
            return swapWindow(.id(id), direction: direction)
        case .tiledStack, .nativeFullscreen:
            return false
        case .floating:
            switch direction {
            case .west: return moveWindow(.id(id), spec: .rel(dx: -step, dy: 0))
            case .east: return moveWindow(.id(id), spec: .rel(dx: step, dy: 0))
            case .north: return moveWindow(.id(id), spec: .rel(dx: 0, dy: -step))
            case .south: return moveWindow(.id(id), spec: .rel(dx: 0, dy: step))
            }
        }
    }

    @discardableResult
    public func resizeWindow(_ selector: WindowSelector, spec: WindowResizeSpec) -> Bool {
        guard let id = resolveWindow(selector)?.id, let w = tracked[id] else { return false }
        switch spec {
        case .abs(let width, let height):
            guard setFrame(id, Frame(x: w.frame.x, y: w.frame.y, w: max(1, width), h: max(1, height))) else { return false }
        case .edge(let edge, let dx, let dy):
            if let sid = w.spaceID, let view = views[sid], view.contains(windowID: id) {
                guard view.layout == .bsp,
                      view.resize(windowID: id, edge: edge, dx: dx, dy: dy, container: container(forSpace: sid), gap: wmConfig.windowGap)
                else { return false }
                dirtySpaces.insert(sid)
            } else {
                var f = w.frame
                switch edge {
                case .west: f.x += dx; f.w = max(50, f.w - dx)
                case .east: f.w = max(50, f.w + dx)
                case .north: f.y += dy; f.h = max(50, f.h - dy)
                case .south: f.h = max(50, f.h + dy)
                }
                guard setFrame(id, f) else { return false }
            }
        case .grow(let step):
            if let sid = w.spaceID, let view = views[sid], view.contains(windowID: id) {
                let edge: Direction
                switch view.splitInfo(for: id) {
                case (.vertical, .firstChild): edge = .east
                case (.vertical, .secondChild): edge = .west
                case (.horizontal, .firstChild): edge = .south
                case (.horizontal, .secondChild): edge = .north
                default: return false // stack, or the only window in the tree
                }
                let delta = (edge == .east || edge == .south) ? step : -step
                let vertical = edge == .east || edge == .west
                guard view.resize(windowID: id, edge: edge, dx: vertical ? delta : 0, dy: vertical ? 0 : delta,
                                  container: container(forSpace: sid), gap: wmConfig.windowGap)
                else { return false }
                dirtySpaces.insert(sid)
            } else {
                // Shrinking stops at 200x120 so the window does not vanish.
                let width = step < 0 ? max(min(w.frame.w, 200), w.frame.w + 2 * step) : w.frame.w + 2 * step
                let height = step < 0 ? max(min(w.frame.h, 120), w.frame.h + 2 * step) : w.frame.h + 2 * step
                guard setFrame(id, Frame(x: w.frame.x, y: w.frame.y, w: width, h: height)) else { return false }
            }
        }
        commit()
        return true
    }

    @discardableResult
    public func moveWindowToSpace(_ selector: WindowSelector, target: SpaceSelector, followFocus: Bool = false) -> Bool {
        refreshTopology()
        guard let id = resolveWindow(selector)?.id, let w = tracked[id], let dest = resolveSpace(target) else { return false }
        let wasFocused = focusedWindowID == id
        let source = w.spaceID
        guard moveWindowDirect(windowID: id, toSpaceID: dest.id) else { return false }
        if followFocus {
            if topology.isVisible(spaceID: dest.id) {
                _ = focusWindowNow(id)
            } else {
                _ = requestSpaceFocus(dest.id, focusAfter: id)
            }
        } else if wasFocused, let source, source != dest.id {
            // Keep keyboard focus on the space the user is looking at.
            focusTopWindow(onSpace: source)
        }
        commit()
        return true
    }

    @discardableResult
    public func moveWindowToDisplay(_ selector: WindowSelector, target: DisplaySelector, followFocus: Bool = false) -> Bool {
        refreshTopology()
        guard let win = resolveWindow(selector),
              let dest = resolveDisplay(target),
              let sp = topology.visibleSpace(onDisplay: dest.uuid),
              let idx = topology.spaceIndex(id: sp.id) else { return false }
        return moveWindowToSpace(.id(win.id), target: .index(idx), followFocus: followFocus)
    }

    /// Moves a window to another space in the system and in the model. No commit.
    /// Off-space windows (minimized or ordered out) have no WindowServer space assignment to move.
    @discardableResult
    internal func moveWindowDirect(windowID: Int, toSpaceID: Int) -> Bool {
        guard let w = tracked[windowID], let dest = topology.space(id: toSpaceID) else { return false }
        guard let currentSpace = w.spaceID else {
            logInfo("move: skipped wid=\(windowID) app=\"\(w.app)\" -> \(spaceTag(toSpaceID)) [off-space: \(describe(w.presence))]")
            return false
        }
        if currentSpace == toSpaceID { return true }
        guard backend.moveWindow(id: windowID, toSpaceID: toSpaceID) else { return false }
        let sourceDisplay = topology.space(id: currentSpace)?.displayUUID
        logInfo("move wid=\(windowID) app=\"\(w.app)\" \(spaceTag(currentSpace)) -> \(spaceTag(toSpaceID))")
        setPresence(.onSpace(toSpaceID), for: windowID, source: "move", handoffFocus: false)
        pendingMoves[windowID] = toSpaceID
        scheduleTimer?(0.3)
        // A floating window keeps its coordinates when moved by WindowServer; bring it onto
        // the destination display. Tiled windows get their frame from the next flush.
        if sourceDisplay != dest.displayUUID, let updated = tracked[windowID], !isTileable(updated),
           let srcUUID = sourceDisplay,
           let src = topology.display(uuid: srcUUID), let dst = topology.display(uuid: dest.displayUUID) {
            let rx = (updated.frame.x - src.usableFrame.x) / max(1, src.usableFrame.w)
            let ry = (updated.frame.y - src.usableFrame.y) / max(1, src.usableFrame.h)
            let width = min(updated.frame.w, dst.usableFrame.w)
            let height = min(updated.frame.h, dst.usableFrame.h)
            let x = min(max(dst.usableFrame.x + rx * dst.usableFrame.w, dst.usableFrame.x), dst.usableFrame.maxX - width)
            let y = min(max(dst.usableFrame.y + ry * dst.usableFrame.h, dst.usableFrame.y), dst.usableFrame.maxY - height)
            _ = setFrame(windowID, Frame(x: x, y: y, w: width, h: height))
        }
        return true
    }

    @discardableResult
    public func toggleWindow(_ selector: WindowSelector, kind: WindowToggleKind) -> Bool {
        guard let id = resolveWindow(selector)?.id, let w = tracked[id] else { return false }
        switch kind {
        case .float:
            tracked[id]?.manage = w.wantsTiling ? .float : .tile
            if let sid = w.spaceID { dirtySpaces.insert(sid) }
            invalidate()
            persistState()
        case .floatCenter:
            let floatLayout = w.spaceID.map { viewFor(spaceID: $0).layout == .float } ?? false
            switch (floatLayout, w.wantsTiling) {
            case (true, _):
                guard let sid = w.spaceID,
                      setFrame(id, Self.floatCenterFrame(in: container(forSpace: sid))) else { return false }
            case (false, false):
                return toggleWindow(.id(id), kind: .float)
            case (false, true):
                guard let sid = w.spaceID,
                      setFrame(id, Self.floatCenterFrame(in: container(forSpace: sid))) else { return false }
                tracked[id]?.manage = .float
                dirtySpaces.insert(sid)
                invalidate()
                persistState()
            }
        case .split:
            guard let sid = w.spaceID, let view = views[sid], view.layout == .bsp,
                  view.contains(windowID: id), view.toggleSplit(for: id) else { return false }
            dirtySpaces.insert(sid)
        case .zoomFullscreen:
            guard let sid = w.spaceID, let view = views[sid], view.layout == .bsp,
                  view.contains(windowID: id) else { return false }
            view.zoomedWindowID = (view.zoomedWindowID == id) ? nil : id
            dirtySpaces.insert(sid)
        case .nativeFullscreen:
            guard backend.setWindowNativeFullscreen(id: id, enabled: !w.isNativeFullscreen) else { return false }
            tracked[id]?.isNativeFullscreen = !w.isNativeFullscreen
            invalidate()
        }
        commit()
        return true
    }

    /// Owner's numbers, carried over from the Hammerspoon float-and-centre binding.
    internal static func floatCenterFrame(in area: Frame) -> Frame {
        var width = max(1000, 0.40 * area.w)
        var height = width * 0.75
        if width > 0.85 * area.w {
            width = 0.85 * area.w
            height = width * 0.75
        }
        if height > 0.85 * area.h {
            height = 0.85 * area.h
            width = height * 4 / 3
        }
        return Frame(x: area.x + (area.w - width) / 2, y: area.y + (area.h - height) / 2, w: width, h: height)
    }

    /// Presses the close button. The window leaves the model on its destroy event, not here:
    /// the app may keep it open (unsaved changes sheet).
    @discardableResult
    public func closeWindow(_ selector: WindowSelector) -> Bool {
        guard let win = resolveWindow(selector) else { return false }
        return backend.closeWindow(id: win.id)
    }

    // MARK: - Rules

    /// `rule --apply` without arguments, and rules on start: every rule except one-shot ones.
    @discardableResult
    public func applyAllRulesToExistingWindows() -> Int {
        var count = 0
        for w in tracked.values.sorted(by: { $0.id < $1.id }) where !w.isPanel && !w.presence.isOrderedOut {
            let effect = ruleEngine.evaluate(window: publicWindow(w), includeOneShot: false)
            guard !effect.isEmpty else { continue }
            applyRuleEffect(effect, to: w.id, allowFollow: false)
            count += 1
        }
        logInfo("rules: applied to \(count) existing windows")
        commit()
        return count
    }

    @discardableResult
    public func applyAdHocRule(_ rule: WindowRule) -> Int {
        var count = 0
        for w in tracked.values.sorted(by: { $0.id < $1.id }) where !w.isPanel && !w.presence.isOrderedOut {
            guard ruleEngine.matches(rule: rule, window: publicWindow(w)) else { continue }
            let effect = RuleEffect(manage: rule.manage, space: rule.space, followSpace: rule.followSpace, display: rule.display)
            applyRuleEffect(effect, to: w.id, allowFollow: false)
            count += 1
        }
        commit()
        return count
    }

    private func applyRuleEffect(_ effect: RuleEffect, to id: Int, allowFollow: Bool) {
        if let manage = effect.manage {
            tracked[id]?.manage = manage ? .tile : .float
            if let sid = tracked[id]?.spaceID { dirtySpaces.insert(sid) }
            invalidate()
        }
        var target: Int?
        if let raw = effect.space {
            // Rules name spaces by label (config lists are labels too); only fall back to the
            // general selector when no space carries that label.
            target = space(label: raw)?.id ?? resolveSpace(parseSpaceSelector(raw))?.id
        } else if let d = effect.display, d >= 1, d <= topology.displays.count {
            target = topology.visibleSpace(onDisplay: topology.displays[d - 1].uuid)?.id
        }
        guard let t = target else { return }
        guard moveWindowDirect(windowID: id, toSpaceID: t) else { return }
        if allowFollow && effect.followSpace {
            if topology.isVisible(spaceID: t) {
                _ = focusWindowNow(id)
            } else {
                _ = requestSpaceFocus(t, focusAfter: id)
            }
        }
    }

    private func describe(_ e: RuleEffect) -> String {
        var parts: [String] = []
        if let m = e.manage { parts.append("manage=\(m ? "on" : "off")") }
        if let s = e.space { parts.append("space=\(e.followSpace ? "^" : "")\(s)") }
        if let d = e.display { parts.append("display=\(d)") }
        return parts.joined(separator: " ")
    }

    // MARK: - Model maintenance

    /// Re-reads displays, spaces and the active space: one cheap WindowServer query.
    internal func refreshTopology() {
        let fresh = Topology(displays: backend.listDisplays(), spaces: backend.listSpaces(), activeSpaceID: backend.activeSpaceID())
        guard fresh != topology else { return }
        if topology.activeSpaceID != fresh.activeSpaceID {
            logInfo("space: active \(topology.activeSpaceID.map(spaceTag) ?? "nil") -> \(fresh.activeSpaceID.map { fresh.spaceIndex(id: $0).map { "#\($0)" } ?? "id=\($0)" } ?? "nil")\(fresh.activeSpaceID.flatMap { spaceLabels[$0] }.map { " (\($0))" } ?? "")")
        }
        if let prev = topology.activeSpaceID, prev != fresh.activeSpaceID {
            if case let .switching(request, _, _) = switchState {
                // Mid-swipe spaces do not count; landing makes the origin the recent space.
                if fresh.activeSpaceID == request.space, let origin = switchOrigin { recentSpaceID = origin }
            } else {
                recentSpaceID = prev
            }
        }
        if let prevD = topology.activeDisplayUUID, prevD != fresh.activeDisplayUUID { recentDisplayUUID = prevD }
        if fresh.displays != topology.displays { markAllDirty() }
        let spaceSetChanged = Set(fresh.spaces.map(\.id)) != Set(topology.spaces.map(\.id))
        let hadTopology = !topology.spaces.isEmpty
        topology = fresh
        if spaceSetChanged {
            // A destroyed space hands its windows to another space; off-space windows only lose
            // their stale lastSpaceID hint.
            for w in Array(tracked.values) {
                switch w.presence {
                case .onSpace(let sid) where topology.space(id: sid) == nil:
                    if let newSID = backend.windowSpaceID(id: w.id), topology.space(id: newSID) != nil {
                        setPresence(.onSpace(newSID), for: w.id, source: "space_gone", handoffFocus: false)
                    } else if backend.windowBounds(id: w.id) != nil {
                        // Window is still alive in WindowServer, just off-space (minimized or
                        // ordered out): keep it tracked instead of dropping its subscriptions.
                        let next = resolvePresence(
                            backend.windowPresence(id: w.id),
                            old: nil,
                            id: w.id,
                            app: w.app,
                            source: "space_gone"
                        ) ?? .orderedOut(lastSpaceID: nil)
                        setPresence(next, for: w.id, source: "space_gone", handoffFocus: false)
                    } else {
                        untrack(w.id, reason: "space_gone")
                    }
                case .minimized(let last) where last != nil && topology.space(id: last!) == nil:
                    setPresence(.minimized(lastSpaceID: nil), for: w.id, source: "space_gone", handoffFocus: false)
                case .orderedOut(let last) where last != nil && topology.space(id: last!) == nil:
                    setPresence(.orderedOut(lastSpaceID: nil), for: w.id, source: "space_gone", handoffFocus: false)
                default:
                    break
                }
            }
            if let cur = focusedWindowID, tracked[cur]?.spaceID == nil {
                refreshFocusFromSystem()
                if focusedWindowID == cur {
                    clearFocused(reason: "space_gone")
                }
            }
            dirtySpaces = dirtySpaces.filter { topology.space(id: $0) != nil }
            if hadTopology { scheduleRebalanceIfNeeded() }
        }
        invalidate()
    }

    /// Tracks windows WindowServer lists that we never saw created.
    private func discoverUntracked(_ ids: [Int]) {
        let now = clock.nowSeconds()
        for id in ids where tracked[id] == nil && (ignoredWindowIDs[id] ?? -1) < now {
            if let sw = backend.windowInfo(id: id) {
                if let sid = sw.presence.spaceID, topology.space(id: sid) == nil {
                    ignoredWindowIDs[id] = now + 10
                } else {
                    track(sw, origin: .discovered)
                }
            } else {
                ignoredWindowIDs[id] = now + 10 // not an app window (or not yet); ask again later
            }
        }
    }

    /// Checks the visible spaces against WindowServer: picks up windows we never saw created
    /// and windows that changed space behind our back (Mission Control drag and drop).
    private func validateVisibleSpaces() {
        for sp in topology.spaces where sp.isCurrent {
            let ids = backend.windowIDs(onSpace: sp.id)
            let present = Set(ids)
            discoverUntracked(ids)
            // Windows we could not describe through AX (hidden space, app not answering).
            for w in Array(tracked.values) where w.spaceID == sp.id && (!w.isAXDescribed || !w.canMove) {
                if let sw = backend.windowInfo(id: w.id) { updateTracked(sw, source: "validate") }
            }
            // Windows we think are on `sp.id`, but WindowServer did not list on `sp.id`:
            // they either moved to another space or were silently hidden/minimized.
            for w in Array(tracked.values) where w.spaceID == sp.id && !hiddenPIDs.contains(w.pid) && !present.contains(w.id) {
                recheckPresence(id: w.id, source: "validate")
            }
            for id in ids where tracked[id] != nil {
                guard let w = tracked[id] else { continue }
                if w.presence.isOrderedOut {
                    recheckPresence(id: id, source: "validate")
                } else if let cur = w.spaceID, cur != sp.id {
                    setPresence(.onSpace(sp.id), for: id, source: "validate", handoffFocus: false)
                }
            }
        }
    }

    private func track(_ sw: SystemWindow, origin: WindowOrigin) {
        if tracked[sw.id] != nil {
            updateTracked(sw, source: "track_\(origin)")
            return
        }
        guard let initialPresence = resolvePresence(
            sw.presence,
            hint: sw.spaceHint,
            old: nil,
            id: sw.id,
            app: sw.app,
            source: "track_\(origin)"
        ) else {
            if loggedSkips.insert(sw.id).inserted {
                logInfo("tree-skip wid=\(sw.id) app=\"\(sw.app)\" reason=unknown_space(presence=\(describe(sw.presence)))")
            }
            return
        }
        let manage: ManageOverride = persistedFloating.remove(sw.id) != nil ? .float : .auto
        var w = TrackedWindow(sw, presence: initialPresence, manage: manage, now: clock.nowSeconds())
        w.createdLive = origin == .created || origin == .launched
        tracked[sw.id] = w
        trackedDirty = true
        newlyTrackedIDs.insert(sw.id)
        if sw.isHidden { hiddenPIDs.insert(sw.pid) }
        if let sid = w.spaceID { dirtySpaces.insert(sid) }
        invalidate()
        if !w.isStandard && loggedSkips.insert(sw.id).inserted {
            logInfo("tree-skip wid=\(sw.id) app=\"\(sw.app)\" title=\"\(sw.title.prefix(40))\" role=\(sw.role) subrole=\(sw.subrole) layer=\(sw.layer) accessory=\(sw.fromAccessoryApp) root=\(sw.isRoot) sticky=\(sw.isSticky) move=\(sw.canMove) resize=\(sw.canResize) frame=\(fmt(sw.frame))")
        }
        if origin != .bootstrap {
            if w.spaceID != nil {
                applyRulesToNewWindow(sw.id, origin: origin)
            } else {
                // Defer rules and windowOriginDisplay until the window gets its first space.
                pendingRules[sw.id] = origin
                logInfo("rule: wid=\(sw.id) app=\"\(w.app)\" deferred [off-space, origin=\(origin)]")
            }
        }
        recoverLostFocus(for: sw.id)
    }

    private func applyRulesToNewWindow(_ id: Int, origin: WindowOrigin) {
        guard let w = tracked[id], !w.isPanel else { return }
        // One-shot rules are startup rules ("Ghostty starts on sT"): they apply to the windows
        // an app has when it launches, not to the next window of an app that already runs.
        let isNew = origin == .created || origin == .launched
        let effect = ruleEngine.evaluate(window: publicWindow(w), includeOneShot: origin == .launched)
        if !effect.isEmpty { logInfo("rule: wid=\(id) app=\"\(w.app)\" origin=\(origin) -> \(describe(effect))") }
        applyRuleEffect(effect, to: id, allowFollow: isNew)
        guard isNew, effect.space == nil, effect.display == nil,
              let current = tracked[id], current.wantsTiling, let curSpace = current.spaceID else { return }
        let originSpace: Int?
        switch wmConfig.windowOriginDisplay {
        case .focused: originSpace = topology.activeSpaceID
        case .cursor: originSpace = backend.cursorDisplayUUID().flatMap { topology.visibleSpace(onDisplay: $0)?.id }
        case .default: originSpace = nil
        }
        if let o = originSpace, o != curSpace, topology.space(id: o)?.isNativeFullscreen == false {
            _ = moveWindowDirect(windowID: id, toSpaceID: o)
        }
    }

    @discardableResult
    private func updateTracked(_ sw: SystemWindow, source: String, handoffFocus: Bool = true) -> Bool {
        guard let old = tracked[sw.id] else { return false }
        var w = old
        w.updateAttributes(from: sw)
        let attrsChanged = w != old
        if attrsChanged {
            if w.isAXDescribed != old.isAXDescribed { trackedDirty = true }
            tracked[sw.id] = w
            invalidate()
        }
        let isHidden = sw.isHidden || hiddenPIDs.contains(sw.pid)
        guard let nextPresence = resolvePresence(
            sw.presence,
            hint: sw.spaceHint,
            old: old.presence,
            isHidden: isHidden,
            id: sw.id,
            app: w.app,
            source: source
        ) else {
            return attrsChanged
        }
        let presenceChanged = setPresence(nextPresence, for: sw.id, source: source, handoffFocus: handoffFocus)
        return attrsChanged || presenceChanged
    }

    /// Single resolution point from backend-reported presence (`SystemWindowPresence`) to the
    /// controller's `WindowPresence`. Handles unknown spaces, preserves `.minimized` on
    /// `.offSpaceUnknown`, keeps Cmd+H hidden windows on their space, and prefers observed
    /// `lastSpaceID` over a discovery-time display estimate.
    private func resolvePresence(
        _ reported: SystemWindowPresence,
        hint: Int? = nil,
        old: WindowPresence?,
        isHidden: Bool = false,
        id: Int,
        app: String,
        source: String
    ) -> WindowPresence? {
        let validOldLast = old?.lastOrCurrentSpaceID.flatMap { topology.space(id: $0) != nil ? $0 : nil }
        let validHint = hint.flatMap { topology.space(id: $0) != nil ? $0 : nil }
        let lastSpace = validOldLast ?? validHint
        switch reported {
        case .onSpace(let sid):
            guard topology.space(id: sid) != nil else {
                if let old {
                    logInfo("presence: wid=\(id) app=\"\(app)\" kept \(describe(old)) on unknown space(id=\(sid)) [\(source)]")
                }
                return old
            }
            return .onSpace(sid)
        case .minimized:
            return .minimized(lastSpaceID: lastSpace)
        case .orderedOut:
            // Cmd+H orders out an app's windows in WindowServer, but obi tracks app hiding via
            // `hiddenPIDs` so the windows stay in the snapshot with `isHidden: true`.
            if isHidden, let old, old.spaceID != nil {
                logInfo("presence: wid=\(id) app=\"\(app)\" kept \(describe(old)) on orderedOut [hidden, \(source)]")
                return old
            }
            return .orderedOut(lastSpaceID: lastSpace)
        case .offSpaceUnknown:
            if isHidden, let old, old.spaceID != nil {
                logInfo("presence: wid=\(id) app=\"\(app)\" kept \(describe(old)) on offSpaceUnknown [hidden, \(source)]")
                return old
            }
            if let old, old.isMinimized {
                logInfo("presence: wid=\(id) app=\"\(app)\" kept \(describe(old)) on offSpaceUnknown [\(source)]")
                return .minimized(lastSpaceID: lastSpace)
            }
            return .orderedOut(lastSpaceID: lastSpace)
        }
    }

    /// Single write point for a window's presence. Keeps dirty spaces, applied frames, deferred
    /// rules, focus handoff / lost-focus recovery and transition logs consistent across sources.
    @discardableResult
    private func setPresence(
        _ next: WindowPresence,
        for id: Int,
        source: String,
        handoffFocus: Bool = true
    ) -> Bool {
        guard var w = tracked[id] else { return false }
        let normalized: WindowPresence
        switch next {
        case .onSpace(let sid):
            normalized = .onSpace(sid)
        case .minimized(let last):
            let validLast = last.flatMap { topology.space(id: $0) != nil ? $0 : nil }
            normalized = .minimized(lastSpaceID: validLast)
        case .orderedOut(let last):
            let validLast = last.flatMap { topology.space(id: $0) != nil ? $0 : nil }
            normalized = .orderedOut(lastSpaceID: validLast)
        }
        guard normalized != w.presence else { return false }
        let old = w.presence
        if let oldSpace = old.spaceID { dirtySpaces.insert(oldSpace) }
        if let newSpace = normalized.spaceID { dirtySpaces.insert(newSpace) }
        w.presence = normalized
        tracked[id] = w
        applied[id] = nil
        invalidate()
        logInfo("presence: wid=\(id) app=\"\(w.app)\" \(describe(old)) -> \(describe(normalized)) [\(source)]")
        if old.spaceID == nil, normalized.spaceID != nil {
            if let origin = pendingRules.removeValue(forKey: id) {
                applyRulesToNewWindow(id, origin: origin)
            }
            recoverLostFocus(for: id)
        } else if handoffFocus, old.spaceID != nil, normalized.spaceID == nil, focusedWindowID == id {
            refreshFocusFromSystem()
            // If the system focused an untracked window, `refreshFocusFromSystem` only saved
            // `lostFocusWindowID`; never leave model focus on a window that just went off-space.
            if focusedWindowID == id {
                clearFocused(reason: "window left space")
            }
        }
        return true
    }

    private func untrack(_ id: Int, reason: String) {
        guard let w = tracked.removeValue(forKey: id) else { return }
        trackedDirty = true
        newlyTrackedIDs.remove(id)
        if let deferred = pendingRules.removeValue(forKey: id) {
            logInfo("rule: wid=\(id) app=\"\(w.app)\" dropped deferred [untrack, origin=\(deferred)]")
        }
        applied[id] = nil
        loggedSkips.remove(id)
        if let sid = w.spaceID { dirtySpaces.insert(sid) }
        for (sid, fid) in lastFocusedBySpace where fid == id { lastFocusedBySpace[sid] = nil }
        if focusedWindowID == id { focusedWindowID = nil }
        if recentWindowID == id { recentWindowID = nil }
        logInfo("untrack wid=\(id) app=\"\(w.app)\" reason=\(reason)")
        invalidate()
    }

    /// Asks the system which window has keyboard focus. None (an empty space, the desktop)
    /// clears our focus, so commands never act on a window the user is not looking at.
    private func refreshFocusFromSystem() {
        guard let fid = backend.focusedWindowID() else {
            clearFocused(reason: "system reports no focused window")
            return
        }
        if tracked[fid] != nil {
            if tracked[fid]?.spaceID == nil { recheckPresence(id: fid, source: "system_focus") }
            if tracked[fid]?.spaceID != nil {
                setFocused(fid, reason: "system")
            } else {
                clearFocused(reason: "system focus is off-space")
            }
        } else {
            if lostFocusWindowID != fid {
                if let prev = lostFocusWindowID {
                    logInfo("focus: remembered lostFocus wid=\(fid) (replaced \(prev))")
                } else {
                    logInfo("focus: remembered lostFocus wid=\(fid)")
                }
            }
            lostFocusWindowID = fid
        }
    }

    private func clearFocused(reason: String) {
        guard let prev = focusedWindowID else { return }
        logInfo("focus: \(w(prev)) -> nil [\(reason)]")
        recentWindowID = prev
        focusedWindowID = nil
        invalidate()
    }

    private func recoverLostFocus(for id: Int) {
        guard lostFocusWindowID == id, tracked[id]?.spaceID != nil else { return }
        if backend.focusedWindowID() == id {
            setFocused(id, reason: "lost_focus")
        } else {
            logInfo("focus: dropped stale lostFocus wid=\(id)")
            lostFocusWindowID = nil
        }
    }

    private func setFocused(_ id: Int, reason: String = "") {
        guard let t = tracked[id] else { return }
        guard let sid = t.spaceID else {
            logInfo("focus: ignored \(w(id)) [off-space\(reason.isEmpty ? "" : ", \(reason)")]")
            return
        }
        if let dropped = lostFocusWindowID, dropped != id {
            logInfo("focus: dropped lostFocus wid=\(dropped) (focused \(w(id)))")
        }
        lostFocusWindowID = nil
        lastFocusedBySpace[sid] = id
        guard focusedWindowID != id else { return }
        logInfo("focus: \(w(focusedWindowID)) -> \(w(id))\(reason.isEmpty ? "" : " [\(reason)]")")
        if let prev = focusedWindowID { recentWindowID = prev }
        focusedWindowID = id
        invalidate()
    }

    /// The space a window actively occupies (not minimized, not ordered out, and its app is not
    /// hidden via Cmd+H). Tiling trees use this across both visible and inactive spaces.
    private func activeSpaceID(of w: TrackedWindow) -> Int? {
        guard !hiddenPIDs.contains(w.pid) else { return nil }
        return w.spaceID
    }

    /// Visible to the user right now: actively on a visible space of some display.
    private func isVisible(_ w: TrackedWindow) -> Bool {
        guard let sid = activeSpaceID(of: w) else { return false }
        return topology.isVisible(spaceID: sid)
    }

    /// Eligible to participate in focus selection on `sid`: actively on `sid` and not a panel.
    private func isFocusable(_ w: TrackedWindow, onSpace sid: Int) -> Bool {
        activeSpaceID(of: w) == sid && !w.isPanel
    }

    private func isTileable(_ w: TrackedWindow) -> Bool {
        guard let sid = activeSpaceID(of: w),
              let sp = topology.space(id: sid), !sp.isNativeFullscreen else { return false }
        return w.wantsTiling
            && !w.isNativeFullscreen
            && viewFor(spaceID: sid).layout != .float
    }

    private func markAllDirty() {
        dirtySpaces.formUnion(topology.spaces.map(\.id))
        invalidate()
    }

    private func invalidate() { derivedCache = nil }

    // MARK: - Space switching (state machine)

    /// Starts (or queues) focusing a space. Returns false only when nothing will happen:
    /// unknown target, already focused, or the gesture could not be posted.
    private func requestSpaceFocus(_ targetID: Int, focusAfter: Int?) -> Bool {
        guard let target = topology.space(id: targetID), let display = topology.display(uuid: target.displayUUID) else {
            return false
        }
        let now = clock.nowSeconds()
        if case let (current, startedAt, _)? = switchState.inFlight {
            if now - startedAt < spaceSwitchTimeout {
                let request = SpaceRequest(space: targetID, focusAfter: focusAfter)
                if current.space == targetID {
                    switchState = switchState.with(SpaceRequest(space: targetID, focusAfter: focusAfter ?? current.focusAfter), queued: nil)
                } else {
                    switchState = switchState.with(current, queued: request)
                    logInfo("switch: queued \(spaceTag(targetID)) behind \(spaceTag(current.space))")
                }
                return true
            }
            logInfo("switch: \(spaceTag(current.space)) timed out")
            switchState = .idle
        }

        if target.isCurrent {
            if let f = focusAfter, tracked[f] != nil { return focusWindowNow(f) }
            if targetID == topology.activeSpaceID { return false } // yabai contract: already focused
            guard focusDisplayInternal(uuid: display.uuid) else { return false }
            switchState = .focusingDisplay(SpaceRequest(space: targetID, focusAfter: focusAfter), startedAt: now, queued: nil)
            logInfo("switch: \(topology.activeSpaceID.map(spaceTag) ?? "?") -> \(spaceTag(targetID)) by display focus")
            scheduleTimer?(displayFocusCheckDelay)
            return true
        }

        let onDisplay = topology.spaces(onDisplay: display.uuid)
        guard let from = onDisplay.firstIndex(where: { $0.isCurrent }),
              let to = onDisplay.firstIndex(where: { $0.id == targetID }) else { return false }
        // Dock routes the swipe to the display under the cursor.
        if backend.cursorDisplayUUID() != display.uuid {
            backend.warpMouse(x: display.frame.midX, y: display.frame.midY)
        }
        guard backend.focusSpace(spaceID: targetID, displayUUID: display.uuid, steps: abs(to - from), towardHigher: to > from) else {
            return false
        }
        switchOrigin = topology.activeSpaceID
        switchState = .switching(SpaceRequest(space: targetID, focusAfter: focusAfter), startedAt: now, queued: nil)
        logInfo("switch: \(topology.activeSpaceID.map(spaceTag) ?? "?") -> \(spaceTag(targetID)) steps=\(abs(to - from))")
        scheduleTimer?(spaceSwitchTimeout + 0.05)
        return true
    }

    private func advanceSpaceSwitch() {
        switch switchState {
        case .idle:
            return
        case let .switching(current, startedAt, queued):
            let arrived = topology.isVisible(spaceID: current.space)
            guard arrived || clock.nowSeconds() - startedAt >= spaceSwitchTimeout else { return }
            switchState = .idle
            switchOrigin = nil
            let next = queued.flatMap { $0.space != current.space || $0.focusAfter != nil ? $0 : nil }
            if arrived {
                if let f = current.focusAfter, tracked[f] != nil {
                    _ = focusWindowNow(f)
                } else if next == nil, topology.activeSpaceID != current.space {
                    // The swipe moved a display without focus: macOS keeps focus on the other one.
                    _ = requestSpaceFocus(current.space, focusAfter: nil)
                }
            } else {
                logInfo("switch: \(spaceTag(current.space)) timed out")
            }
            if let q = next { _ = requestSpaceFocus(q.space, focusAfter: q.focusAfter) }
        case let .focusingDisplay(current, startedAt, queued):
            refreshTopology()
            let arrived = topology.activeSpaceID == current.space
            guard arrived || clock.nowSeconds() - startedAt >= spaceSwitchTimeout else {
                scheduleTimer?(displayFocusCheckDelay)
                return
            }
            switchState = .idle
            if arrived {
                if let f = current.focusAfter, tracked[f] != nil { _ = focusWindowNow(f) } else { refreshFocusFromSystem() }
            } else {
                logInfo("switch: display focus for \(spaceTag(current.space)) timed out")
            }
            if let q = queued, q.space != current.space || q.focusAfter != nil {
                _ = requestSpaceFocus(q.space, focusAfter: q.focusAfter)
            }
        }
    }

    /// Focus is set in the model right away (scripts query it next), and checked against the
    /// system a moment later: if the app did not take focus, the model follows the system.
    /// A dock swipe does not hand keyboard focus to the new space: the old app keeps it,
    /// with its window on a space you no longer see. Give it to the window used last on the
    /// new space, or the front-most one, as macOS does for a native switch.
    private func focusSomethingOnActiveSpace() {
        guard !missionControlActive, case .idle = switchState, let active = topology.activeSpaceID,
              topology.space(id: active)?.isNativeFullscreen == false else { return }
        if let fid = focusedWindowID, let w = tracked[fid], activeSpaceID(of: w) == active { return }
        logInfo("focus: \(w(focusedWindowID)) is not on the active space \(spaceTag(active)), handing focus over")
        if let last = lastFocusedBySpace[active], let t = tracked[last], isFocusable(t, onSpace: active) {
            _ = focusWindowNow(last)
        } else if !focusTopWindow(onSpace: active) {
            logInfo("focus: no window to focus on \(spaceTag(active))")
        }
    }

    private func focusWindowNow(_ id: Int) -> Bool {
        guard let target = tracked[id] else { return false }
        guard target.spaceID != nil else {
            logInfo("focus: skipped \(w(id)) [off-space]")
            return false
        }
        guard backend.focusWindow(id: id, pid: target.pid) else {
            logInfo("focus: focusing \(w(id)) failed in the backend")
            return false
        }
        setFocused(id, reason: "obi focused it")
        maybeWarpMouse(to: target.frame)
        pendingFocusCheck = id
        scheduleTimer?(focusCheckDelay)
        return true
    }

    private func verifyPendingFocus() {
        guard let expected = pendingFocusCheck else { return }
        pendingFocusCheck = nil
        let actual = backend.focusedWindowID()
        guard actual != expected, focusedWindowID == expected else { return }
        logInfo("focus: asked for \(expected) (\(tracked[expected]?.app ?? "?")), system has \(actual.map(String.init) ?? "nil") (\(actual.flatMap { tracked[$0]?.app } ?? "?"))")
        refreshFocusFromSystem()
    }

    private func focusDisplayInternal(uuid: String) -> Bool {
        guard let sp = topology.visibleSpace(onDisplay: uuid) else { return false }
        if let last = lastFocusedBySpace[sp.id], let w = tracked[last], isFocusable(w, onSpace: sp.id) {
            return focusWindowNow(last)
        }
        if focusTopWindow(onSpace: sp.id) { return true }
        backend.activateDisplay(uuid: uuid)
        return true
    }

    @discardableResult
    private func focusTopWindow(onSpace sid: Int) -> Bool {
        for id in backend.windowIDs(onSpace: sid) {
            if let w = tracked[id], isFocusable(w, onSpace: sid) {
                return focusWindowNow(id)
            }
        }
        return false
    }

    private func maybeWarpMouse(to frame: Frame) {
        guard wmConfig.mouseFollowsFocus else { return }
        if let loc = backend.cursorLocation(), frame.contains(x: loc.x, y: loc.y) { return }
        backend.warpMouse(x: frame.midX, y: frame.midY)
    }

    private func geometricNeighbor(of src: TrackedWindow, direction: Direction) -> Int? {
        guard let srcSpace = src.spaceID else { return nil }
        var best: Int?
        var bestDist = Double.greatestFiniteMagnitude
        for c in tracked.values where c.id != src.id && isFocusable(c, onSpace: srcSpace) {
            let dx = c.frame.midX - src.frame.midX
            let dy = c.frame.midY - src.frame.midY
            let valid: Bool
            switch direction {
            case .west: valid = dx < -1
            case .east: valid = dx > 1
            case .north: valid = dy < -1
            case .south: valid = dy > 1
            }
            let d = hypot(dx, dy)
            if valid && (d < bestDist || (d == bestDist && c.id < (best ?? Int.max))) {
                bestDist = d
                best = c.id
            }
        }
        return best
    }

    // MARK: - Commit pipeline

    /// Ends every public entry point. `publish: false` skips the bar snapshot (frame-only changes).
    public func commit(publish: Bool = true) {
        if missionControlActive && clock.nowSeconds() - missionControlSince > missionControlTimeout {
            logInfo("mission control: no exit event after \(Int(missionControlTimeout)) s, assuming closed")
            missionControlActive = false
        }
        reconcileViews()
        flush()
        if trackedDirty, let onTrackedWindowsChanged {
            trackedDirty = false
            let added = newlyTrackedIDs
            newlyTrackedIDs.removeAll()
            onTrackedWindowsChanged(trackedWindows)
            // Subscribe-then-check: AX window_created can arrive while WindowServer has not
            // yet assigned a space (presence == .orderedOut). If SLS 815 fired before we
            // subscribed the new window, pick up the order-in state right now.
            var changed = false
            for id in added where tracked[id]?.presence.isOrderedOut == true {
                if recheckPresence(id: id, source: "post_subscribe") { changed = true }
            }
            if changed {
                reconcileViews()
                flush()
                if trackedDirty {
                    trackedDirty = false
                    onTrackedWindowsChanged(trackedWindows)
                }
            }
        }
        if let fid = focusedWindowID, tracked[fid]?.spaceID == nil {
            logInfo("warn: invariant focused=\(w(fid)) is off-space")
        }
        if publish {
            let snap = derive()
            if snap != lastEmitted {
                lastEmitted = snap
                for handler in snapshotHandlers.values { handler(snap) }
            }
        }
        updateBorder()
    }

    /// The only place windows enter or leave layout trees: each tree ends up holding exactly
    /// the tileable windows of its space.
    private func reconcileViews() {
        var desired: [Int: [TrackedWindow]] = [:]
        for w in tracked.values where isTileable(w) {
            if let sid = w.spaceID { desired[sid, default: []].append(w) }
        }

        for (sid, view) in views {
            let want = Set((desired[sid] ?? []).map(\.id))
            for wid in view.stackOrder where !want.contains(wid) {
                view.remove(windowID: wid, zoomPersist: wmConfig.windowZoomPersist)
                dirtySpaces.insert(sid)
                invalidate()
                logInfo("tree- space=\(spaceTag(sid)) wid=\(wid) tree=\(view.treeSummary)")
            }
        }
        for (sid, list) in desired {
            let view = viewFor(spaceID: sid)
            for w in list.sorted(by: { ($0.trackedAt, $0.id) < ($1.trackedAt, $1.id) }) where !view.contains(windowID: w.id) {
                let focus = focusedWindowID
                let anchor = focus == w.id ? recentWindowID : focus
                view.insert(
                    windowID: w.id,
                    anchorWindowID: anchor,
                    placement: wmConfig.windowPlacement,
                    insertionPoint: wmConfig.windowInsertionPoint,
                    container: container(forSpace: sid),
                    gap: wmConfig.windowGap,
                    zoomPersist: wmConfig.windowZoomPersist
                )
                dirtySpaces.insert(sid)
                invalidate()
                logInfo("tree+ space=\(spaceTag(sid)) wid=\(w.id) app=\"\(w.app)\" title=\"\(w.title.prefix(40))\" anchor=\(anchor.map(String.init) ?? "nil") tree=\(view.treeSummary)")
            }
        }
    }

    /// Applies frames for dirty spaces that are visible. Nothing happens in Mission Control.
    private func flush() {
        guard !missionControlActive else { return }
        let now = clock.nowSeconds()
        settleUntil = settleUntil.filter { $0.value > now }
        for sid in dirtySpaces.sorted() where topology.isVisible(spaceID: sid) && settleUntil[sid] == nil {
            dirtySpaces.remove(sid)
            layoutSpace(sid)
        }
    }

    private func layoutSpace(_ sid: Int) {
        guard let sp = topology.space(id: sid), !sp.isNativeFullscreen,
              let view = views[sid], view.layout != .float else { return }
        let frames = view.computeFrames(in: container(forSpace: sid), gap: wmConfig.windowGap)
        for (wid, target) in frames.sorted(by: { $0.key < $1.key }) {
            guard let w = tracked[wid] else { continue }
            if nearlyEqual(w.frame, target) {
                applied[wid] = AppliedFrame(requested: target, result: w.frame)
                continue
            }
            // Same request as last time and the window is where it settled then: the app
            // rounds to its own grid (terminals). Asking again would only make it jump.
            if let a = applied[wid], a.requested == target, nearlyEqual(a.result, w.frame) { continue }
            guard backend.setWindowFrame(id: wid, frame: target) else { continue }
            let actual = backend.windowBounds(id: wid) ?? target
            tracked[wid]?.frame = actual
            applied[wid] = AppliedFrame(requested: target, result: actual)
            invalidate()
            logInfo("layout space=\(spaceTag(sid)) wid=\(wid) app=\"\(w.app)\" \(fmt(w.frame))->\(fmt(target)) actual=\(fmt(actual))")
        }
    }

    private func setFrame(_ id: Int, _ frame: Frame) -> Bool {
        guard backend.setWindowFrame(id: id, frame: frame) else { return false }
        tracked[id]?.frame = backend.windowBounds(id: id) ?? frame
        invalidate()
        return true
    }

    private func nearlyEqual(_ a: Frame, _ b: Frame, tolerance: Double = 0.5) -> Bool {
        abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance
            && abs(a.w - b.w) <= tolerance && abs(a.h - b.h) <= tolerance
    }

    public func updateBorder() {
        guard let presenter = borderPresenter else { return }
        var wid: Int?
        var frame: Frame?
        if bordersConfig.enabled, !missionControlActive, clock.nowSeconds() >= borderHiddenUntil,
           let fid = focusedWindowID, let w = tracked[fid],
           isVisible(w), !w.isPanel,
           !(bordersConfig.hideInFullscreen && w.isNativeFullscreen),
           !bordersConfig.blacklist.contains(w.app.lowercased()) {
            wid = fid
            frame = w.frame
        }
        if let last = lastBorder, last.wid == wid, last.frame == frame, last.config == bordersConfig { return }
        if lastBorder?.wid != wid { logInfo("border: \(wid.map { self.w($0) } ?? "hidden")") }
        lastBorder = (wid, frame, bordersConfig)
        presenter.update(targetWindowID: wid, frame: frame, config: bordersConfig)
    }

    // MARK: - Derived snapshot

    private func publicWindow(_ w: TrackedWindow) -> Window {
        let reportSpace = w.presence.lastOrCurrentSpaceID
        let view = w.spaceID.flatMap { views[$0] }
        let (split, child) = view?.splitInfo(for: w.id) ?? (.none, .none)
        let layoutIsFloat = (reportSpace.flatMap { views[$0]?.layout } ?? wmConfig.defaultLayout) == .float
        return Window(
            id: w.id,
            pid: w.pid,
            app: w.app,
            title: w.title,
            role: w.role,
            subrole: w.subrole,
            frame: w.frame,
            display: reportSpace.flatMap { topology.displayIndex(forSpace: $0) } ?? 0,
            space: reportSpace.flatMap { topology.spaceIndex(id: $0) } ?? 0,
            stackIndex: view?.stackIndex(for: w.id) ?? 0,
            hasFocus: w.id == focusedWindowID,
            isVisible: isVisible(w),
            isMinimized: w.presence.isMinimized,
            isHidden: hiddenPIDs.contains(w.pid),
            isSticky: w.isSticky,
            isFloating: !w.wantsTiling || layoutIsFloat,
            isNativeFullscreen: w.isNativeFullscreen,
            hasFullscreenZoom: view?.zoomedWindowID == w.id,
            splitType: split.rawValue,
            splitChild: child.rawValue,
            layer: w.layer
        )
    }

    private func derive() -> Snapshot {
        if let cached = derivedCache { return cached }
        var displays: [Display] = []
        for (i, d) in topology.displays.enumerated() {
            let indices = topology.spaces.enumerated().filter { $0.element.displayUUID == d.uuid }.map { $0.offset + 1 }
            displays.append(Display(id: d.id, uuid: d.uuid, index: i + 1, frame: d.frame, spaces: indices,
                                    hasFocus: d.uuid == topology.activeDisplayUUID))
        }

        // Windows the app hid without destroying them are not "on a space" for anyone outside.
        let ordered = tracked.values.filter { !$0.presence.isOrderedOut }.sorted { a, b in
            let sa = a.presence.lastOrCurrentSpaceID.flatMap { topology.spaceIndex(id: $0) } ?? Int.max
            let sb = b.presence.lastOrCurrentSpaceID.flatMap { topology.spaceIndex(id: $0) } ?? Int.max
            if sa != sb { return sa < sb }
            let oa = a.spaceID.flatMap { views[$0]?.stackOrder.firstIndex(of: a.id) } ?? Int.max
            let ob = b.spaceID.flatMap { views[$0]?.stackOrder.firstIndex(of: b.id) } ?? Int.max
            if oa != ob { return oa < ob }
            return a.id < b.id
        }
        let windows = ordered.map(publicWindow)

        var spaces: [Space] = []
        for (i, sp) in topology.spaces.enumerated() {
            spaces.append(Space(
                id: sp.id,
                uuid: sp.uuid,
                index: i + 1,
                label: spaceLabels[sp.id] ?? "",
                type: viewFor(spaceID: sp.id).layout.rawValue,
                display: topology.displayIndex(uuid: sp.displayUUID) ?? 0,
                windows: windows.filter { $0.space == i + 1 }.map(\.id),
                hasFocus: sp.id == topology.activeSpaceID,
                isVisible: sp.isCurrent,
                isNativeFullscreen: sp.isNativeFullscreen
            ))
        }
        let snap = Snapshot(spaces: spaces, windows: windows, displays: displays)
        derivedCache = snap
        return snap
    }

    // MARK: - Tracing
    //
    // The log is meant to reconstruct what the user did and what obi did in response:
    // every incoming event, every focus and space change with its reason, every frame set,
    // every border target. Timestamps carry milliseconds (see Log).

    private func w(_ id: Int?) -> String {
        guard let id else { return "nil" }
        guard let t = tracked[id] else { return "\(id)(untracked)" }
        let title = t.title.isEmpty ? "" : " \"\(t.title.prefix(30))\""
        let loc = t.spaceID.map(spaceTag) ?? describe(t.presence)
        return "\(id)(\(t.app)\(title) @\(loc))"
    }

    private func ev(_ text: String) { logInfo("ev: " + text) }

    // MARK: - Test hooks

    internal func viewWindowIDs(spaceID: Int) -> [Int] { views[spaceID]?.stackOrder ?? [] }
    internal func isSettling(spaceID: Int) -> Bool { (settleUntil[spaceID] ?? 0) > clock.nowSeconds() }
    internal func trackedPresence(id: Int) -> WindowPresence? { tracked[id]?.presence }
    internal var allTrackedPresences: [Int: WindowPresence] { tracked.mapValues(\.presence) }

    // MARK: - Formatting

    private func describe(_ p: WindowPresence) -> String {
        switch p {
        case .onSpace(let sid): return "onSpace(\(spaceTag(sid)))"
        case .minimized(let last): return "minimized(\(last.map(spaceTag) ?? "nil"))"
        case .orderedOut(let last): return "orderedOut(\(last.map(spaceTag) ?? "nil"))"
        }
    }

    private func describe(_ p: SystemWindowPresence) -> String {
        switch p {
        case .onSpace(let sid): return "onSpace(\(spaceTag(sid)))"
        case .minimized: return "minimized"
        case .orderedOut: return "orderedOut"
        case .offSpaceUnknown: return "offSpaceUnknown"
        }
    }

    private func fmt(_ f: Frame) -> String {
        "(\(Int(f.x.rounded())),\(Int(f.y.rounded())),\(Int(f.w.rounded()))x\(Int(f.h.rounded())))"
    }

    private func spaceTag(_ sid: Int) -> String {
        let idx = topology.spaceIndex(id: sid).map { "#\($0)" } ?? "id=\(sid)"
        if let label = spaceLabels[sid], !label.isEmpty { return "\(label)(\(idx))" }
        return idx
    }
}

/// A space focus request: the space and, optionally, a window to focus once it is shown.
public struct SpaceRequest: Equatable, Sendable {
    public var space: Int
    public var focusAfter: Int?
}

/// Minimal identity of a tracked window for platform event subscriptions.
public struct TrackedWindowRef: Equatable, Sendable {
    public let id: Int
    public let pid: Int32
    public let app: String
}
