import Foundation
import Darwin
import BatteryBulletCore

public enum IPCError: Error, LocalizedError {
    case socketPathTooLong(String)
    case socketCreationFailed(Int32)
    case bindFailed(String, Int32)
    case listenFailed(Int32)
    case connectFailed(String, Int32)
    case timeout
    case malformedMessage(String)
    case unauthorizedPeer(uid_t)

    public var errorDescription: String? {
        switch self {
        case .socketPathTooLong(let path):
            return "Unix socket path exceeds 103-byte limit: \(path)"
        case .socketCreationFailed(let code):
            return "Failed to create Unix socket: \(String(cString: strerror(code))) (\(code))"
        case .bindFailed(let path, let code):
            return "Failed to bind Unix socket at \(path): \(String(cString: strerror(code))) (\(code))"
        case .listenFailed(let code):
            return "Failed to listen on Unix socket: \(String(cString: strerror(code))) (\(code))"
        case .connectFailed(let path, let code):
            return "Failed to connect to \(path): \(String(cString: strerror(code))) (\(code))"
        case .timeout:
            return "IPC request timed out"
        case .malformedMessage(let detail):
            return "Malformed IPC payload: \(detail)"
        case .unauthorizedPeer(let uid):
            return "Unauthorized peer UID \(uid)"
        }
    }
}

enum IPCJSONCodec {
    static func encodeLine<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var data = try encoder.encode(value)
        data.append(0x0A) // '\n'
        return data
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }
}

private func makeUnixSocketAddress(path: String) throws -> (sockaddr_un, socklen_t) {
    var addr = sockaddr_un()
    let maxPathBytes = MemoryLayout.size(ofValue: addr.sun_path)
    let utf8Bytes = Array(path.utf8)
    guard utf8Bytes.count < maxPathBytes else {
        throw IPCError.socketPathTooLong(path)
    }
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    addr.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
        rawBuf.initializeMemory(as: UInt8.self, repeating: 0)
        for (idx, byte) in utf8Bytes.enumerated() {
            rawBuf[idx] = byte
        }
    }
    return (addr, socklen_t(MemoryLayout<sockaddr_un>.size))
}

private func applySocketTimeouts(fd: Int32, timeout: TimeInterval) {
    let clamped = max(0.05, timeout)
    let sec = Int(clamped)
    let usec = Int32((clamped - Double(sec)) * 1_000_000)
    var tv = timeval(tv_sec: sec, tv_usec: usec)
    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
}

private func enableNoSigPipe(fd: Int32) {
    var one: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
}

/// Writes all bytes to `fd`. Returns `0` on success, or the failing `errno` code.
private func writeAll(fd: Int32, data: Data) -> Int32 {
    return data.withUnsafeBytes { rawBuffer -> Int32 in
        guard let base = rawBuffer.baseAddress else { return 0 }
        var totalWritten = 0
        let totalCount = rawBuffer.count
        while totalWritten < totalCount {
            let written = Darwin.send(fd, base.advanced(by: totalWritten), totalCount - totalWritten, 0)
            if written > 0 {
                totalWritten += written
            } else if written < 0 && errno == EINTR {
                continue
            } else {
                let err = errno
                return err != 0 ? err : EIO
            }
        }
        return 0
    }
}

private func readLine(fd: Int32, maxBytes: Int = 1_048_576, deadlineUptime: TimeInterval) -> Result<Data, Error> {
    var buffer = Data()
    var chunk = [UInt8](repeating: 0, count: 4096)
    while buffer.count < maxBytes {
        let remaining = deadlineUptime - ProcessInfo.processInfo.systemUptime
        if remaining <= 0 {
            return .failure(IPCError.timeout)
        }
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let pollMs = max(1, Int32(min(remaining, 30.0) * 1000))
        let ready = Darwin.poll(&pfd, 1, pollMs)
        if ready < 0 {
            if errno == EINTR { continue }
            return .failure(IPCError.malformedMessage("poll failed: \(String(cString: strerror(errno)))"))
        }
        if ready == 0 {
            // Re-check monotonic deadline so timeouts longer than 30 s do not expire early.
            continue
        }

        let n = Darwin.recv(fd, &chunk, chunk.count, 0)
        if n > 0 {
            if let nlIndex = chunk[0..<n].firstIndex(of: 0x0A) {
                buffer.append(contentsOf: chunk[0..<nlIndex])
                return .success(buffer)
            }
            buffer.append(contentsOf: chunk[0..<n])
        } else if n == 0 {
            // Peer closed connection; return whatever was accumulated.
            return .success(buffer)
        } else {
            if errno == EINTR { continue }
            if errno == EAGAIN || errno == EWOULDBLOCK {
                return .failure(IPCError.timeout)
            }
            return .failure(IPCError.malformedMessage("recv failed: \(String(cString: strerror(errno)))"))
        }
    }
    return .failure(IPCError.malformedMessage("message exceeds \(maxBytes) bytes"))
}

// MARK: - IPC Client

public final class BatteryBulletIPCClient: @unchecked Sendable {
    private let explicitSocketPath: String?
    private let lock = NSLock()
    private var lastConnectedSocketPath: String?

    public var activeSocketPath: String? {
        if let explicit = explicitSocketPath {
            return FileManager.default.fileExists(atPath: explicit) ? explicit : nil
        }
        lock.lock()
        let cached = lastConnectedSocketPath
        lock.unlock()
        if let cached, FileManager.default.fileExists(atPath: cached) {
            return cached
        }
        for path in candidateSocketPaths() {
            if FileManager.default.fileExists(atPath: path) {
                return path
            }
        }
        return nil
    }

    public init(socketPath: String? = nil) {
        self.explicitSocketPath = socketPath
    }

    public func isDaemonReachable() -> Bool {
        send(.ping, timeout: 0.6).ok
    }

    public func send(_ command: DaemonCommand, timeout: TimeInterval = 5.0) -> DaemonResponse {
        sendWithMetadata(command, timeout: timeout).response
    }

    /// Sends a command and reports whether the reply came from an in-process local fallback
    /// or failed because a live daemon was busy / did not answer in time.
    public func sendWithMetadata(
        _ command: DaemonCommand,
        timeout: TimeInterval = 5.0
    ) -> (response: DaemonResponse, answeredLocally: Bool, daemonBusy: Bool) {
        let payload: Data
        do {
            payload = try IPCJSONCodec.encodeLine(command)
        } catch {
            return (
                DaemonResponse(ok: false, message: "Failed to encode command: \(error.localizedDescription)"),
                false,
                false
            )
        }

        let candidates = candidateSocketPaths()
        var lastFailureMessage = "Daemon not running"
        var daemonIsRunningButDidNotAnswer = false

        for path in candidates {
            let result = sendOnce(payload: payload, socketPath: path, timeout: timeout)
            switch result {
            case .success(let response):
                lock.lock()
                lastConnectedSocketPath = path
                lock.unlock()
                return (response, false, false)
            case .failure(let error):
                if Self.meansDaemonIsRunning(error) {
                    daemonIsRunningButDidNotAnswer = true
                    if case IPCError.timeout = error {
                        lastFailureMessage = "The daemon is busy and did not answer in time; the command may still be applied"
                    } else if case IPCError.connectFailed(_, let code) = error,
                              code == EAGAIN || code == EWOULDBLOCK {
                        lastFailureMessage = "The daemon is busy and could not accept the connection in time"
                    } else {
                        lastFailureMessage = error.localizedDescription
                    }
                } else if !daemonIsRunningButDidNotAnswer {
                    lastFailureMessage = error.localizedDescription
                }
            }
            // Never try a secondary socket (or local fallback) once a daemon is confirmed running.
            if daemonIsRunningButDidNotAnswer {
                break
            }
        }

        if !daemonIsRunningButDidNotAnswer {
            lock.lock()
            lastConnectedSocketPath = nil
            lock.unlock()
        }

        // A daemon that is running but slow is still in charge of the hardware. Handling the command
        // locally as well would set a second, different limit behind its back, so only do that when
        // no daemon is there at all (on macOS 27 the app or CLI can then drive the built-in limit).
        if !daemonIsRunningButDidNotAnswer,
           explicitSocketPath == nil,
           let fallback = Self.localFallback,
           let response = fallback(command) {
            return (response, true, false)
        }

        return (DaemonResponse(ok: false, message: lastFailureMessage), false, daemonIsRunningButDidNotAnswer)
    }

    /// Whether a failed request shows that a daemon is listening on the socket, as opposed to
    /// there being no daemon to talk to.
    public static func meansDaemonIsRunning(_ error: Error) -> Bool {
        guard let ipcError = error as? IPCError else { return false }
        switch ipcError {
        case .timeout, .malformedMessage, .unauthorizedPeer:
            // The socket accepted the connection (or is too swamped to), so something is serving it.
            return true
        case .connectFailed(_, let code):
            // On macOS/BSD, non-blocking AF_UNIX connect() to a swamped listen backlog returns
            // EAGAIN/EWOULDBLOCK; EACCES/EPERM can occur during a root socket permission window;
            // EINTR means interrupted rather than refused.
            return code == EAGAIN || code == EWOULDBLOCK || code == EACCES || code == EPERM || code == EINTR
        case .socketPathTooLong, .socketCreationFailed, .bindFailed, .listenFailed:
            return false
        }
    }

    private static let fallbackLock = NSLock()
    nonisolated(unsafe) private static var _localFallback: (@Sendable (DaemonCommand) -> DaemonResponse?)?

    /// Optional in-process handler used when no daemon is reachable. Set once at launch.
    /// Returning nil means "cannot handle this here", and the normal failure is reported.
    public static var localFallback: (@Sendable (DaemonCommand) -> DaemonResponse?)? {
        get {
            fallbackLock.lock()
            defer { fallbackLock.unlock() }
            return _localFallback
        }
        set {
            fallbackLock.lock()
            _localFallback = newValue
            fallbackLock.unlock()
        }
    }

    private func candidateSocketPaths() -> [String] {
        if let explicit = explicitSocketPath {
            return [explicit]
        }
        return [
            BatteryBulletPaths.privilegedSocketPath,
            BatteryBulletPaths.userSocketPath
        ]
    }

    private func sendOnce(payload: Data, socketPath: String, timeout: TimeInterval) -> Result<DaemonResponse, Error> {
        let (addr, addrLen): (sockaddr_un, socklen_t)
        do {
            (addr, addrLen) = try makeUnixSocketAddress(path: socketPath)
        } catch {
            return .failure(error)
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return .failure(IPCError.socketCreationFailed(errno))
        }
        defer { Darwin.close(fd) }

        enableNoSigPipe(fd: fd)
        applySocketTimeouts(fd: fd, timeout: timeout)

        let deadlineUptime = ProcessInfo.processInfo.systemUptime + max(0.05, timeout)

        // Non-blocking connect with monotonic poll timeout & EINTR retry.
        let origFlags = fcntl(fd, F_GETFL, 0)
        if origFlags >= 0 {
            _ = fcntl(fd, F_SETFL, origFlags | O_NONBLOCK)
        }

        var mutableAddr = addr
        var connectRC: Int32 = -1
        var connectErr: Int32 = 0
        while true {
            connectRC = withUnsafePointer(to: &mutableAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.connect(fd, sockPtr, addrLen)
                }
            }
            if connectRC == 0 {
                break
            }
            connectErr = errno
            if connectErr == EINTR {
                if ProcessInfo.processInfo.systemUptime >= deadlineUptime {
                    return .failure(IPCError.timeout)
                }
                continue
            }
            break
        }

        if connectRC != 0 {
            if connectErr == EINPROGRESS {
                while true {
                    let remaining = deadlineUptime - ProcessInfo.processInfo.systemUptime
                    if remaining <= 0 {
                        return .failure(IPCError.timeout)
                    }
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let pollMs = max(1, Int32(min(remaining, 30.0) * 1000))
                    let ready = Darwin.poll(&pfd, 1, pollMs)
                    if ready < 0 {
                        if errno == EINTR { continue }
                        return .failure(IPCError.connectFailed(socketPath, errno))
                    }
                    if ready == 0 {
                        continue
                    }
                    var soError: Int32 = 0
                    var len = socklen_t(MemoryLayout<Int32>.size)
                    _ = getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len)
                    if soError != 0 {
                        return .failure(IPCError.connectFailed(socketPath, soError))
                    }
                    break
                }
            } else {
                return .failure(IPCError.connectFailed(socketPath, connectErr))
            }
        }

        // Restore blocking mode for framed send/recv (protected by SO_RCVTIMEO / SO_SNDTIMEO & poll)
        if origFlags >= 0 {
            _ = fcntl(fd, F_SETFL, origFlags & ~O_NONBLOCK)
        }

        let writeErr = writeAll(fd: fd, data: payload)
        if writeErr != 0 {
            if writeErr == EAGAIN || writeErr == EWOULDBLOCK || writeErr == ETIMEDOUT {
                return .failure(IPCError.timeout)
            }
            return .failure(IPCError.malformedMessage(
                "Failed to write request to \(socketPath): \(String(cString: strerror(writeErr)))"
            ))
        }

        switch readLine(fd: fd, deadlineUptime: deadlineUptime) {
        case .failure(let err):
            return .failure(err)
        case .success(let responseData):
            guard !responseData.isEmpty else {
                return .failure(IPCError.malformedMessage("Empty response from daemon"))
            }
            do {
                let response = try IPCJSONCodec.decode(DaemonResponse.self, from: responseData)
                return .success(response)
            } catch {
                return .failure(IPCError.malformedMessage(error.localizedDescription))
            }
        }
    }
}

// MARK: - IPC Server

public final class BatteryBulletIPCServer: @unchecked Sendable {
    public let socketPath: String
    private let handler: @Sendable (DaemonCommand) -> DaemonResponse

    private let stateLock = NSLock()
    private let acceptQueue = DispatchQueue(label: "com.batterybullet.ipc.accept")
    private let clientQueue = DispatchQueue(label: "com.batterybullet.ipc.client", attributes: .concurrent)
    private let connectionLimiter = DispatchSemaphore(value: 16)

    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var cancelSemaphore: DispatchSemaphore?
    private var isRunning = false
    private var isStarting = false

    public init(socketPath: String, handler: @escaping @Sendable (DaemonCommand) -> DaemonResponse) {
        self.socketPath = socketPath
        self.handler = handler
    }

    deinit {
        stop()
    }

    public func start() throws {
        stateLock.lock()
        if isRunning || isStarting {
            stateLock.unlock()
            return
        }
        isStarting = true
        stateLock.unlock()

        var startedSuccessfully = false
        defer {
            if !startedSuccessfully {
                stateLock.lock()
                isStarting = false
                stateLock.unlock()
            }
        }

        let parentDir = (socketPath as NSString).deletingLastPathComponent
        if !parentDir.isEmpty {
            try FileManager.default.createDirectory(
                atPath: parentDir,
                withIntermediateDirectories: true,
                attributes: nil
            )
        }

        var (addr, addrLen) = try makeUnixSocketAddress(path: socketPath)

        // Remove stale socket file if present.
        _ = Darwin.unlink(socketPath)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw IPCError.socketCreationFailed(errno)
        }

        enableNoSigPipe(fd: fd)

        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, addrLen)
            }
        }
        guard bindRC == 0 else {
            let err = errno
            Darwin.close(fd)
            throw IPCError.bindFailed(socketPath, err)
        }

        // Privileged root socket uses 0666 + strict getpeereid authorization (root or console user).
        // User-mode socket uses 0600 (owner only).
        let isPrivileged = (geteuid() == 0) || (socketPath == BatteryBulletPaths.privilegedSocketPath)
        _ = Darwin.chmod(socketPath, isPrivileged ? mode_t(0o666) : mode_t(0o600))

        guard Darwin.listen(fd, 32) == 0 else {
            let err = errno
            Darwin.close(fd)
            _ = Darwin.unlink(socketPath)
            throw IPCError.listenFailed(err)
        }

        // Record bound socket identity so stop() never unlinks a newer daemon's socket.
        var boundStat = stat()
        let hasBoundStat = (Darwin.lstat(socketPath, &boundStat) == 0)
        let boundDev = boundStat.st_dev
        let boundIno = boundStat.st_ino

        // Non-blocking listen FD so accept loop drains cleanly under GCD DispatchSourceRead.
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        let sem = DispatchSemaphore(value: 0)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        let pathToClean = socketPath

        source.setEventHandler { [weak self] in
            self?.drainIncomingConnections(listenFD: fd)
        }

        source.setCancelHandler {
            Darwin.close(fd)
            if hasBoundStat {
                var currentStat = stat()
                if Darwin.lstat(pathToClean, &currentStat) == 0,
                   currentStat.st_dev == boundDev,
                   currentStat.st_ino == boundIno {
                    _ = Darwin.unlink(pathToClean)
                }
            } else {
                _ = Darwin.unlink(pathToClean)
            }
            sem.signal()
        }

        stateLock.lock()
        self.listenFD = fd
        self.acceptSource = source
        self.cancelSemaphore = sem
        self.isRunning = true
        self.isStarting = false
        stateLock.unlock()
        startedSuccessfully = true

        source.resume()
    }

    public func stop() {
        stateLock.lock()
        guard isRunning else {
            stateLock.unlock()
            return
        }
        let source = acceptSource
        let sem = cancelSemaphore
        acceptSource = nil
        cancelSemaphore = nil
        listenFD = -1
        isRunning = false
        stateLock.unlock()

        source?.cancel()
        _ = sem?.wait(timeout: .now() + 2.0)
    }

    private func drainIncomingConnections(listenFD: Int32) {
        autoreleasepool {
            while true {
                let clientFD = Darwin.accept(listenFD, nil, nil)
                if clientFD < 0 {
                    if errno == EINTR { continue }
                    break // EAGAIN / EWOULDBLOCK / EBADF
                }
                if connectionLimiter.wait(timeout: .now()) != .success {
                    enableNoSigPipe(fd: clientFD)
                    applySocketTimeouts(fd: clientFD, timeout: 0.2)
                    Self.sendResponse(
                        DaemonResponse(ok: false, message: "Daemon busy: too many concurrent IPC connections"),
                        to: clientFD
                    )
                    Darwin.close(clientFD)
                    continue
                }
                let commandHandler = self.handler
                let limiter = self.connectionLimiter
                clientQueue.async {
                    defer { limiter.signal() }
                    autoreleasepool {
                        Self.handleClientConnection(clientFD: clientFD, handler: commandHandler)
                    }
                }
            }
        }
    }

    private static func handleClientConnection(
        clientFD: Int32,
        handler: @Sendable (DaemonCommand) -> DaemonResponse
    ) {
        defer { Darwin.close(clientFD) }

        // Ensure client socket is blocking with sane read/write timeouts and no SIGPIPE.
        let flags = fcntl(clientFD, F_GETFL, 0)
        if flags >= 0 && (flags & O_NONBLOCK) != 0 {
            _ = fcntl(clientFD, F_SETFL, flags & ~O_NONBLOCK)
        }
        enableNoSigPipe(fd: clientFD)
        applySocketTimeouts(fd: clientFD, timeout: 5.0)

        // Validate peer credentials via getpeereid.
        var peerUID: uid_t = uid_t.max
        var peerGID: gid_t = gid_t.max
        guard Darwin.getpeereid(clientFD, &peerUID, &peerGID) == 0 else {
            sendResponse(DaemonResponse(ok: false, message: "Failed to verify peer credentials"), to: clientFD)
            return
        }
        guard isAuthorizedPeer(uid: peerUID) else {
            sendResponse(DaemonResponse(ok: false, message: "Unauthorized peer UID \(peerUID)"), to: clientFD)
            return
        }

        let deadlineUptime = ProcessInfo.processInfo.systemUptime + 5.0
        switch readLine(fd: clientFD, deadlineUptime: deadlineUptime) {
        case .failure(let error):
            sendResponse(DaemonResponse(ok: false, message: error.localizedDescription), to: clientFD)
        case .success(let lineData):
            guard !lineData.isEmpty else {
                sendResponse(DaemonResponse(ok: false, message: "Empty command"), to: clientFD)
                return
            }
            do {
                let command = try IPCJSONCodec.decode(DaemonCommand.self, from: lineData)
                let response = handler(command)
                sendResponse(response, to: clientFD)
            } catch {
                sendResponse(
                    DaemonResponse(ok: false, message: "Invalid command JSON: \(error.localizedDescription)"),
                    to: clientFD
                )
            }
        }
    }

    private static func sendResponse(_ response: DaemonResponse, to fd: Int32) {
        if let encoded = try? IPCJSONCodec.encodeLine(response) {
            _ = writeAll(fd: fd, data: encoded)
        }
    }

    /// Authorizes root (UID 0), the daemon's own effective UID (for user-mode),
    /// or the currently active macOS console user (via `/dev/console` ownership).
    public static func isAuthorizedPeer(uid: uid_t) -> Bool {
        if uid == 0 || uid == geteuid() {
            return true
        }
        if geteuid() == 0 {
            if let consoleUID = currentConsoleUserUID(), uid == consoleUID {
                return true
            }
        }
        return false
    }

    public static func currentConsoleUserUID() -> uid_t? {
        if let attrs = try? FileManager.default.attributesOfItem(atPath: "/dev/console"),
           let ownerID = attrs[.ownerAccountID] as? NSNumber {
            return uid_t(ownerID.uint32Value)
        }
        return nil
    }
}
