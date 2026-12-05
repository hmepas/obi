import ApplicationServices
import Foundation
import ObiWMCore

/// Instant Mission Control space switching without SIP changes or Dock injection.
/// Posts high-velocity synthetic dock-swipe CGEvents augmented with field 4205 on macOS 27+.
enum GestureSpaceSwitcher {
    private static func field(_ raw: UInt32) -> CGEventField {
        unsafeBitCast(raw, to: CGEventField.self)
    }

    private enum F {
        static let eventType: UInt32 = 55
        static let hidType: UInt32 = 110
        static let swipeMotion: UInt32 = 123
        static let swipeProgress: UInt32 = 124
        static let swipePositionX: UInt32 = 125
        static let swipeVelocityX: UInt32 = 129
        static let phase: UInt32 = 132
        static let phaseAlias: UInt32 = 134
        static let zoomDeltaY: UInt32 = 138
        static let timestampAlias: UInt32 = 169
    }

    private static let dockControl: Int64 = 30
    private static let dockSwipe: Int64 = 23

    static func naturalScrollingEnabled() -> Bool {
        var exists: DarwinBoolean = false
        let val = CFPreferencesGetAppBooleanValue(
            "com.apple.swipescrolldirection" as CFString,
            kCFPreferencesAnyApplication,
            &exists
        )
        return exists.boolValue ? val : true
    }

    /// Posts `steps` synthetic dock swipes on the display currently under the cursor.
    /// Builds all three events per step upfront before posting to avoid leaving Dock mid-gesture.
    @discardableResult
    static func swipe(
        steps: Int,
        towardHigherIndex: Bool,
        progressMagnitude: Double = 0.1,
        velocityMagnitude: Double = 9999.0
    ) -> Bool {
        guard steps > 0 else { return true }
        let useField4205 = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
        var right = towardHigherIndex
        if !naturalScrollingEnabled() { right.toggle() }

        for _ in 0..<steps {
            if useField4205 {
                let progress = right ? -progressMagnitude : progressMagnitude
                let velocity = right ? -velocityMagnitude : velocityMagnitude
                var batch: [CGEvent] = []
                let phases = [
                    GesturePayload4205.phaseBegan,
                    GesturePayload4205.phaseChanged,
                    GesturePayload4205.phaseEnded,
                ]
                for phase in phases {
                    guard let ev = baseEvent() else { return false }
                    let ts = mach_absolute_time()
                    ev.setIntegerValueField(field(F.phase), value: phase)
                    ev.setIntegerValueField(field(F.phaseAlias), value: phase)
                    ev.setDoubleValueField(field(F.swipeProgress), value: progress)
                    ev.setDoubleValueField(field(F.zoomDeltaY), value: 3.0)
                    ev.setDoubleValueField(field(F.timestampAlias), value: Double(ts))
                    ev.setDoubleValueField(field(F.swipePositionX), value: 0.1)
                    if phase == GesturePayload4205.phaseEnded {
                        ev.setDoubleValueField(field(F.swipeVelocityX), value: velocity)
                    }
                    guard let rawData = ev.data as Data? else { return false }
                    let payload = GesturePayload4205.buildIOHIDPayload(
                        timestamp: ts,
                        phase: phase,
                        posX: 0.1,
                        progress: progress,
                        velocityX: phase == GesturePayload4205.phaseEnded ? velocity : 0.0
                    )
                    guard let augmentedData = GesturePayload4205.augmentCGEventData(rawData, payload: payload),
                          let full = CGEvent(withDataAllocator: nil, data: augmentedData as CFData) else {
                        return false
                    }
                    batch.append(full)
                }
                for ev in batch {
                    ev.post(tap: .cgSessionEventTap)
                }
            } else {
                guard let began = baseEvent(), let ended = baseEvent() else { return false }
                let sign = right ? 1.0 : -1.0
                for (ev, phase) in [(began, GesturePayload4205.phaseBegan), (ended, GesturePayload4205.phaseEnded)] {
                    ev.setDoubleValueField(field(F.swipeProgress), value: sign)
                    ev.setDoubleValueField(field(F.swipeVelocityX), value: sign * velocityMagnitude)
                    ev.setIntegerValueField(field(F.phase), value: phase)
                }
                began.post(tap: .cgSessionEventTap)
                ended.post(tap: .cgSessionEventTap)
            }
        }
        return true
    }

    private static func baseEvent() -> CGEvent? {
        guard let ev = CGEvent(source: nil) else { return nil }
        ev.setIntegerValueField(field(F.eventType), value: dockControl)
        ev.setIntegerValueField(field(F.hidType), value: dockSwipe)
        ev.setIntegerValueField(field(F.swipeMotion), value: GesturePayload4205.motionHorizontal)
        return ev
    }
}
