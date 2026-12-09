import Foundation

public enum WindowPlacement: String, Equatable, Sendable {
    case firstChild = "first_child"
    case secondChild = "second_child"
}

public enum InsertionPoint: String, Equatable, Sendable {
    case focused
    case first
    case last
}

public enum OriginDisplay: String, Equatable, Sendable {
    case focused
    case cursor
    case `default`
}

public enum BorderStyle: String, Equatable, Sendable {
    case round
    case square
}

public enum BorderOrder: String, Equatable, Sendable {
    case below
    case above
}

public struct WindowRule: Equatable, Sendable {
    public var label: String?
    public var app: String?
    public var appNot: String?
    public var title: String?
    public var titleNot: String?
    public var role: String?
    public var roleNot: String?
    public var subrole: String?
    public var subroleNot: String?
    public var manage: Bool?
    public var space: String?
    public var followSpace: Bool
    public var display: Int?
    public var oneShot: Bool

    public init(
        label: String? = nil,
        app: String? = nil,
        appNot: String? = nil,
        title: String? = nil,
        titleNot: String? = nil,
        role: String? = nil,
        roleNot: String? = nil,
        subrole: String? = nil,
        subroleNot: String? = nil,
        manage: Bool? = nil,
        space: String? = nil,
        followSpace: Bool = false,
        display: Int? = nil,
        oneShot: Bool = false
    ) {
        self.label = label
        self.app = app
        self.appNot = appNot
        self.title = title
        self.titleNot = titleNot
        self.role = role
        self.roleNot = roleNot
        self.subrole = subrole
        self.subroleNot = subroleNot
        self.manage = manage
        self.space = space
        self.followSpace = followSpace
        self.display = display
        self.oneShot = oneShot
    }

    public static func parseSpaceSpec(_ raw: String) -> (space: String, follow: Bool) {
        if raw.hasPrefix("^") {
            return (String(raw.dropFirst()), true)
        }
        return (raw, false)
    }
}

public struct SpacesConfig: Equatable, Sendable {
    public static let defaultSingleLabels = [
        "s1", "s2", "s3", "s4", "s5", "s6", "s7", "s8", "s9",
        "sC", "sM", "sV", "sT", "sG", "sB", "s16",
    ]
    public static let defaultDualPrimaryLabels = [
        "s1", "s2", "s3", "s4", "sC", "sM", "sV", "sT", "sG", "sB", "s16",
    ]
    public static let defaultDualSecondaryLabels = [
        "s5", "s6", "s7", "s8", "s9",
    ]

    public var rebalanceOnStart: Bool
    public var rebalanceOnDisplayChange: Bool
    public var rebalanceDebounceMs: Int
    public var manageSpaceCount: Bool
    public var mcWaitMs: Int
    public var applyRulesOnStart: Bool
    public var single: [String]
    public var dualPrimary: [String]
    public var dualSecondary: [String]
    public var layouts: [String: LayoutType]

    public init(
        rebalanceOnStart: Bool = true,
        rebalanceOnDisplayChange: Bool = true,
        rebalanceDebounceMs: Int = 3000,
        manageSpaceCount: Bool = true,
        mcWaitMs: Int = 250,
        applyRulesOnStart: Bool = true,
        single: [String] = SpacesConfig.defaultSingleLabels,
        dualPrimary: [String] = SpacesConfig.defaultDualPrimaryLabels,
        dualSecondary: [String] = SpacesConfig.defaultDualSecondaryLabels,
        layouts: [String: LayoutType] = [:]
    ) {
        self.rebalanceOnStart = rebalanceOnStart
        self.rebalanceOnDisplayChange = rebalanceOnDisplayChange
        self.rebalanceDebounceMs = rebalanceDebounceMs
        self.manageSpaceCount = manageSpaceCount
        self.mcWaitMs = mcWaitMs
        self.applyRulesOnStart = applyRulesOnStart
        self.single = single
        self.dualPrimary = dualPrimary
        self.dualSecondary = dualSecondary
        self.layouts = layouts
    }
}

public struct WMConfig: Equatable, Sendable {
    public var enabled: Bool
    public var defaultLayout: LayoutType
    public var windowPlacement: WindowPlacement
    public var windowInsertionPoint: InsertionPoint
    public var windowOriginDisplay: OriginDisplay
    public var windowZoomPersist: Bool
    public var mouseFollowsFocus: Bool
    public var focusFollowsMouse: Bool
    public var windowGap: Double
    public var topPadding: Double
    public var bottomPadding: Double
    public var leftPadding: Double
    public var rightPadding: Double
    public var externalBarTop: Double
    public var externalBarBottom: Double
    /// Lowercased app names `window --focus next|prev` skips.
    public var focusCycleExclude: Set<String>
    public var socketPath: String
    public var statePath: String
    public var spaces: SpacesConfig
    public var rules: [WindowRule]

    public static func defaultSocketPath(user: String = NSUserName()) -> String {
        "/tmp/obi-wm_\(user).socket"
    }

    public static var defaultStatePath: String {
        ("~/Library/Application Support/obi/state.json" as NSString).expandingTildeInPath
    }

    public init(
        enabled: Bool = true,
        defaultLayout: LayoutType = .stack,
        windowPlacement: WindowPlacement = .secondChild,
        windowInsertionPoint: InsertionPoint = .focused,
        windowOriginDisplay: OriginDisplay = .focused,
        windowZoomPersist: Bool = false,
        mouseFollowsFocus: Bool = true,
        focusFollowsMouse: Bool = false,
        windowGap: Double = 8,
        topPadding: Double = 2,
        bottomPadding: Double = 4,
        leftPadding: Double = 4,
        rightPadding: Double = 4,
        externalBarTop: Double = 0,
        externalBarBottom: Double = 0,
        focusCycleExclude: Set<String> = [],
        socketPath: String = WMConfig.defaultSocketPath(),
        statePath: String = WMConfig.defaultStatePath,
        spaces: SpacesConfig = SpacesConfig(),
        rules: [WindowRule] = []
    ) {
        self.enabled = enabled
        self.defaultLayout = defaultLayout
        self.windowPlacement = windowPlacement
        self.windowInsertionPoint = windowInsertionPoint
        self.windowOriginDisplay = windowOriginDisplay
        self.windowZoomPersist = windowZoomPersist
        self.mouseFollowsFocus = mouseFollowsFocus
        self.focusFollowsMouse = focusFollowsMouse
        self.windowGap = windowGap
        self.topPadding = topPadding
        self.bottomPadding = bottomPadding
        self.leftPadding = leftPadding
        self.rightPadding = rightPadding
        self.externalBarTop = externalBarTop
        self.externalBarBottom = externalBarBottom
        self.focusCycleExclude = focusCycleExclude
        self.socketPath = socketPath
        self.statePath = statePath
        self.spaces = spaces
        self.rules = rules
    }
}

public struct BordersConfig: Equatable, Sendable {
    public var enabled: Bool
    public var activeColor: UInt32
    public var width: Double
    /// Corner radius of the window itself. `nil` queries macOS for the window's native radius and falls back to 9pt.
    public var radius: Double?
    public var style: BorderStyle
    public var order: BorderOrder
    public var hidpi: Bool
    public var hideInFullscreen: Bool
    public var blacklist: Set<String>

    public init(
        enabled: Bool = false,
        activeColor: UInt32 = 0xffe1e3e4,
        width: Double = 5.0,
        radius: Double? = nil,
        style: BorderStyle = .round,
        order: BorderOrder = .below,
        hidpi: Bool = true,
        hideInFullscreen: Bool = true,
        blacklist: Set<String> = []
    ) {
        self.enabled = enabled
        self.activeColor = activeColor
        self.width = width
        self.radius = radius
        self.style = style
        self.order = order
        self.hidpi = hidpi
        self.hideInFullscreen = hideInFullscreen
        self.blacklist = blacklist
    }

    /// Parses `#rrggbb`, `#aarrggbb`, `0xrrggbb`, or `0xaarrggbb` into ARGB UInt32.
    public static func parseARGBColor(_ raw: String) -> UInt32? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") {
            s.removeFirst()
        } else if s.hasPrefix("0x") || s.hasPrefix("0X") {
            s.removeFirst(2)
        }
        guard s.count == 6 || s.count == 8, let val = UInt32(s, radix: 16) else {
            return nil
        }
        return s.count == 6 ? (0xff00_0000 | val) : val
    }
}

/// `[karabiner]`: receives Karabiner-Elements `send_user_command` payloads.
public struct KarabinerConfig: Equatable, Sendable {
    public var enabled: Bool
    public var socketPath: String

    /// obi's own path, not Karabiner's default `user_command_receiver.sock`, so that one stays free
    /// for other receivers; Karabiner rules name it in `endpoint`.
    public static func defaultSocketPath(user: String = NSUserName()) -> String {
        "/tmp/obi-karabiner_\(user).socket"
    }

    public init(enabled: Bool = false, socketPath: String = KarabinerConfig.defaultSocketPath()) {
        self.enabled = enabled
        self.socketPath = socketPath
    }
}

/// Parsed `~/.config/obi/config.toml` plus CLI overrides.
public struct Config: Equatable, Sendable {
    public static let defaultPath = "~/.config/obi/config.toml"

    public struct Section: Sendable {
        public let prefix: String
        public let values: [String: TOMLValue]

        public init(prefix: String, values: [String: TOMLValue]) {
            self.prefix = prefix
            self.values = values
        }

        private func get(_ key: String) -> TOMLValue? {
            values[prefix.isEmpty ? key : "\(prefix).\(key)"]
        }

        public func string(_ key: String, _ fallback: String) -> String {
            if case .string(let s)? = get(key) { return s }
            return fallback
        }

        public func optionalString(_ key: String) -> String? {
            if case .string(let s)? = get(key) { return s }
            return nil
        }

        public func int(_ key: String, _ fallback: Int) -> Int {
            if case .int(let i)? = get(key) { return i }
            return fallback
        }

        public func double(_ key: String, _ fallback: Double) -> Double {
            switch get(key) {
            case .double(let d)?: return d
            case .int(let i)?: return Double(i)
            default: return fallback
            }
        }

        public func bool(_ key: String, _ fallback: Bool) -> Bool {
            if case .bool(let b)? = get(key) { return b }
            return fallback
        }

        /// Every `key = "string"` directly under this section.
        public var stringEntries: [String: String] {
            var out: [String: String] = [:]
            let p = prefix.isEmpty ? "" : prefix + "."
            for (k, v) in values where k.hasPrefix(p) {
                let rest = k.dropFirst(p.count)
                if rest.contains("."), !prefix.isEmpty { continue }
                if case .string(let s) = v { out[String(rest)] = s }
            }
            return out
        }

        public func strings(_ key: String, _ fallback: [String]) -> [String] {
            if case .array(let items)? = get(key) {
                return items.compactMap { if case .string(let s) = $0 { return s } else { return nil } }
            }
            return fallback
        }

        public func tables(_ key: String) -> [[String: TOMLValue]] {
            if case .array(let items)? = get(key) {
                return items.compactMap { if case .table(let t) = $0 { return t } else { return nil } }
            }
            return []
        }
    }

    public let values: [String: TOMLValue]
    public let path: String
    public var offset: Double = 0

    public init(values: [String: TOMLValue] = [:], path: String = Config.defaultPath) {
        self.values = values
        self.path = path
    }

    public static func parse(_ text: String, path: String = Config.defaultPath) throws -> Config {
        let values = try TOML.parse(text)
        return Config(values: values, path: path)
    }

    public static func load(
        path: String?,
        onInfo: ((String) -> Void)? = nil,
        onError: ((String) -> Void)? = nil
    ) -> Config {
        let p = ((path ?? defaultPath) as NSString).expandingTildeInPath
        guard let text = try? String(contentsOfFile: p, encoding: .utf8) else {
            onInfo?("config: \(p) not found, using defaults")
            return Config(path: p)
        }
        do {
            let values = try TOML.parse(text)
            onInfo?("config: loaded \(p) (\(values.count) keys)")
            return Config(values: values, path: p)
        } catch {
            onError?("config: \(p): \(error), using defaults")
            return Config(path: p)
        }
    }

    public func section(_ prefix: String) -> Section { Section(prefix: prefix, values: values) }
    private var root: Section { section("") }

    public var theme: String { root.string("theme", "material-ocean") }
    public var modeFile: String {
        (root.string("mode_file", "~/Library/Caches/obi/mode") as NSString).expandingTildeInPath
    }
    public var spacesExclude: [String] { section("spaces").strings("exclude", []) }
    public var spacesShowExcludedWhenFocused: Bool { section("spaces").bool("show_excluded_when_focused", false) }
    /// Floating windows in the process strip: no pill, a drop shadow instead.
    public var spacesFloatShadow: Bool { section("spaces").bool("float_shadow", true) }
    public var appIcons: [String: String] {
        Dictionary(section("icons").stringEntries.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
    }
    public var appsExclude: Set<String> { Set(section("spaces").strings("apps_exclude", []).map { $0.lowercased() }) }

    public var wm: WMConfig {
        let s = section("wm")
        let sp = section("wm.spaces")
        let layoutsRaw = section("wm.spaces.layouts").stringEntries
        var layouts: [String: LayoutType] = [:]
        for (k, v) in layoutsRaw {
            if let l = LayoutType(rawValue: v.lowercased()) {
                layouts[k] = l
            }
        }

        let spacesCfg = SpacesConfig(
            rebalanceOnStart: sp.bool("rebalance_on_start", true),
            rebalanceOnDisplayChange: sp.bool("rebalance_on_display_change", true),
            rebalanceDebounceMs: sp.int("rebalance_debounce_ms", 3000),
            manageSpaceCount: sp.bool("manage_space_count", true),
            mcWaitMs: sp.int("mc_wait_ms", 250),
            applyRulesOnStart: sp.bool("apply_rules_on_start", true),
            single: sp.strings("single", SpacesConfig.defaultSingleLabels),
            dualPrimary: sp.strings("dual_primary", SpacesConfig.defaultDualPrimaryLabels),
            dualSecondary: sp.strings("dual_secondary", SpacesConfig.defaultDualSecondaryLabels),
            layouts: layouts
        )

        let rules = s.tables("rules").map { Self.parseRule($0) }

        let socketPath = s.optionalString("socket_path").map { ($0 as NSString).expandingTildeInPath }
            ?? WMConfig.defaultSocketPath()
        let statePath = s.optionalString("state_path").map { ($0 as NSString).expandingTildeInPath }
            ?? WMConfig.defaultStatePath

        return WMConfig(
            enabled: s.bool("enabled", true),
            defaultLayout: LayoutType(rawValue: s.string("default_layout", "stack").lowercased()) ?? .stack,
            windowPlacement: WindowPlacement(rawValue: s.string("window_placement", "second_child")) ?? .secondChild,
            windowInsertionPoint: InsertionPoint(rawValue: s.string("window_insertion_point", "focused")) ?? .focused,
            windowOriginDisplay: OriginDisplay(rawValue: s.string("window_origin_display", "focused")) ?? .focused,
            windowZoomPersist: s.bool("window_zoom_persist", false),
            mouseFollowsFocus: s.bool("mouse_follows_focus", true),
            focusFollowsMouse: s.bool("focus_follows_mouse", false),
            windowGap: s.double("window_gap", 8),
            topPadding: s.double("top_padding", 2),
            bottomPadding: s.double("bottom_padding", 4),
            leftPadding: s.double("left_padding", 4),
            rightPadding: s.double("right_padding", 4),
            externalBarTop: s.double("external_bar_top", 0),
            externalBarBottom: s.double("external_bar_bottom", 0),
            focusCycleExclude: Set(s.strings("focus_cycle_exclude", []).map { $0.lowercased() }),
            socketPath: socketPath,
            statePath: statePath,
            spaces: spacesCfg,
            rules: rules
        )
    }

    public var borders: BordersConfig {
        let s = section("borders")
        let color: UInt32
        if let raw = s.optionalString("active_color"), let parsed = BordersConfig.parseARGBColor(raw) {
            color = parsed
        } else if case .int(let intVal)? = values["borders.active_color"] {
            color = UInt32(truncatingIfNeeded: intVal)
        } else {
            color = 0xffe1e3e4
        }

        let radius: Double?
        switch values["borders.radius"] {
        case .double(let d)?: radius = d
        case .int(let i)?: radius = Double(i)
        default: radius = nil
        }

        return BordersConfig(
            enabled: s.bool("enabled", false),
            activeColor: color,
            width: s.double("width", 5.0),
            radius: radius,
            style: BorderStyle(rawValue: s.string("style", "round").lowercased()) ?? .round,
            order: BorderOrder(rawValue: s.string("order", "below").lowercased()) ?? .below,
            hidpi: s.bool("hidpi", true),
            hideInFullscreen: s.bool("hide_in_fullscreen", true),
            blacklist: Set(s.strings("blacklist", []).map { $0.lowercased() })
        )
    }

    public var karabiner: KarabinerConfig {
        let s = section("karabiner")
        return KarabinerConfig(
            enabled: s.bool("enabled", false),
            socketPath: s.optionalString("socket_path").map { ($0 as NSString).expandingTildeInPath }
                ?? KarabinerConfig.defaultSocketPath()
        )
    }

    private static func parseRule(_ dict: [String: TOMLValue]) -> WindowRule {
        func str(_ k: String) -> String? {
            if case .string(let v)? = dict[k] { return v }
            return nil
        }
        func bool(_ k: String) -> Bool? {
            if case .bool(let v)? = dict[k] { return v }
            return nil
        }
        func int(_ k: String) -> Int? {
            if case .int(let v)? = dict[k] { return v }
            return nil
        }

        var space: String? = nil
        var followSpace = false
        if let rawSpace = str("space") {
            let parsed = WindowRule.parseSpaceSpec(rawSpace)
            space = parsed.space
            followSpace = parsed.follow
        }
        if let explicitFollow = bool("follow_space") {
            followSpace = explicitFollow
        }

        return WindowRule(
            label: str("label"),
            app: str("app"),
            appNot: str("app_not"),
            title: str("title"),
            titleNot: str("title_not"),
            role: str("role"),
            roleNot: str("role_not"),
            subrole: str("subrole"),
            subroleNot: str("subrole_not"),
            manage: bool("manage"),
            space: space,
            followSpace: followSpace,
            display: int("display"),
            oneShot: bool("one_shot") ?? false
        )
    }
}
