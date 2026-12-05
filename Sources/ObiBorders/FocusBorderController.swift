import CoreGraphics
import Foundation
import ObiWMCore

/// Manages the lifecycle, geometry, drawing, and placement of the active-window focus border.
/// Conforms to `BorderPresenter` so `WMController` can drive it from the WM thread while
/// compositor mutations execute on the main thread.
public final class FocusBorderController: BorderPresenter {
    public typealias Executor = (@escaping () -> Void) -> Void
    public typealias RetryScheduler = (TimeInterval, @escaping () -> Void) -> Void

    public static let maxRetryAttempts = 3
    public static let retryDelay: TimeInterval = 0.05

    public static let mainThreadExecutor: Executor = { work in
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    public static let mainThreadRetryScheduler: RetryScheduler = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private let compositor: BorderCompositorBackend
    private let execute: Executor
    private let scheduleRetry: RetryScheduler

    private var activeSurface: BorderSurfaceHandle?
    private var currentSpaceID: UInt64?
    private var renderedAppearance: BorderAppearance?
    private var cachedWindowRadius: (windowID: UInt32, radius: CGFloat)?
    private var requestGeneration: UInt64 = 0

    public init(
        compositor: BorderCompositorBackend,
        execute: @escaping Executor = FocusBorderController.mainThreadExecutor,
        scheduleRetry: @escaping RetryScheduler = FocusBorderController.mainThreadRetryScheduler
    ) {
        self.compositor = compositor
        self.execute = execute
        self.scheduleRetry = scheduleRetry
    }

    deinit {
        if let surface = activeSurface {
            execute { surface.invalidate() }
        }
    }

    public func update(targetWindowID: Int?, frame: Frame?, config: BordersConfig) {
        execute { [weak self] in
            guard let self else { return }
            self.requestGeneration &+= 1
            self.reconcile(
                targetWindowID: targetWindowID,
                preferredFrame: frame,
                config: config,
                generation: self.requestGeneration,
                attempt: 0
            )
        }
    }

    public func hide() {
        execute { [weak self] in
            guard let self else { return }
            self.requestGeneration &+= 1
            self.hideActiveSurface()
        }
    }

    private func hideActiveSurface() {
        activeSurface?.hide()
        cachedWindowRadius = nil
    }

    private func reconcile(
        targetWindowID: Int?,
        preferredFrame: Frame?,
        config: BordersConfig,
        generation: UInt64,
        attempt: Int
    ) {
        guard config.enabled,
              let rawTargetID = targetWindowID,
              rawTargetID > 0,
              let targetID = UInt32(exactly: rawTargetID) else {
            hideActiveSurface()
            return
        }

        guard let targetFrame = resolveTargetFrame(targetID: targetID, preferredFrame: preferredFrame) else {
            hideActiveSurface()
            scheduleRetryIfAllowed(
                generation: generation,
                attempt: attempt,
                targetWindowID: rawTargetID,
                preferredFrame: preferredFrame,
                config: config
            )
            return
        }

        let cornerRadius = resolveCornerRadius(targetID: targetID, explicitRadius: config.radius)
        guard let layout = BorderLayout.compute(
            targetFrame: targetFrame,
            strokeWidth: config.width,
            cornerRadius: cornerRadius
        ) else {
            hideActiveSurface()
            return
        }

        let backingScale = config.hidpi ? 2.0 : 1.0
        guard let surface = ensureSurface(size: layout.canvasSize, backingScale: backingScale) else {
            hideActiveSurface()
            scheduleRetryIfAllowed(
                generation: generation,
                attempt: attempt,
                targetWindowID: rawTargetID,
                preferredFrame: preferredFrame,
                config: config
            )
            return
        }

        guard syncSpaceIfNeeded(surface: surface, targetID: targetID) else {
            hideActiveSurface()
            scheduleRetryIfAllowed(
                generation: generation,
                attempt: attempt,
                targetWindowID: rawTargetID,
                preferredFrame: preferredFrame,
                config: config
            )
            return
        }

        let color = BorderColor(argb: config.activeColor)
        let appearance = BorderAppearance(layout: layout, style: config.style, color: color)
        let placement = BorderPlacement(
            origin: layout.surfaceOrigin,
            windowLevel: compositor.windowLevel(for: targetID) ?? 0,
            order: config.order,
            anchorWindowID: targetID
        )

        let presented = paintAndPlace(
            surface: surface,
            layout: layout,
            appearance: appearance,
            style: config.style,
            color: color,
            placement: placement
        )
        if !presented {
            scheduleRetryIfAllowed(
                generation: generation,
                attempt: attempt,
                targetWindowID: rawTargetID,
                preferredFrame: preferredFrame,
                config: config
            )
        }
    }

    /// Prefers the controller's AX frame when valid because WindowServer bounds lag
    /// immediately after a tiling relayout; falls back to WindowServer bounds otherwise.
    private func resolveTargetFrame(targetID: UInt32, preferredFrame: Frame?) -> CGRect? {
        if let frame = preferredFrame {
            let rect = CGRect(x: frame.x, y: frame.y, width: frame.w, height: frame.h)
            if isValidTargetRect(rect) {
                return rect
            }
        }
        if let compositorRect = compositor.windowBounds(for: targetID), isValidTargetRect(compositorRect) {
            return compositorRect
        }
        return nil
    }

    private func isValidTargetRect(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite
            && rect.origin.y.isFinite
            && rect.size.width.isFinite
            && rect.size.height.isFinite
            && rect.size.width > BorderMetrics.minimumTargetDimension
            && rect.size.height > BorderMetrics.minimumTargetDimension
    }

    private func resolveCornerRadius(targetID: UInt32, explicitRadius: Double?) -> CGFloat {
        if let explicit = explicitRadius {
            cachedWindowRadius = nil
            guard explicit.isFinite else { return BorderMetrics.fallbackCornerRadius }
            return CGFloat(max(0, explicit))
        }
        if let cached = cachedWindowRadius, cached.windowID == targetID {
            return cached.radius
        }
        if let queried = compositor.windowCornerRadius(for: targetID), queried.isFinite, queried > 0 {
            cachedWindowRadius = (windowID: targetID, radius: queried)
            return queried
        }
        cachedWindowRadius = nil
        return BorderMetrics.fallbackCornerRadius
    }

    private func discardActiveSurface() {
        activeSurface?.invalidate()
        activeSurface = nil
        currentSpaceID = nil
        renderedAppearance = nil
    }

    private func ensureSurface(size: CGSize, backingScale: Double) -> BorderSurfaceHandle? {
        if let existing = activeSurface, existing.backingScale != backingScale {
            discardActiveSurface()
        }
        if let existing = activeSurface {
            return existing
        }
        guard let created = compositor.createSurface(size: size, backingScale: backingScale) else {
            return nil
        }
        activeSurface = created
        currentSpaceID = nil
        renderedAppearance = nil
        return created
    }

    private func syncSpaceIfNeeded(surface: BorderSurfaceHandle, targetID: UInt32) -> Bool {
        switch compositor.windowSpace(for: targetID) {
        case .unsupported:
            return true
        case .unavailable:
            return false
        case .space(let spaceID):
            guard spaceID != 0 else { return false }
            if spaceID == currentSpaceID {
                return true
            }
            guard surface.moveToSpace(spaceID) else {
                return false
            }
            currentSpaceID = spaceID
            return true
        }
    }

    private func paintAndPlace(
        surface: BorderSurfaceHandle,
        layout: BorderLayout,
        appearance: BorderAppearance,
        style: BorderStyle,
        color: BorderColor,
        placement: BorderPlacement
    ) -> Bool {
        let sizeChanged = surface.canvasSize != layout.canvasSize
        if sizeChanged {
            var surfaceBroken = false
            var presented = false
            compositor.performAtomicUpdate {
                var readyToPresent = false
                do {
                    surface.freeze()
                    defer { surface.thaw() }
                    if surface.reshape(origin: layout.surfaceOrigin, size: layout.canvasSize) {
                        renderedAppearance = nil
                        if paint(surface: surface, layout: layout, style: style, color: color) {
                            renderedAppearance = appearance
                            readyToPresent = true
                        }
                    }
                }
                if readyToPresent {
                    if surface.commitPlacement(placement) {
                        presented = true
                    } else {
                        surface.hide()
                    }
                } else {
                    surfaceBroken = true
                    surface.hide()
                }
            }
            if surfaceBroken {
                discardActiveSurface()
            }
            return presented
        }

        if renderedAppearance != appearance {
            guard paint(surface: surface, layout: layout, style: style, color: color) else {
                discardActiveSurface()
                return false
            }
            renderedAppearance = appearance
        }
        guard surface.commitPlacement(placement) else {
            surface.hide()
            return false
        }
        return true
    }

    private func scheduleRetryIfAllowed(
        generation: UInt64,
        attempt: Int,
        targetWindowID: Int,
        preferredFrame: Frame?,
        config: BordersConfig
    ) {
        guard attempt < Self.maxRetryAttempts else { return }
        scheduleRetry(Self.retryDelay) { [weak self] in
            guard let self else { return }
            self.execute { [weak self] in
                guard let self, self.requestGeneration == generation else { return }
                self.reconcile(
                    targetWindowID: targetWindowID,
                    preferredFrame: preferredFrame,
                    config: config,
                    generation: generation,
                    attempt: attempt + 1
                )
            }
        }
    }

    private func paint(
        surface: BorderSurfaceHandle,
        layout: BorderLayout,
        style: BorderStyle,
        color: BorderColor
    ) -> Bool {
        guard let context = surface.drawingContext else { return false }
        BorderCanvasRenderer.render(layout: layout, style: style, color: color, into: context)
        return surface.flush()
    }
}
