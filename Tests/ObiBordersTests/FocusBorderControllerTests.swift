import CoreGraphics
import ObiBorders
import ObiWMCore
import XCTest

private final class RecordingBorderSurface: BorderSurfaceHandle {
    let id: Int
    var canvasSize: CGSize
    let backingScale: Double
    var drawingContext: CGContext?
    var reshapeSucceeds = true
    var moveToSpaceSucceeds = true
    var flushSucceeds = true
    var commitPlacementSucceeds = true

    private let record: (String) -> Void
    private let buffer: UnsafeMutableRawPointer?

    init(id: Int, size: CGSize, backingScale: Double, hasContext: Bool = true, record: @escaping (String) -> Void) {
        self.id = id
        self.canvasSize = size
        self.backingScale = backingScale
        self.record = record

        if hasContext {
            let w = max(1, Int(ceil(size.width)))
            let h = max(1, Int(ceil(size.height)))
            let buf = UnsafeMutableRawPointer.allocate(byteCount: w * h * 4, alignment: 16)
            buf.initializeMemory(as: UInt8.self, repeating: 0, count: w * h * 4)
            self.buffer = buf
            self.drawingContext = CGContext(
                data: buf,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        } else {
            self.buffer = nil
            self.drawingContext = nil
        }
    }

    deinit {
        buffer?.deallocate()
    }

    func moveToSpace(_ spaceID: UInt64) -> Bool {
        record("surface(\(id)).moveToSpace(\(spaceID))")
        return moveToSpaceSucceeds
    }

    func reshape(origin: CGPoint, size: CGSize) -> Bool {
        record("surface(\(id)).reshape(\(Int(origin.x)),\(Int(origin.y)),\(Int(size.width))x\(Int(size.height)))")
        if reshapeSucceeds {
            canvasSize = size
        }
        return reshapeSucceeds
    }

    func freeze() { record("surface(\(id)).freeze") }
    func thaw() { record("surface(\(id)).thaw") }

    func flush() -> Bool {
        record("surface(\(id)).flush")
        return flushSucceeds
    }

    func commitPlacement(_ placement: BorderPlacement) -> Bool {
        record(
            "surface(\(id)).commit(origin:\(Int(placement.origin.x)),\(Int(placement.origin.y)),level:\(placement.windowLevel),order:\(placement.order.rawValue),anchor:\(placement.anchorWindowID))"
        )
        return commitPlacementSucceeds
    }

    func hide() { record("surface(\(id)).hide") }
    func invalidate() { record("surface(\(id)).invalidate") }
}

private final class RecordingBorderCompositor: BorderCompositorBackend {
    var boundsByWindow: [UInt32: CGRect] = [:]
    var cornerRadiusByWindow: [UInt32: CGFloat?] = [:]
    var defaultCornerRadius: CGFloat? = 9.0
    var spaceByWindow: [UInt32: BorderSpaceLookup] = [:]
    var defaultSpaceLookup: BorderSpaceLookup = .unsupported
    var levelByWindow: [UInt32: Int32] = [:]
    var failCreateSurface = false
    var nextSurfaceReshapeSucceeds = true

    private(set) var events: [String] = []
    private(set) var createdSurfaces: [RecordingBorderSurface] = []
    private(set) var radiusQueryCount = 0
    private(set) var boundsQueryCount = 0

    func clearEvents() {
        events.removeAll()
    }

    func windowBounds(for windowID: UInt32) -> CGRect? {
        boundsQueryCount += 1
        events.append("query.bounds(\(windowID))")
        return boundsByWindow[windowID]
    }

    func windowCornerRadius(for windowID: UInt32) -> CGFloat? {
        radiusQueryCount += 1
        events.append("query.radius(\(windowID))")
        if let entry = cornerRadiusByWindow[windowID] {
            return entry
        }
        return defaultCornerRadius
    }

    func windowSpace(for windowID: UInt32) -> BorderSpaceLookup {
        spaceByWindow[windowID] ?? defaultSpaceLookup
    }

    func windowLevel(for windowID: UInt32) -> Int32? {
        levelByWindow[windowID]
    }

    func createSurface(size: CGSize, backingScale: Double) -> BorderSurfaceHandle? {
        events.append("createSurface(\(Int(size.width))x\(Int(size.height)),scale:\(Int(backingScale)))")
        if failCreateSurface { return nil }
        let surface = RecordingBorderSurface(
            id: createdSurfaces.count + 1,
            size: size,
            backingScale: backingScale
        ) { [weak self] event in
            self?.events.append(event)
        }
        surface.reshapeSucceeds = nextSurfaceReshapeSucceeds
        createdSurfaces.append(surface)
        return surface
    }

    func performAtomicUpdate(_ body: () -> Void) {
        events.append("atomic.begin")
        defer { events.append("atomic.end") }
        body()
    }
}

final class FocusBorderControllerTests: XCTestCase {
    private let syncExecutor: FocusBorderController.Executor = { $0() }

    private func makeConfig(
        enabled: Bool = true,
        color: UInt32 = 0xffe1e3e4,
        width: Double = 5.0,
        radius: Double? = nil,
        style: BorderStyle = .round,
        order: BorderOrder = .below,
        hidpi: Bool = true
    ) -> BordersConfig {
        BordersConfig(
            enabled: enabled,
            activeColor: color,
            width: width,
            radius: radius,
            style: style,
            order: order,
            hidpi: hidpi
        )
    }

    func testDisabledOrMissingTargetDoesNotCreateSurface() {
        let compositor = RecordingBorderCompositor()
        let controller = FocusBorderController(compositor: compositor, execute: syncExecutor)

        controller.update(targetWindowID: 42, frame: Frame(x: 10, y: 20, w: 300, h: 200), config: makeConfig(enabled: false))
        controller.update(targetWindowID: nil, frame: Frame(x: 10, y: 20, w: 300, h: 200), config: makeConfig(enabled: true))
        controller.update(targetWindowID: 0, frame: Frame(x: 10, y: 20, w: 300, h: 200), config: makeConfig(enabled: true))
        controller.update(targetWindowID: -5, frame: Frame(x: 10, y: 20, w: 300, h: 200), config: makeConfig(enabled: true))
        controller.hide()

        XCTAssertTrue(compositor.createdSurfaces.isEmpty)
        XCTAssertTrue(compositor.events.isEmpty)
    }

    func testInitialShowCreatesSurfaceSyncsSpaceDrawsAndCommitsWithoutFreeze() {
        let compositor = RecordingBorderCompositor()
        compositor.cornerRadiusByWindow[101] = 12
        compositor.spaceByWindow[101] = .space(77)
        compositor.levelByWindow[101] = 3
        let controller = FocusBorderController(compositor: compositor, execute: syncExecutor)

        controller.update(
            targetWindowID: 101,
            frame: Frame(x: 100, y: 200, w: 600, h: 400),
            config: makeConfig(width: 5, order: .below, hidpi: true)
        )

        XCTAssertEqual(compositor.events, [
            "query.radius(101)",
            "createSurface(626x426,scale:2)",
            "surface(1).moveToSpace(77)",
            "surface(1).flush",
            "surface(1).commit(origin:87,187,level:3,order:below,anchor:101)",
        ])
    }

    func testPrefersAXFrameAndFallsBackToWindowServerBounds() {
        let compositor = RecordingBorderCompositor()
        compositor.boundsByWindow[55] = CGRect(x: 50, y: 60, width: 400, height: 300)
        compositor.spaceByWindow[55] = .space(10)
        var retries: [() -> Void] = []
        let controller = FocusBorderController(
            compositor: compositor,
            execute: syncExecutor,
            scheduleRetry: { _, work in retries.append(work) }
        )

        // Valid AX frame avoids querying WindowServer bounds.
        controller.update(targetWindowID: 55, frame: Frame(x: 10, y: 20, w: 500, h: 350), config: makeConfig())
        XCTAssertEqual(compositor.boundsQueryCount, 0)
        XCTAssertEqual(compositor.createdSurfaces.first?.canvasSize, CGSize(width: 526, height: 376))

        // Nil or degenerate AX frame falls back to WindowServer bounds.
        compositor.clearEvents()
        controller.update(targetWindowID: 55, frame: nil, config: makeConfig())
        XCTAssertEqual(compositor.boundsQueryCount, 1)
        XCTAssertEqual(compositor.createdSurfaces.first?.canvasSize, CGSize(width: 426, height: 326))

        // Missing both AX frame and WindowServer bounds hides and schedules retry.
        compositor.boundsByWindow[55] = nil
        compositor.clearEvents()
        controller.update(targetWindowID: 55, frame: Frame(x: 0, y: 0, w: 0, h: 0), config: makeConfig())
        XCTAssertEqual(compositor.events, ["query.bounds(55)", "surface(1).hide"])
        XCTAssertEqual(retries.count, 1)

        // When WindowServer bounds recover, the retry places the border without a new update().
        compositor.boundsByWindow[55] = CGRect(x: 50, y: 60, width: 400, height: 300)
        compositor.clearEvents()
        retries.removeFirst()()
        XCTAssertEqual(compositor.events, [
            "query.bounds(55)",
            "query.radius(55)",
            "surface(1).commit(origin:37,47,level:0,order:below,anchor:55)",
        ])
    }

    func testMoveOnlyFastPathSkipsFreezeReshapeAndRedraw() {
        let compositor = RecordingBorderCompositor()
        compositor.spaceByWindow[10] = .space(5)
        let controller = FocusBorderController(compositor: compositor, execute: syncExecutor)

        controller.update(targetWindowID: 10, frame: Frame(x: 100, y: 100, w: 400, h: 300), config: makeConfig())
        compositor.clearEvents()

        controller.update(targetWindowID: 10, frame: Frame(x: 240, y: 180, w: 400, h: 300), config: makeConfig())

        XCTAssertEqual(compositor.events, [
            "surface(1).commit(origin:227,167,level:0,order:below,anchor:10)",
        ])
    }

    func testResizeRunsBalancedAtomicFreezeReshapeFlushThawCommit() {
        let compositor = RecordingBorderCompositor()
        compositor.spaceByWindow[10] = .space(5)
        let controller = FocusBorderController(compositor: compositor, execute: syncExecutor)

        controller.update(targetWindowID: 10, frame: Frame(x: 100, y: 100, w: 400, h: 300), config: makeConfig())
        compositor.clearEvents()

        controller.update(targetWindowID: 10, frame: Frame(x: 100, y: 100, w: 500, h: 350), config: makeConfig())

        XCTAssertEqual(compositor.events, [
            "atomic.begin",
            "surface(1).freeze",
            "surface(1).reshape(87,87,526x376)",
            "surface(1).flush",
            "surface(1).thaw",
            "surface(1).commit(origin:87,87,level:0,order:below,anchor:10)",
            "atomic.end",
        ])
    }

    func testVisualConfigChangeRedrawsWithoutFreezeAndOrderChangeSkipsRedraw() {
        let compositor = RecordingBorderCompositor()
        compositor.spaceByWindow[10] = .space(5)
        let controller = FocusBorderController(compositor: compositor, execute: syncExecutor)

        controller.update(targetWindowID: 10, frame: Frame(x: 100, y: 100, w: 400, h: 300), config: makeConfig(color: 0xff111111, order: .below))
        compositor.clearEvents()

        // Order-only change updates stacking order without redrawing pixels.
        controller.update(targetWindowID: 10, frame: Frame(x: 100, y: 100, w: 400, h: 300), config: makeConfig(color: 0xff111111, order: .above))
        XCTAssertEqual(compositor.events, [
            "surface(1).commit(origin:87,87,level:0,order:above,anchor:10)",
        ])

        // Color change redraws and flushes without freezing or disabling updates.
        compositor.clearEvents()
        controller.update(targetWindowID: 10, frame: Frame(x: 100, y: 100, w: 400, h: 300), config: makeConfig(color: 0xff22cc44, order: .above))
        XCTAssertEqual(compositor.events, [
            "surface(1).flush",
            "surface(1).commit(origin:87,87,level:0,order:above,anchor:10)",
        ])
    }

    func testCornerRadiusCachingFallbackAndExplicitOverride() {
        let compositor = RecordingBorderCompositor()
        compositor.cornerRadiusByWindow[1] = 14
        compositor.cornerRadiusByWindow[2] = .some(nil) // falls back to 9pt without caching
        let controller = FocusBorderController(compositor: compositor, execute: syncExecutor)

        // Window 1 queried once, then cached across moves.
        controller.update(targetWindowID: 1, frame: Frame(x: 0, y: 0, w: 200, h: 200), config: makeConfig(radius: nil))
        controller.update(targetWindowID: 1, frame: Frame(x: 20, y: 20, w: 200, h: 200), config: makeConfig(radius: nil))
        XCTAssertEqual(compositor.radiusQueryCount, 1)

        // Switching to explicit radius and back to nil re-queries the native radius.
        controller.update(targetWindowID: 1, frame: Frame(x: 20, y: 20, w: 200, h: 200), config: makeConfig(radius: 4))
        XCTAssertEqual(compositor.radiusQueryCount, 1)
        controller.update(targetWindowID: 1, frame: Frame(x: 20, y: 20, w: 200, h: 200), config: makeConfig(radius: nil))
        XCTAssertEqual(compositor.radiusQueryCount, 2)

        // Switching to window 2 queries again and falls back to 9pt without caching the fallback.
        compositor.clearEvents()
        controller.update(targetWindowID: 2, frame: Frame(x: 0, y: 0, w: 21, h: 21), config: makeConfig(radius: nil))
        XCTAssertEqual(compositor.radiusQueryCount, 3)
        XCTAssertEqual(compositor.events, ["query.radius(2)", "surface(1).hide"])

        // When window 2 grows to 22x22 and still returns nil, fallback is used without caching.
        controller.update(targetWindowID: 2, frame: Frame(x: 0, y: 0, w: 22, h: 22), config: makeConfig(radius: nil))
        XCTAssertEqual(compositor.radiusQueryCount, 4)

        // Once native radius lookup succeeds, it is adopted and cached for subsequent moves.
        compositor.cornerRadiusByWindow[2] = 6
        controller.update(targetWindowID: 2, frame: Frame(x: 5, y: 5, w: 22, h: 22), config: makeConfig(radius: nil))
        controller.update(targetWindowID: 2, frame: Frame(x: 10, y: 10, w: 22, h: 22), config: makeConfig(radius: nil))
        XCTAssertEqual(compositor.radiusQueryCount, 5)
    }

    func testHiDPIToggleRecreatesSurfaceAndSyncsSpace() {
        let compositor = RecordingBorderCompositor()
        compositor.spaceByWindow[10] = .space(33)
        let controller = FocusBorderController(compositor: compositor, execute: syncExecutor)

        controller.update(targetWindowID: 10, frame: Frame(x: 50, y: 50, w: 300, h: 200), config: makeConfig(hidpi: true))
        XCTAssertEqual(compositor.createdSurfaces.count, 1)
        compositor.clearEvents()

        controller.update(targetWindowID: 10, frame: Frame(x: 50, y: 50, w: 300, h: 200), config: makeConfig(hidpi: false))

        XCTAssertEqual(compositor.createdSurfaces.count, 2)
        XCTAssertEqual(compositor.events, [
            "surface(1).invalidate",
            "createSurface(326x226,scale:1)",
            "surface(2).moveToSpace(33)",
            "surface(2).flush",
            "surface(2).commit(origin:37,37,level:0,order:below,anchor:10)",
        ])
    }

    func testSpaceChangeMovesSurfaceOnlyWhenSpaceDiffers() {
        let compositor = RecordingBorderCompositor()
        compositor.spaceByWindow[10] = .space(11)
        let controller = FocusBorderController(compositor: compositor, execute: syncExecutor)

        controller.update(targetWindowID: 10, frame: Frame(x: 0, y: 0, w: 200, h: 200), config: makeConfig())
        compositor.clearEvents()

        // Same space: no moveToSpace call.
        controller.update(targetWindowID: 10, frame: Frame(x: 10, y: 0, w: 200, h: 200), config: makeConfig())
        XCTAssertFalse(compositor.events.contains { $0.contains("moveToSpace") })

        // Different space: moves surface once.
        compositor.spaceByWindow[10] = .space(22)
        compositor.clearEvents()
        controller.update(targetWindowID: 10, frame: Frame(x: 10, y: 0, w: 200, h: 200), config: makeConfig())
        XCTAssertEqual(compositor.events, [
            "surface(1).moveToSpace(22)",
            "surface(1).commit(origin:-3,-13,level:0,order:below,anchor:10)",
        ])
    }

    func testFailedReshapeThawsHidesDiscardsAndRetriesWithFreshSurface() {
        let compositor = RecordingBorderCompositor()
        var retries: [() -> Void] = []
        let controller = FocusBorderController(
            compositor: compositor,
            execute: syncExecutor,
            scheduleRetry: { _, work in retries.append(work) }
        )

        controller.update(targetWindowID: 10, frame: Frame(x: 0, y: 0, w: 200, h: 200), config: makeConfig())
        compositor.createdSurfaces[0].reshapeSucceeds = false
        compositor.clearEvents()

        controller.update(targetWindowID: 10, frame: Frame(x: 0, y: 0, w: 300, h: 250), config: makeConfig())

        XCTAssertEqual(compositor.events, [
            "atomic.begin",
            "surface(1).freeze",
            "surface(1).reshape(-13,-13,326x276)",
            "surface(1).thaw",
            "surface(1).hide",
            "atomic.end",
            "surface(1).invalidate",
        ])
        XCTAssertEqual(retries.count, 1)

        // Retry allocates a fresh surface at the new size and presents cleanly.
        compositor.clearEvents()
        retries.removeFirst()()
        XCTAssertEqual(compositor.createdSurfaces.count, 2)
        XCTAssertEqual(compositor.events, [
            "createSurface(326x276,scale:2)",
            "surface(2).flush",
            "surface(2).commit(origin:-13,-13,level:0,order:below,anchor:10)",
        ])
    }

    func testFailedPaintDiscardsBrokenSurfaceAndRetriesWithFreshSurface() {
        let compositor = RecordingBorderCompositor()
        var retries: [() -> Void] = []
        let controller = FocusBorderController(
            compositor: compositor,
            execute: syncExecutor,
            scheduleRetry: { _, work in retries.append(work) }
        )

        controller.update(targetWindowID: 10, frame: Frame(x: 0, y: 0, w: 200, h: 200), config: makeConfig(color: 0xff111111))
        compositor.createdSurfaces[0].drawingContext = nil
        compositor.clearEvents()

        // Same-size redraw with missing drawing context invalidates the broken surface and schedules retry.
        controller.update(targetWindowID: 10, frame: Frame(x: 0, y: 0, w: 200, h: 200), config: makeConfig(color: 0xff222222))
        XCTAssertEqual(compositor.events, ["surface(1).invalidate"])
        XCTAssertEqual(retries.count, 1)

        // Retry allocates a fresh surface with a valid context and presents cleanly.
        compositor.clearEvents()
        retries.removeFirst()()
        XCTAssertEqual(compositor.events, [
            "createSurface(226x226,scale:2)",
            "surface(2).flush",
            "surface(2).commit(origin:-13,-13,level:0,order:below,anchor:10)",
        ])

        // Resize with missing drawing context thaws, hides, discards, and retries.
        compositor.createdSurfaces[1].drawingContext = nil
        compositor.clearEvents()
        controller.update(targetWindowID: 10, frame: Frame(x: 0, y: 0, w: 260, h: 200), config: makeConfig(color: 0xff222222))
        XCTAssertEqual(compositor.events, [
            "atomic.begin",
            "surface(2).freeze",
            "surface(2).reshape(-13,-13,286x226)",
            "surface(2).thaw",
            "surface(2).hide",
            "atomic.end",
            "surface(2).invalidate",
        ])
        XCTAssertEqual(retries.count, 1)
    }

    func testFailedFlushDiscardsSurfaceAndFailedPlacementHidesAndRetries() {
        let compositor = RecordingBorderCompositor()
        var retries: [() -> Void] = []
        let controller = FocusBorderController(
            compositor: compositor,
            execute: syncExecutor,
            scheduleRetry: { _, work in retries.append(work) }
        )

        controller.update(targetWindowID: 10, frame: Frame(x: 0, y: 0, w: 200, h: 200), config: makeConfig(color: 0xff111111))
        compositor.createdSurfaces[0].flushSucceeds = false
        compositor.clearEvents()

        // Failed flush invalidates the surface so appearance is not cached as rendered.
        controller.update(targetWindowID: 10, frame: Frame(x: 0, y: 0, w: 200, h: 200), config: makeConfig(color: 0xff222222))
        XCTAssertEqual(compositor.events, ["surface(1).flush", "surface(1).invalidate"])
        XCTAssertEqual(retries.count, 1)

        // Retry allocates a fresh surface and succeeds.
        compositor.clearEvents()
        retries.removeFirst()()
        XCTAssertEqual(compositor.createdSurfaces.count, 2)
        XCTAssertEqual(compositor.events, [
            "createSurface(226x226,scale:2)",
            "surface(2).flush",
            "surface(2).commit(origin:-13,-13,level:0,order:below,anchor:10)",
        ])

        // Failed placement hides the healthy surface and schedules retry without invalidating it.
        compositor.createdSurfaces[1].commitPlacementSucceeds = false
        compositor.clearEvents()
        controller.update(targetWindowID: 10, frame: Frame(x: 15, y: 25, w: 200, h: 200), config: makeConfig(color: 0xff222222))
        XCTAssertEqual(compositor.events, [
            "surface(2).commit(origin:2,12,level:0,order:below,anchor:10)",
            "surface(2).hide",
        ])
        XCTAssertEqual(retries.count, 1)

        // When placement recovers, retry reuses surface 2 and commits cleanly.
        compositor.createdSurfaces[1].commitPlacementSucceeds = true
        compositor.clearEvents()
        retries.removeFirst()()
        XCTAssertEqual(compositor.events, [
            "surface(2).commit(origin:2,12,level:0,order:below,anchor:10)",
        ])
    }

    func testFailedSpaceMigrationHidesAndRetriesWithoutNewCallerUpdate() {
        let compositor = RecordingBorderCompositor()
        compositor.spaceByWindow[10] = .space(11)
        var retries: [() -> Void] = []
        let controller = FocusBorderController(
            compositor: compositor,
            execute: syncExecutor,
            scheduleRetry: { _, work in retries.append(work) }
        )

        controller.update(targetWindowID: 10, frame: Frame(x: 0, y: 0, w: 200, h: 200), config: makeConfig())
        compositor.spaceByWindow[10] = .space(22)
        compositor.createdSurfaces[0].moveToSpaceSucceeds = false
        compositor.clearEvents()

        controller.update(targetWindowID: 10, frame: Frame(x: 10, y: 10, w: 200, h: 200), config: makeConfig())
        XCTAssertEqual(compositor.events, [
            "surface(1).moveToSpace(22)",
            "surface(1).hide",
        ])
        XCTAssertEqual(retries.count, 1)

        // When space migration succeeds, the scheduled retry places the border without a new update().
        compositor.createdSurfaces[0].moveToSpaceSucceeds = true
        compositor.clearEvents()
        retries.removeFirst()()
        XCTAssertEqual(compositor.events, [
            "query.radius(10)",
            "surface(1).moveToSpace(22)",
            "surface(1).commit(origin:-3,-3,level:0,order:below,anchor:10)",
        ])
        XCTAssertTrue(retries.isEmpty)
    }

    func testUnavailableSpaceHidesAndRetriesEvenOnFirstPresentation() {
        let compositor = RecordingBorderCompositor()
        compositor.defaultSpaceLookup = .unavailable
        var retries: [() -> Void] = []
        let controller = FocusBorderController(
            compositor: compositor,
            execute: syncExecutor,
            scheduleRetry: { _, work in retries.append(work) }
        )

        // First presentation when space lookup is transiently unavailable hides and schedules retry.
        controller.update(targetWindowID: 20, frame: Frame(x: 30, y: 40, w: 200, h: 200), config: makeConfig())
        XCTAssertEqual(compositor.events, [
            "query.radius(20)",
            "createSurface(226x226,scale:2)",
            "surface(1).hide",
        ])
        XCTAssertEqual(retries.count, 1)

        // Exhaust bounded retries while lookup remains unavailable.
        for _ in 0..<FocusBorderController.maxRetryAttempts {
            let work = retries.removeFirst()
            work()
        }
        XCTAssertTrue(retries.isEmpty, "retries must stop after maxRetryAttempts")
        XCTAssertFalse(compositor.events.contains { $0.contains(".commit(") })
    }

    func testFailedSurfaceCreationRetriesUntilAllocationSucceeds() {
        let compositor = RecordingBorderCompositor()
        compositor.failCreateSurface = true
        compositor.spaceByWindow[10] = .space(5)
        var retries: [() -> Void] = []
        let controller = FocusBorderController(
            compositor: compositor,
            execute: syncExecutor,
            scheduleRetry: { _, work in retries.append(work) }
        )

        controller.update(targetWindowID: 10, frame: Frame(x: 10, y: 20, w: 200, h: 200), config: makeConfig())
        XCTAssertEqual(retries.count, 1)
        XCTAssertTrue(compositor.createdSurfaces.isEmpty)

        compositor.failCreateSurface = false
        compositor.clearEvents()
        retries.removeFirst()()
        XCTAssertEqual(compositor.createdSurfaces.count, 1)
        XCTAssertEqual(compositor.events, [
            "query.radius(10)",
            "createSurface(226x226,scale:2)",
            "surface(1).moveToSpace(5)",
            "surface(1).flush",
            "surface(1).commit(origin:-3,7,level:0,order:below,anchor:10)",
        ])
    }

    func testNewerUpdateCancelsPendingRetry() {
        let compositor = RecordingBorderCompositor()
        compositor.spaceByWindow[10] = .space(11)
        compositor.spaceByWindow[20] = .unavailable
        var retries: [() -> Void] = []
        let controller = FocusBorderController(
            compositor: compositor,
            execute: syncExecutor,
            scheduleRetry: { _, work in retries.append(work) }
        )

        controller.update(targetWindowID: 10, frame: Frame(x: 0, y: 0, w: 200, h: 200), config: makeConfig())
        controller.update(targetWindowID: 20, frame: Frame(x: 30, y: 40, w: 200, h: 200), config: makeConfig())
        XCTAssertEqual(retries.count, 1)

        // A newer hide() invalidates the pending retry for window 20.
        controller.hide()
        compositor.spaceByWindow[20] = .space(22)
        compositor.clearEvents()

        retries.removeFirst()()
        XCTAssertTrue(compositor.events.isEmpty)
    }

    func testDeinitInvalidatesActiveSurfaceThroughExecutor() {
        let compositor = RecordingBorderCompositor()
        var pending: [() -> Void] = []
        do {
            let controller = FocusBorderController(compositor: compositor) { work in
                pending.append(work)
            }
            controller.update(targetWindowID: 10, frame: Frame(x: 0, y: 0, w: 200, h: 200), config: makeConfig())
            pending.removeFirst()()
            compositor.clearEvents()
        }
        // Invalidation was scheduled through the executor rather than called directly in deinit.
        XCTAssertTrue(compositor.events.isEmpty)
        XCTAssertEqual(pending.count, 1)
        pending.removeFirst()()
        XCTAssertEqual(compositor.events, ["surface(1).invalidate"])
    }

    func testCustomExecutorReceivesUpdateAndHideClosures() {
        let compositor = RecordingBorderCompositor()
        var pending: [() -> Void] = []
        let controller = FocusBorderController(compositor: compositor) { work in
            pending.append(work)
        }

        controller.update(targetWindowID: 10, frame: Frame(x: 0, y: 0, w: 200, h: 200), config: makeConfig())
        controller.hide()
        XCTAssertEqual(pending.count, 2)
        XCTAssertTrue(compositor.events.isEmpty)

        pending.forEach { $0() }
        XCTAssertTrue(compositor.events.contains("createSurface(226x226,scale:2)"))
        XCTAssertEqual(compositor.events.last, "surface(1).hide")
    }
}
