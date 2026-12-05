import Foundation
import ObiWMCore

/// Main-thread holder of the latest WM snapshot for the status bar.
/// The embedded window manager publishes snapshots here; bar actions are sent back
/// as ordinary `yabai -m`-style commands, so they take the same path as the CLI.
final class WMStore {
    final class Subscription {
        private let cancelBlock: () -> Void
        fileprivate init(_ cancelBlock: @escaping () -> Void) { self.cancelBlock = cancelBlock }
        func cancel() { cancelBlock() }
        deinit { cancelBlock() }
    }

    private(set) var snapshot: Snapshot
    private var handlers: [Int: (Snapshot) -> Void] = [:]
    private var nextId = 0
    private let send: ([String]) -> Void

    /// `send` runs a WM command asynchronously; it is a no-op when the WM is disabled.
    init(snapshot: Snapshot = Snapshot(), send: @escaping ([String]) -> Void = { _ in }) {
        self.snapshot = snapshot
        self.send = send
    }

    /// Must be called on the main thread.
    func publish(_ next: Snapshot) {
        guard next != snapshot else { return }
        snapshot = next
        for handler in handlers.values { handler(next) }
    }

    func subscribe(_ handler: @escaping (Snapshot) -> Void) -> Subscription {
        let id = nextId
        nextId += 1
        handlers[id] = handler
        return Subscription { [weak self] in self?.handlers[id] = nil }
    }

    func focusSpace(index: Int) { send(["space", "--focus", "\(index)"]) }
    func label(spaceIndex: Int, _ label: String) { send(["space", "\(spaceIndex)", "--label", label]) }
    func focusWindow(id: Int) { send(["window", "--focus", "\(id)"]) }
}
