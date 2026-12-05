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

public struct SystemWindow: Equatable, Sendable {
    public var id: Int
    public var pid: Int32
    public var app: String
    public var title: String
    public var role: String
    public var subrole: String
    public var frame: Frame
    public var spaceID: Int
    public var isVisible: Bool
    public var isMinimized: Bool
    public var isHidden: Bool
    public var isNativeFullscreen: Bool
    public var layer: String
    public var isRoot: Bool
    public var isSticky: Bool
    public var canMove: Bool
    public var canResize: Bool
    /// Hidden by the app without being destroyed (closed but kept, `orderOut`).
    public var isOrderedOut: Bool
    /// False when AX could not describe the window (no handle, app not answering): role,
    /// subrole and the move/resize flags are then guesses and must not replace known values.
    public var isAXDescribed: Bool

    public init(
        id: Int,
        pid: Int32,
        app: String,
        title: String = "",
        role: String = "AXWindow",
        subrole: String = "AXStandardWindow",
        frame: Frame = Frame(x: 0, y: 0, w: 800, h: 600),
        spaceID: Int = 1,
        isVisible: Bool = true,
        isMinimized: Bool = false,
        isHidden: Bool = false,
        isNativeFullscreen: Bool = false,
        layer: String = "normal",
        isRoot: Bool = true,
        isSticky: Bool = false,
        canMove: Bool = true,
        canResize: Bool = true,
        isOrderedOut: Bool = false,
        isAXDescribed: Bool = true
    ) {
        self.id = id
        self.pid = pid
        self.app = app
        self.title = title
        self.role = role
        self.subrole = subrole
        self.frame = frame
        self.spaceID = spaceID
        self.isVisible = isVisible
        self.isMinimized = isMinimized
        self.isHidden = isHidden
        self.isNativeFullscreen = isNativeFullscreen
        self.layer = layer
        self.isRoot = isRoot
        self.isSticky = isSticky
        self.canMove = canMove
        self.canResize = canResize
        self.isOrderedOut = isOrderedOut
        self.isAXDescribed = isAXDescribed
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
    /// Every window of every regular application on every space. Expensive.
    /// `resolveHidden`: also search AX handles of windows on hidden spaces (slow; worth it at
    /// start, not after wake when AX may not answer yet).
    func listAllWindows(resolveHidden: Bool) -> [SystemWindow]
    /// Windows of one application on every space, including inactive ones.
    func listWindows(pid: Int32) -> [SystemWindow]
    /// Fresh attributes of one window, or nil if it no longer exists.
    func windowInfo(id: Int) -> SystemWindow?
    /// Window ids on one space, front to back, straight from WindowServer.
    func windowIDs(onSpace spaceID: Int) -> [Int]
    /// The space a window currently lives on (cheap WindowServer query).
    func windowSpaceID(id: Int) -> Int?
    /// Whether the app hid the window without destroying it (cheap WindowServer query).
    func windowIsOrderedOut(id: Int) -> Bool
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
