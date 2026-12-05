import Foundation

public enum TOMLValue: Equatable, Sendable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case array([TOMLValue])
    case table([String: TOMLValue])
}

public struct TOMLError: Error, CustomStringConvertible, Equatable {
    public let line: Int
    public let message: String
    public var description: String { "line \(line): \(message)" }

    public init(line: Int, message: String) {
        self.line = line
        self.message = message
    }
}

/// Strict TOML subset: `key = value`, `[a.b]` tables, `[[a.b]]` arrays of tables, `#` comments,
/// double-quoted and single-quoted strings, decimal/hex integers, floating-point numbers, booleans,
/// and single- or multi-line arrays. Result keys are dotted paths (`widgets.cpu.threshold`).
/// Array-of-table entries are stored at their path as `.array([.table([...]), ...])`.
public enum TOML {
    public static func parse(_ text: String) throws -> [String: TOMLValue] {
        var result: [String: TOMLValue] = [:]
        var arrayTables: [String: [[String: TOMLValue]]] = [:]
        var activeTable = ""
        var activeArrayTable: String? = nil

        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var lineIdx = 0

        while lineIdx < lines.count {
            let lineNo = lineIdx + 1
            let rawLine = lines[lineIdx]
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            lineIdx += 1

            if line.isEmpty || line.hasPrefix("#") { continue }

            // Array of tables: [[wm.rules]]
            if line.hasPrefix("[[") {
                guard let closeRange = line.range(of: "]]") else {
                    throw TOMLError(line: lineNo, message: "unterminated array-of-tables header")
                }
                let start = line.index(line.startIndex, offsetBy: 2)
                let name = line[start..<closeRange.lowerBound].trimmingCharacters(in: .whitespaces)
                guard isValidTableName(name) else {
                    throw TOMLError(line: lineNo, message: "bad table name '\(name)'")
                }
                try expectEnd(line, from: closeRange.upperBound, lineNo)
                if result[name] != nil {
                    throw TOMLError(line: lineNo, message: "cannot redefine '\(name)' as array of tables")
                }
                arrayTables[name, default: []].append([:])
                activeArrayTable = name
                activeTable = ""
                continue
            }

            // Standard table: [a.b]
            if line.hasPrefix("[") {
                guard let close = line.firstIndex(of: "]") else {
                    throw TOMLError(line: lineNo, message: "unterminated table header")
                }
                let name = line[line.index(after: line.startIndex)..<close].trimmingCharacters(in: .whitespaces)
                guard isValidTableName(name) else {
                    throw TOMLError(line: lineNo, message: "bad table name '\(name)'")
                }
                try expectEnd(line, from: line.index(after: close), lineNo)
                activeTable = name
                activeArrayTable = nil
                continue
            }

            // Key = Value
            let key: String
            var rhs: String
            if line.hasPrefix("\"") || line.hasPrefix("'") {
                var keyScanner = LineScanner(line: line, pos: line.startIndex, lineNo: lineNo)
                key = line.hasPrefix("\"") ? try keyScanner.doubleQuotedString() : try keyScanner.singleQuotedString()
                keyScanner.skipSpace()
                guard keyScanner.current == "=" else {
                    throw TOMLError(line: lineNo, message: "expected '=' after quoted key")
                }
                keyScanner.pos = line.index(after: keyScanner.pos)
                rhs = String(line[keyScanner.pos...])
            } else {
                guard let eq = line.firstIndex(of: "=") else {
                    throw TOMLError(line: lineNo, message: "expected 'key = value'")
                }
                key = line[..<eq].trimmingCharacters(in: .whitespaces)
                guard !key.isEmpty, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else {
                    throw TOMLError(line: lineNo, message: "bad key '\(key)'")
                }
                rhs = String(line[line.index(after: eq)...])
            }

            let trimmedRHS = rhs.trimmingCharacters(in: .whitespaces)
            let value: TOMLValue
            if trimmedRHS.hasPrefix("[") {
                // Possibly multi-line array: gather until balanced closing ']' outside strings/comments
                var combined = trimmedRHS
                while !isArrayBalanced(combined) {
                    guard lineIdx < lines.count else {
                        throw TOMLError(line: lineNo, message: "unterminated array")
                    }
                    combined += "\n" + lines[lineIdx]
                    lineIdx += 1
                }
                var scanner = LineScanner(line: combined, pos: combined.startIndex, lineNo: lineNo)
                value = try scanner.value()
                try scanner.end()
            } else {
                var scanner = LineScanner(line: rhs, pos: rhs.startIndex, lineNo: lineNo)
                value = try scanner.value()
                try scanner.end()
            }

            if let arrayName = activeArrayTable {
                guard var list = arrayTables[arrayName], !list.isEmpty else { continue }
                let lastIdx = list.count - 1
                if list[lastIdx][key] != nil {
                    throw TOMLError(line: lineNo, message: "duplicate key '\(key)' in [[\(arrayName)]]")
                }
                list[lastIdx][key] = value
                arrayTables[arrayName] = list
            } else {
                let path = activeTable.isEmpty ? key : "\(activeTable).\(key)"
                if result[path] != nil || arrayTables[path] != nil {
                    throw TOMLError(line: lineNo, message: "duplicate key '\(path)'")
                }
                result[path] = value
            }
        }

        for (name, tables) in arrayTables {
            result[name] = .array(tables.map { .table($0) })
        }

        return result
    }

    private static func isValidTableName(_ name: String) -> Bool {
        guard !name.isEmpty, !name.hasPrefix("."), !name.hasSuffix("."), !name.contains("..") else {
            return false
        }
        return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "." }
    }

    private static func expectEnd(_ line: String, from: String.Index, _ lineNo: Int) throws {
        let rest = line[from...].trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty && !rest.hasPrefix("#") {
            throw TOMLError(line: lineNo, message: "unexpected '\(rest)'")
        }
    }

    private static func isArrayBalanced(_ text: String) -> Bool {
        var depth = 0
        var inDouble = false
        var inSingle = false
        var escaped = false
        var inComment = false

        for ch in text {
            if inComment {
                if ch == "\n" { inComment = false }
                continue
            }
            if inDouble {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inDouble = false
                }
                continue
            }
            if inSingle {
                if ch == "'" { inSingle = false }
                continue
            }
            switch ch {
            case "#": inComment = true
            case "\"": inDouble = true
            case "'": inSingle = true
            case "[": depth += 1
            case "]":
                depth -= 1
                if depth == 0 { return true }
            default: break
            }
        }
        return false
    }

    private struct LineScanner {
        let line: String
        var pos: String.Index
        let lineNo: Int

        var current: Character? { pos < line.endIndex ? line[pos] : nil }

        mutating func skipSpace() {
            while let c = current, c == " " || c == "\t" {
                pos = line.index(after: pos)
            }
        }

        mutating func skipWhitespaceAndComments() {
            while let c = current {
                if c == " " || c == "\t" || c == "\n" || c == "\r" {
                    pos = line.index(after: pos)
                } else if c == "#" {
                    while let ch = current, ch != "\n" {
                        pos = line.index(after: pos)
                    }
                } else {
                    break
                }
            }
        }

        mutating func value() throws -> TOMLValue {
            skipSpace()
            guard let c = current else { throw TOMLError(line: lineNo, message: "missing value") }
            switch c {
            case "\"": return .string(try doubleQuotedString())
            case "'": return .string(try singleQuotedString())
            case "[": return .array(try array())
            case "+", "-", "0"..."9": return try number()
            default:
                if matchKeyword("true") { return .bool(true) }
                if matchKeyword("false") { return .bool(false) }
                throw TOMLError(line: lineNo, message: "unsupported value at '\(line[pos...].prefix(10))'")
            }
        }

        private mutating func matchKeyword(_ word: String) -> Bool {
            guard line[pos...].hasPrefix(word) else { return false }
            let after = line.index(pos, offsetBy: word.count)
            if after < line.endIndex {
                let next = line[after]
                if next.isLetter || next.isNumber || next == "_" { return false }
            }
            pos = after
            return true
        }

        mutating func doubleQuotedString() throws -> String {
            pos = line.index(after: pos)
            var out = ""
            while let c = current {
                pos = line.index(after: pos)
                switch c {
                case "\"": return out
                case "\\":
                    guard let e = current else { break }
                    pos = line.index(after: pos)
                    switch e {
                    case "n": out.append("\n")
                    case "t": out.append("\t")
                    case "r": out.append("\r")
                    case "\"": out.append("\"")
                    case "\\": out.append("\\")
                    default: throw TOMLError(line: lineNo, message: "bad escape '\\\(e)'")
                    }
                default: out.append(c)
                }
            }
            throw TOMLError(line: lineNo, message: "unterminated string")
        }

        mutating func singleQuotedString() throws -> String {
            pos = line.index(after: pos)
            var out = ""
            while let c = current {
                pos = line.index(after: pos)
                if c == "'" { return out }
                out.append(c)
            }
            throw TOMLError(line: lineNo, message: "unterminated literal string")
        }

        mutating func number() throws -> TOMLValue {
            let start = pos
            if current == "+" || current == "-" {
                pos = line.index(after: pos)
            }
            // Hex integer: 0x...
            if line[pos...].hasPrefix("0x") || line[pos...].hasPrefix("0X") {
                pos = line.index(pos, offsetBy: 2)
                let hexStart = pos
                while let c = current, c.isHexDigit || c == "_" {
                    pos = line.index(after: pos)
                }
                let raw = line[hexStart..<pos].replacingOccurrences(of: "_", with: "")
                guard !raw.isEmpty, let v = Int(raw, radix: 16) else {
                    throw TOMLError(line: lineNo, message: "bad hex integer '\(line[start..<pos])'")
                }
                return .int(line[start] == "-" ? -v : v)
            }

            var isFloat = false
            while let c = current {
                if c.isNumber || c == "_" {
                    pos = line.index(after: pos)
                } else if c == "." {
                    isFloat = true
                    pos = line.index(after: pos)
                } else if c == "e" || c == "E" {
                    isFloat = true
                    pos = line.index(after: pos)
                    if current == "+" || current == "-" {
                        pos = line.index(after: pos)
                    }
                } else {
                    break
                }
            }

            let text = line[start..<pos].replacingOccurrences(of: "_", with: "")
            if isFloat {
                guard let d = Double(text) else {
                    throw TOMLError(line: lineNo, message: "bad float '\(text)'")
                }
                return .double(d)
            } else {
                guard let i = Int(text) else {
                    throw TOMLError(line: lineNo, message: "bad integer '\(text)'")
                }
                return .int(i)
            }
        }

        mutating func array() throws -> [TOMLValue] {
            pos = line.index(after: pos)
            var items: [TOMLValue] = []
            while true {
                skipWhitespaceAndComments()
                guard let c = current else { throw TOMLError(line: lineNo, message: "unterminated array") }
                if c == "]" {
                    pos = line.index(after: pos)
                    return items
                }
                items.append(try value())
                skipWhitespaceAndComments()
                switch current {
                case ",":
                    pos = line.index(after: pos)
                case "]":
                    continue
                default:
                    throw TOMLError(line: lineNo, message: "expected ',' or ']' in array")
                }
            }
        }

        mutating func end() throws {
            skipSpace()
            if let c = current, c != "#" {
                throw TOMLError(line: lineNo, message: "unexpected '\(line[pos...])'")
            }
        }
    }
}
