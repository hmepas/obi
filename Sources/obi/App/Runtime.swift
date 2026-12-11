import AppKit
import ApplicationServices
import ObiBorders
import ObiWMCore

/// Owns the bar panel, embedded window manager, active border overlay, Unix socket server
/// (CLI and `yabai -m` commands), and the current set of widgets. Reload / theme change rebuilds widgets
/// and updates WM/border config without losing live layout trees.
final class Runtime {
    struct Options {
        var configPath: String?
        var offset: Double = 0
    }

    let log = Log()
    private let options: Options
    private let scheduler = Scheduler()
    private let shell: Shell
    private let layout = BarLayout()
    private var config: Config
    private var theme: Theme
    private var wmStore: WMStore?
    private var panel: BarPanel?
    private var widgets: [Widget] = []
    private var sighup: DispatchSourceSignal?

    // Built-in obi-wm components
    private let wmThread = WMThread()
    private var macBackend: MacOSSystemBackend?
    private var focusBorder: FocusBorderController?
    private var wmController: WMController?
    private var commandDispatcher: CommandDispatcher?
    private var wmSocketServer: WMSocketServer?
    private var karabinerReceiver: KarabinerCommandReceiver?
    private let karabinerQueue = DispatchQueue(label: "obi.karabiner", qos: .userInteractive)
    private var eventMonitor: MacOSEventMonitor?
    private var wmSnapshotUnsub: (() -> Void)?
    private var axPollTimer: Timer?
    private var wmTrackingStarted = false

    init(options: Options) {
        self.options = options
        shell = Shell(log: log)
        config = Config.load(path: options.configPath, log: log)
        config.offset = options.offset
        theme = ThemeRegistry.get(config.theme) ?? ThemeRegistry.get(ThemeRegistry.defaultName)!
    }

    func start() {
        log.info("obi starting, pid \(ProcessInfo.processInfo.processIdentifier)")
        layout.log = { [log] in log.info($0) }
        let panel = BarPanel(height: theme.metrics.barHeight, offset: CGFloat(config.offset))
        panel.contentView = layout.root
        panel.place()
        panel.orderFrontRegardless()
        panel.trackSystemMenuBar()
        self.panel = panel
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.panel?.place()
            self?.layout.updateNotch(BarLayout.NotchSpan.forScreen(NSScreen.screens.first))
        }

        if config.wm.enabled {
            startWindowManager()
        }

        startSocketServer()
        applyKarabinerConfig()
        installSighup()
        rebuild()
    }

    // MARK: - Window Manager lifecycle

    /// The controller, backend and monitor live on `wmThread`; UI stays on main.
    private func startWindowManager() {
        if !SkyLightBridge.shared.displaysHaveSeparateSpaces() {
            log.error("wm: 'Displays have separate Spaces' is disabled; multi-display space management may misbehave")
        }

        let backend = MacOSSystemBackend(log: log, barReserve: barReserve) // main thread: reads NSScreen once
        backend.mcWaitMs = config.wm.spaces.mcWaitMs
        let border = FocusBorderController(compositor: SkyLightBorderCompositor())
        let wm = WMController(
            wmConfig: config.wm,
            bordersConfig: config.borders,
            backend: backend,
            borderPresenter: border
        )
        wm.logger = { [log] msg in log.info("wm: \(msg)") }
        wm.scheduleTimer = { [wmThread, weak wm] delay in
            wmThread.after(delay) { wm?.timerFired() }
        }
        let monitor = MacOSEventMonitor(controller: wm, backend: backend, wmThread: wmThread, log: log)
        monitor.displayDebounceMs = config.wm.spaces.rebalanceDebounceMs

        macBackend = backend
        focusBorder = border
        wmController = wm
        commandDispatcher = CommandDispatcher(controller: wm)
        eventMonitor = monitor
        wmSnapshotUnsub = wm.subscribe { [weak self] snap in
            DispatchQueue.main.async { self?.wmStore?.publish(snap) }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak backend] _ in
            backend?.refreshDisplays()
        }

        if AXIsProcessTrusted() {
            activateWMTracking()
        } else {
            log.error("wm: Accessibility access is not granted; prompting and waiting for permission")
            let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
            startAccessibilityPolling()
        }
    }

    private func activateWMTracking() {
        guard !wmTrackingStarted, let wm = wmController, let monitor = eventMonitor else { return }
        wmTrackingStarted = true
        axPollTimer?.invalidate()
        axPollTimer = nil
        let summary = "layout=\(config.wm.defaultLayout.rawValue), rules=\(config.wm.rules.count), borders=\(config.borders.enabled)"
        wmThread.async { [log] in
            let t0 = Date()
            monitor.start()
            wm.start()
            log.info("wm: started (\(summary)) in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        }
    }

    private func startAccessibilityPolling() {
        axPollTimer?.invalidate()
        axPollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self, AXIsProcessTrusted() else { return }
            self.log.info("wm: Accessibility access granted, activating window tracking")
            self.activateWMTracking()
        }
    }

    // MARK: - Bar lifecycle

    private func rebuild() {
        widgets.forEach { $0.stop() }
        widgets.removeAll()

        if let panel {
            panel.height = theme.metrics.barHeight
            panel.backgroundColor = theme.roles.barBg
            panel.place()
        }
        if wmTrackingStarted, let backend = macBackend, let wm = wmController, backend.setBarReserve(barReserve) {
            wmThread.async { wm.displaysChanged(setChanged: false) }
        }

        let store = WMStore(snapshot: wmStore?.snapshot ?? Snapshot()) { [weak self] args in
            guard let self, let dispatcher = self.commandDispatcher else { return }
            self.wmThread.async { _ = dispatcher.execute(args) }
        }
        wmStore = store

        let ctx = Context(config: config, theme: theme, wm: store, scheduler: scheduler, shell: shell, log: log)
        let slots = WidgetRegistry.make(ctx)
        layout.set(slots, theme: theme, notch: BarLayout.NotchSpan.forScreen(NSScreen.screens.first))
        widgets = slots.all
        widgets.forEach { $0.start(ctx) }
        log.info("widgets built: \(widgets.count), theme \(theme.name)")
    }

    private var barReserve: CGFloat { theme.metrics.barHeight + CGFloat(config.offset) }

    /// Returns an error message when the new config could not be applied completely.
    @discardableResult
    func reload() -> String? {
        var fresh = Config.load(path: options.configPath, log: log)
        fresh.offset = options.offset
        config = fresh
        if let t = ThemeRegistry.get(config.theme) { theme = t }
        eventMonitor?.displayDebounceMs = config.wm.spaces.rebalanceDebounceMs
        if let wm = wmController, let backend = macBackend {
            let wmCfg = config.wm
            let borders = config.borders
            wmThread.async {
                backend.mcWaitMs = wmCfg.spaces.mcWaitMs
                wm.reloadConfig(wm: wmCfg, borders: borders)
            }
        }
        let karabinerError = applyKarabinerConfig()
        rebuild()
        return karabinerError
    }

    func setTheme(_ name: String) -> Bool {
        guard let t = ThemeRegistry.get(name) else { return false }
        theme = t
        rebuild()
        return true
    }

    // MARK: - Unix socket (CLI and `yabai -m` commands)

    private func startSocketServer() {
        let socketPath = ProcessInfo.processInfo.environment["OBI_WM_SOCKET"] ?? config.wm.socketPath
        let server = WMSocketServer(path: socketPath, handlerQueue: DispatchQueue(label: "obi.socket.handler")) { [weak self] args in
            self?.handleCommand(args) ?? .fail("obi: shutting down")
        }
        do {
            try server.start()
            log.info("listening on \(socketPath)")
        } catch {
            log.error("failed to start unix socket at \(socketPath): \(error)")
        }
        wmSocketServer = server
    }

    // MARK: - Karabiner-Elements `send_user_command`

    /// Starts, moves or stops the receiver so it matches `[karabiner]`; on reload it also rebinds
    /// a socket file that was removed. A move keeps the old receiver until the new one listens.
    /// Runs on main. Returns the error when the receiver could not listen.
    @discardableResult
    private func applyKarabinerConfig() -> String? {
        let cfg = config.karabiner
        guard cfg.enabled else {
            stopKarabinerReceiver()
            return nil
        }
        let path = cfg.socketPath
        if let current = karabinerReceiver, current.path == path, current.ownsSocketFile {
            return nil
        }

        let receiver = KarabinerCommandReceiver(path: path, queue: karabinerQueue, handler: { [weak self] args in
            guard let self else { return }
            let response = self.handleCommand(args)
            if response.exitCode != 0 {
                let reason = response.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                self.log.error("karabiner: '\(args.joined(separator: " "))' failed (\(response.exitCode)): \(reason)")
            }
        }, onError: { [weak self] message in
            self?.log.error(message)
        })
        do {
            try receiver.start()
            stopKarabinerReceiver()
            karabinerReceiver = receiver
            log.info("karabiner: listening on \(path)")
            return nil
        } catch {
            let message = "karabiner: failed to listen on \(path): \(error.localizedDescription)"
            log.error(message)
            return message
        }
    }

    private func stopKarabinerReceiver() {
        guard let old = karabinerReceiver else { return }
        old.stop()
        karabinerReceiver = nil
        log.info("karabiner: stopped listening on \(old.path)")
    }

    /// Runs on the socket handler queue or the Karabiner queue, never on main. `obi reload` / `obi theme` are app commands and run
    /// on main; everything else is a `yabai -m`-style command and runs on the WM thread.
    private func handleCommand(_ args: [String]) -> CommandResponse {
        if args.first == "obi" {
            return DispatchQueue.main.sync { handleAppCommand(args) }
        }
        guard let dispatcher = commandDispatcher else {
            return .fail("obi-wm is disabled ([wm] enabled = false)")
        }
        return wmThread.sync { dispatcher.execute(args) }
    }

    private func handleAppCommand(_ args: [String]) -> CommandResponse {
        switch args.dropFirst().first {
        case "reload":
            log.info("reload requested over socket")
            if let error = reload() {
                return .fail(error + "\n")
            }
            return .ok()
        case "theme":
            guard args.count >= 3 else { return .fail("usage: obi theme <name>") }
            return setTheme(args[2]) ? .ok() : .fail("unknown theme '\(args[2])'")
        default:
            return .fail("unknown obi command '\(args.dropFirst().joined(separator: " "))'")
        }
    }

    private func installSighup() {
        signal(SIGHUP, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGHUP, queue: .main)
        source.setEventHandler { [weak self] in
            self?.log.info("SIGHUP: reloading")
            self?.reload()
        }
        source.resume()
        sighup = source
    }
}
