import XCTest
@testable import ObiWMCore

final class ConfigTests: XCTestCase {
    func testDefaults() {
        let cfg = Config()
        XCTAssertEqual(cfg.theme, "material-ocean")
        XCTAssertTrue(cfg.wm.enabled)
        XCTAssertEqual(cfg.wm.defaultLayout, .stack)
        XCTAssertEqual(cfg.wm.windowPlacement, .secondChild)
        XCTAssertEqual(cfg.wm.windowInsertionPoint, .focused)
        XCTAssertEqual(cfg.wm.windowOriginDisplay, .focused)
        XCTAssertFalse(cfg.wm.windowZoomPersist)
        XCTAssertTrue(cfg.wm.mouseFollowsFocus)
        XCTAssertFalse(cfg.wm.focusFollowsMouse)
        XCTAssertEqual(cfg.wm.windowGap, 8)
        XCTAssertEqual(cfg.wm.topPadding, 2)
        XCTAssertEqual(cfg.wm.bottomPadding, 4)
        XCTAssertEqual(cfg.wm.leftPadding, 4)
        XCTAssertEqual(cfg.wm.rightPadding, 4)
        XCTAssertEqual(cfg.wm.spaces.single.count, 16)
        XCTAssertEqual(cfg.wm.spaces.dualPrimary.count, 11)
        XCTAssertEqual(cfg.wm.spaces.dualSecondary.count, 5)
        XCTAssertFalse(cfg.borders.enabled)
        XCTAssertEqual(cfg.borders.activeColor, 0xffe1e3e4)
        XCTAssertEqual(cfg.borders.width, 5.0)
    }

    func testFullWMAndBordersConfig() throws {
        let text = """
        theme = "pills"

        [spaces]
        exclude = ["16", "C"]
        apps_exclude = ["Wispr Flow"]

        [icons]
        Ghostty = "svg:ghostty"

        [wm]
        enabled = true
        default_layout = "bsp"
        window_placement = "first_child"
        window_insertion_point = "last"
        window_origin_display = "cursor"
        window_zoom_persist = true
        mouse_follows_focus = false
        window_gap = 10
        top_padding = 3
        bottom_padding = 5
        left_padding = 6
        right_padding = 7
        external_bar_top = 35
        focus_cycle_exclude = ["Wispr Flow"]

        [wm.spaces]
        rebalance_on_start = false
        rebalance_debounce_ms = 5000
        manage_space_count = true
        mc_wait_ms = 300
        apply_rules_on_start = true
        single = ["1", "2"]

        [wm.spaces.layouts]
        9 = "float"
        C = "bsp"

        [borders]
        enabled = true
        active_color = "#ff112233"
        width = 4.5
        radius = 12.0
        style = "square"
        hidpi = false
        hide_in_fullscreen = true
        blacklist = ["Raycast", "BetterTouchTool"]

        [[wm.rules]]
        label = "cursor"
        app = "^Cursor$"
        space = "^C"

        [[wm.rules]]
        label = "ghostty_startup"
        app = "^Ghostty$"
        space = "T"
        one_shot = true

        [[wm.rules]]
        app = "^Finder$"
        manage = false
        """

        let cfg = try Config.parse(text)
        XCTAssertEqual(cfg.theme, "pills")
        XCTAssertEqual(cfg.spacesExclude, ["16", "C"])
        XCTAssertEqual(cfg.appsExclude, ["wispr flow"])
        XCTAssertEqual(cfg.appIcons["ghostty"], "svg:ghostty")

        let wm = cfg.wm
        XCTAssertEqual(wm.defaultLayout, .bsp)
        XCTAssertEqual(wm.windowPlacement, .firstChild)
        XCTAssertEqual(wm.windowInsertionPoint, .last)
        XCTAssertEqual(wm.windowOriginDisplay, .cursor)
        XCTAssertTrue(wm.windowZoomPersist)
        XCTAssertFalse(wm.mouseFollowsFocus)
        XCTAssertEqual(wm.windowGap, 10)
        XCTAssertEqual(wm.topPadding, 3)
        XCTAssertEqual(wm.externalBarTop, 35)
        XCTAssertEqual(wm.focusCycleExclude, ["wispr flow"])

        XCTAssertFalse(wm.spaces.rebalanceOnStart)
        XCTAssertEqual(wm.spaces.rebalanceDebounceMs, 5000)
        XCTAssertEqual(wm.spaces.mcWaitMs, 300)
        XCTAssertEqual(wm.spaces.single, ["1", "2"])
        XCTAssertEqual(wm.spaces.layouts["9"], .float)
        XCTAssertEqual(wm.spaces.layouts["C"], .bsp)

        XCTAssertEqual(wm.rules.count, 3)
        XCTAssertEqual(wm.rules[0].space, "C")
        XCTAssertTrue(wm.rules[0].followSpace)
        XCTAssertEqual(wm.rules[1].space, "T")
        XCTAssertFalse(wm.rules[1].followSpace)
        XCTAssertTrue(wm.rules[1].oneShot)
        XCTAssertEqual(wm.rules[2].manage, false)

        let borders = cfg.borders
        XCTAssertTrue(borders.enabled)
        XCTAssertEqual(borders.activeColor, 0xff112233)
        XCTAssertEqual(borders.width, 4.5)
        XCTAssertEqual(borders.radius, 12.0)
        XCTAssertEqual(borders.style, .square)
        XCTAssertFalse(borders.hidpi)
        XCTAssertTrue(borders.blacklist.contains("raycast"))
    }

    func testSpacesShowExcludedWhenFocused() throws {
        XCTAssertFalse(Config().spacesShowExcludedWhenFocused)
        let cfg = try Config.parse("""
        [spaces]
        exclude = ["T"]
        show_excluded_when_focused = true
        """)
        XCTAssertTrue(cfg.spacesShowExcludedWhenFocused)
    }

    func testSpacesFloatShadow() throws {
        XCTAssertTrue(Config().spacesFloatShadow)
        let cfg = try Config.parse("""
        [spaces]
        float_shadow = false
        """)
        XCTAssertFalse(cfg.spacesFloatShadow)
    }

    func testColorParsing() {
        XCTAssertEqual(BordersConfig.parseARGBColor("#e1e3e4"), 0xffe1e3e4)
        XCTAssertEqual(BordersConfig.parseARGBColor("0xffe1e3e4"), 0xffe1e3e4)
        XCTAssertEqual(BordersConfig.parseARGBColor("0x80112233"), 0x80112233)
        XCTAssertEqual(BordersConfig.parseARGBColor("#80112233"), 0x80112233)
        XCTAssertNil(BordersConfig.parseARGBColor("invalid"))
    }

    func testExampleConfigFileParsesAndRulesWork() throws {
        // Resolve obi/examples/config.toml relative to this test file
        let testFileURL = URL(fileURLWithPath: #filePath)
        let repoRoot = testFileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let configURL = repoRoot.appendingPathComponent("examples/config.toml")
        let text = try String(contentsOf: configURL, encoding: .utf8)
        let cfg = try Config.parse(text, path: configURL.path)

        XCTAssertEqual(cfg.wm.defaultLayout, .stack)
        XCTAssertEqual(cfg.wm.spaces.single.count, 16)
        XCTAssertEqual(cfg.wm.spaces.dualPrimary.count, 11)
        XCTAssertEqual(cfg.wm.spaces.dualSecondary.count, 5)
        XCTAssertEqual(cfg.wm.spaces.layouts["9"], .float)
        XCTAssertTrue(cfg.borders.enabled)
        XCTAssertEqual(cfg.borders.activeColor, 0xffe1e3e4)
        XCTAssertEqual(cfg.borders.width, 5.0)
        XCTAssertGreaterThanOrEqual(cfg.wm.rules.count, 25)

        let engine = RuleEngine(configRules: cfg.wm.rules)
        XCTAssertEqual(engine.evaluate(window: Window(id: 1, pid: 1, app: "Finder"), includeOneShot: false).manage, false)
        XCTAssertEqual(engine.evaluate(window: Window(id: 2, pid: 2, app: "Cursor"), includeOneShot: false).space, "C")
        XCTAssertEqual(engine.evaluate(window: Window(id: 3, pid: 3, app: "Microsoft Outlook", title: "Calendar"), includeOneShot: false).space, "C")
        XCTAssertEqual(engine.evaluate(window: Window(id: 4, pid: 4, app: "Microsoft Outlook", title: "Inbox"), includeOneShot: false).space, "M")
        XCTAssertEqual(engine.evaluate(window: Window(id: 5, pid: 5, app: "Telegram"), includeOneShot: false).space, "G")
        XCTAssertEqual(engine.evaluate(window: Window(id: 6, pid: 6, app: "zoom.us"), includeOneShot: false).space, "V")
        XCTAssertEqual(engine.evaluate(window: Window(id: 7, pid: 7, app: "Spotify"), includeOneShot: false).space, "9")
        XCTAssertEqual(engine.evaluate(window: Window(id: 8, pid: 8, app: "Raycast"), includeOneShot: false).space, "9")
        XCTAssertEqual(engine.evaluate(window: Window(id: 8, pid: 8, app: "Raycast"), includeOneShot: false).manage, false)
        XCTAssertEqual(engine.evaluate(window: Window(id: 9, pid: 9, app: "Bitwarden"), includeOneShot: false).space, "16")
        XCTAssertEqual(engine.evaluate(window: Window(id: 10, pid: 10, app: "Obsidian"), includeOneShot: false).space, "16")
        XCTAssertEqual(engine.evaluate(window: Window(id: 11, pid: 11, app: "Ghostty"), includeOneShot: true).space, "T")
        XCTAssertNil(engine.evaluate(window: Window(id: 12, pid: 11, app: "Ghostty"), includeOneShot: true).space)
    }

    func testUnicodeAndWhitespaceAppRegex() throws {
        let cfg = try Config.parse("""
        [[wm.rules]]
        app = '^Толк$'
        space = "^V"

        [[wm.rules]]
        app = '^Yandex.Music$'
        manage = false
        space = "^9"
        """)
        let engine = RuleEngine(configRules: cfg.wm.rules)
        XCTAssertEqual(engine.evaluate(window: Window(id: 1, pid: 1, app: "Толк"), includeOneShot: false).space, "V")
        XCTAssertEqual(engine.evaluate(window: Window(id: 2, pid: 2, app: "Yandex\u{00A0}Music"), includeOneShot: false).space, "9")
        XCTAssertEqual(engine.evaluate(window: Window(id: 2, pid: 2, app: "Yandex Music"), includeOneShot: false).manage, false)
    }
}
