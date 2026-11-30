import Darwin
import Foundation
import TrellisCore

public enum LinkListenerError: Error, Equatable, Sendable {
    case invalidAddress
    case addressInUse
    case addressUnavailable
    case permissionDenied
    case io(Int32)

    /// Shown in Settings → Remote Access.
    public var message: String {
        switch self {
        case .invalidAddress: "The address is not a valid IP address."
        case .addressInUse: "The port is already in use. Choose another port in Settings → Remote Access."
        case .addressUnavailable: "This address is no longer available on this Mac."
        case .permissionDenied: "macOS did not allow listening on this address and port."
        case .io(let code): "The listener could not start (error \(code))."
        }
    }
}

/// A TCP listener bound to one address (never the wildcard), so each switch in Settings → Remote Access covers exactly its own
/// interfaces (MC-7, MC-28). Accepted sockets go to `accept` with the peer's address; the listener keeps no state about
/// them.
final class LinkSocketListener: @unchecked Sendable {
    typealias Accept = @Sendable (_ fd: Int32, _ peer: IPAddressLiteral?) -> Void
    private let lock = NSLock()
    private var wakeFD: Int32 = -1
    private var exited: DispatchSemaphore?
    private(set) var port: UInt16 = 0

    /// Binds and starts accepting. Returns the bound port (useful with port 0 in tests).
    @discardableResult
    func start(address: String, port: UInt16, accept: @escaping Accept) throws(LinkListenerError) -> UInt16 {
        guard let literal = IPAddressLiteral(address) else { throw .invalidAddress }
        let family: Int32 = if case .v4 = literal { AF_INET } else { AF_INET6 }
        let fd = socket(family, SOCK_STREAM, 0)
        guard fd >= 0 else { throw .io(errno) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        let bound: Int32
        switch literal {
        case .v4(let raw):
            var sin = sockaddr_in()
            sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); sin.sin_family = sa_family_t(AF_INET); sin.sin_port = port.bigEndian
            sin.sin_addr = in_addr(s_addr: raw)
            bound = withUnsafePointer(to: &sin) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        case .v6(let bytes):
            setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &one, socklen_t(MemoryLayout<Int32>.size))
            var sin6 = sockaddr_in6()
            sin6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size); sin6.sin6_family = sa_family_t(AF_INET6); sin6.sin6_port = port.bigEndian
            withUnsafeMutableBytes(of: &sin6.sin6_addr) { $0.copyBytes(from: bytes) }
            bound = withUnsafePointer(to: &sin6) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
        }
        guard bound == 0, listen(fd, 32) == 0 else {
            let failure = errno
            close(fd)
            switch failure {
            case EADDRINUSE: throw .addressInUse
            case EADDRNOTAVAIL: throw .addressUnavailable
            case EACCES, EPERM: throw .permissionDenied
            default: throw .io(failure)
            }
        }
        let actual = Self.localPort(fd) ?? port
        var wake: [Int32] = [-1, -1]
        guard pipe(&wake) == 0 else {
            let failure = errno
            close(fd)
            throw .io(failure)
        }
        for end in wake { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let done = DispatchSemaphore(value: 0)
        lock.withLock {
            wakeFD = wake[1]; exited = done; self.port = actual
        }
        let wakeRead = wake[0]
        let thread = Thread {
            Self.acceptLoop(fd, wake: wakeRead, accept: accept)
            close(fd); close(wakeRead)
            done.signal()
        }
        thread.name = "Trellis link accept"
        thread.start()
        return actual
    }

    /// Returns once the listening socket is closed. Accepted connections are left to their owner.
    func stop() {
        let (wake, done) = lock.withLock { () -> (Int32, DispatchSemaphore?) in
            defer { wakeFD = -1; exited = nil }
            return (wakeFD, exited)
        }
        guard wake >= 0 else { return }
        var byte: UInt8 = 1
        _ = Darwin.write(wake, &byte, 1)
        close(wake)
        done?.wait()
    }

    private static func acceptLoop(_ fd: Int32, wake: Int32, accept handle: Accept) {
        while true {
            var fds = [pollfd(fd: fd, events: Int16(POLLIN), revents: 0), pollfd(fd: wake, events: Int16(POLLIN), revents: 0)]
            if poll(&fds, 2, -1) < 0 {
                if errno == EINTR { continue }
                return
            }
            if fds[1].revents != 0 { return }
            var storage = sockaddr_storage()
            var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let client = withUnsafeMutablePointer(to: &storage) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(fd, $0, &length) } }
            if client < 0 {
                let failure = errno
                if failure == EINTR || failure == ECONNABORTED || failure == EAGAIN || failure == EWOULDBLOCK { continue }
                if failure == EMFILE || failure == ENFILE || failure == ENOBUFS || failure == ENOMEM {
                    usleep(100_000)
                    continue
                }
                return
            }
            _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
            _ = fcntl(client, F_SETFD, FD_CLOEXEC)
            var one: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            handle(client, peerAddress(storage))
        }
    }

    static func peerAddress(_ storage: sockaddr_storage) -> IPAddressLiteral? {
        var storage = storage
        switch Int32(storage.ss_family) {
        case AF_INET:
            return withUnsafePointer(to: &storage) { $0.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { .v4($0.pointee.sin_addr.s_addr) } }
        case AF_INET6:
            let bytes = withUnsafePointer(to: &storage) { $0.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { pointer in withUnsafeBytes(of: pointer.pointee.sin6_addr) { Array($0) } } }
            // An IPv4-mapped address (::ffff:a.b.c.d) is the IPv4 peer it maps.
            if bytes.prefix(12) == [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF] {
                return .v4(bytes[12..<16].withUnsafeBytes { $0.load(as: in_addr_t.self) })
            }
            return .v6(bytes)
        default: return nil
        }
    }

    private static func localPort(_ fd: Int32) -> UInt16? {
        var storage = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        guard withUnsafeMutablePointer(to: &storage, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }) == 0 else { return nil }
        let family = Int32(storage.ss_family)
        return withUnsafePointer(to: &storage) { pointer in
            family == AF_INET
                ? pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin_port) }
                : pointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin6_port) }
        }
    }
}

/// Blocking socket helpers for connection threads.
enum LinkSocketIO {
    /// Writes everything or returns false.
    static func write(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { return false }
                offset += written
            }
            return true
        }
    }

    enum Read { case bytes(Data), tick, end }

    /// One read; `tick` when the receive timeout passed with nothing.
    static func read(_ fd: Int32, into buffer: inout [UInt8]) -> Read {
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count > 0 { return .bytes(Data(buffer.prefix(count))) }
            if count == 0 { return .end }
            if errno == EINTR { continue }
            return errno == EAGAIN || errno == EWOULDBLOCK ? .tick : .end
        }
    }

    static func setTimeouts(_ fd: Int32, receive: TimeInterval, send: TimeInterval) {
        var r = timeval(tv_sec: Int(receive), tv_usec: Int32((receive - receive.rounded(.down)) * 1_000_000))
        var s = timeval(tv_sec: Int(send), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &r, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &s, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Whether the peer has closed its side (readable with nothing to read), without consuming data.
    static func peerClosed(_ fd: Int32) -> Bool {
        var probe = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&probe, 1, 0) > 0 else { return false }
        if probe.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 { return true }
        var byte: UInt8 = 0
        let count = recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT)
        return count == 0 || (count < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR)
    }
}
