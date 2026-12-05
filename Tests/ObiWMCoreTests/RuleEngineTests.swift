import XCTest
@testable import ObiWMCore

final class RuleEngineTests: XCTestCase {
    func testRegexMatchingTitleNotAndMerging() {
        let rules = [
            WindowRule(label: "outlook_cal", app: "^Microsoft Outlook$", title: "^Calendar$", space: "sC", followSpace: true),
            WindowRule(label: "outlook_mail", app: "^Microsoft Outlook$", titleNot: "^Calendar$", space: "sM", followSpace: true),
            WindowRule(label: "yamusic_float", app: "^Yandex Music$", manage: false),
            WindowRule(label: "yamusic_space", app: "^Yandex Music$", space: "s9", followSpace: true),
        ]
        let engine = RuleEngine(configRules: rules)

        let calWin = Window(id: 1, pid: 10, app: "Microsoft Outlook", title: "Calendar")
        let calEffect = engine.evaluate(window: calWin, includeOneShot: true)
        XCTAssertEqual(calEffect.space, "sC")
        XCTAssertTrue(calEffect.followSpace)

        let mailWin = Window(id: 2, pid: 10, app: "Microsoft Outlook", title: "Inbox - Work")
        let mailEffect = engine.evaluate(window: mailWin, includeOneShot: true)
        XCTAssertEqual(mailEffect.space, "sM")
        XCTAssertTrue(mailEffect.followSpace)

        let musicWin = Window(id: 3, pid: 11, app: "Yandex Music", title: "Track")
        let musicEffect = engine.evaluate(window: musicWin, includeOneShot: true)
        XCTAssertEqual(musicEffect.manage, false)
        XCTAssertEqual(musicEffect.space, "s9")
        XCTAssertTrue(musicEffect.followSpace)
    }

    func testOneShotRuleConsumedOnce() {
        let rules = [
            WindowRule(label: "ghostty_startup", app: "^Ghostty$", space: "sT", followSpace: false, oneShot: true)
        ]
        let engine = RuleEngine(configRules: rules)
        let g1 = Window(id: 1, pid: 20, app: "Ghostty", title: "zsh")
        let g2 = Window(id: 2, pid: 20, app: "Ghostty", title: "vim")

        let e1 = engine.evaluate(window: g1, includeOneShot: true)
        XCTAssertEqual(e1.space, "sT")
        XCTAssertFalse(e1.followSpace)

        let e2 = engine.evaluate(window: g2, includeOneShot: true)
        XCTAssertNil(e2.space)
    }

    func testReapplyingRulesSkipsOneShot() {
        let engine = RuleEngine(configRules: [
            WindowRule(label: "ghostty_startup", app: "^Ghostty$", space: "sT", followSpace: false, oneShot: true)
        ])
        let g = Window(id: 1, pid: 20, app: "Ghostty")
        XCTAssertNil(engine.evaluate(window: g, includeOneShot: false).space)
        // Still armed for the first new window.
        XCTAssertEqual(engine.evaluate(window: g, includeOneShot: true).space, "sT")
    }

    func testRuntimeRuleReplacementByLabel() {
        let engine = RuleEngine(configRules: [])
        engine.addRuntimeRule(WindowRule(label: "tg", app: "^Telegram$", space: "sG"))
        engine.addRuntimeRule(WindowRule(label: "tg", app: "^Telegram$", space: "s9"))
        XCTAssertEqual(engine.allEntries.count, 1)
        let eff = engine.evaluate(window: Window(id: 1, pid: 1, app: "Telegram"), includeOneShot: false)
        XCTAssertEqual(eff.space, "s9")
    }
}
