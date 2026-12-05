import XCTest
@testable import ObiWMCore

final class GesturePayload4205Tests: XCTestCase {
    func testFixed1616PreservesTinyDirection() {
        XCTAssertEqual(GesturePayload4205.fixed1616(0.0), 0)
        XCTAssertEqual(GesturePayload4205.fixed1616(1.0), 65536)
        XCTAssertEqual(GesturePayload4205.fixed1616(-1.0), -65536)
        XCTAssertEqual(GesturePayload4205.fixed1616(0.000016), 1)
        XCTAssertEqual(GesturePayload4205.fixed1616(-0.000016), -1)
    }

    func testIOHIDPayloadSizesAndHeader() {
        let began = GesturePayload4205.buildIOHIDPayload(
            timestamp: 123456,
            phase: GesturePayload4205.phaseBegan,
            progress: -0.000016
        )
        XCTAssertEqual(began.count, 68)
        // Event count at byte offset 24 (little-endian UInt32) == 1
        XCTAssertEqual(began[24], 1)

        let ended = GesturePayload4205.buildIOHIDPayload(
            timestamp: 123457,
            phase: GesturePayload4205.phaseEnded,
            progress: -0.000016,
            velocityX: -9999.0
        )
        XCTAssertEqual(ended.count, 96)
        XCTAssertEqual(ended[24], 2)
    }

    func testAugmentCGEventDataAppendsAndReplacesField4205() {
        // Minimal valid CGEvent v2 data: version=2, plus one int64 field (tag 0, size 1, fieldID 55, value 30)
        var base = Data([0, 0, 0, 2])
        base.append(contentsOf: [0, 1, 0, 55])                  // size=1, tag=0, field=55
        base.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 30])      // 8 bytes

        let payload1 = GesturePayload4205.buildIOHIDPayload(timestamp: 1, phase: 1, progress: -0.1)
        guard let aug1 = GesturePayload4205.augmentCGEventData(base, payload: payload1) else {
            return XCTFail("augment failed")
        }
        XCTAssertEqual(aug1.count, base.count + 4 + payload1.count)

        // Replacing existing field 4205 with a 96-byte ended payload
        let payload2 = GesturePayload4205.buildIOHIDPayload(timestamp: 2, phase: 4, progress: -0.1, velocityX: -9999)
        guard let aug2 = GesturePayload4205.augmentCGEventData(aug1, payload: payload2) else {
            return XCTFail("replace augment failed")
        }
        XCTAssertEqual(aug2.count, base.count + 4 + payload2.count)

        // Rejects unsupported version
        let bad = Data([0, 0, 0, 1])
        XCTAssertNil(GesturePayload4205.augmentCGEventData(bad, payload: payload1))
    }
}
