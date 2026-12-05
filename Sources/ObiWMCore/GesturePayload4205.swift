import Foundation

/// Pure serialization helpers for macOS 27+ synthetic dock-swipe CGEvent field 4205.
/// Based on proto/space-switch/spaceswitch.swift and refs/noswoosh/noswoosh.swift.
public enum GesturePayload4205 {
    public static let rawPayloadFieldID: UInt16 = 4205
    public static let phaseBegan: Int64 = 1
    public static let phaseChanged: Int64 = 2
    public static let phaseEnded: Int64 = 4
    public static let motionHorizontal: Int64 = 1
    public static let dockPrimaryFlavor: UInt16 = 3

    /// Signed 16.16 fixed-point conversion. Preserves direction for tiny non-zero inputs
    /// (such as progress = 0.000016) that would otherwise truncate to 0.
    public static func fixed1616(_ v: Double) -> Int32 {
        let clamped = max(-32768.0, min(32767.9999, v))
        let f = Int32(clamped * 65536.0)
        if f == 0 && v != 0 { return v > 0 ? 1 : -1 }
        return f
    }

    /// Builds the packed little-endian `IOHIDSystemQueueElement` holding a FluidTouchGesture
    /// event (40 bytes) and, when velocity is present or phase is ended, a Velocity child
    /// event (28 bytes). Total: 68 bytes (began/changed) or 96 bytes (ended).
    public static func buildIOHIDPayload(
        timestamp: UInt64,
        phase: Int64,
        posX: Double = 0.1,
        posY: Double = 0.0,
        swipeMask: UInt32 = 0,
        motion: UInt16 = 1,
        progress: Double,
        velocityX: Double = 0.0,
        velocityY: Double = 0.0
    ) -> Data {
        let withVelocity = velocityX != 0 || velocityY != 0 || phase == phaseEnded
        var d = Data(capacity: withVelocity ? 96 : 68)

        // Queue element header: 28 bytes
        appendLE(&d, timestamp)
        appendLE(&d, UInt64(0))                       // sender id
        appendLE(&d, UInt32(0))                       // options
        appendLE(&d, UInt32(0))                       // attribute length
        appendLE(&d, UInt32(withVelocity ? 2 : 1))    // event count

        // FluidTouchGesture event: 40 bytes
        appendLE(&d, UInt32(40))                      // size
        appendLE(&d, UInt32(23))                      // kIOHIDEventTypeFluidTouchGesture
        appendLE(&d, UInt32(truncatingIfNeeded: (phase & 0xFF) << 24))
        appendLE(&d, UInt8(0))                        // depth
        d.append(contentsOf: [0, 0, 0])               // reserved
        appendLE(&d, fixed1616(posX))
        appendLE(&d, fixed1616(posY))
        appendLE(&d, Int32(0))                        // pos z
        appendLE(&d, swipeMask)
        appendLE(&d, motion)
        appendLE(&d, dockPrimaryFlavor)
        appendLE(&d, fixed1616(progress))

        if withVelocity {
            // Velocity child event: 28 bytes
            appendLE(&d, UInt32(28))                  // size
            appendLE(&d, UInt32(9))                   // kIOHIDEventTypeVelocity
            appendLE(&d, UInt32(0))                   // options
            appendLE(&d, UInt8(1))                    // depth (child)
            d.append(contentsOf: [0, 0, 0])           // reserved
            appendLE(&d, fixed1616(velocityX))
            appendLE(&d, fixed1616(velocityY))
            appendLE(&d, Int32(0))                    // velocity z
        }

        return d
    }

    /// Inserts or replaces field 4205 in a serialized `CGEventCreateData` v2 buffer (big-endian).
    public static func augmentCGEventData(_ src: Data, payload: Data) -> Data? {
        guard src.count >= 4,
              src[src.startIndex] == 0,
              src[src.startIndex + 1] == 0,
              src[src.startIndex + 2] == 0,
              src[src.startIndex + 3] == 2 else {
            return nil
        }

        var blob = Data(capacity: 4 + payload.count)
        appendBE16(&blob, UInt16(payload.count))
        appendBE16(&blob, rawPayloadFieldID)          // tag 0 in top two bits
        blob.append(payload)

        var out = Data(src[src.startIndex..<(src.startIndex + 4)])
        var offset = 4
        var replaced = false

        while offset + 4 <= src.count {
            let size = Int(readBE16(src, at: offset))
            let tagAndField = readBE16(src, at: offset + 2)
            let tag = tagAndField >> 14
            let length: Int
            switch tag {
            case 0: length = (size == 1) ? 8 : size
            case 1, 3: length = size * 4
            default: return nil
            }
            guard (size > 0 || tag != 0), offset + 4 + length <= src.count else {
                return nil
            }
            if (tagAndField & 0x3FFF) == rawPayloadFieldID {
                out.append(blob)
                replaced = true
            } else {
                let s = src.startIndex + offset
                out.append(src[s..<(s + 4 + length)])
            }
            offset += 4 + length
        }
        guard offset == src.count else { return nil }
        if !replaced {
            out.append(blob)
        }
        return out
    }

    private static func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ v: T) {
        Swift.withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) }
    }

    private static func appendBE16(_ data: inout Data, _ v: UInt16) {
        Swift.withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) }
    }

    private static func readBE16(_ data: Data, at offset: Int) -> UInt16 {
        let i = data.startIndex + offset
        return (UInt16(data[i]) << 8) | UInt16(data[i + 1])
    }
}
