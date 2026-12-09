import XCTest
import Darwin
@testable import ObiWMCore

final class KarabinerReceiverTests: XCTestCase {
    private var receiver: KarabinerCommandReceiver?
    private var path = ""

    override func tearDown() {
        receiver?.stop()
        receiver = nil
        if !path.isEmpty { unlink(path) }
        super.tearDown()
    }

    /// Sends one datagram the way Karabiner's `send_user_command_handler` does (`send_to`).
    private func sendDatagram(_ text: String) {
        let fd = socket(AF_UNIX, SOCK_DGRAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        guard var (addr, len) = SocketIO.makeUnixAddr(path: path) else {
            return XCTFail("path too long")
        }
        let bytes = Array(text.utf8)
        let sent = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, bytes, bytes.count, 0, $0, len)
            }
        }
        XCTAssertEqual(sent, bytes.count, "sendto: \(String(cString: strerror(errno)))")
    }

    private func startReceiver(
        handler: @escaping ([String]) -> Void,
        onError: @escaping (String) -> Void = { _ in }
    ) throws {
        path = "/tmp/obi-karabiner-test-\(UUID().uuidString.prefix(8)).sock"
        let r = KarabinerCommandReceiver(
            path: path, queue: DispatchQueue(label: "obi.karabiner.test"), handler: handler, onError: onError
        )
        try r.start()
        receiver = r
    }

    func testDeliversArgsInOrder() throws {
        let done = expectation(description: "two commands")
        done.expectedFulfillmentCount = 2
        var got: [[String]] = []
        try startReceiver { args in
            got.append(args)
            done.fulfill()
        }
        sendDatagram(#"["space","--focus","label:C"]"#)
        sendDatagram(#"["obi","reload"]"#)
        wait(for: [done], timeout: 2)
        XCTAssertEqual(got, [["space", "--focus", "label:C"], ["obi", "reload"]])
    }

    func testRejectsPayloadsThatAreNotArgArrays() throws {
        let errors = expectation(description: "three errors")
        errors.expectedFulfillmentCount = 3
        try startReceiver(handler: { args in
            XCTFail("unexpected command \(args)")
        }, onError: { _ in
            errors.fulfill()
        })
        sendDatagram(#""hello""#)
        sendDatagram("[]")
        sendDatagram(#"{"command":"space"}"#)
        wait(for: [errors], timeout: 2)
    }

    func testStopRemovesSocket() throws {
        try startReceiver { _ in }
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        receiver?.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testOwnsSocketFileUntilRemoved() throws {
        try startReceiver { _ in }
        XCTAssertEqual(receiver?.ownsSocketFile, true)
        unlink(path)
        XCTAssertEqual(receiver?.ownsSocketFile, false)
    }

    func testReplacesStaleSocketButNotLiveOneOrRegularFile() throws {
        // A crashed obi leaves its socket file behind with nobody listening.
        path = "/tmp/obi-karabiner-test-\(UUID().uuidString.prefix(8)).sock"
        let fd = socket(AF_UNIX, SOCK_DGRAM, 0)
        guard var (addr, len) = SocketIO.makeUnixAddr(path: path) else { return XCTFail("path too long") }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, len) }
        }
        XCTAssertEqual(bound, 0)
        close(fd)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))

        let first = KarabinerCommandReceiver(path: path, queue: .global(), handler: { _ in }, onError: { _ in })
        XCTAssertNoThrow(try first.start())
        receiver = first

        // A live receiver keeps its socket.
        let second = KarabinerCommandReceiver(path: path, queue: .global(), handler: { _ in }, onError: { _ in })
        XCTAssertThrowsError(try second.start())
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))

        // Not a socket: left alone.
        let filePath = "/tmp/obi-karabiner-test-\(UUID().uuidString.prefix(8)).txt"
        FileManager.default.createFile(atPath: filePath, contents: Data("keep".utf8))
        defer { unlink(filePath) }
        let third = KarabinerCommandReceiver(path: filePath, queue: .global(), handler: { _ in }, onError: { _ in })
        XCTAssertThrowsError(try third.start())
        XCTAssertEqual(FileManager.default.contents(atPath: filePath), Data("keep".utf8))
    }

    func testConfig() throws {
        XCTAssertFalse(Config().karabiner.enabled)
        XCTAssertEqual(
            Config().karabiner.socketPath,
            "/tmp/obi-karabiner_\(NSUserName()).socket"
        )
        let cfg = try Config.parse("""
        [karabiner]
        enabled = true
        socket_path = "/tmp/obi-karabiner.sock"
        """)
        XCTAssertEqual(cfg.karabiner, KarabinerConfig(enabled: true, socketPath: "/tmp/obi-karabiner.sock"))
    }
}
