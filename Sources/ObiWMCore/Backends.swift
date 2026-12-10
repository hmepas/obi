import Foundation

public struct SystemDisplay: Equatable, Sendable {
    public var id: Int
    public var uuid: String
    public var frame: Frame
    /// Visible work area excluding notch / menu bar / non-hidden Dock (CG top-left coordinates).
    public var usableFrame: Frame

    public init(id: Int, uuid: String, frame: Frame, usableFrame: Frame? = nil) {
        self.id = id
        self.uuid = uuid
        self.frame = frame
        self.usableFrame = usableFrame ?? frame
    }
}

public struct SystemSpace: Equatable, Sendable {
    public var id: Int
    public var uuid: String
    public var displayUUID: String
    public var isNativeFullscreen: Bool
    public var isCurrent: Bool

    public init(
        id: Int,
        uuid: String = "",
        displayUUID: String,
        isNativeFullscreen: Bool = false,
        isCurrent: Bool = false
    ) {
        self.id = id
        self.uuid = uuid
        self.displayUUID = displayUUID
        self.isNativeFullscreen = isNativeFullscreen
        self.isCurrent = isCurrent
    }
}

/// Where a window lives in WindowServer: actively on a space, minimized, or hidden (`orderOut`).
public enum WindowPresence: Equatable, Sendable {
    case onSpace(Int)
    case minimized(lastSpaceID: Int?)
    case orderedOut(lastSpaceID: Int?)

    /// The space the window actively occupies, or `nil` when minimized or ordered out.
    public var spaceID: Int? {
        if case .onSpace(let sid) = self { return sid }
        return nil
    }

    /// Active space when on a space, otherwise the last known space (for snapshots and logs).
    public var lastOrCurrentSpaceID: Int? {
        switch self {
        case .onSpace(let sid): return sid
        case .minimized(let last), .orderedOut(let last): return last
        }
    }

    public var isMinimized: Bool {
        if case .minimized = self { return true }
        return false
    }

    public var isOrderedOut: Bool {
        if case .orderedOut = self { return true }
        return false
    }
}

/// Cheap single-window probe against WindowServer plus cached AX.
public enum SystemWindowPresence: Equatable, Sendable {
    case onSpace(Int)
    case minimized
    case orderedOut
    /// WindowServer reports no space, and AX could not confirm minimized vs ordered-out
    /// (missing handle or unresponsive app).
    case offSpaceUnknown

    public var spaceID: Int? {
        if case .onSpace(let sid) = self { return sid }
        return nil
    }

    public var isMinimized: Bool {
        if case .minimized = self { return true }
        return false
    }

    public var isOrderedOut: Bool {
        if case .orderedOut = self { return true }
        return false
    }
}

public struct SystemWindow: Equatable, Sendable {
    public var id: Int
    public var pid: Int32
    public var app: String
    public var title: String
    public var role: String
    public var subrole: String
    public var frame: Frame
    public var presence: SystemWindowPresence
    /// Best-effort space hint for a window discovered already off-space (e.g. minimized at startup).
    public var spaceHint: Int?
    public var isHidden: Bool
    public var isNativeFullscreen: Bool
    public var layer: String
    public var isRoot: Bool
    public var isSticky: Bool
    public var canMove: Bool
    public var canResize: Bool
    /// False when AX could not describe the window (no handle, app not answering): role,
    /// subrole and the move/resize flags are then guesses and must not replace known values.
    public var isAXDescribed: Bool
    /// Owned by an app without a Dock icon (`.accessory`: menu bar apps, updaters). Such
    /// windows are tracked for focus but never tiled.
    public var fromAccessoryApp: Bool

    public init(
        id: Int,
        pid: Int32,
        app: String,
        title: String = "",
        role: String = "AXWindow",
        subrole: String = "AXStandardWindow",
        frame: Frame = Frame(x: 0, y: 0, w: 800, h: 600),
        presence: SystemWindowPresence = .onSpace(1),
        spaceHint: Int? = nil,
        isHidden: Bool = false,
        isNativeFullscreen: Bool = false,
        layer: String = "normal",
        isRoot: Bool = true,
        isSticky: Bool = false,
        canMove: Bool = true,
        canResize: Bool = true,
        isAXDescribed: Bool = true,
        fromAccessoryApp: Bool = false
    ) {
        self.id = id
        self.pid = pid
        self.app = app
        self.title = title
        self.role = role
        self.subrole = subrole
        self.frame = frame
        self.presence = presence
        self.spaceHint = spaceHint
        self.isHidden = isHidden
        self.isNativeFullscreen = isNativeFullscreen
        self.layer = layer
        self.isRoot = isRoot
        self.isSticky = isSticky
        self.canMove = canMove
        self.canResize = canResize
        self.isAXDescribed = isAXDescribed
        self.fromAccessoryApp = fromAccessoryApp
    }
}

public protocol Clock: Sendable {
    func nowSeconds() -> Double
}

public struct SystemClock: Clock {
    public init() {}
    public func nowSeconds() -> Double { ProcessInfo.processInfo.systemUptime }
}

public protocol BorderPresenter: AnyObject {
    func update(targetWindowID: Int?, frame: Frame?, config: BordersConfig)
}

public protocol MissionControlBackend: AnyObject {
    func openMissionControl() -> Bool
    func closeMissionControl() -> Bool
    func addSpace(displayID: Int) -> Bool
    func removeSpace(displayID: Int, indexOnDisplay: Int) -> Bool
}

/// Everything the window manager needs from macOS. Calls are synchronous and made from the
/// WM thread only. The split between cheap and expensive calls is deliberate: the controller
/// keeps its own model and asks about one window or one application per event. Only startup,
/// wake and display reconfiguration enumerate every window (`listAllWindows`).
public protocol SystemBackend: MissionControlBackend {
    // Topology: cheap WindowServer queries.
    func listDisplays() -> [SystemDisplay]
    func listSpaces() -> [SystemSpace]
    /// The space that owns keyboard focus (`SLSGetActiveSpace`).
    func activeSpaceID() -> Int?

    // Windows.
    /// Every window of every regular application on every space, plus the qualifying windows of
    /// accessory apps that have windows on a space. Expensive.
    /// `resolveHidden`: also search AX handles of windows on hidden spaces (slow; worth it at
    /// start, not after wake when AX may not answer yet).
    func listAllWindows(resolveHidden: Bool) -> [SystemWindow]
    /// Windows of one application on every space, including inactive ones.
    func listWindows(pid: Int32) -> [SystemWindow]
    /// Fresh attributes of one window, or nil if it no longer exists.
    func windowInfo(id: Int) -> SystemWindow?
    /// Window ids on one space, front to back, straight from WindowServer.
    func windowIDs(onSpace spaceID: Int) -> [Int]
    /// The space WindowServer assigns to this window, or `nil` if minimized or ordered out
    /// (cheap WindowServer query, never falls back to a display's visible space).
    func windowSpaceID(id: Int) -> Int?
    /// Cheap WindowServer + cached AX presence probe for one window.
    func windowPresence(id: Int) -> SystemWindowPresence
    func focusedWindowID() -> Int?
    /// Just the title of one window (one AX read).
    func windowTitle(id: Int) -> String?
    func windowBounds(id: Int) -> Frame?
    func cursorLocation() -> (x: Double, y: Double)?
    func cursorDisplayUUID() -> String?

    // Mutations.
    @discardableResult func setWindowFrame(id: Int, frame: Frame) -> Bool
    @discardableResult func focusWindow(id: Int, pid: Int32) -> Bool
    @discardableResult func closeWindow(id: Int) -> Bool
    @discardableResult func setWindowNativeFullscreen(id: Int, enabled: Bool) -> Bool
    @discardableResult func moveWindow(id: Int, toSpaceID: Int) -> Bool
    /// Starts a synthetic dock swipe of `steps` spaces on the display under the cursor.
    /// Asynchronous: the switch is confirmed later by a space-changed event.
    @discardableResult func focusSpace(spaceID: Int, displayUUID: String, steps: Int, towardHigher: Bool) -> Bool
    /// Gives keyboard focus to a display that has no window to focus (warp and click).
    func activateDisplay(uuid: String)
    func warpMouse(x: Double, y: Double)
}

public protocol StatePersistence: AnyObject {
    func load() -> PersistedWMState?
    func save(_ state: PersistedWMState)
}
