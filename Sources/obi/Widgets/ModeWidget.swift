import AppKit

/// Hammerspoon / WM mode badge read from `[bar] mode_file` (e.g. `APP_RUN`).
/// Sits to the right of the notch, or immediately to the right of the space layout badge
/// on displays without a notch.
final class ModeWidget: Widget {
    private struct Mode: Decodable {
        let mode: String
        let color: String
    }

    private let theme: Theme
    private let pill: PillView
    private let label: NSTextField
    var view: NSView { pill }
    private var ctx: Context!
    private var watcher: DispatchSourceFileSystemObject?
    private var stopped = false

    init(theme: Theme) {
        self.theme = theme
        pill = PillView(theme: theme)
        label = pill.addLabel("", color: theme.roles.badgeText)
        label.font = NSFontManager.shared.convert(theme.font, toHaveTrait: .italicFontMask)
        // A long mode name truncates instead of running into the data group.
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultHigh - 1, for: .horizontal)
        pill.isHidden = true
    }

    func start(_ ctx: Context) {
        self.ctx = ctx
        stopped = false
        render(readMode())
        watchModeFile()
    }

    func stop() {
        stopped = true
        watcher?.cancel()
        watcher = nil
    }

    /// Hammerspoon rewrites the mode file in place; watching it means no HTTP ping is required
    /// (the dev instance on another port would otherwise never hear about mode changes).
    private func watchModeFile() {
        guard !stopped else { return }
        watcher?.cancel()
        let fd = open(ctx.config.modeFile, O_EVTONLY)
        guard fd >= 0 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.watchModeFile() }
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .delete, .rename],
            queue: .main
        )
        source.setEventHandler { [weak self, weak source] in
            guard let self, let source, !self.stopped else { return }
            let flags = source.data
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
                guard let self, !self.stopped else { return }
                self.render(self.readMode())
            }
            if flags.contains(.delete) || flags.contains(.rename) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.watchModeFile() }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    private func readMode() -> Mode {
        guard let data = FileManager.default.contents(atPath: ctx.config.modeFile),
              let parsed = try? JSONDecoder().decode(Mode.self, from: data) else {
            return Mode(mode: "", color: "")
        }
        return parsed
    }

    private func render(_ mode: Mode) {
        let modeName = mode.mode.trimmingCharacters(in: .whitespaces)
        if modeName.isEmpty || modeName == "default" {
            pill.isHidden = true
            return
        }
        pill.background = theme.palette.color(named: mode.color) ?? theme.roles.pillBg
        label.stringValue = modeName.uppercased()
        pill.isHidden = false
    }
}
