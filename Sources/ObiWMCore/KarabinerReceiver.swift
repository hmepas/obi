import Foundation
import Darwin

/// Receives Karabiner-Elements `send_user_command` events (Karabiner-Elements 16+).
/// Karabiner sends each `payload` as one JSON datagram to a Unix datagram socket and expects
/// no reply. obi takes a JSON array of strings, the same args as `obi -m`, e.g.
/// `["space", "--focus", "label:C"]` or `["obi", "reload"]`.
public final class KarabinerCommandReceiver {
    /// Karabiner's send buffer is 32 KiB, so no datagram is larger.
    static let bufferSize = 64 * 1024

    public let path: String
    private let queue: DispatchQueue
    private let handler: ([String]) -> Void
    private let onError: (String) -> Void
    private var source: DispatchSourceRead?
    /// Device and inode of the socket file this receiver bound, so `stop` leaves a replacement alone.
    private var boundFile: (dev: dev_t, ino: ino_t)?
    private var buffer = [UInt8](repeating: 0, count: KarabinerCommandReceiver.bufferSize)

    /// `handler` and `onError` run on `queue`, one datagram at a time, in arrival order.
    public init(
        path: String,
        queue: DispatchQueue,
        handler: @escaping ([String]) -> Void,
        onError: @escaping (String) -> Void
    ) {
        self.path = path
        self.queue = queue
        self.handler = handler
        self.onError = onError
    }

    deinit {
        stop()
    }

    public func start() throws {
        guard source == nil else { return }
        guard let (addr, addrLen) = SocketIO.makeUnixAddr(path: path) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENAMETOOLONG))
        }
        try Self.removeStaleSocket(path: path, addr: addr, addrLen: addrLen)

        let fd = socket(AF_UNIX, SOCK_DGRAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        // The macOS default (net.local.dgram.recvspace) is 4 KiB: a burst of key repeats while
        // the WM thread is busy would be dropped on Karabiner's side.
        var rcvbuf = Int32(Self.bufferSize)
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvbuf, socklen_t(MemoryLayout<Int32>.size))

        var bindAddr = addr
        let bindRes = withUnsafePointer(to: &bindAddr) {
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
        var st = stat()
        if lstat(path, &st) == 0 {
            boundFile = (st.st_dev, st.st_ino)
        }

        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in
            self?.receiveOne(fd: fd)
        }
        src.setCancelHandler {
            Darwin.close(fd)
        }
        source = src
        src.resume()
    }

    /// False when the socket file at `path` was removed or replaced since `start`:
    /// Karabiner's datagrams no longer reach this receiver.
    public var ownsSocketFile: Bool {
        var st = stat()
        guard let bound = boundFile, lstat(path, &st) == 0 else { return false }
        return st.st_dev == bound.dev && st.st_ino == bound.ino
    }

    public func stop() {
        guard let src = source else { return }
        source = nil
        src.cancel()
        if ownsSocketFile {
            unlink(path)
        }
        boundFile = nil
    }

    /// Clears the path for `bind`: removes a socket nobody listens on (left by a crashed obi),
    /// refuses a live one (another obi or another receiver) and anything that is not a socket.
    private static func removeStaleSocket(path: String, addr: sockaddr_un, addrLen: socklen_t) throws {
        var st = stat()
        guard lstat(path, &st) == 0 else { return }
        guard (st.st_mode & S_IFMT) == S_IFSOCK else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EEXIST))
        }
        let probe = socket(AF_UNIX, SOCK_DGRAM, 0)
        guard probe >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { close(probe) }
        var probeAddr = addr
        let res = withUnsafePointer(to: &probeAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(probe, $0, addrLen)
            }
        }
        guard res != 0, errno == ECONNREFUSED else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EADDRINUSE))
        }
        unlink(path)
    }

    private func receiveOne(fd: Int32) {
        let n = buffer.withUnsafeMutableBytes { raw in
            Darwin.recv(fd, raw.baseAddress, raw.count, MSG_DONTWAIT)
        }
        guard n >= 0 else { return }
        let data = Data(buffer[0..<n])
        if let args = try? JSONDecoder().decode([String].self, from: data), !args.isEmpty {
            handler(args)
        } else {
            let text = String(decoding: data.prefix(200), as: UTF8.self)
            onError("karabiner: payload must be a non-empty JSON array of strings, got: \(text)")
        }
    }
}
