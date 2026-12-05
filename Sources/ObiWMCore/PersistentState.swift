import Foundation

public struct PersistedWMState: Codable, Equatable, Sendable {
    public var spaceLabels: [String: String]    // String(ManagedSpaceID) -> label
    public var spaceLayouts: [String: String]   // String(ManagedSpaceID) -> LayoutType.rawValue
    public var floatingWindows: [Int]

    public init(
        spaceLabels: [String: String] = [:],
        spaceLayouts: [String: String] = [:],
        floatingWindows: [Int] = []
    ) {
        self.spaceLabels = spaceLabels
        self.spaceLayouts = spaceLayouts
        self.floatingWindows = floatingWindows
    }
}

public final class FileStatePersistence: StatePersistence {
    public let path: String

    public init(path: String) {
        self.path = path
    }

    public func load() -> PersistedWMState? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return try? JSONDecoder().decode(PersistedWMState.self, from: data)
    }

    public func save(_ state: PersistedWMState) {
        let url = URL(fileURLWithPath: path)
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(state) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

public final class InMemoryStatePersistence: StatePersistence {
    public var state: PersistedWMState?
    public var saveCount = 0

    public init(initial: PersistedWMState? = nil) {
        self.state = initial
    }

    public func load() -> PersistedWMState? { state }

    public func save(_ state: PersistedWMState) {
        self.state = state
        saveCount += 1
    }
}
