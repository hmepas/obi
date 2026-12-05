import CoreGraphics
import ObiWMCore

/// Rasterizes a focus border into a `CGContext`.
/// Masks out the window interior with an even-odd clip so translucent windows
/// never show border color bleeding through their contents.
public enum BorderCanvasRenderer {
    public static func render(
        layout: BorderLayout,
        style: BorderStyle,
        color: BorderColor,
        into context: CGContext
    ) {
        context.saveGState()
        defer { context.restoreGState() }

        context.clear(layout.canvasBounds)
        context.setLineWidth(layout.strokeWidth)
        context.setStrokeColor(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
        context.setFillColor(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha)

        applyInteriorCutoutClip(layout: layout, to: context)

        switch style {
        case .square:
            context.fill(layout.squareFillRect)
        case .round:
            let strokePath = roundedRectPath(
                rect: layout.targetRectInCanvas,
                cornerRadius: layout.clampedCornerRadius
            )
            context.addPath(strokePath)
            context.strokePath()
        }

        context.flush()
    }

    private static func applyInteriorCutoutClip(layout: BorderLayout, to context: CGContext) {
        let cutoutPath = roundedRectPath(
            rect: layout.interiorCutoutRect,
            cornerRadius: layout.clampedCutoutCornerRadius
        )
        let clipRegion = CGMutablePath()
        clipRegion.addRect(layout.canvasBounds)
        clipRegion.addPath(cutoutPath)
        context.addPath(clipRegion)
        context.clip(using: .evenOdd)
    }

    private static func roundedRectPath(rect: CGRect, cornerRadius: CGFloat) -> CGPath {
        CGPath(
            roundedRect: rect,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )
    }
}
