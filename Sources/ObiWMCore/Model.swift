import Foundation

public struct Frame: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + w }
    public var maxY: Double { y + h }
    public var midX: Double { x + w / 2.0 }
    public var midY: Double { y + h / 2.0 }

    public func contains(x px: Double, y py: Double) -> Bool {
        px >= minX && px <= maxX && py >= minY && py <= maxY
    }

    public func inset(top: Double, bottom: Double, left: Double, right: Double) -> Frame {
        Frame(
            x: x + left,
            y: y + top,
            w: max(0, w - left - right),
            h: max(0, h - top - bottom)
        )
    }

    /// Moves the top edge down to `minTop` if it is above it; the bottom edge stays.
    public func clippingTop(to minTop: Double) -> Frame {
        guard minTop > y else { return self }
        let top = min(minTop, maxY)
        return Frame(x: x, y: top, w: w, h: maxY - top)
    }
}

public enum LayoutType: String, Codable, Equatable, Sendable, CaseIterable {
    case bsp
    case stack
    case float
}

public enum SplitType: String, Codable, Equatable, Sendable {
    case vertical
    case horizontal
    case none
}

public enum SplitChild: String, Codable, Equatable, Sendable {
    case firstChild = "first_child"
    case secondChild = "second_child"
    case none
}

public enum Direction: String, Codable, Equatable, Sendable, CaseIterable {
    case west
    case east
    case north
    case south
}

public struct Space: Codable, Equatable, Sendable {
    public var id: Int
    public var uuid: String
    public var index: Int
    public var label: String
    public var type: String
    public var display: Int
    public var windows: [Int]
    public var hasFocus: Bool
    public var isVisible: Bool
    public var isNativeFullscreen: Bool

    public init(
        id: Int,
        uuid: String = "",
        index: Int,
        label: String = "",
        type: String = LayoutType.stack.rawValue,
        display: Int,
        windows: [Int] = [],
        hasFocus: Bool = false,
        isVisible: Bool = false,
        isNativeFullscreen: Bool = false
    ) {
        self.id = id
        self.uuid = uuid
        self.index = index
        self.label = label
        self.type = type
        self.display = display
        self.windows = windows
        self.hasFocus = hasFocus
        self.isVisible = isVisible
        self.isNativeFullscreen = isNativeFullscreen
    }

    public enum CodingKeys: String, CodingKey {
        case id, uuid, index, label, type, display, windows
        case hasFocus = "has-focus"
        case isVisible = "is-visible"
        case isNativeFullscreen = "is-native-fullscreen"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        uuid = try c.decodeIfPresent(String.self, forKey: .uuid) ?? ""
        index = try c.decode(Int.self, forKey: .index)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? LayoutType.stack.rawValue
        display = try c.decode(Int.self, forKey: .display)
        windows = try c.decodeIfPresent([Int].self, forKey: .windows) ?? []
        hasFocus = try c.decodeIfPresent(Bool.self, forKey: .hasFocus) ?? false
        isVisible = try c.decodeIfPresent(Bool.self, forKey: .isVisible) ?? false
        isNativeFullscreen = try c.decodeIfPresent(Bool.self, forKey: .isNativeFullscreen) ?? false
    }
}

public struct Window: Codable, Equatable, Sendable {
    public var id: Int
    public var pid: Int32
    public var app: String
    public var title: String
    public var role: String
    public var subrole: String
    public var frame: Frame
    public var display: Int
    public var space: Int
    public var stackIndex: Int
    public var hasFocus: Bool
    public var isVisible: Bool
    public var isMinimized: Bool
    public var isHidden: Bool
    public var isSticky: Bool
    public var isFloating: Bool
    public var isNativeFullscreen: Bool
    public var hasFullscreenZoom: Bool
    public var splitType: String
    public var splitChild: String
    public var layer: String

    public init(
        id: Int,
        pid: Int32,
        app: String,
        title: String = "",
        role: String = "AXWindow",
        subrole: String = "AXStandardWindow",
        frame: Frame = Frame(x: 0, y: 0, w: 800, h: 600),
        display: Int = 1,
        space: Int = 1,
        stackIndex: Int = 0,
        hasFocus: Bool = false,
        isVisible: Bool = true,
        isMinimized: Bool = false,
        isHidden: Bool = false,
        isSticky: Bool = false,
        isFloating: Bool = false,
        isNativeFullscreen: Bool = false,
        hasFullscreenZoom: Bool = false,
        splitType: String = SplitType.none.rawValue,
        splitChild: String = SplitChild.none.rawValue,
        layer: String = "normal"
    ) {
        self.id = id
        self.pid = pid
        self.app = app
        self.title = title
        self.role = role
        self.subrole = subrole
        self.frame = frame
        self.display = display
        self.space = space
        self.stackIndex = stackIndex
        self.hasFocus = hasFocus
        self.isVisible = isVisible
        self.isMinimized = isMinimized
        self.isHidden = isHidden
        self.isSticky = isSticky
        self.isFloating = isFloating
        self.isNativeFullscreen = isNativeFullscreen
        self.hasFullscreenZoom = hasFullscreenZoom
        self.splitType = splitType
        self.splitChild = splitChild
        self.layer = layer
    }

    public enum CodingKeys: String, CodingKey {
        case id, pid, app, title, role, subrole, frame, display, space, layer
        case stackIndex = "stack-index"
        case hasFocus = "has-focus"
        case isVisible = "is-visible"
        case isMinimized = "is-minimized"
        case isHidden = "is-hidden"
        case isSticky = "is-sticky"
        case isFloating = "is-floating"
        case isNativeFullscreen = "is-native-fullscreen"
        case hasFullscreenZoom = "has-fullscreen-zoom"
        case splitType = "split-type"
        case splitChild = "split-child"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        pid = try c.decode(Int32.self, forKey: .pid)
        app = try c.decode(String.self, forKey: .app)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        role = try c.decodeIfPresent(String.self, forKey: .role) ?? "AXWindow"
        subrole = try c.decodeIfPresent(String.self, forKey: .subrole) ?? "AXStandardWindow"
        frame = try c.decode(Frame.self, forKey: .frame)
        display = try c.decode(Int.self, forKey: .display)
        space = try c.decode(Int.self, forKey: .space)
        stackIndex = try c.decodeIfPresent(Int.self, forKey: .stackIndex) ?? 0
        hasFocus = try c.decodeIfPresent(Bool.self, forKey: .hasFocus) ?? false
        isVisible = try c.decodeIfPresent(Bool.self, forKey: .isVisible) ?? true
        isMinimized = try c.decodeIfPresent(Bool.self, forKey: .isMinimized) ?? false
        isHidden = try c.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
        isSticky = try c.decodeIfPresent(Bool.self, forKey: .isSticky) ?? false
        isFloating = try c.decodeIfPresent(Bool.self, forKey: .isFloating) ?? false
        isNativeFullscreen = try c.decodeIfPresent(Bool.self, forKey: .isNativeFullscreen) ?? false
        hasFullscreenZoom = try c.decodeIfPresent(Bool.self, forKey: .hasFullscreenZoom) ?? false
        splitType = try c.decodeIfPresent(String.self, forKey: .splitType) ?? SplitType.none.rawValue
        splitChild = try c.decodeIfPresent(String.self, forKey: .splitChild) ?? SplitChild.none.rawValue
        layer = try c.decodeIfPresent(String.self, forKey: .layer) ?? "normal"
    }
}

public extension Window {
    /// Panels and quick terminals (Ghostty cmd+/) are AXFloatingWindow: not real app windows.
    /// Tooltips (role AXHelpTag) and non-standard window levels (layer "unknown") are ignored.
    var isPanel: Bool {
        isPanelWindow(role: role, subrole: subrole, layer: layer, frame: frame)
    }
}

extension Frame {
    var isUndersized: Bool { w <= 500 || h <= 500 }
}

func isPanelWindow(role: String, subrole: String, layer: String, frame: Frame) -> Bool {
    role != "AXWindow" || subrole == "AXFloatingWindow" || layer == "unknown"
        || (subrole != "AXStandardWindow" && layer != "normal")
        || (subrole == "AXUnknown" && frame.isUndersized)
}

public struct Display: Codable, Equatable, Sendable {
    public var id: Int
    public var uuid: String
    public var index: Int
    public var label: String
    public var frame: Frame
    public var spaces: [Int]
    public var hasFocus: Bool

    public init(
        id: Int,
        uuid: String = "",
        index: Int,
        label: String = "",
        frame: Frame,
        spaces: [Int] = [],
        hasFocus: Bool = false
    ) {
        self.id = id
        self.uuid = uuid
        self.index = index
        self.label = label
        self.frame = frame
        self.spaces = spaces
        self.hasFocus = hasFocus
    }

    public enum CodingKeys: String, CodingKey {
        case id, uuid, index, label, frame, spaces
        case hasFocus = "has-focus"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        uuid = try c.decodeIfPresent(String.self, forKey: .uuid) ?? ""
        index = try c.decode(Int.self, forKey: .index)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        frame = try c.decode(Frame.self, forKey: .frame)
        spaces = try c.decodeIfPresent([Int].self, forKey: .spaces) ?? []
        hasFocus = try c.decodeIfPresent(Bool.self, forKey: .hasFocus) ?? false
    }
}

public struct Snapshot: Equatable, Sendable {
    public var spaces: [Space]
    public var windows: [Window]
    public var displays: [Display]

    public init(spaces: [Space] = [], windows: [Window] = [], displays: [Display] = []) {
        self.spaces = spaces
        self.windows = windows
        self.displays = displays
    }

    public var focusedSpace: Space? { spaces.first { $0.hasFocus } }
    public func window(id: Int) -> Window? { windows.first { $0.id == id } }
}
