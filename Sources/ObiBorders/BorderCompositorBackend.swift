import CoreGraphics
import ObiWMCore

/// Atomic placement instruction for positioning a border surface relative to its target window.
public struct BorderPlacement: Equatable, Sendable {
    public let origin: CGPoint
    public let windowLevel: Int32
    public let order: BorderOrder
    public let anchorWindowID: UInt32

    public init(origin: CGPoint, windowLevel: Int32, order: BorderOrder, anchorWindowID: UInt32) {
        self.origin = origin
        self.windowLevel = windowLevel
        self.order = order
        self.anchorWindowID = anchorWindowID
    }
}

/// Handle to a single compositor-backed border overlay surface.
public protocol BorderSurfaceHandle: AnyObject {
    var canvasSize: CGSize { get }
    var backingScale: Double { get }
    var drawingContext: CGContext? { get }

    @discardableResult
    func moveToSpace(_ spaceID: UInt64) -> Bool

    @discardableResult
    func reshape(origin: CGPoint, size: CGSize) -> Bool

    func freeze()
    func thaw()
    func flush() -> Bool
    func commitPlacement(_ placement: BorderPlacement) -> Bool
    func hide()
    func invalidate()
}

/// Result of resolving which Mission Control Space owns a target window.
public enum BorderSpaceLookup: Equatable, Sendable {
    /// The window currently belongs to the specified Space ID.
    case space(UInt64)
    /// The compositor supports Spaces, but could not determine the window's Space right now.
    case unavailable
    /// The compositor does not manage Spaces; the surface may be placed without migrating Spaces.
    case unsupported
}

/// Platform compositor boundary used by `FocusBorderController` to query target windows
/// and manage border overlay surfaces.
public protocol BorderCompositorBackend: AnyObject {
    func windowBounds(for windowID: UInt32) -> CGRect?
    func windowCornerRadius(for windowID: UInt32) -> CGFloat?
    func windowSpace(for windowID: UInt32) -> BorderSpaceLookup
    func windowLevel(for windowID: UInt32) -> Int32?
    func createSurface(size: CGSize, backingScale: Double) -> BorderSurfaceHandle?
    func performAtomicUpdate(_ body: () -> Void)
}
