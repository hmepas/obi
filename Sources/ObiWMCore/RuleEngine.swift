import Foundation

public struct RuleEffect: Equatable, Sendable {
    public var manage: Bool?
    public var space: String?
    public var followSpace: Bool
    public var display: Int?

    public init(manage: Bool? = nil, space: String? = nil, followSpace: Bool = false, display: Int? = nil) {
        self.manage = manage
        self.space = space
        self.followSpace = followSpace
        self.display = display
    }

    public var isEmpty: Bool {
        manage == nil && space == nil && display == nil
    }
}

/// Evaluates configured and runtime window rules against windows using NSRegularExpression.
public final class RuleEngine {
    public struct Entry: Equatable {
        public let id: Int
        public let rule: WindowRule
        public let isRuntime: Bool
    }

    private var entries: [Entry] = []
    private var nextID = 1
    private var regexCache: [String: NSRegularExpression] = [:]

    public init(configRules: [WindowRule] = []) {
        reload(configRules: configRules)
    }

    public var allEntries: [Entry] { entries }

    public func reload(configRules: [WindowRule]) {
        let runtimeEntries = entries.filter(\.isRuntime)
        entries = configRules.map { rule in
            defer { nextID += 1 }
            return Entry(id: nextID, rule: rule, isRuntime: false)
        } + runtimeEntries
    }

    @discardableResult
    public func addRuntimeRule(_ rule: WindowRule) -> Int {
        // Match yabai behavior: replacing an existing rule with the same non-empty label
        if let label = rule.label, !label.isEmpty {
            entries.removeAll { $0.rule.label == label }
        }
        let id = nextID
        nextID += 1
        entries.append(Entry(id: id, rule: rule, isRuntime: true))
        return id
    }

    public func removeRule(labelOrIndex: String) -> Bool {
        if let idx = Int(labelOrIndex), idx >= 0, idx < entries.count {
            entries.remove(at: idx)
            return true
        }
        let before = entries.count
        entries.removeAll { $0.rule.label == labelOrIndex }
        return entries.count != before
    }

    /// Evaluates all rules for a window and merges effects in order.
    /// One-shot rules take part only when `includeOneShot` is true (a newly created window),
    /// and are removed once they match. Re-applying rules to existing windows skips them,
    /// as yabai's `rule --apply` does.
    /// `onlyTitleRules` limits evaluation to rules that filter on the title (title changes).
    public func evaluate(window: Window, includeOneShot: Bool, onlyTitleRules: Bool = false) -> RuleEffect {
        var merged = RuleEffect()
        var consumedIDs = Set<Int>()

        for entry in entries {
            if entry.rule.oneShot && !includeOneShot { continue }
            if onlyTitleRules && entry.rule.title == nil && entry.rule.titleNot == nil { continue }
            if matches(rule: entry.rule, window: window) {
                if let m = entry.rule.manage { merged.manage = m }
                if let s = entry.rule.space {
                    merged.space = s
                    merged.followSpace = entry.rule.followSpace
                }
                if let d = entry.rule.display { merged.display = d }
                if entry.rule.oneShot { consumedIDs.insert(entry.id) }
            }
        }

        if !consumedIDs.isEmpty {
            entries.removeAll { consumedIDs.contains($0.id) }
        }
        return merged
    }

    public var hasTitleRules: Bool {
        entries.contains { $0.rule.title != nil || $0.rule.titleNot != nil }
    }

    public func matches(rule: WindowRule, window: Window) -> Bool {
        if let p = rule.app, !regexMatch(pattern: p, value: window.app) { return false }
        if let p = rule.appNot, regexMatch(pattern: p, value: window.app) { return false }
        if let p = rule.title, !regexMatch(pattern: p, value: window.title) { return false }
        if let p = rule.titleNot, regexMatch(pattern: p, value: window.title) { return false }
        if let p = rule.role, !regexMatch(pattern: p, value: window.role) { return false }
        if let p = rule.roleNot, regexMatch(pattern: p, value: window.role) { return false }
        if let p = rule.subrole, !regexMatch(pattern: p, value: window.subrole) { return false }
        if let p = rule.subroleNot, regexMatch(pattern: p, value: window.subrole) { return false }
        return true
    }

    private func regexMatch(pattern: String, value: String) -> Bool {
        let regex: NSRegularExpression
        if let cached = regexCache[pattern] {
            regex = cached
        } else {
            guard let compiled = try? NSRegularExpression(pattern: pattern, options: []) else {
                return false
            }
            regexCache[pattern] = compiled
            regex = compiled
        }
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return regex.firstMatch(in: value, options: [], range: range) != nil
    }
}
