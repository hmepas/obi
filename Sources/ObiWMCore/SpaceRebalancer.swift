import Foundation

public struct RebalanceReport: Equatable, Sendable {
    public var displayCount: Int
    public var spacesAdded: Int
    public var spacesRemoved: Int
    public var labelsAssigned: Int
    public var windowsRestored: Int
    public var rulesApplied: Int

    public init(
        displayCount: Int = 0,
        spacesAdded: Int = 0,
        spacesRemoved: Int = 0,
        labelsAssigned: Int = 0,
        windowsRestored: Int = 0,
        rulesApplied: Int = 0
    ) {
        self.displayCount = displayCount
        self.spacesAdded = spacesAdded
        self.spacesRemoved = spacesRemoved
        self.labelsAssigned = labelsAssigned
        self.windowsRestored = windowsRestored
        self.rulesApplied = rulesApplied
    }
}

/// Pure, testable orchestrator that brings Mission Control spaces, labels, layouts,
/// and window placements into the desired configuration without requiring SIP off or SA.
public enum SpaceRebalancer {
    private struct LabelSnapshot {
        let spaceID: Int
        let layout: LayoutType
        let windowIDs: [Int]
    }

    @discardableResult
    public static func rebalance(controller: WMController, applyRules: Bool) -> RebalanceReport {
        controller.isRebalancing = true
        defer { controller.isRebalancing = false }
        controller.refreshTopology()
        let config = controller.wmConfig.spaces
        controller.logInfo("rebalance: start, displays=\(controller.displays.count) spaces per display=\(controller.displays.map { $0.spaces.count })")
        let displays = controller.displays
        guard !displays.isEmpty else { return RebalanceReport() }

        var report = RebalanceReport(displayCount: displays.count)

        // 1. Capture current label -> (layout, windows) snapshot before mutating spaces.
        var labelSnapshots: [String: LabelSnapshot] = [:]
        for sp in controller.spaces where !sp.label.isEmpty && !sp.isNativeFullscreen {
            let layout = LayoutType(rawValue: sp.type) ?? controller.wmConfig.defaultLayout
            let wids = controller.windows.filter { $0.space == sp.index && !$0.isPanel }.map(\.id)
            labelSnapshots[sp.label] = LabelSnapshot(spaceID: sp.id, layout: layout, windowIDs: wids)
        }

        // 2. Determine target labels per display.
        let targetsPerDisplay: [(display: Display, labels: [String])]
        if displays.count == 1 {
            targetsPerDisplay = [(displays[0], config.single)]
        } else {
            // Primary = display index 1, secondary = display index 2.
            var list: [(Display, [String])] = [
                (displays[0], config.dualPrimary),
                (displays[1], config.dualSecondary),
            ]
            // Any extra displays beyond 2 keep empty target list (untouched).
            if displays.count > 2 {
                for d in displays.dropFirst(2) {
                    list.append((d, []))
                }
            }
            targetsPerDisplay = list
        }

        // 3. Adjust space counts via Mission Control AX in a single MC open/close session.
        if config.manageSpaceCount {
            var ops: [(displayID: Int, delta: Int, removableIndices: [Int])] = []
            for (display, labels) in targetsPerDisplay where !labels.isEmpty {
                let displaySpaces = controller.spaces
                    .filter { $0.display == display.index }
                    .sorted { $0.index < $1.index }
                let userSpaces = displaySpaces.filter { !$0.isNativeFullscreen }
                let delta = labels.count - userSpaces.count
                if delta > 0 {
                    ops.append((display.id, delta, []))
                } else if delta < 0 {
                    // Removable: never visible or focused, empty spaces first (macOS would move a
                    // removed space's windows somewhere), then from the end. Indices are 1-based
                    // within the display and removed in descending order so they stay valid.
                    let candidates = displaySpaces.enumerated().filter { _, sp in
                        !sp.isNativeFullscreen && !sp.isVisible && !sp.hasFocus
                    }.sorted { a, b in
                        let ea = a.element.windows.isEmpty, eb = b.element.windows.isEmpty
                        if ea != eb { return ea }
                        return a.offset > b.offset
                    }
                    var removable = candidates.prefix(-delta).map { $0.offset + 1 }.sorted(by: >)
                    // Ensure at least one user space remains on the display
                    let maxRemovable = max(0, userSpaces.count - 1)
                    if removable.count > maxRemovable {
                        removable = Array(removable.prefix(maxRemovable))
                    }
                    if !removable.isEmpty {
                        ops.append((display.id, -removable.count, removable))
                    }
                }
            }

            for op in ops {
                controller.logInfo("rebalance: display id=\(op.displayID) \(op.delta > 0 ? "add \(op.delta)" : "remove spaces at \(op.removableIndices)")")
            }
            if !ops.isEmpty {
                let opened = controller.backend.openMissionControl()
                if !opened { controller.logInfo("rebalance: could not open Mission Control; space count left as is") }
                if opened {
                    for op in ops {
                        if op.delta > 0 {
                            for _ in 0..<op.delta {
                                if controller.backend.addSpace(displayID: op.displayID) {
                                    report.spacesAdded += 1
                                } else {
                                    controller.logInfo("rebalance: adding a space on display id=\(op.displayID) failed")
                                }
                            }
                        } else {
                            for idxOnDisplay in op.removableIndices {
                                if controller.backend.removeSpace(displayID: op.displayID, indexOnDisplay: idxOnDisplay) {
                                    report.spacesRemoved += 1
                                } else {
                                    controller.logInfo("rebalance: removing space #\(idxOnDisplay) on display id=\(op.displayID) failed")
                                }
                            }
                        }
                    }
                    _ = controller.backend.closeMissionControl()
                    controller.refreshTopology()
                }
            }
        }

        // 4. Assign labels in config order. A label that lands on another space "moves" the
        //    space: its layout tree, last focused window and (step 5) its windows go along.
        var labelToSpaceID: [String: Int] = [:]
        var carried: [(from: Int, to: Int)] = []
        for (display, labels) in targetsPerDisplay where !labels.isEmpty {
            let userSpaces = controller.spaces
                .filter { $0.display == display.index && !$0.isNativeFullscreen }
                .sorted { $0.index < $1.index }

            for (label, sp) in zip(labels, userSpaces) {
                controller.setSpaceLabelDirect(spaceID: sp.id, label: label)
                labelToSpaceID[label] = sp.id
                report.labelsAssigned += 1

                if let prev = labelSnapshots[label], prev.spaceID != sp.id {
                    carried.append((prev.spaceID, sp.id))
                }
            }
        }
        if !carried.isEmpty {
            controller.carrySpaceState(carried)
        }
        for (label, sid) in labelToSpaceID {
            if let overrideLayout = config.layouts[label] {
                controller.setSpaceLayoutDirect(spaceID: sid, layout: overrideLayout)
            } else if let prev = labelSnapshots[label], prev.spaceID == sid {
                controller.setSpaceLayoutDirect(spaceID: sid, layout: prev.layout)
            }
        }

        // Refresh spaces so new labels & layouts are visible to window restoration and rules.
        controller.refreshTopology()

        // 5. Restore windows to their snapshotted labeled spaces.
        let existingWindowIDs = Set(controller.windows.map(\.id))
        for (label, snap) in labelSnapshots {
            guard let targetSpaceID = labelToSpaceID[label] else { continue }
            for wid in snap.windowIDs where existingWindowIDs.contains(wid) {
                if let current = controller.window(id: wid),
                   let currentSpace = controller.space(index: current.space),
                   currentSpace.id != targetSpaceID {
                    if controller.moveWindowDirect(windowID: wid, toSpaceID: targetSpaceID) {
                        report.windowsRestored += 1
                    }
                }
            }
        }

        // 6. Optionally apply configured [[wm.rules]] to all existing windows.
        if applyRules {
            report.rulesApplied = controller.applyAllRulesToExistingWindows()
        }

        controller.logInfo("rebalance: done added=\(report.spacesAdded) removed=\(report.spacesRemoved) labels=\(report.labelsAssigned) windows_restored=\(report.windowsRestored) rules=\(report.rulesApplied)")
        controller.persistState()
        controller.commit()
        return report
    }
}
