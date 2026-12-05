import CoreGraphics
import ObiBorders
import ObiWMCore
import XCTest

final class BorderCanvasRendererTests: XCTestCase {
    private struct PixelCanvas {
        let width: Int
        let height: Int
        let scale: Int
        let bytes: [UInt8]

        func rgba(atPointX x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
            let px = x * scale
            let py = y * scale
            let offset = (py * width + px) * 4
            return (bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
        }
    }

    private func makeBitmapContext(size: CGSize, scale: Int) throws -> (CGContext, UnsafeMutableRawPointer, Int) {
        let pixelWidth = Int(ceil(size.width)) * scale
        let pixelHeight = Int(ceil(size.height)) * scale
        let byteCount = pixelWidth * pixelHeight * 4
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 16)
        buffer.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: buffer,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: pixelWidth * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            buffer.deallocate()
            throw XCTSkip("Failed to create bitmap CGContext")
        }
        ctx.interpolationQuality = .none
        ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        return (ctx, buffer, byteCount)
    }

    private func renderNew(
        targetFrame: CGRect,
        width: Double,
        radius: CGFloat,
        style: BorderStyle,
        argb: UInt32,
        scale: Int = 1
    ) throws -> PixelCanvas {
        let layout = try XCTUnwrap(
            BorderLayout.compute(targetFrame: targetFrame, strokeWidth: width, cornerRadius: radius)
        )
        let (ctx, buffer, byteCount) = try makeBitmapContext(size: layout.canvasSize, scale: scale)
        defer { buffer.deallocate() }

        BorderCanvasRenderer.render(
            layout: layout,
            style: style,
            color: BorderColor(argb: argb),
            into: ctx
        )
        let data = Array(UnsafeBufferPointer(start: buffer.assumingMemoryBound(to: UInt8.self), count: byteCount))
        return PixelCanvas(
            width: Int(ceil(layout.canvasSize.width)) * scale,
            height: Int(ceil(layout.canvasSize.height)) * scale,
            scale: scale,
            bytes: data
        )
    }

    /// Properties of the rendered border, for both styles, several sizes, colors and scales:
    /// the window area stays transparent, the band around it carries the border color, and
    /// the canvas margin beyond the band stays transparent.
    func testBorderBandIsColoredAndEverythingElseIsTransparent() throws {
        let cases: [(CGRect, Double, CGFloat, BorderStyle, UInt32, Int)] = [
            (CGRect(x: 10, y: 20, width: 120, height: 80), 5.0, 9.0, .round, 0xffe1e3e4, 1),
            (CGRect(x: 10, y: 20, width: 120, height: 80), 5.0, 9.0, .round, 0xffe1e3e4, 2),
            (CGRect(x: 50, y: 60, width: 140, height: 90), 4.0, 14.0, .square, 0xff112233, 1),
            (CGRect(x: 50, y: 60, width: 140, height: 90), 4.0, 14.0, .square, 0x803388cc, 2),
            (CGRect(x: 0, y: 0, width: 300, height: 200), 8.0, 0.0, .round, 0xffff00aa, 1),
        ]

        for (frame, width, radius, style, argb, scale) in cases {
            let tag = "style=\(style) width=\(width) radius=\(radius) scale=\(scale)"
            let layout = try XCTUnwrap(BorderLayout.compute(targetFrame: frame, strokeWidth: width, cornerRadius: radius))
            let canvas = try renderNew(targetFrame: frame, width: width, radius: radius, style: style, argb: argb, scale: scale)
            let target = layout.targetRectInCanvas
            let band = layout.strokeWidth

            // Inside the window: transparent (center and near each straight edge).
            let inside = [
                CGPoint(x: target.midX, y: target.midY),
                CGPoint(x: target.midX, y: target.minY + band + 2),
                CGPoint(x: target.midX, y: target.maxY - band - 2),
                CGPoint(x: target.minX + band + 2, y: target.midY),
                CGPoint(x: target.maxX - band - 2, y: target.midY),
            ]
            for p in inside {
                XCTAssertEqual(canvas.rgba(atPointX: Int(p.x), y: Int(p.y)).a, 0, "inside \(p) \(tag)")
            }

            // The pixel row/column right outside each straight edge of the window lies in the
            // band and carries the border color. Colors are premultiplied in the bitmap.
            let alpha = Double((argb >> 24) & 0xff) / 255.0
            func premul(_ shift: UInt32) -> Int { Int((Double((argb >> shift) & 0xff) * alpha).rounded()) }
            let onBand = [
                CGPoint(x: target.midX, y: target.minY - 1),
                CGPoint(x: target.midX, y: target.maxY),
                CGPoint(x: target.minX - 1, y: target.midY),
                CGPoint(x: target.maxX, y: target.midY),
            ]
            for p in onBand {
                let px = canvas.rgba(atPointX: Int(p.x), y: Int(p.y))
                XCTAssertEqual(Int(px.a), Int((alpha * 255).rounded()), accuracy: 1, "band alpha \(p) \(tag)")
                XCTAssertEqual(Int(px.r), premul(16), accuracy: 1, "band red \(p) \(tag)")
                XCTAssertEqual(Int(px.g), premul(8), accuracy: 1, "band green \(p) \(tag)")
                XCTAssertEqual(Int(px.b), premul(0), accuracy: 1, "band blue \(p) \(tag)")
            }

            // Canvas margin beyond the band: transparent.
            let w = layout.canvasSize.width, h = layout.canvasSize.height
            for p in [CGPoint(x: w / 2, y: 0), CGPoint(x: w / 2, y: h - 1), CGPoint(x: 0, y: h / 2), CGPoint(x: w - 1, y: h / 2)] {
                XCTAssertEqual(canvas.rgba(atPointX: Int(p.x), y: Int(p.y)).a, 0, "margin \(p) \(tag)")
            }
        }
    }

    func testInteriorCutoutAndOuterPaddingStayTransparent() throws {
        // Target 100x80, stroke 6 -> margin 14 -> canvas 128x108.
        // Target sits at [14..114, 14..94]; outer stroke reaches 11..117; interior cutout is [15..113, 15..93].
        let canvas = try renderNew(
            targetFrame: CGRect(x: 0, y: 0, width: 100, height: 80),
            width: 6.0,
            radius: 9.0,
            style: .round,
            argb: 0xff22aa44,
            scale: 1
        )

        // Center of interior cutout must be completely transparent.
        XCTAssertEqual(canvas.rgba(atPointX: 64, y: 54).a, 0)
        // Just inside the 1pt cutout boundary along the straight edge must be transparent.
        XCTAssertEqual(canvas.rgba(atPointX: 64, y: 17).a, 0)
        // Outer bleed padding outside the stroke must be transparent.
        XCTAssertEqual(canvas.rgba(atPointX: 64, y: 2).a, 0)
        XCTAssertEqual(canvas.rgba(atPointX: 2, y: 54).a, 0)
        // Pixel on the border stroke band along the top straight edge must be painted with exact color.
        let edge = canvas.rgba(atPointX: 64, y: 13)
        XCTAssertEqual(edge.r, 0x22)
        XCTAssertEqual(edge.g, 0xaa)
        XCTAssertEqual(edge.b, 0x44)
        XCTAssertEqual(edge.a, 0xff)
    }

    func testRedrawClearsPreviousPixelsAndRestoresGraphicsState() throws {
        let layout = try XCTUnwrap(
            BorderLayout.compute(targetFrame: CGRect(x: 0, y: 0, width: 80, height: 60), strokeWidth: 4.0, cornerRadius: 6.0)
        )
        let (ctx, buffer, byteCount) = try makeBitmapContext(size: layout.canvasSize, scale: 1)
        defer { buffer.deallocate() }

        // Pre-fill entire canvas with non-zero bytes to simulate stale pixels from an earlier draw.
        buffer.initializeMemory(as: UInt8.self, repeating: 0xff, count: byteCount)

        BorderCanvasRenderer.render(
            layout: layout,
            style: .square,
            color: BorderColor(argb: 0xff102030),
            into: ctx
        )

        let bytes = Array(UnsafeBufferPointer(start: buffer.assumingMemoryBound(to: UInt8.self), count: byteCount))
        let canvas = PixelCanvas(width: Int(layout.canvasSize.width), height: Int(layout.canvasSize.height), scale: 1, bytes: bytes)
        // Interior and outer margin were cleared despite pre-existing 0xff bytes.
        XCTAssertEqual(canvas.rgba(atPointX: 52, y: 42).a, 0)
        XCTAssertEqual(canvas.rgba(atPointX: 1, y: 1).a, 0)
        // Clipping path was restored so drawing at canvas center is no longer clipped out.
        XCTAssertEqual(ctx.boundingBoxOfClipPath, layout.canvasBounds)
    }
}
