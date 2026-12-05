import CoreGraphics
import ObiBorders
import ObiWMCore
import XCTest

final class BorderGeometryTests: XCTestCase {
    func testColorUnpacksARGBChannels() {
        let color = BorderColor(argb: 0x80_11_22_33)
        XCTAssertEqual(color.alpha, CGFloat(0x80) / 255.0, accuracy: 1e-6)
        XCTAssertEqual(color.red, CGFloat(0x11) / 255.0, accuracy: 1e-6)
        XCTAssertEqual(color.green, CGFloat(0x22) / 255.0, accuracy: 1e-6)
        XCTAssertEqual(color.blue, CGFloat(0x33) / 255.0, accuracy: 1e-6)
    }

    func testStandardLayoutComputesOriginCanvasAndCutout() throws {
        let frame = CGRect(x: 100, y: 200, width: 600, height: 400)
        let layout = try XCTUnwrap(
            BorderLayout.compute(targetFrame: frame, strokeWidth: 5.0, cornerRadius: 9.0)
        )

        // Margin = strokeWidth (5) + canvasBleedPadding (8) = 13pt on each side.
        XCTAssertEqual(layout.surfaceOrigin, CGPoint(x: 87, y: 187))
        XCTAssertEqual(layout.canvasSize, CGSize(width: 626, height: 426))
        XCTAssertEqual(layout.canvasBounds, CGRect(x: 0, y: 0, width: 626, height: 426))
        XCTAssertEqual(layout.targetRectInCanvas, CGRect(x: 13, y: 13, width: 600, height: 400))
        XCTAssertEqual(layout.interiorCutoutRect, CGRect(x: 14, y: 14, width: 598, height: 398))
        XCTAssertEqual(layout.squareFillRect, CGRect(x: 10.5, y: 10.5, width: 605, height: 405))
        XCTAssertEqual(layout.strokeWidth, 5.0)
        XCTAssertEqual(layout.cornerRadius, 9.0)
        XCTAssertEqual(layout.interiorCutoutCornerRadius, 10.0)
        XCTAssertEqual(layout.clampedCornerRadius, 9.0)
        XCTAssertEqual(layout.clampedCutoutCornerRadius, 10.0)
    }

    func testClampsNonPositiveStrokeWidthAndNegativeRadius() throws {
        let frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        let layout = try XCTUnwrap(
            BorderLayout.compute(targetFrame: frame, strokeWidth: 0.2, cornerRadius: -4.0)
        )

        XCTAssertEqual(layout.strokeWidth, 1.0)
        XCTAssertEqual(layout.cornerRadius, 0.0)
        XCTAssertEqual(layout.interiorCutoutCornerRadius, 1.0)
        // Margin = 1 + 8 = 9pt
        XCTAssertEqual(layout.surfaceOrigin, CGPoint(x: -9, y: -9))
        XCTAssertEqual(layout.canvasSize, CGSize(width: 218, height: 118))
    }

    func testRejectsTargetTooSmallForRoundedCutout() {
        // Radius 9 -> cutoutRadius 10 -> inset width must be >= 20 -> target width >= 22.
        XCTAssertNil(
            BorderLayout.compute(
                targetFrame: CGRect(x: 0, y: 0, width: 21.9, height: 100),
                strokeWidth: 5.0,
                cornerRadius: 9.0
            )
        )
        XCTAssertNil(
            BorderLayout.compute(
                targetFrame: CGRect(x: 0, y: 0, width: 100, height: 21.9),
                strokeWidth: 5.0,
                cornerRadius: 9.0
            )
        )
        XCTAssertNotNil(
            BorderLayout.compute(
                targetFrame: CGRect(x: 0, y: 0, width: 22.0, height: 22.0),
                strokeWidth: 5.0,
                cornerRadius: 9.0
            )
        )
    }

    func testRejectsDegenerateOrNonFiniteFrames() {
        XCTAssertNil(BorderLayout.compute(targetFrame: CGRect(x: 0, y: 0, width: 1, height: 100), strokeWidth: 5, cornerRadius: 0))
        XCTAssertNil(BorderLayout.compute(targetFrame: CGRect(x: 0, y: 0, width: 100, height: 0), strokeWidth: 5, cornerRadius: 0))
        XCTAssertNil(BorderLayout.compute(targetFrame: CGRect(x: 0, y: 0, width: -100, height: 100), strokeWidth: 5, cornerRadius: 0))
        XCTAssertNil(BorderLayout.compute(targetFrame: CGRect(x: 0, y: 0, width: 100, height: -50), strokeWidth: 5, cornerRadius: 0))
        XCTAssertNil(BorderLayout.compute(targetFrame: CGRect(x: CGFloat.nan, y: 0, width: 100, height: 100), strokeWidth: 5, cornerRadius: 9))
        XCTAssertNil(BorderLayout.compute(targetFrame: CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 100), strokeWidth: 5, cornerRadius: 9))
        XCTAssertNil(BorderLayout.compute(targetFrame: CGRect(x: 0, y: 0, width: 200, height: 100), strokeWidth: Double.greatestFiniteMagnitude, cornerRadius: 9))
    }

    func testAppearanceChangesOnlyOnVisualDifferences() throws {
        let layoutA = try XCTUnwrap(
            BorderLayout.compute(targetFrame: CGRect(x: 10, y: 20, width: 400, height: 300), strokeWidth: 5, cornerRadius: 9)
        )
        let layoutMoved = try XCTUnwrap(
            BorderLayout.compute(targetFrame: CGRect(x: 250, y: 400, width: 400, height: 300), strokeWidth: 5, cornerRadius: 9)
        )
        let color = BorderColor(argb: 0xffe1e3e4)

        let a = BorderAppearance(layout: layoutA, style: .round, color: color)
        let moved = BorderAppearance(layout: layoutMoved, style: .round, color: color)
        let square = BorderAppearance(layout: layoutA, style: .square, color: color)
        let recolored = BorderAppearance(layout: layoutA, style: .round, color: BorderColor(argb: 0xffff0000))

        XCTAssertEqual(a, moved)
        XCTAssertNotEqual(a, square)
        XCTAssertNotEqual(a, recolored)
    }
}
