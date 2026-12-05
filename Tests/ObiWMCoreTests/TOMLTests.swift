import XCTest
@testable import ObiWMCore

final class TOMLTests: XCTestCase {
    func testBasicTypesAndTables() throws {
        let input = """
        # Top-level comment
        theme = "pills"
        port = 7776
        neg = -42
        ratio = 0.75
        enabled = true
        disabled = false
        hex_color = 0xffe1e3e4
        literal = '^Finder$'

        [widgets.cpu]
        threshold = 50
        "Wispr Flow" = "mic.fill"
        """
        let parsed = try TOML.parse(input)
        XCTAssertEqual(parsed["theme"], .string("pills"))
        XCTAssertEqual(parsed["port"], .int(7776))
        XCTAssertEqual(parsed["neg"], .int(-42))
        XCTAssertEqual(parsed["ratio"], .double(0.75))
        XCTAssertEqual(parsed["enabled"], .bool(true))
        XCTAssertEqual(parsed["disabled"], .bool(false))
        XCTAssertEqual(parsed["hex_color"], .int(0xffe1e3e4))
        XCTAssertEqual(parsed["literal"], .string("^Finder$"))
        XCTAssertEqual(parsed["widgets.cpu.threshold"], .int(50))
        XCTAssertEqual(parsed["widgets.cpu.Wispr Flow"], .string("mic.fill"))
    }

    func testMultilineArraysWithCommentsAndTrailingComma() throws {
        let input = """
        [wm.spaces]
        single = [
            "s1", # first
            "s2",
            'sC', # literal string
        ]
        """
        let parsed = try TOML.parse(input)
        XCTAssertEqual(
            parsed["wm.spaces.single"],
            .array([.string("s1"), .string("s2"), .string("sC")])
        )
    }

    func testArrayOfTables() throws {
        let input = """
        [wm]
        default_layout = "stack"

        [[wm.rules]]
        label = "finder"
        app = "^Finder$"
        manage = false

        [[wm.rules]]
        label = "outlook_mail"
        app = "^Microsoft Outlook$"
        title_not = "^Calendar$"
        space = "^sM"
        one_shot = true

        [borders]
        width = 5.0
        """
        let parsed = try TOML.parse(input)
        XCTAssertEqual(parsed["wm.default_layout"], .string("stack"))
        XCTAssertEqual(parsed["borders.width"], .double(5.0))

        guard case .array(let rules)? = parsed["wm.rules"] else {
            return XCTFail("expected wm.rules array")
        }
        XCTAssertEqual(rules.count, 2)
        guard case .table(let r0) = rules[0], case .table(let r1) = rules[1] else {
            return XCTFail("expected tables in wm.rules")
        }
        XCTAssertEqual(r0["label"], .string("finder"))
        XCTAssertEqual(r0["app"], .string("^Finder$"))
        XCTAssertEqual(r0["manage"], .bool(false))
        XCTAssertEqual(r1["title_not"], .string("^Calendar$"))
        XCTAssertEqual(r1["space"], .string("^sM"))
        XCTAssertEqual(r1["one_shot"], .bool(true))
    }

    func testEscapesAndErrors() throws {
        let escaped = try TOML.parse(#"msg = "a\"b\\c\nd\te""#)
        XCTAssertEqual(escaped["msg"], .string("a\"b\\c\nd\te"))

        XCTAssertThrowsError(try TOML.parse("a = 1\na = 2"))
        XCTAssertThrowsError(try TOML.parse("[unterminated"))
        XCTAssertThrowsError(try TOML.parse("[[unterminated"))
        XCTAssertThrowsError(try TOML.parse("arr = [1, 2"))
        XCTAssertThrowsError(try TOML.parse("s = \"nope"))
    }
}
