import CoreGraphics
import Foundation
import ObiWMCore

/// Layout constants for the active-window focus border.
public enum BorderMetrics {
    /// Target frames at or below this size in either axis are treated as degenerate and hidden.
    public static let minimumTargetDimension: CGFloat = 1.0
    /// Minimum drawn stroke width in points.
    public static let minimumStrokeWidth: CGFloat = 1.0
    /// Fallback window corner radius when WindowServer does not report one.
    public static let fallbackCornerRadius: CGFloat = 9.0
    /// Extra transparent margin around the stroke so rounded caps and anti-aliasing never clip.
    public static let canvasBleedPadding: CGFloat = 8.0
    /// Inward offset of the interior cutout mask from the target window edge.
    /// Keeps translucent windows free of border bleed-through without opening corner gaps.
    public static let interiorCutoutInset: CGFloat = 1.0
    /// Additional radius added to the interior cutout so its curve hugs the window's native corner.
    public static let interiorCutoutRadiusOffset: CGFloat = 1.0
}

/// Normalized RGBA components decoded from an `0xAARRGGBB` configuration value.
public struct BorderColor: Equatable, Sendable {
    public let red: CGFloat
    public let green: CGFloat
    public let blue: CGFloat
    public let alpha: CGFloat

    public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public init(argb: UInt32) {
        self.alpha = CGFloat((argb >> 24) & 0xff) / 255.0
        self.red = CGFloat((argb >> 16) & 0xff) / 255.0
        self.green = CGFloat((argb >> 8) & 0xff) / 255.0
        self.blue = CGFloat(argb & 0xff) / 255.0
    }
}

/// Complete surface and drawing geometry for a border around one target window.
public struct BorderLayout: Equatable, Sendable {
    /// Top-left origin of the border surface in screen coordinates.
    public let surfaceOrigin: CGPoint
    /// Backing surface dimensions in points.
    public let canvasSize: CGSize
    /// Target window frame expressed in surface-local coordinates.
    public let targetRectInCanvas: CGRect
    /// Rounded interior region masked out so translucent windows never show bleed-through.
    public let interiorCutoutRect: CGRect
    /// Clamped stroke thickness in points.
    public let strokeWidth: CGFloat
    /// Effective corner radius of the target window in points.
    public let cornerRadius: CGFloat
    /// Corner radius used for the interior cutout mask in points.
    public let interiorCutoutCornerRadius: CGFloat

    public var canvasBounds: CGRect {
        CGRect(origin: .zero, size: canvasSize)
    }

    /// Fill rectangle used when `BorderStyle.square` is selected.
    public var squareFillRect: CGRect {
        targetRectInCanvas.insetBy(dx: -strokeWidth / 2.0, dy: -strokeWidth / 2.0)
    }

    public var clampedCornerRadius: CGFloat {
        min(cornerRadius, min(targetRectInCanvas.width, targetRectInCanvas.height) / 2.0)
    }

    public var clampedCutoutCornerRadius: CGFloat {
        min(interiorCutoutCornerRadius, min(interiorCutoutRect.width, interiorCutoutRect.height) / 2.0)
    }

    /// Computes border geometry for `targetFrame`, returning `nil` if the frame is invalid
    /// or too small to render its rounded interior cutout cleanly.
    public static func compute(
        targetFrame: CGRect,
        strokeWidth rawStrokeWidth: Double,
        cornerRadius rawCornerRadius: CGFloat
    ) -> BorderLayout? {
        guard targetFrame.origin.x.isFinite,
              targetFrame.origin.y.isFinite,
              targetFrame.size.width.isFinite,
              targetFrame.size.height.isFinite,
              targetFrame.size.width > BorderMetrics.minimumTargetDimension,
              targetFrame.size.height > BorderMetrics.minimumTargetDimension else {
            return nil
        }

        let safeRadius = rawCornerRadius.isFinite ? rawCornerRadius : BorderMetrics.fallbackCornerRadius
        let cornerRadius = max(0, safeRadius)
        let cutoutCornerRadius = cornerRadius + BorderMetrics.interiorCutoutRadiusOffset

        let cutoutWidth = targetFrame.width - 2.0 * BorderMetrics.interiorCutoutInset
        let cutoutHeight = targetFrame.height - 2.0 * BorderMetrics.interiorCutoutInset
        guard cutoutWidth >= 2.0 * cutoutCornerRadius,
              cutoutHeight >= 2.0 * cutoutCornerRadius else {
            return nil
        }

        let safeStroke = rawStrokeWidth.isFinite ? rawStrokeWidth : Double(BorderMetrics.minimumStrokeWidth)
        let strokeWidth = CGFloat(max(Double(BorderMetrics.minimumStrokeWidth), safeStroke))
        let canvasMargin = strokeWidth + BorderMetrics.canvasBleedPadding

        let surfaceRect = targetFrame.insetBy(dx: -canvasMargin, dy: -canvasMargin)
        guard canvasMargin.isFinite,
              surfaceRect.origin.x.isFinite,
              surfaceRect.origin.y.isFinite,
              surfaceRect.width.isFinite,
              surfaceRect.height.isFinite else {
            return nil
        }
        let targetRectInCanvas = CGRect(
            x: canvasMargin,
            y: canvasMargin,
            width: targetFrame.width,
            height: targetFrame.height
        )
        let interiorCutoutRect = targetRectInCanvas.insetBy(
            dx: BorderMetrics.interiorCutoutInset,
            dy: BorderMetrics.interiorCutoutInset
        )

        return BorderLayout(
            surfaceOrigin: surfaceRect.origin,
            canvasSize: surfaceRect.size,
            targetRectInCanvas: targetRectInCanvas,
            interiorCutoutRect: interiorCutoutRect,
            strokeWidth: strokeWidth,
            cornerRadius: cornerRadius,
            interiorCutoutCornerRadius: cutoutCornerRadius
        )
    }
}

/// Snapshot of every visual input that changes the rendered border pixels.
/// Comparing `BorderAppearance` avoids redrawing the backing store when only
/// non-visual properties (such as stacking order or app blacklist) change.
public struct BorderAppearance: Equatable, Sendable {
    public let canvasSize: CGSize
    public let targetSize: CGSize
    public let strokeWidth: CGFloat
    public let cornerRadius: CGFloat
    public let style: BorderStyle
    public let color: BorderColor

    public init(layout: BorderLayout, style: BorderStyle, color: BorderColor) {
        self.canvasSize = layout.canvasSize
        self.targetSize = layout.targetRectInCanvas.size
        self.strokeWidth = layout.strokeWidth
        self.cornerRadius = layout.cornerRadius
        self.style = style
        self.color = color
    }
}
