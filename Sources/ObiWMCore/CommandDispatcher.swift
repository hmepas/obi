import Foundation

public struct CommandResponse: Codable, Equatable, Sendable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String

    public init(exitCode: Int32, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }

    public static func ok(_ stdout: String = "") -> CommandResponse {
        CommandResponse(exitCode: 0, stdout: stdout, stderr: "")
    }

    public static func fail(_ stderr: String = "", code: Int32 = 1) -> CommandResponse {
        CommandResponse(exitCode: code, stdout: "", stderr: stderr.isEmpty ? "" : (stderr.hasSuffix("\n") ? stderr : stderr + "\n"))
    }
}

/// Parses and executes `yabai -m ...` and `obi wm ...` commands against a `WMController`.
public final class CommandDispatcher {
    public let controller: WMController
    private let encoder: JSONEncoder

    public init(controller: WMController) {
        self.controller = controller
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = enc
    }

    public func execute(_ rawArgs: [String]) -> CommandResponse {
        var args = rawArgs
        if args.first == "-m" || args.first == "--message" {
            args.removeFirst()
        }
        guard let domain = args.first else {
            return .fail("missing command domain")
        }
        let rest = Array(args.dropFirst())
        let started = Date()
        let response: CommandResponse
        switch domain {
        case "query":
            return handleQuery(rest)
        case "space":
            response = handleSpace(rest)
        case "display":
            response = handleDisplay(rest)
        case "window":
            response = handleWindow(rest)
        case "rule":
            response = handleRule(rest)
        case "config":
            response = handleConfig(rest)
        case "wm":
            response = handleWM(rest)
        default:
            response = .fail("unknown domain '\(domain)'")
        }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        controller.logInfo("cmd: \(args.joined(separator: " ")) -> \(response.exitCode == 0 ? "ok" : "err(\(response.exitCode)) \(response.stderr.trimmingCharacters(in: .whitespacesAndNewlines))") \(ms)ms focus=\(controller.focusedWindowID.map(String.init) ?? "nil") space=\(controller.focusedSpaceID.flatMap { controller.space(id: $0) }.map { $0.label.isEmpty ? "#\($0.index)" : $0.label } ?? "nil")")
        return response
    }

    // MARK: - query

    private func handleQuery(_ args: [String]) -> CommandResponse {
        guard let kind = args.first else {
            return .fail("query requires --spaces, --windows, or --displays")
        }
        let rest = Array(args.dropFirst())

        switch kind {
        case "--spaces":
            var spaceFilter: SpaceSelector?
            var displayFilter: DisplaySelector?
            var i = 0
            while i < rest.count {
                switch rest[i] {
                case "--space":
                    if i + 1 < rest.count && !rest[i + 1].hasPrefix("--") {
                        spaceFilter = controller.parseSpaceSelector(rest[i + 1])
                        i += 2
                    } else {
                        spaceFilter = .focused
                        i += 1
                    }
                case "--display":
                    if i + 1 < rest.count && !rest[i + 1].hasPrefix("--") {
                        guard let sel = parseDisplaySelector(rest[i + 1]) else {
                            return .fail("invalid display selector '\(rest[i + 1])'")
                        }
                        displayFilter = sel
                        i += 2
                    } else {
                        displayFilter = .focused
                        i += 1
                    }
                default:
                    return .fail("unknown query --spaces option '\(rest[i])'")
                }
            }

            if let spaceFilter {
                guard let sp = controller.resolveSpace(spaceFilter) else {
                    return .fail("could not locate space")
                }
                return encodeJSON(sp)
            }
            var list = controller.spaces
            if let displayFilter {
                guard let disp = controller.resolveDisplay(displayFilter) else {
                    return .fail("could not locate display")
                }
                list = list.filter { $0.display == disp.index }
            }
            return encodeJSON(list)

        case "--windows":
            var windowFilter: WindowSelector?
            var spaceFilter: SpaceSelector?
            var displayFilter: DisplaySelector?
            var i = 0
            while i < rest.count {
                switch rest[i] {
                case "--window":
                    if i + 1 < rest.count && !rest[i + 1].hasPrefix("--") {
                        guard let sel = parseWindowSelector(rest[i + 1]) else {
                            return .fail("invalid window selector '\(rest[i + 1])'")
                        }
                        windowFilter = sel
                        i += 2
                    } else {
                        windowFilter = .focused
                        i += 1
                    }
                case "--space":
                    if i + 1 < rest.count && !rest[i + 1].hasPrefix("--") {
                        spaceFilter = controller.parseSpaceSelector(rest[i + 1])
                        i += 2
                    } else {
                        spaceFilter = .focused
                        i += 1
                    }
                case "--display":
                    if i + 1 < rest.count && !rest[i + 1].hasPrefix("--") {
                        guard let sel = parseDisplaySelector(rest[i + 1]) else {
                            return .fail("invalid display selector '\(rest[i + 1])'")
                        }
                        displayFilter = sel
                        i += 2
                    } else {
                        displayFilter = .focused
                        i += 1
                    }
                default:
                    return .fail("unknown query --windows option '\(rest[i])'")
                }
            }

            if let windowFilter {
                guard let win = controller.resolveWindow(windowFilter) else {
                    return .fail("could not locate window")
                }
                return encodeJSON(win)
            }
            var list = controller.windows
            if let spaceFilter {
                guard let sp = controller.resolveSpace(spaceFilter) else {
                    return .fail("could not locate space")
                }
                list = list.filter { $0.space == sp.index }
            }
            if let displayFilter {
                guard let disp = controller.resolveDisplay(displayFilter) else {
                    return .fail("could not locate display")
                }
                list = list.filter { $0.display == disp.index }
            }
            return encodeJSON(list)

        case "--displays":
            var displayFilter: DisplaySelector?
            var i = 0
            while i < rest.count {
                if rest[i] == "--display" {
                    if i + 1 < rest.count && !rest[i + 1].hasPrefix("--") {
                        guard let sel = parseDisplaySelector(rest[i + 1]) else {
                            return .fail("invalid display selector '\(rest[i + 1])'")
                        }
                        displayFilter = sel
                        i += 2
                    } else {
                        displayFilter = .focused
                        i += 1
                    }
                } else {
                    return .fail("unknown query --displays option '\(rest[i])'")
                }
            }
            if let displayFilter {
                guard let disp = controller.resolveDisplay(displayFilter) else {
                    return .fail("could not locate display")
                }
                return encodeJSON(disp)
            }
            return encodeJSON(controller.displays)

        default:
            return .fail("unknown query target '\(kind)'")
        }
    }

    // MARK: - space

    private func handleSpace(_ args: [String]) -> CommandResponse {
        guard !args.isEmpty else { return .fail("space requires an action") }
        var idx = 0
        var selector: SpaceSelector = .focused
        if !args[0].hasPrefix("--") {
            selector = controller.parseSpaceSelector(args[0])
            idx = 1
        }
        guard idx < args.count else { return .fail("space requires an action") }

        while idx < args.count {
            let cmd = args[idx]
            idx += 1
            switch cmd {
            case "--focus":
                guard idx < args.count else { return .fail("space --focus requires a target") }
                let target = controller.parseSpaceSelector(args[idx])
                idx += 1
                guard controller.focusSpace(target) else {
                    return .fail("could not focus space")
                }
            case "--label":
                let label: String
                if idx < args.count && !args[idx].hasPrefix("--") {
                    label = args[idx]
                    idx += 1
                } else {
                    label = ""
                }
                guard controller.labelSpace(selector, label: label) else {
                    return .fail("could not label space")
                }
            case "--layout":
                guard idx < args.count, let layout = LayoutType(rawValue: args[idx]) else {
                    return .fail("space --layout requires bsp, stack, or float")
                }
                idx += 1
                guard controller.setSpaceLayout(selector, layout: layout) else {
                    return .fail("could not set space layout")
                }
            case "--rotate":
                guard idx < args.count, let deg = Int(args[idx]) else {
                    return .fail("space --rotate requires 90, 180, or 270")
                }
                idx += 1
                guard controller.rotateSpace(selector, degrees: deg) else {
                    return .fail("could not rotate space")
                }
            case "--rotate-or-bsp":
                guard idx < args.count, let deg = Int(args[idx]), [90, 180, 270].contains(deg) else {
                    return .fail("space --rotate-or-bsp requires 90, 180, or 270")
                }
                idx += 1
                guard controller.rotateSpaceOrSetBSP(selector, degrees: deg) else {
                    return .fail("could not rotate space or set bsp layout")
                }
            default:
                return .fail("unsupported space command '\(cmd)'")
            }
        }
        return .ok()
    }

    // MARK: - display

    private func handleDisplay(_ args: [String]) -> CommandResponse {
        guard !args.isEmpty else { return .fail("display requires an action") }
        var idx = 0
        if !args[0].hasPrefix("--") {
            idx = 1
        }
        guard idx < args.count else { return .fail("display requires an action") }
        let cmd = args[idx]
        idx += 1
        switch cmd {
        case "--focus":
            guard idx < args.count, let target = parseDisplaySelector(args[idx]) else {
                return .fail("display --focus requires a valid display selector")
            }
            guard controller.focusDisplay(target) else {
                return .fail("could not focus display")
            }
            return .ok()
        default:
            return .fail("unsupported display command '\(cmd)'")
        }
    }

    // MARK: - window

    private func handleWindow(_ args: [String]) -> CommandResponse {
        guard !args.isEmpty else { return .fail("window requires an action") }
        var idx = 0
        var selector: WindowSelector = .focused
        if !args[0].hasPrefix("--") {
            guard let parsed = parseWindowSelector(args[0]) else {
                return .fail("invalid window selector '\(args[0])'")
            }
            selector = parsed
            idx = 1
        }
        guard idx < args.count else { return .fail("window requires an action") }

        // Support chained actions such as:
        //   window <id> --space sG --focus
        //   window <id> --space mouse --focus <id>
        //   window --display 2 --focus
        while idx < args.count {
            let cmd = args[idx]
            idx += 1
            switch cmd {
            case "--focus":
                if idx < args.count && !args[idx].hasPrefix("--") {
                    guard let target = parseWindowFocusTarget(args[idx]) else {
                        return .fail("invalid window --focus target '\(args[idx])'")
                    }
                    idx += 1
                    guard controller.focusWindow(target) else {
                        return .fail("could not focus window")
                    }
                } else {
                    guard let win = controller.resolveWindow(selector) else {
                        return .fail("could not locate window")
                    }
                    guard controller.focusWindow(.id(win.id)) else {
                        return .fail("could not focus window")
                    }
                }

            case "--focus-or-display":
                guard idx < args.count, let dir = Direction(rawValue: args[idx]) else {
                    return .fail("window --focus-or-display requires west, east, north, or south")
                }
                idx += 1
                guard controller.focusWindowOrDisplay(dir) else {
                    return .fail("nothing to focus \(dir.rawValue)")
                }

            case "--warp":
                guard idx < args.count, let dir = Direction(rawValue: args[idx]) else {
                    return .fail("window --warp requires west, east, north, or south")
                }
                idx += 1
                guard controller.warpWindow(selector, direction: dir) else {
                    return .fail("could not warp window")
                }

            case "--swap":
                guard idx < args.count, let dir = Direction(rawValue: args[idx]) else {
                    return .fail("window --swap requires west, east, north, or south")
                }
                idx += 1
                guard controller.swapWindow(selector, direction: dir) else {
                    return .fail("could not swap window")
                }

            case "--move":
                if idx < args.count, let (dir, step) = parseDirectionalMove(args[idx]) {
                    idx += 1
                    guard controller.moveWindow(selector, direction: dir, step: step) else {
                        return .fail("could not move window \(dir.rawValue)")
                    }
                    continue
                }
                guard idx < args.count, let spec = parseMoveSpec(args[idx]) else {
                    return .fail("window --move requires rel:<dx>:<dy>, abs:<x>:<y> or <dir>[:<step>]")
                }
                idx += 1
                guard controller.moveWindow(selector, spec: spec) else {
                    return .fail("could not move window")
                }

            case "--resize":
                guard idx < args.count, let spec = parseResizeSpec(args[idx]) else {
                    return .fail("window --resize requires abs:<w>:<h>, <edge>:<dx>:<dy>, grow:<step> or shrink:<step>")
                }
                idx += 1
                guard controller.resizeWindow(selector, spec: spec) else {
                    return .fail("could not resize window")
                }

            case "--space":
                guard idx < args.count else { return .fail("window --space requires a target") }
                let target = controller.parseSpaceSelector(args[idx])
                idx += 1
                var followFocus = false
                if idx < args.count && args[idx] == "--focus" {
                    followFocus = true
                    idx += 1
                    // Consume optional trailing window id (e.g. `new-ghostty-window.sh`: `--space mouse --focus "$id"`)
                    if idx < args.count && !args[idx].hasPrefix("--") && Int(args[idx]) != nil {
                        idx += 1
                    }
                }
                guard controller.moveWindowToSpace(selector, target: target, followFocus: followFocus) else {
                    return .fail("could not move window to space")
                }

            case "--display":
                guard idx < args.count, let target = parseDisplaySelector(args[idx]) else {
                    return .fail("window --display requires a valid display selector")
                }
                idx += 1
                var followFocus = false
                if idx < args.count && args[idx] == "--focus" {
                    followFocus = true
                    idx += 1
                    if idx < args.count && !args[idx].hasPrefix("--") && Int(args[idx]) != nil {
                        idx += 1
                    }
                }
                guard controller.moveWindowToDisplay(selector, target: target, followFocus: followFocus) else {
                    return .fail("could not move window to display")
                }

            case "--toggle":
                guard idx < args.count, let kind = WindowToggleKind(rawValue: args[idx]) else {
                    return .fail("window --toggle supports float, float-center, split, zoom-fullscreen, native-fullscreen")
                }
                idx += 1
                guard controller.toggleWindow(selector, kind: kind) else {
                    return .fail("could not toggle window property")
                }

            case "--close":
                guard controller.closeWindow(selector) else {
                    return .fail("could not close window")
                }

            default:
                return .fail("unsupported window command '\(cmd)'")
            }
        }
        return .ok()
    }

    // MARK: - rule

    private func handleRule(_ args: [String]) -> CommandResponse {
        guard let cmd = args.first else { return .fail("rule requires --add, --apply, --remove, or --list") }
        let rest = Array(args.dropFirst())

        switch cmd {
        case "--add":
            guard let rule = parseRuleArgs(rest) else {
                return .fail("invalid rule specification")
            }
            controller.ruleEngine.addRuntimeRule(rule)
            return .ok()

        case "--apply":
            if rest.isEmpty {
                _ = controller.applyAllRulesToExistingWindows()
                return .ok()
            }
            guard let rule = parseRuleArgs(rest) else {
                return .fail("invalid rule specification")
            }
            _ = controller.applyAdHocRule(rule)
            return .ok()

        case "--remove":
            guard let target = rest.first else { return .fail("rule --remove requires a label or index") }
            guard controller.ruleEngine.removeRule(labelOrIndex: target) else {
                return .fail("rule '\(target)' not found")
            }
            return .ok()

        case "--list":
            struct RuleSummary: Encodable {
                let index: Int
                let label: String
                let app: String
                let title: String
                let space: String
                let manage: Bool?
                let oneShot: Bool
                enum CodingKeys: String, CodingKey {
                    case index, label, app, title, space, manage
                    case oneShot = "one-shot"
                }
            }
            let list = controller.ruleEngine.allEntries.enumerated().map { idx, entry in
                RuleSummary(
                    index: idx,
                    label: entry.rule.label ?? "",
                    app: entry.rule.app ?? "",
                    title: entry.rule.title ?? "",
                    space: entry.rule.space ?? "",
                    manage: entry.rule.manage,
                    oneShot: entry.rule.oneShot
                )
            }
            return encodeJSON(list)

        default:
            return .fail("unsupported rule command '\(cmd)'")
        }
    }

    // MARK: - config & wm

    private func handleConfig(_ args: [String]) -> CommandResponse {
        guard !args.isEmpty else { return .fail("config requires a key") }
        if args.count == 1 {
            let wm = controller.wmConfig
            switch args[0] {
            case "layout": return .ok(wm.defaultLayout.rawValue + "\n")
            case "window_gap": return .ok("\(Int(wm.windowGap))\n")
            case "mouse_follows_focus": return .ok((wm.mouseFollowsFocus ? "on" : "off") + "\n")
            default: return .fail("unknown config key '\(args[0])'")
            }
        }
        var cfg = controller.wmConfig
        var i = 0
        while i + 1 < args.count {
            let k = args[i]
            let v = args[i + 1]
            i += 2
            switch k {
            case "layout":
                if let l = LayoutType(rawValue: v) { cfg.defaultLayout = l }
            case "window_gap":
                if let d = Double(v) { cfg.windowGap = d }
            case "top_padding":
                if let d = Double(v) { cfg.topPadding = d }
            case "bottom_padding":
                if let d = Double(v) { cfg.bottomPadding = d }
            case "left_padding":
                if let d = Double(v) { cfg.leftPadding = d }
            case "right_padding":
                if let d = Double(v) { cfg.rightPadding = d }
            case "mouse_follows_focus":
                cfg.mouseFollowsFocus = (v == "on" || v == "true")
            case "window_zoom_persist":
                cfg.windowZoomPersist = (v == "on" || v == "true")
            case "window_placement":
                if let p = WindowPlacement(rawValue: v) { cfg.windowPlacement = p }
            case "window_insertion_point":
                if let p = InsertionPoint(rawValue: v) { cfg.windowInsertionPoint = p }
            case "window_origin_display":
                if let p = OriginDisplay(rawValue: v) { cfg.windowOriginDisplay = p }
            default:
                break
            }
        }
        controller.reloadConfig(wm: cfg, borders: controller.bordersConfig)
        return .ok()
    }

    private func handleWM(_ args: [String]) -> CommandResponse {
        guard let sub = args.first else { return .fail("wm requires rebalance or rearrange") }
        switch sub {
        case "rebalance":
            let applyRules = args.contains("--apply-rules")
            let report = SpaceRebalancer.rebalance(controller: controller, applyRules: applyRules)
            struct ReportJSON: Encodable {
                let displays: Int
                let spacesAdded: Int
                let spacesRemoved: Int
                let labelsAssigned: Int
                let windowsRestored: Int
                let rulesApplied: Int
            }
            return encodeJSON(ReportJSON(
                displays: report.displayCount,
                spacesAdded: report.spacesAdded,
                spacesRemoved: report.spacesRemoved,
                labelsAssigned: report.labelsAssigned,
                windowsRestored: report.windowsRestored,
                rulesApplied: report.rulesApplied
            ))
        case "rearrange":
            let count = controller.applyAllRulesToExistingWindows()
            return .ok("{\"rulesApplied\": \(count)}\n")
        default:
            return .fail("unknown wm subcommand '\(sub)'")
        }
    }

    // MARK: - Parsers

    private func parseDisplaySelector(_ raw: String) -> DisplaySelector? {
        switch raw {
        case "recent": return .recent
        case "mouse": return .mouse
        case "west": return .direction(.west)
        case "east": return .direction(.east)
        case "north": return .direction(.north)
        case "south": return .direction(.south)
        default:
            if let idx = Int(raw) { return .index(idx) }
            return nil
        }
    }

    private func parseWindowSelector(_ raw: String) -> WindowSelector? {
        if raw == "uncle" { return .uncle }
        if let id = Int(raw) { return .id(id) }
        return nil
    }

    private func parseWindowFocusTarget(_ raw: String) -> WindowFocusTarget? {
        switch raw {
        case "west": return .direction(.west)
        case "east": return .direction(.east)
        case "north": return .direction(.north)
        case "south": return .direction(.south)
        case "recent": return .recent
        case "stack.next": return .stackNext
        case "stack.prev": return .stackPrev
        case "stack.first": return .stackFirst
        case "stack.last": return .stackLast
        case "next": return .next
        case "prev": return .prev
        default:
            if let id = Int(raw) { return .id(id) }
            return nil
        }
    }

    private func parseMoveSpec(_ raw: String) -> WindowMoveSpec? {
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let a = Double(parts[1]), let b = Double(parts[2]) else { return nil }
        switch parts[0] {
        case "abs": return .abs(x: a, y: b)
        case "rel": return .rel(dx: a, dy: b)
        default: return nil
        }
    }

    private func parseDirectionalMove(_ raw: String) -> (Direction, Double)? {
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count <= 2, let dir = Direction(rawValue: parts[0]) else { return nil }
        guard parts.count == 2 else { return (dir, 100) }
        guard let step = Double(parts[1]), step.isFinite, step > 0 else { return nil }
        return (dir, step)
    }

    private func parseResizeSpec(_ raw: String) -> WindowResizeSpec? {
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 2, let step = Double(parts[1]), step.isFinite, step > 0 {
            switch parts[0] {
            case "grow": return .grow(step)
            case "shrink": return .grow(-step)
            default: return nil
            }
        }
        guard parts.count == 3, let a = Double(parts[1]), let b = Double(parts[2]) else { return nil }
        switch parts[0] {
        case "abs": return .abs(w: a, h: b)
        case "left": return .edge(.west, dx: a, dy: b)
        case "right": return .edge(.east, dx: a, dy: b)
        case "top": return .edge(.north, dx: a, dy: b)
        case "bottom": return .edge(.south, dx: a, dy: b)
        default: return nil
        }
    }

    private func parseRuleArgs(_ args: [String]) -> WindowRule? {
        var rule = WindowRule()
        var sawField = false
        for token in args {
            if token == "--one-shot" {
                rule.oneShot = true
                continue
            }
            let negated: Bool
            let key: String
            let value: String
            if let range = token.range(of: "!=") {
                negated = true
                key = String(token[..<range.lowerBound])
                value = String(token[range.upperBound...])
            } else if let eq = token.firstIndex(of: "=") {
                negated = false
                key = String(token[..<eq])
                value = String(token[token.index(after: eq)...])
            } else {
                return nil
            }
            sawField = true
            switch key {
            case "label": rule.label = value
            case "app": if negated { rule.appNot = value } else { rule.app = value }
            case "title": if negated { rule.titleNot = value } else { rule.title = value }
            case "role": if negated { rule.roleNot = value } else { rule.role = value }
            case "subrole": if negated { rule.subroleNot = value } else { rule.subrole = value }
            case "manage": rule.manage = (value == "on" || value == "true")
            case "space":
                let parsed = WindowRule.parseSpaceSpec(value)
                rule.space = parsed.space
                rule.followSpace = parsed.follow
            case "display":
                if let d = Int(value.hasPrefix("^") ? String(value.dropFirst()) : value) {
                    rule.display = d
                    if value.hasPrefix("^") { rule.followSpace = true }
                }
            default:
                break // ignore SA-only keys like sub-layer, opacity gracefully
            }
        }
        return sawField ? rule : nil
    }

    private func encodeJSON<T: Encodable>(_ value: T) -> CommandResponse {
        guard let data = try? encoder.encode(value),
              let str = String(data: data, encoding: .utf8) else {
            return .fail("failed to encode json")
        }
        return .ok(str + "\n")
    }
}
