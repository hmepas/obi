import AppKit
import ObiWMCore

/// Windows of the focused space (any display) as app icons sorted left-to-right, followed by
/// the space label when hidden from SpacesWidget (`[spaces] show_excluded_when_focused`) and
/// the space layout badge (`bsp` / `stack` / `float`) anchored on the right edge of the group.
final class ProcessWidget: Widget {
    private let theme: Theme
    private let stack = NSStackView()
    var view: NSView { stack }
    private var ctx: Context!
    private var sub: WMStore.Subscription?

    init(theme: Theme) {
        self.theme = theme
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = theme.metrics.gap
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.setClippingResistancePriority(.defaultLow, for: .horizontal)
        stack.isHidden = true
    }

    func start(_ ctx: Context) {
        self.ctx = ctx
        sub = ctx.wm.subscribe { [weak self] snap in self?.render(snap) }
        render(ctx.wm.snapshot)
    }

    func stop() {
        sub?.cancel()
        sub = nil
    }

    private func render(_ snap: Snapshot) {
        for v in stack.arrangedSubviews {
            stack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        guard let space = snap.focusedSpace else {
            stack.isHidden = true
            return
        }

        let excluded = ctx.config.appsExclude
        let windows = snap.windows
            .filter { $0.space == space.index && !$0.isMinimized && !$0.isPanel && !excluded.contains($0.app.lowercased()) }
            .sorted { a, b in
                if a.frame.x != b.frame.x { return a.frame.x < b.frame.x }
                if a.frame.y != b.frame.y { return a.frame.y < b.frame.y }
                if a.stackIndex != b.stackIndex { return a.stackIndex < b.stackIndex }
                return a.id < b.id
            }
        let symbols = ctx.config.appIcons
        let floatShadow = ctx.config.spacesFloatShadow
        for w in windows {
            let pill = PillView(theme: theme)
            if floatShadow && w.isFloating {
                // No pill to carry focus: the accent tints the glyph, unfocused icons are dimmed.
                pill.floats = true
                pill.stack.addArrangedSubview(AppIcons.view(
                    app: w.app, pid: w.pid, size: theme.metrics.iconSize,
                    tint: w.hasFocus ? theme.roles.focusedBg : theme.roles.pillText,
                    alpha: w.hasFocus ? 1 : 0.5, symbols: symbols
                ))
            } else {
                pill.background = w.hasFocus ? theme.roles.focusedBg : theme.roles.pillBg
                pill.stack.addArrangedSubview(AppIcons.view(
                    app: w.app, pid: w.pid, size: theme.metrics.iconSize,
                    tint: w.hasFocus ? theme.roles.focusedText : theme.roles.pillText, symbols: symbols
                ))
            }
            pill.onClick = { [weak self] _ in self?.ctx.wm.focusWindow(id: w.id) }
            stack.addArrangedSubview(pill)
            stack.setVisibilityPriority(.detachOnlyIfNecessary, for: pill)
        }

        // An excluded space has no pill in SpacesWidget; name it here so the user still sees where they are.
        if ctx.config.spacesShowExcludedWhenFocused && ctx.config.spacesExclude.contains(space.label) {
            let pill = PillView(theme: theme, paddingH: theme.metrics.spacePaddingH)
            pill.background = theme.roles.focusedBg
            _ = pill.addLabel(space.label.isEmpty ? String(space.index) : space.label, color: theme.roles.focusedText)
            stack.addArrangedSubview(pill)
        }

        let layout = PillView(theme: theme)
        layout.background = theme.roles.layoutBadgeBg
        _ = layout.addLabel(space.type, color: theme.roles.layoutBadgeText)
        stack.addArrangedSubview(layout)

        stack.isHidden = false
    }
}
