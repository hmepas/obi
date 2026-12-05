import Foundation
import Darwin

private struct WireRequest: Codable {
    let args: [String]
}

private enum SocketIO {
    static func writeAll(fd: Int32, data: Data) -> Bool {
        var sent = 0
        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            while sent < data.count {
                let n = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
                if n <= 0 {
                    if errno == EINTR { continue }
                    return false
                }
                sent += n
            }
            return true
        }
    }

    static func readExact(fd: Int32, count: Int) -> Data? {
        guard count >= 0, count <= 16 * 1024 * 1024 else { return nil }
        var buf = Data(count: count)
        var received = 0
        let ok = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return count == 0 }
            while received < count {
                let n = Darwin.read(fd, base.advanced(by: received), count - received)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                received += n
            }
            return true
        }
        return ok ? buf : nil
    }

    static func sendFrame(fd: Int32, payload: Data) -> Bool {
        var header = UInt32(payload.count).bigEndian
        let headerData = withUnsafeBytes(of: &header) { Data($0) }
        return writeAll(fd: fd, data: headerData) && writeAll(fd: fd, data: payload)
    }

    static func readFrame(fd: Int32) -> Data? {
        guard let headerData = readExact(fd: fd, count: 4) else { return nil }
        let len = headerData.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
        return readExact(fd: fd, count: Int(len))
    }

    static func makeUnixAddr(path: String) -> (sockaddr_un, socklen_t)? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let utf8 = path.utf8CString
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard utf8.count <= maxLen else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for i in 0..<utf8.count {
                buf[i] = UInt8(bitPattern: utf8[i])
            }
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        addr.sun_len = UInt8(len)
        return (addr, len)
    }
}

/// Unix domain socket server for `yabai -m` and `obi -m` CLI commands.
public final class WMSocketServer {
    public let path: String
    private let handlerQueue: DispatchQueue
    private let handler: ([String]) -> CommandResponse
    private let acceptQueue = DispatchQueue(label: "obi.wm.socket.accept", qos: .userInitiated)
    private let clientQueue = DispatchQueue(label: "obi.wm.socket.client", qos: .userInitiated, attributes: .concurrent)

    private var listenFD: Int32 = -1
    private var running = false
    private let stateLock = NSLock()

    public init(
        path: String,
        handlerQueue: DispatchQueue,
        handler: @escaping ([String]) -> CommandResponse
    ) {
        self.path = path
        self.handlerQueue = handlerQueue
        self.handler = handler
    }

    deinit {
        stop()
    }

    public func start() throws {
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        // Suppress SIGPIPE on this socket
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        guard let made = SocketIO.makeUnixAddr(path: path) else {
            close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENAMETOOLONG))
        }
        var addr = made.0
        let addrLen = made.1

        let bindRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, addrLen)
            }
        }
        guard bindRes == 0 else {
            let err = errno
            close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        chmod(path, 0o600)

        guard Darwin.listen(fd, 64) == 0 else {
            let err = errno
            close(fd)
            unlink(path)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        stateLock.lock()
        listenFD = fd
        running = true
        stateLock.unlock()

        acceptQueue.async { [weak self] in
            self?.acceptLoop(listenFD: fd)
        }
    }

    public func stop() {
        stateLock.lock()
        let wasRunning = running
        running = false
        let fd = listenFD
        listenFD = -1
        stateLock.unlock()

        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
        if wasRunning {
            unlink(path)
        }
    }

    private func acceptLoop(listenFD: Int32) {
        while true {
            stateLock.lock()
            let active = running
            stateLock.unlock()
            guard active else { break }

            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }
            var one: Int32 = 1
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            clientQueue.async { [weak self] in
                self?.handleClient(fd: clientFD)
            }
        }
    }

    /// Serves a single already-connected socket file descriptor (closes `fd` when finished).
    public func handleClient(fd: Int32) {
        defer { Darwin.close(fd) }
        guard let reqData = SocketIO.readFrame(fd: fd),
              let req = try? JSONDecoder().decode(WireRequest.self, from: reqData) else {
            return
        }

        let response: CommandResponse = handlerQueue.sync {
            handler(req.args)
        }

        if let respData = try? JSONEncoder().encode(response) {
            _ = SocketIO.sendFrame(fd: fd, payload: respData)
        }
    }
}

/// Client that sends CLI commands to a running `obi` daemon over its Unix domain socket.
public enum WMSocketClient {
    /// Sends a command and reads the response over an already-connected socket fd.
    public static func exchange(fd: Int32, args: [String]) -> CommandResponse {
        guard let reqData = try? JSONEncoder().encode(WireRequest(args: args)),
              SocketIO.sendFrame(fd: fd, payload: reqData) else {
            return .fail("obi-wm: failed to send command")
        }

        guard let respData = SocketIO.readFrame(fd: fd),
              let resp = try? JSONDecoder().decode(CommandResponse.self, from: respData) else {
            return .fail("obi-wm: invalid response from daemon")
        }
        return resp
    }

    public static func send(args: [String], socketPath: String, timeoutSeconds: Int = 5) -> CommandResponse {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return .fail("obi-wm: failed to create socket")
        }
        defer { Darwin.close(fd) }

        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        var tv = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        guard let made = SocketIO.makeUnixAddr(path: socketPath) else {
            return .fail("obi-wm: socket path too long: \(socketPath)")
        }
        var addr = made.0
        let addrLen = made.1

        let connectRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, addrLen)
            }
        }
        guard connectRes == 0 else {
            let errStr = String(cString: strerror(errno))
            return .fail("obi-wm: could not connect to \(socketPath): \(errStr)")
        }

        return exchange(fd: fd, args: args)
    }
}
