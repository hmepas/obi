import AppKit
import ObiWMCore

let usage = """
usage:
  obi [--offset PX] [--config PATH]              run the bar + WM
  obi install | uninstall                        manage the launchd agent
                                                 (a `yabai` symlink to this binary makes it a yabai CLI)
  obi reload                                     reload config.toml in the running instance
  obi theme                                      list available themes
  obi theme <name>                               switch the running instance to a theme
  obi -m <domain> <args...>                      send a yabai-compatible WM command over unix socket
  obi wm rebalance [--apply-rules]               rebalance Mission Control spaces and labels
  obi wm rearrange                               apply all configured [[wm.rules]] to open windows
  obi wm selftest [--live-swipe]                 verify macOS private APIs (Accessibility, SkyLight)
  obi wm e2e [--spaces]                          live end-to-end check against the running obi
                                                 (opens test windows; run on an empty space)
"""

func option(_ name: String, in args: [String]) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

let invokedName = URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent
let args = Array(CommandLine.arguments.dropFirst())
let configPath = option("--config", in: args)

func resolvedSocketPath() -> String {
    if let env = ProcessInfo.processInfo.environment["OBI_WM_SOCKET"], !env.isEmpty {
        return env
    }
    return Config.load(path: configPath, log: nil).wm.socketPath
}

func runSocketCommand(_ cmdArgs: [String]) -> Never {
    let response = WMSocketClient.send(args: cmdArgs, socketPath: resolvedSocketPath())
    if !response.stdout.isEmpty, let data = response.stdout.data(using: .utf8) {
        FileHandle.standardOutput.write(data)
    }
    if !response.stderr.isEmpty, let data = response.stderr.data(using: .utf8) {
        FileHandle.standardError.write(data)
    }
    exit(response.exitCode)
}

// Multicall mode: when invoked through the `yabai` symlink.
if invokedName == "yabai" {
    switch args.first {
    case "--version", "-v":
        print("yabai-v7.1.25 (obi-wm)")
        exit(0)
    case "-m", "--message":
        runSocketCommand(args)
    case "-h", "--help":
        print("yabai (obi-wm, invoked through a yabai symlink)\nusage: yabai -m <domain> <args...>")
        exit(0)
    default:
        let msg = "yabai (obi-wm): unsupported flag '\(args.first ?? "")'\n"
        FileHandle.standardError.write(msg.data(using: .utf8)!)
        exit(1)
    }
}

switch args.first {
case "-m", "--message":
    runSocketCommand(args)
case "wm":
    if args.count >= 2 && args[1] == "selftest" {
        exit(MacOSSelfTest.run(liveSwipe: args.contains("--live-swipe")))
    }
    if args.count >= 2 && args[1] == "e2e" {
        exit(LiveE2E.run(socketPath: resolvedSocketPath(), withSpaceSwitch: args.contains("--spaces")))
    }
    runSocketCommand(args)
case "install":
    exit(Install.install())
case "uninstall":
    exit(Install.uninstall())
case "reload":
    runSocketCommand(["obi", "reload"])
case "theme":
    guard args.count >= 2 else {
        for name in ThemeRegistry.all.keys.sorted() { print(name) }
        exit(0)
    }
    runSocketCommand(["obi", "theme", args[1]])
case "-h", "--help", "help":
    print(usage)
    exit(0)
case "--version", "-v":
    print("obi-wm 0.2.11")
    exit(0)
case .some(let cmd) where !cmd.hasPrefix("--"):
    print("unknown command: \(cmd)\n\(usage)")
    exit(2)
default:
    let options = Runtime.Options(
        configPath: configPath,
        offset: option("--offset", in: args).flatMap(Double.init) ?? 0
    )
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate(options: options)
    app.delegate = delegate
    app.run()
}
