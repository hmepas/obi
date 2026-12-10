import Foundation

/// How a window's tiling is decided. `auto` follows `TrackedWindow.isStandard`; the two
/// overrides come from rules (`manage=on|off`) or from `window --toggle float`.
public enum ManageOverride: String, Codable, Equatable, Sendable {
    case auto
    case tile
    case float
}

/// Where a window came from when it entered the model. Decides whether rules and
/// `window_origin_display` apply.
public enum WindowOrigin: Equatable, Sendable {
    /// Present when obi started. Rules only if `apply_rules_on_start`, never one-shot ones.
    case bootstrap
    /// Present when its application launched (found on the launch notification).
    /// The only origin one-shot ("startup") rules apply to.
    case launched
    /// Created while obi runs (AX window-created) by an app that was already running.
    case created
    /// Found later without a creation event (wake, display change, space validation).
    case discovered
}

/// One window as the controller knows it. Updated incrementally from events.
struct TrackedWindow: Equatable {
    var id: Int
    var pid: Int32
    var app: String
    var title: String
    var role: String
    var subrole: String
    var frame: Frame
    /// Where the window lives in WindowServer. ManagedSpaceID, never a Mission Control index.
    var presence: WindowPresence
    var layer: String
    var isRoot: Bool
    var isSticky: Bool
    var canMove: Bool
    var canResize: Bool
    var isNativeFullscreen: Bool
    var isAXDescribed: Bool
    var fromAccessoryApp: Bool
    var manage: ManageOverride
    /// Clock time the window entered the model; title rules re-run only shortly after it.
    var trackedAt: Double
    /// Only windows created while obi runs get title rules on title changes.
    var createdLive = false

    /// Active ManagedSpaceID, or `nil` when minimized or ordered out.
    var spaceID: Int? { presence.spaceID }

    init(_ sw: SystemWindow, presence: WindowPresence, manage: ManageOverride = .auto, now: Double) {
        id = sw.id
        pid = sw.pid
        app = sw.app
        title = sw.title
        role = sw.role
        subrole = sw.subrole
        frame = sw.frame
        self.presence = presence
        layer = sw.layer
        isRoot = sw.isRoot
        isSticky = sw.isSticky
        canMove = sw.canMove
        canResize = sw.canResize
        isNativeFullscreen = sw.isNativeFullscreen
        isAXDescribed = sw.isAXDescribed
        fromAccessoryApp = sw.fromAccessoryApp
        self.manage = manage
        trackedAt = now
    }

    /// Refreshes system attributes, keeping the controller's own decisions (presence, manage,
    /// trackedAt, createdLive) so every presence transition goes through `WMController.setPresence`.
    /// A description without AX keeps what AX told us before.
    mutating func updateAttributes(from sw: SystemWindow) {
        let old = self
        self = TrackedWindow(sw, presence: old.presence, manage: old.manage, now: old.trackedAt)
        createdLive = old.createdLive
        if !sw.isAXDescribed && old.isAXDescribed {
            role = old.role
            subrole = old.subrole
            isRoot = old.isRoot
            canMove = old.canMove
            canResize = old.canResize
            isAXDescribed = true
            if sw.title.isEmpty { title = old.title }
        }
    }

    /// A real, resizable application window that the tiling layouts may take.
    var isStandard: Bool {
        let isUndersized = frame.w <= 500 || frame.h <= 500
        let isTiny = frame.w < 10 || frame.h < 10
        return isRoot
            && !fromAccessoryApp
            && role == "AXWindow"
            && subrole == "AXStandardWindow"
            && layer == "normal"
            && !isSticky
            && canMove
            && (canResize || !isUndersized)
            && !isTiny
    }

    var wantsTiling: Bool {
        switch manage {
        case .auto: return isStandard
        case .tile: return true
        case .float: return false
        }
    }

    /// Panels, tooltips, popups and odd window levels never get rules or focus-by-direction.
    var isPanel: Bool {
        role != "AXWindow" || subrole == "AXFloatingWindow" || layer == "unknown"
            || (subrole != "AXStandardWindow" && layer != "normal")
    }
}

/// Displays and spaces as WindowServer reports them. Rebuilt from one cheap query.
struct Topology: Equatable {
    var displays: [SystemDisplay] = []
    /// Grouped by display, in display order: position + 1 is the Mission Control index.
    var spaces: [SystemSpace] = []
    var activeSpaceID: Int?

    init() {}

    init(displays: [SystemDisplay], spaces: [SystemSpace], activeSpaceID: Int?) {
        self.displays = displays
        var ordered: [SystemSpace] = []
        for d in displays {
            ordered.append(contentsOf: spaces.filter { $0.displayUUID == d.uuid })
        }
        self.spaces = ordered
        // Fall back to the visible space of the first display if WindowServer gave nothing usable.
        if let active = activeSpaceID, ordered.contains(where: { $0.id == active }) {
            self.activeSpaceID = active
        } else {
            self.activeSpaceID = ordered.first(where: { $0.isCurrent })?.id
        }
    }

    func space(id: Int) -> SystemSpace? { spaces.first { $0.id == id } }
    func spaceIndex(id: Int) -> Int? { spaces.firstIndex { $0.id == id }.map { $0 + 1 } }
    func displayIndex(uuid: String) -> Int? { displays.firstIndex { $0.uuid == uuid }.map { $0 + 1 } }
    func display(uuid: String) -> SystemDisplay? { displays.first { $0.uuid == uuid } }

    func displayIndex(forSpace id: Int) -> Int? {
        space(id: id).flatMap { displayIndex(uuid: $0.displayUUID) }
    }

    func isVisible(spaceID: Int) -> Bool { space(id: spaceID)?.isCurrent ?? false }

    func spaces(onDisplay uuid: String) -> [SystemSpace] { spaces.filter { $0.displayUUID == uuid } }

    func visibleSpace(onDisplay uuid: String) -> SystemSpace? {
        spaces.first { $0.displayUUID == uuid && $0.isCurrent }
    }

    var activeDisplayUUID: String? { activeSpaceID.flatMap { space(id: $0)?.displayUUID } }
}

/// Space focus goes through an asynchronous dock swipe, so it is an explicit state machine:
/// a request starts a gesture, a space-changed event (or a timeout) ends it. Requests that
/// arrive meanwhile are queued instead of dropped or computed from a stale position.
public enum SpaceSwitchState: Equatable, Sendable {
    case idle
    /// `queued`: the latest request that arrived while this gesture runs.
    case switching(SpaceRequest, startedAt: Double, queued: SpaceRequest?)
    /// The target is visible on a display without focus, and obi has given that display focus.
    /// macOS reports no space change for this, so it is confirmed by re-reading the active
    /// space (on a timer, or on a focus event), or given up after the timeout.
    case focusingDisplay(SpaceRequest, startedAt: Double, queued: SpaceRequest?)

    /// The running request, whichever kind, or nil when idle.
    var inFlight: (request: SpaceRequest, startedAt: Double, queued: SpaceRequest?)? {
        switch self {
        case .idle: return nil
        case let .switching(r, startedAt, queued), let .focusingDisplay(r, startedAt, queued): return (r, startedAt, queued)
        }
    }

    /// The same state with its request and queue replaced.
    func with(_ request: SpaceRequest, queued: SpaceRequest?) -> SpaceSwitchState {
        switch self {
        case .idle: return .idle
        case let .switching(_, startedAt, _): return .switching(request, startedAt: startedAt, queued: queued)
        case let .focusingDisplay(_, startedAt, _): return .focusingDisplay(request, startedAt: startedAt, queued: queued)
        }
    }
}

/// What the last frame request for a window produced. Lets the flush skip windows that
/// snap to their own grid (terminals rounding to character cells) instead of fighting them.
struct AppliedFrame: Equatable {
    var requested: Frame
    var result: Frame
}
