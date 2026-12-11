import AppKit

/// Bar content:
/// - Notch display: `[spaces]` … `[windows, layout]` | notch | `[mode]` … `[data]`
/// - No notch:      `[spaces]` … `[windows, layout] [mode]` (anchored at screen centre) … `[data]`
/// Groups hide when empty.
final class BarLayout {
    struct Slots {
        var left: [Widget]
        var centerLeft: [Widget]
        var centerRight: [Widget]
        var right: [Widget]
        var all: [Widget] { left + centerLeft + centerRight + right }
    }

    struct NotchSpan: Equatable {
        /// Horizontal bounds of the display notch in bar coordinates.
        let left: CGFloat
        let right: CGFloat

        static func forScreen(_ screen: NSScreen?) -> NotchSpan? {
            guard let screen,
                  let leftArea = screen.auxiliaryTopLeftArea,
                  let rightArea = screen.auxiliaryTopRightArea else { return nil }
            let left = leftArea.maxX - screen.frame.minX
            let right = rightArea.minX - screen.frame.minX
            guard right > left else { return nil }
            return NotchSpan(left: left, right: right)
        }
    }

    let root = RootView()
    /// Receives one line whenever the bar starts or stops overflowing.
    var log: ((String) -> Void)?
    private var lastOverflow = ""
    private var leftGroup: GroupView?
    private var centerLeftGroup: GroupView?
    private var centerRightGroup: GroupView?
    private var rightGroup: GroupView?
    private var theme: Theme?
    private var notch: NotchSpan?
    private var baseConstraints: [NSLayoutConstraint] = []
    private var anchorConstraints: [NSLayoutConstraint] = []
    private var modeRightConstraint: NSLayoutConstraint?
    private var modeHiddenObserver: NSKeyValueObservation?

    init() {
        root.translatesAutoresizingMaskIntoConstraints = false
        root.onLayout = { [weak self] in self?.checkOverflow() }
    }

    func set(_ slots: Slots, theme: Theme, notch: NotchSpan?) {
        NSLayoutConstraint.deactivate(baseConstraints)
        NSLayoutConstraint.deactivate(anchorConstraints)
        baseConstraints.removeAll()
        anchorConstraints.removeAll()
        modeRightConstraint = nil
        modeHiddenObserver = nil
        root.subviews.forEach { $0.removeFromSuperview() }

        let left = GroupView(theme: theme, background: theme.roles.groupBg)
        let centerLeft = GroupView(theme: theme, background: theme.roles.groupBg)
        let centerRight = GroupView(theme: theme, background: theme.roles.groupBg)
        let right = GroupView(theme: theme, background: theme.roles.dataGroupBg, separator: theme.roles.dataSeparator)
        left.setChildren(slots.left.map(\.view))
        centerLeft.setChildren(slots.centerLeft.map(\.view))
        centerRight.setChildren(slots.centerRight.map(\.view))
        right.setChildren(slots.right.map(\.view))

        // If spaces and windows ever compete for the left half, overflowing window pills detach first.
        centerLeft.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        centerLeft.stack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        centerLeft.stack.setClippingResistancePriority(.defaultLow, for: .horizontal)

        for g in [left, centerLeft, centerRight, right] { root.addSubview(g) }
        leftGroup = left
        centerLeftGroup = centerLeft
        centerRightGroup = centerRight
        rightGroup = right
        self.theme = theme
        self.notch = notch

        let leftCollision = left.trailingAnchor.constraint(
            lessThanOrEqualTo: centerLeft.leadingAnchor,
            constant: -theme.metrics.groupGap
        )
        // Above NSStackView's detachOnlyIfNecessary (900) so window pills detach before overlapping,
        // below required (1000) so a very wide spaces row never breaks layout.
        leftCollision.priority = .init(950)

        let modeCollision = centerRight.trailingAnchor.constraint(
            lessThanOrEqualTo: right.leadingAnchor,
            constant: -theme.metrics.groupGap
        )
        modeCollision.priority = .defaultHigh
        modeRightConstraint = modeCollision

        baseConstraints = [
            left.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: theme.metrics.leftInset),
            left.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            centerLeft.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            centerRight.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            right.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -theme.metrics.rightInset),
            right.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            leftCollision,
        ]
        NSLayoutConstraint.activate(baseConstraints)
        modeCollision.isActive = !centerRight.isHidden
        modeHiddenObserver = centerRight.observe(\.isHidden) { [weak self] view, _ in
            self?.modeRightConstraint?.isActive = !view.isHidden
        }

        applyAnchors()
    }

    func updateNotch(_ notch: NotchSpan?) {
        guard notch != self.notch else { return }
        self.notch = notch
        applyAnchors()
    }

    private func applyAnchors() {
        NSLayoutConstraint.deactivate(anchorConstraints)
        anchorConstraints.removeAll()
        guard let theme, let centerLeft = centerLeftGroup, let centerRight = centerRightGroup else { return }

        if let notch {
            let margin = max(0, 6 - theme.metrics.groupPaddingH)
            anchorConstraints = [
                centerLeft.trailingAnchor.constraint(equalTo: root.leadingAnchor, constant: notch.left - margin),
                centerRight.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: notch.right + margin),
            ]
        } else {
            // No notch: layout badge ends at screen centre; mode badge sits immediately to its right.
            let modeGap = theme.roles.groupBg.alphaComponent > 0
                ? theme.metrics.groupGap
                : theme.metrics.gap - 2 * theme.metrics.groupPaddingH
            anchorConstraints = [
                centerLeft.trailingAnchor.constraint(equalTo: root.centerXAnchor, constant: theme.metrics.groupPaddingH),
                centerRight.leadingAnchor.constraint(equalTo: centerLeft.trailingAnchor, constant: modeGap),
            ]
        }
        NSLayoutConstraint.activate(anchorConstraints)
    }

    /// Logs when a group sticks out of the bar, groups overlap or the bar is not as wide as its
    /// screen, with every group's frame, so a crowded bar can be traced afterwards.
    private func checkOverflow() {
        guard let theme else { return }
        let named: [(String, GroupView?)] = [
            ("spaces", leftGroup), ("windows", centerLeftGroup), ("mode", centerRightGroup), ("data", rightGroup),
        ]
        let visible = named.compactMap { name, g in g.flatMap { $0.isHidden ? nil : (name, $0.frame.insetBy(dx: theme.metrics.groupPaddingH, dy: 0)) } }
        let bounds = root.bounds
        var problems: [String] = []
        if let screen = root.window?.screen, screen.frame.width != bounds.width {
            problems.append("bar width \(Int(bounds.width)) != screen \(Int(screen.frame.width))")
        }
        for (name, f) in visible where f.minX < bounds.minX || f.maxX > bounds.maxX {
            problems.append("\(name) outside the bar")
        }
        for (i, a) in visible.enumerated() {
            for b in visible[(i + 1)...] where a.1.minX < b.1.maxX && b.1.minX < a.1.maxX {
                problems.append("\(a.0) overlaps \(b.0)")
            }
        }
        let summary = problems.joined(separator: ", ")
        guard summary != lastOverflow else { return }
        lastOverflow = summary
        let frames = named.map { name, g -> String in
            guard let g, !g.isHidden else { return "\(name)=hidden" }
            return "\(name)=\(Int(g.frame.minX))..\(Int(g.frame.maxX))"
        }.joined(separator: " ")
        let notchText = notch.map { "\(Int($0.left))..\(Int($0.right))" } ?? "none"
        let state = "\(frames) notch=\(notchText)"
        log?(problems.isEmpty ? "bar: layout fits again: \(state)" : "bar: overflow: \(summary); \(state)")
    }

    final class RootView: NSView {
        var onLayout: (() -> Void)?

        override func layout() {
            super.layout()
            onLayout?()
        }
    }
}
