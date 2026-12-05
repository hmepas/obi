import CoreGraphics
import Foundation
import ObiBorders
import ObiWMCore

/// Dynamic loader and thin wrappers for the private SkyLight surface and transaction APIs
/// required to draw and position a focus border overlay without NSWindow z-order flicker.
final class SkyLightBorderAPI {
    static let shared = SkyLightBorderAPI()

    private enum Constants {
        static let bufferedBackingStore: Int32 = 2
        static let offscreenSpawnX: Float = -9999
        static let offscreenSpawnY: Float = -9999
        static let ignoreForExposeTagBit: UInt64 = 1 << 1
        static let overlayAuxTagBit: UInt64 = 1 << 9
        static let surfaceTagMask: UInt64 = ignoreForExposeTagBit | overlayAuxTagBit
        static let tagBitWidth: Int32 = 64
        static let shadowDensityKey = "com.apple.WindowShadowDensity"
        static let orderOut: Int32 = 0
        static let orderBelow: Int32 = -1
        static let orderAbove: Int32 = 1
    }

    private typealias FnNewRegionWithRect = @convention(c) (
        UnsafeMutablePointer<CGRect>, UnsafeMutablePointer<Unmanaged<CFTypeRef>?>
    ) -> CGError
    private typealias FnNewWindow = @convention(c) (
        Int32, Int32, Float, Float, CFTypeRef, UnsafeMutablePointer<UInt32>
    ) -> CGError
    private typealias FnReleaseWindow = @convention(c) (Int32, UInt32) -> CGError
    private typealias FnWindowContextCreate = @convention(c) (
        Int32, UInt32, CFDictionary?
    ) -> Unmanaged<CGContext>?
    private typealias FnSetWindowResolution = @convention(c) (Int32, UInt32, Double) -> CGError
    private typealias FnSetWindowTags = @convention(c) (
        Int32, UInt32, UnsafeMutablePointer<UInt64>, Int32
    ) -> CGError
    private typealias FnClearWindowTags = @convention(c) (
        Int32, UInt32, UnsafeMutablePointer<UInt64>, Int32
    ) -> CGError
    private typealias FnSetWindowOpacity = @convention(c) (Int32, UInt32, Bool) -> CGError
    private typealias FnSetWindowShape = @convention(c) (Int32, UInt32, Float, Float, CFTypeRef) -> CGError
    private typealias FnWindowSetShadowProperties = @convention(c) (UInt32, CFDictionary) -> CGError
    private typealias FnFlushWindowContentRegion = @convention(c) (Int32, UInt32, CFTypeRef?) -> CGError
    private typealias FnWindowFreezeWithOptions = @convention(c) (Int32, UInt32, CFDictionary?) -> CGError
    private typealias FnWindowThaw = @convention(c) (Int32, UInt32) -> CGError
    private typealias FnDisableUpdate = @convention(c) (Int32) -> CGError
    private typealias FnReenableUpdate = @convention(c) (Int32) -> CGError
    private typealias FnTransactionCreate = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?
    // SkyLight transaction mutators and commit return Void (verified on macOS arm64 ABI).
    private typealias FnTransactionCommit = @convention(c) (CFTypeRef, Int32) -> Void
    private typealias FnTransactionOrderWindow = @convention(c) (CFTypeRef, UInt32, Int32, UInt32) -> Void
    private typealias FnTransactionSetWindowLevel = @convention(c) (CFTypeRef, UInt32, Int32) -> Void
    private typealias FnTransactionMoveWindowWithGroup = @convention(c) (CFTypeRef, UInt32, CGPoint) -> Void
    private typealias FnTransactionSetWindowTransform = @convention(c) (
        CFTypeRef, UInt32, Int32, Int32, CGAffineTransform
    ) -> Void

    private let bridge: SkyLightBridge

    private let fnNewRegionWithRect: FnNewRegionWithRect?
    private let fnNewWindow: FnNewWindow?
    private let fnReleaseWindow: FnReleaseWindow?
    private let fnWindowContextCreate: FnWindowContextCreate?
    private let fnSetWindowResolution: FnSetWindowResolution?
    private let fnSetWindowTags: FnSetWindowTags?
    private let fnClearWindowTags: FnClearWindowTags?
    private let fnSetWindowOpacity: FnSetWindowOpacity?
    private let fnSetWindowShape: FnSetWindowShape?
    private let fnWindowSetShadowProperties: FnWindowSetShadowProperties?
    private let fnFlushWindowContentRegion: FnFlushWindowContentRegion?
    private let fnWindowFreezeWithOptions: FnWindowFreezeWithOptions?
    private let fnWindowThaw: FnWindowThaw?
    private let fnDisableUpdate: FnDisableUpdate?
    private let fnReenableUpdate: FnReenableUpdate?
    private let fnTransactionCreate: FnTransactionCreate?
    private let fnTransactionCommit: FnTransactionCommit?
    private let fnTransactionOrderWindow: FnTransactionOrderWindow?
    private let fnTransactionSetWindowLevel: FnTransactionSetWindowLevel?
    private let fnTransactionMoveWindowWithGroup: FnTransactionMoveWindowWithGroup?
    private let fnTransactionSetWindowTransform: FnTransactionSetWindowTransform?

    init(bridge: SkyLightBridge = .shared) {
        self.bridge = bridge
        fnNewRegionWithRect = bridge.resolveSkyLightSymbol(["CGSNewRegionWithRect"], as: FnNewRegionWithRect.self)
        fnNewWindow = bridge.resolveSkyLightSymbol(["SLSNewWindow"], as: FnNewWindow.self)
        fnReleaseWindow = bridge.resolveSkyLightSymbol(["SLSReleaseWindow"], as: FnReleaseWindow.self)
        fnWindowContextCreate = bridge.resolveSkyLightSymbol(["SLWindowContextCreate"], as: FnWindowContextCreate.self)
        fnSetWindowResolution = bridge.resolveSkyLightSymbol(["SLSSetWindowResolution"], as: FnSetWindowResolution.self)
        fnSetWindowTags = bridge.resolveSkyLightSymbol(["SLSSetWindowTags"], as: FnSetWindowTags.self)
        fnClearWindowTags = bridge.resolveSkyLightSymbol(["SLSClearWindowTags"], as: FnClearWindowTags.self)
        fnSetWindowOpacity = bridge.resolveSkyLightSymbol(["SLSSetWindowOpacity"], as: FnSetWindowOpacity.self)
        fnSetWindowShape = bridge.resolveSkyLightSymbol(["SLSSetWindowShape"], as: FnSetWindowShape.self)
        fnWindowSetShadowProperties = bridge.resolveSkyLightSymbol(
            ["SLSWindowSetShadowProperties"], as: FnWindowSetShadowProperties.self
        )
        fnFlushWindowContentRegion = bridge.resolveSkyLightSymbol(
            ["SLSFlushWindowContentRegion"], as: FnFlushWindowContentRegion.self
        )
        fnWindowFreezeWithOptions = bridge.resolveSkyLightSymbol(
            ["SLSWindowFreezeWithOptions"], as: FnWindowFreezeWithOptions.self
        )
        fnWindowThaw = bridge.resolveSkyLightSymbol(["SLSWindowThaw"], as: FnWindowThaw.self)
        fnDisableUpdate = bridge.resolveSkyLightSymbol(["SLSDisableUpdate"], as: FnDisableUpdate.self)
        fnReenableUpdate = bridge.resolveSkyLightSymbol(["SLSReenableUpdate"], as: FnReenableUpdate.self)
        fnTransactionCreate = bridge.resolveSkyLightSymbol(["SLSTransactionCreate"], as: FnTransactionCreate.self)
        fnTransactionCommit = bridge.resolveSkyLightSymbol(["SLSTransactionCommit"], as: FnTransactionCommit.self)
        fnTransactionOrderWindow = bridge.resolveSkyLightSymbol(
            ["SLSTransactionOrderWindow"], as: FnTransactionOrderWindow.self
        )
        fnTransactionSetWindowLevel = bridge.resolveSkyLightSymbol(
            ["SLSTransactionSetWindowLevel"], as: FnTransactionSetWindowLevel.self
        )
        fnTransactionMoveWindowWithGroup = bridge.resolveSkyLightSymbol(
            ["SLSTransactionMoveWindowWithGroup"], as: FnTransactionMoveWindowWithGroup.self
        )
        fnTransactionSetWindowTransform = bridge.resolveSkyLightSymbol(
            ["SLSTransactionSetWindowTransform"], as: FnTransactionSetWindowTransform.self
        )
    }

    func diagnosticReport() -> [(symbol: String, resolved: Bool)] {
        [
            ("CGSNewRegionWithRect", fnNewRegionWithRect != nil),
            ("SLSNewWindow", fnNewWindow != nil),
            ("SLSReleaseWindow", fnReleaseWindow != nil),
            ("SLWindowContextCreate", fnWindowContextCreate != nil),
            ("SLSSetWindowResolution", fnSetWindowResolution != nil),
            ("SLSSetWindowShape", fnSetWindowShape != nil),
            ("SLSFlushWindowContentRegion", fnFlushWindowContentRegion != nil),
            ("SLSTransactionCreate", fnTransactionCreate != nil),
            ("SLSTransactionCommit", fnTransactionCommit != nil),
            ("SLSTransactionMoveWindowWithGroup", fnTransactionMoveWindowWithGroup != nil),
            ("SLSTransactionSetWindowTransform", fnTransactionSetWindowTransform != nil),
            ("SLSTransactionSetWindowLevel", fnTransactionSetWindowLevel != nil),
            ("SLSTransactionOrderWindow", fnTransactionOrderWindow != nil),
        ]
    }

    func makeRegion(rect: CGRect) -> CFTypeRef? {
        guard let fn = fnNewRegionWithRect else { return nil }
        var mutableRect = rect
        var region: Unmanaged<CFTypeRef>?
        guard fn(&mutableRect, &region) == .success else { return nil }
        return region?.takeRetainedValue()
    }

    func allocateSurface(size: CGSize, backingScale: Double) -> (windowID: UInt32, context: CGContext)? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              backingScale.isFinite, backingScale > 0,
              let newWindow = fnNewWindow,
              let releaseWindow = fnReleaseWindow,
              let setResolution = fnSetWindowResolution,
              let createContext = fnWindowContextCreate,
              let region = makeRegion(rect: CGRect(origin: .zero, size: size)) else {
            return nil
        }

        let cid = bridge.connectionID
        var windowID: UInt32 = 0
        guard newWindow(
            cid,
            Constants.bufferedBackingStore,
            Constants.offscreenSpawnX,
            Constants.offscreenSpawnY,
            region,
            &windowID
        ) == .success, windowID != 0 else {
            return nil
        }

        guard setResolution(cid, windowID, backingScale) == .success else {
            _ = releaseWindow(cid, windowID)
            return nil
        }

        applySurfaceTags(to: windowID, clearZeroMask: true)
        _ = fnSetWindowOpacity?(cid, windowID, false)
        _ = fnWindowSetShadowProperties?(windowID, [Constants.shadowDensityKey: 0] as CFDictionary)

        guard let context = createContext(cid, windowID, nil)?.takeRetainedValue() else {
            _ = releaseWindow(cid, windowID)
            return nil
        }
        context.interpolationQuality = .none
        return (windowID, context)
    }

    func releaseWindow(_ windowID: UInt32) {
        _ = fnReleaseWindow?(bridge.connectionID, windowID)
    }

    func disableUpdate() -> Bool {
        guard let disable = fnDisableUpdate, fnReenableUpdate != nil else { return false }
        return disable(bridge.connectionID) == .success
    }

    func reenableUpdate() {
        _ = fnReenableUpdate?(bridge.connectionID)
    }

    func freezeWindow(_ windowID: UInt32) -> Bool {
        guard let freeze = fnWindowFreezeWithOptions, fnWindowThaw != nil else { return false }
        return freeze(bridge.connectionID, windowID, nil) == .success
    }

    func thawWindow(_ windowID: UInt32) {
        _ = fnWindowThaw?(bridge.connectionID, windowID)
    }

    func flushWindow(_ windowID: UInt32) -> Bool {
        guard let flush = fnFlushWindowContentRegion else { return false }
        return flush(bridge.connectionID, windowID, nil) == .success
    }

    func reshapeWindow(_ windowID: UInt32, origin: CGPoint, size: CGSize) -> Bool {
        let originX = Float(origin.x)
        let originY = Float(origin.y)
        guard originX.isFinite, originY.isFinite,
              size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              let setShape = fnSetWindowShape,
              let region = makeRegion(rect: CGRect(origin: .zero, size: size)) else {
            return false
        }
        return setShape(bridge.connectionID, windowID, originX, originY, region) == .success
    }

    func commitPlacement(windowID: UInt32, placement: BorderPlacement) -> Bool {
        let cid = bridge.connectionID
        guard placement.origin.x.isFinite, placement.origin.y.isFinite,
              let createTransaction = fnTransactionCreate,
              let moveWindow = fnTransactionMoveWindowWithGroup,
              let setTransform = fnTransactionSetWindowTransform,
              let setLevel = fnTransactionSetWindowLevel,
              let orderWindow = fnTransactionOrderWindow,
              let commitTransaction = fnTransactionCommit,
              let transaction = createTransaction(cid)?.takeRetainedValue() else {
            return false
        }

        let orderMode = (placement.order == .below) ? Constants.orderBelow : Constants.orderAbove
        // Pair screen-space origin placement with the inverse transform so the window's
        // backing-store coordinates stay rooted at (0, 0) across pure move updates.
        let inverseOrigin = CGAffineTransform(translationX: -placement.origin.x, y: -placement.origin.y)
        moveWindow(transaction, windowID, placement.origin)
        setTransform(transaction, windowID, 0, 0, inverseOrigin)
        setLevel(transaction, windowID, placement.windowLevel)
        orderWindow(transaction, windowID, orderMode, placement.anchorWindowID)
        commitTransaction(transaction, 0)
        applySurfaceTags(to: windowID, clearZeroMask: false)
        return true
    }

    func orderOutWindow(_ windowID: UInt32) {
        let cid = bridge.connectionID
        if let createTransaction = fnTransactionCreate,
           let orderWindow = fnTransactionOrderWindow,
           let commitTransaction = fnTransactionCommit,
           let transaction = createTransaction(cid)?.takeRetainedValue() {
            orderWindow(transaction, windowID, Constants.orderOut, 0)
            commitTransaction(transaction, 0)
            return
        }
        _ = bridge.orderWindow(windowID, mode: Constants.orderOut, relativeTo: 0)
    }

    private func applySurfaceTags(to windowID: UInt32, clearZeroMask: Bool) {
        let cid = bridge.connectionID
        var setTags = Constants.surfaceTagMask
        _ = fnSetWindowTags?(cid, windowID, &setTags, Constants.tagBitWidth)
        if clearZeroMask {
            var clearTags: UInt64 = 0
            _ = fnClearWindowTags?(cid, windowID, &clearTags, Constants.tagBitWidth)
        }
    }
}

/// Live SkyLight overlay surface managed by `FocusBorderController`.
final class SkyLightBorderSurface: BorderSurfaceHandle {
    private let api: SkyLightBorderAPI
    private let bridge: SkyLightBridge
    private var windowID: UInt32
    private var isFrozen = false

    private(set) var canvasSize: CGSize
    let backingScale: Double
    private(set) var drawingContext: CGContext?

    init(
        windowID: UInt32,
        canvasSize: CGSize,
        backingScale: Double,
        context: CGContext,
        api: SkyLightBorderAPI,
        bridge: SkyLightBridge
    ) {
        self.windowID = windowID
        self.canvasSize = canvasSize
        self.backingScale = backingScale
        self.drawingContext = context
        self.api = api
        self.bridge = bridge
    }

    deinit {
        invalidate()
    }

    func moveToSpace(_ spaceID: UInt64) -> Bool {
        guard windowID != 0, bridge.moveWindowsToManagedSpace([windowID], spaceID: spaceID) else {
            return false
        }
        return bridge.copySpacesForWindow(windowID).contains(spaceID)
    }

    func reshape(origin: CGPoint, size: CGSize) -> Bool {
        guard windowID != 0 else { return false }
        guard api.reshapeWindow(windowID, origin: origin, size: size) else { return false }
        canvasSize = size
        return true
    }

    func freeze() {
        guard windowID != 0, !isFrozen else { return }
        isFrozen = api.freezeWindow(windowID)
    }

    func thaw() {
        guard windowID != 0, isFrozen else { return }
        isFrozen = false
        api.thawWindow(windowID)
    }

    func flush() -> Bool {
        guard windowID != 0 else { return false }
        return api.flushWindow(windowID)
    }

    func commitPlacement(_ placement: BorderPlacement) -> Bool {
        guard windowID != 0 else { return false }
        return api.commitPlacement(windowID: windowID, placement: placement)
    }

    func hide() {
        guard windowID != 0 else { return }
        api.orderOutWindow(windowID)
    }

    func invalidate() {
        guard windowID != 0 else { return }
        let releasedID = windowID
        windowID = 0
        isFrozen = false
        drawingContext = nil
        api.releaseWindow(releasedID)
    }
}

/// macOS SkyLight implementation of `BorderCompositorBackend`.
final class SkyLightBorderCompositor: BorderCompositorBackend {
    private let bridge: SkyLightBridge
    private let api: SkyLightBorderAPI

    init(bridge: SkyLightBridge = .shared, api: SkyLightBorderAPI = .shared) {
        self.bridge = bridge
        self.api = api
    }

    func windowBounds(for windowID: UInt32) -> CGRect? {
        bridge.getWindowBounds(windowID)
    }

    func windowCornerRadius(for windowID: UInt32) -> CGFloat? {
        bridge.windowCornerRadius(windowID)
    }

    func windowSpace(for windowID: UInt32) -> BorderSpaceLookup {
        guard bridge.supportsWindowSpaceMigration else { return .unsupported }
        let spaces = bridge.copySpacesForWindow(windowID).filter { $0 != 0 }
        guard let first = spaces.first else { return .unavailable }
        if spaces.count == 1 {
            return .space(first)
        }
        // Sticky windows belong to multiple Spaces; prefer the focused or visible display Space.
        if let active = bridge.activeSpace(), spaces.contains(active) {
            return .space(active)
        }
        let visibleSpaces = currentVisibleSpaces()
        if let visible = spaces.first(where: { visibleSpaces.contains($0) }) {
            return .space(visible)
        }
        return .space(first)
    }

    private func currentVisibleSpaces() -> Set<UInt64> {
        var visible = Set<UInt64>()
        for display in bridge.copyManagedDisplaySpaces() {
            guard let current = display["Current Space"] as? [String: Any] else { continue }
            let id = (current["id64"] as? NSNumber)?.uint64Value
                ?? (current["ManagedSpaceID"] as? NSNumber)?.uint64Value
                ?? 0
            if id != 0 {
                visible.insert(id)
            }
        }
        return visible
    }

    func windowLevel(for windowID: UInt32) -> Int32? {
        bridge.getWindowLevel(windowID)
    }

    func createSurface(size: CGSize, backingScale: Double) -> BorderSurfaceHandle? {
        guard let allocated = api.allocateSurface(size: size, backingScale: backingScale) else {
            return nil
        }
        return SkyLightBorderSurface(
            windowID: allocated.windowID,
            canvasSize: size,
            backingScale: backingScale,
            context: allocated.context,
            api: api,
            bridge: bridge
        )
    }

    func performAtomicUpdate(_ body: () -> Void) {
        if api.disableUpdate() {
            defer { api.reenableUpdate() }
            body()
        } else {
            body()
        }
    }
}
