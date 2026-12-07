import AppKit

/// `Mon 7 Dec 23:00` in one pill, refreshed on the minute boundary; the time keeps its own
/// colour (`timeText`). Click opens Calendar.
final class DateTimeWidget: PollingWidget<Date> {
    override var interval: TimeInterval { 60 }
    override var alignToMinute: Bool { true }
    private let timeLabel: NSTextField
    private let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "EEE d MMM"
        return f
    }()
    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "HH:mm"
        return f
    }()

    override init(theme: Theme) {
        timeLabel = PillView.makeLabel("", theme: theme, color: theme.roles.timeText)
        super.init(theme: theme)
        pill.stack.spacing = 10
        pill.stack.addArrangedSubview(timeLabel)
    }

    override func configure() {
        pill.onClick = { [weak self] _ in self?.ctx.shell.open(app: "Calendar") }
    }

    override func fetch() throws -> Date { Date() }

    override func render(_ model: Date) {
        pill.text = dateFormatter.string(from: model)
        timeLabel.stringValue = timeFormatter.string(from: model)
        pill.isHidden = false
    }
}
