#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif
import Dispatch
#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
import TrellisPOSIX

/// The resident `trellis-broker` (FR-R03): owns the PTYs of sessions that outlive the app, keeps a bounded
/// replay of their output and serves one authenticated app at a time over an owner-only AF_UNIX socket.
/// In remote mode (FR-RW06) it runs on a remote host, one per Mac client ID, and its client is a `bridge`
/// started over ssh. All state is confined to `queue`; nothing here logs terminal output, input or environment values.
public final class BrokerServer: @unchecked Sendable {
    public enum Mode: Equatable, Sendable {
        case local
        /// Serves one Mac's client ID. A peer must run a `trellis-broker` installed under `installRoot` (any version,
        /// so an updated bridge keeps an older broker's sessions); a newer connection takes over a stale one (FR-RW13).
        case remote(clientID: String, installRoot: String)
    }

    public struct Configuration: Sendable {
        public var socketPath: String
        /// The only executable allowed to connect (the app), symlink-resolved. Unused in remote mode.
        public var clientPath: String
        public var idleExit: TimeInterval
        public var mode: Mode
        /// Remote mode: a client silent this long is dropped.
        public var clientTimeout: TimeInterval
        public init(socketPath: String, clientPath: String, idleExit: TimeInterval, mode: Mode = .local, clientTimeout: TimeInterval = BrokerProtocol.remoteClientTimeout) {
            self.socketPath = socketPath; self.clientPath = clientPath; self.idleExit = idleExit; self.mode = mode; self.clientTimeout = clientTimeout
        }
    }

    /// Reads pause while this much output waits for a slow client, and resume below a quarter of it.
    static let backpressureLimit = 1_048_576
    static let inputLimit = 1_048_576
    static let endedRetention: TimeInterval = 86_400

    private final class Session: @unchecked Sendable {
        let id: UUID
        let pid: Int32
        let identity: BrokerProcessIdentity?
        let descriptor: Int32
        let nonce: String?
        /// Names this session to its agent hooks (FR-AG08); `agentEvent` is the last one they reported.
        let agentNonce: String?
        var agentEvent: String?
        /// The last `info …` its hooks reported (FR-AG19).
        var agentInfo: String?
        /// The last `info conversation=…` (FR-AR01); never cleared by a new run, whose own report replaces it.
        var agentConversation: String?
        var io: DispatchIO?
        #if canImport(Darwin)
            var exitSource: DispatchSourceProcess?
        #endif
        var drainTimer: DispatchWorkItem?
        var waitStatus: Int32?
        var endedAt: Date?
        var readEnded = false
        var readArmed = false
        var finished = false
        var attached = true
        var pendingInput = 0
        var rejectingInput = false
        var promptActive = false
        var promptCheckScheduled = false
        /// FR-R08: the last output or input, or the detach if later; and when the idle check hung the session up.
        var lastActivity: Date
        var idleHungUpAt: Date?
        var idleForced = false
        init(id: UUID, pid: Int32, identity: BrokerProcessIdentity?, descriptor: Int32, nonce: String?, agentNonce: String?, now: Date) {
            self.id = id; self.pid = pid; self.identity = identity; self.descriptor = descriptor; self.nonce = nonce; self.agentNonce = agentNonce
            lastActivity = now
        }
        var record: BrokerSessionRecord { BrokerSessionRecord(sessionID: id, processID: pid, running: waitStatus == nil, waitStatus: waitStatus) }
    }

    private final class Client: @unchecked Sendable {
        let io: DispatchIO
        var decoder = BrokerFrameDecoder()
        var greeted = false
        var features: Set<String> = []
        var version = 0
        var pending = 0
        var closing = false
        var lastActivity: Date
        /// Upload temporary files this client started and hasn't finished (FR-RW20), removed if it goes.
        var uploads: Set<Upload> = []
        init(io: DispatchIO, now: Date) { self.io = io; lastActivity = now }
    }

    private struct Upload: Hashable, Sendable {
        let directory: String
        let temp: String
    }

    private let configuration: Configuration
    private let queue = DispatchQueue(label: "com.bearstouch.trellis.broker", qos: .userInitiated)
    private let now: @Sendable () -> Date
    private let ownPID = getpid()
    private var core: BrokerCore
    private var listenFD: Int32 = -1
    private var listener: DispatchSourceRead?
    private var agentReceiver: AgentHookReceiver?
    private var client: Client?
    private var sessions: [UUID: Session] = [:]
    private var rings: [UUID: OutputRing] = [:]
    private var paused = false
    private var stopping = false
    /// FR-R08, set by `configure` and kept while the broker lives; 0 ends nothing.
    private var sessionIdleTimeout: TimeInterval = 0
    private var timers: [DispatchSourceTimer] = []
    private var signalSources: [DispatchSourceSignal] = []
    /// Remote mode only: the account and the environment login shells start from (control keys removed).
    private var account: BrokerHost.Account?
    private var hostInfo: BrokerHostInfo?
    private var baseEnvironment: [String: String] = [:]
    private var installRoot: String?
    /// Folders already swept for stale upload files (FR-RW20), so a drop of many files lists each folder once.
    private var sweptFolders: Set<String> = []

    public init(configuration: Configuration, now: @escaping @Sendable () -> Date = Date.init) {
        self.configuration = configuration
        self.now = now
        core = BrokerCore(idleExit: configuration.idleExit, now: now())
        if case .remote(_, let root) = configuration.mode {
            let account = BrokerHost.account()
            self.account = account
            hostInfo = BrokerHost.info(account: account)
            baseEnvironment = ProcessInfo.processInfo.environment.filter { !BrokerCore.isControlKey($0.key) }
            installRoot = BrokerFiles.realPath(root)
        }
    }

    private var isRemote: Bool { if case .remote = configuration.mode { true } else { false } }

    /// Binds the socket inside its owner-only directory and starts serving.
    public func start() throws {
        let path = configuration.socketPath
        guard BrokerFiles.isOwnerOnlyDirectory(BrokerFiles.parent(path)), var address = BrokerFiles.address(path) else { throw BrokerServerError.socketDirectory }
        if isRemote, installRoot == nil { throw BrokerServerError.installRoot }
        // Optional: without it, agents run without live state (FR-AG08). Bound before the broker's socket appears, so the
        // app finds it once the broker is up and no request reads `agentReceiver` while it is set.
        let receiver = AgentHookReceiver(path: BrokerFiles.parent(path) + "/" + BrokerProtocol.agentSocketName, queue: queue) { [weak self] nonce, event in
            self?.agentEvent(nonce: nonce, event: event)
        }
        if (try? receiver.start()) != nil { agentReceiver = receiver }
        let fd = trellis_unix_socket()
        guard fd >= 0 else { agentReceiver?.stop(); agentReceiver = nil; throw BrokerServerError.socket }
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 4) == 0 else {
            close(fd); agentReceiver?.stop(); agentReceiver = nil
            throw BrokerServerError.socket
        }
        BrokerFiles.configure(fd)
        listenFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptClient() }
        listener = source
        source.resume()
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { [weak self] in self?.stopEverything() }
            source.resume()
            signalSources.append(source)
        }
        // The process-exit source can be missed or deferred; a periodic wait keeps reaping independent of it.
        timers.append(repeating(.milliseconds(250)) { $0.reapAll() })
        timers.append(repeating(.seconds(1)) { $0.checkIdle() })
    }

    private func repeating(_ interval: DispatchTimeInterval, _ work: @escaping @Sendable (BrokerServer) -> Void) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in if let self { work(self) } }
        timer.resume()
        return timer
    }

    // MARK: Client

    private func acceptClient() {
        let fd = accept(listenFD, nil, nil)
        guard fd >= 0 else { return }
        BrokerFiles.configure(fd)
        guard peerAllowed(fd) else { close(fd); return }
        // A bridge whose ssh connection died silently may still hold the client slot; the newest one is the live one.
        if isRemote, !stopping, client != nil { dropClient() }
        guard !stopping, core.acceptClient() else {
            let refusal = (try? BrokerFrame.control(BrokerEnvelope(requestID: nil, message: .refused(reason: "BROKER_BUSY"))))?.encoded ?? Data()
            BrokerFiles.writeAll(fd, refusal)
            close(fd)
            return
        }
        let io = DispatchIO(type: .stream, fileDescriptor: fd, queue: queue) { _ in close(fd) }
        io.setLimit(lowWater: 1)
        let connection = Client(io: io, now: now())
        client = connection
        readClient(connection)
    }

    private func peerAllowed(_ fd: Int32) -> Bool {
        guard case .remote = configuration.mode else { return BrokerFiles.peerRuns(fd, executable: configuration.clientPath) }
        guard let root = installRoot, let path = BrokerFiles.peerExecutable(fd) else { return false }
        return path.hasPrefix(root + "/") && BrokerFiles.lastComponent(path) == BrokerProtocol.helperName
    }

    private func readClient(_ connection: Client) {
        connection.io.read(offset: 0, length: 65_536, queue: queue) { [weak self] done, data, error in
            guard let self, self.client === connection else { return }
            if let data, !data.isEmpty {
                connection.lastActivity = self.now()
                do {
                    for frame in try connection.decoder.append(Data(data)) {
                        self.handle(frame, from: connection)
                        guard self.client === connection else { return }
                    }
                } catch {
                    self.dropClient()
                    return
                }
            }
            if error != 0 || (done && (data?.isEmpty ?? true)) { self.dropClient() } else if done { self.readClient(connection) }
        }
    }

    private func dropClient() {
        guard let connection = client else { return }
        client = nil
        connection.io.close(flags: .stop)
        let uploads = connection.uploads
        if !uploads.isEmpty { DispatchQueue.global(qos: .utility).async { for upload in uploads { BrokerRemoteWrite.abort(directory: upload.directory, temp: upload.temp) } } }
        core.clientDisconnected()
        detachSessions()
        setPaused(false)
    }

    /// The idle clock (FR-R08) of a session that was being shown starts no earlier than here.
    private func detachSessions() {
        let now = now()
        for session in sessions.values where session.attached { session.attached = false; session.lastActivity = now }
    }

    private func enqueue(_ frames: [BrokerFrame]) {
        guard let connection = client, !connection.closing else { return }
        for frame in frames {
            let data = frame.encoded
            connection.pending += data.count
            let payload = data.withUnsafeBytes { DispatchData(bytes: $0) }
            connection.io.write(offset: 0, data: payload, queue: queue) { [weak self] done, _, error in
                guard let self, self.client === connection, done || error != 0 else { return }
                connection.pending -= data.count
                if error != 0 { self.dropClient(); return }
                if connection.closing, connection.pending <= 0 { self.dropClient(); return }
                if self.paused, connection.pending < Self.backpressureLimit / 4 { self.setPaused(false) }
            }
        }
        if connection.pending > Self.backpressureLimit { setPaused(true) }
    }

    /// Runs `work` off the server queue and answers only the client that asked: a takeover's request IDs start again, so a
    /// late reply could resolve its unrelated request.
    private func answerOffQueue(_ requestID: UInt64?, _ work: @escaping @Sendable () -> BrokerMessage) {
        let asker = client
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let message = work()
            guard let server = self else { return }
            server.queue.async {
                guard let asker, server.client === asker else { return }
                server.reply(requestID, message)
            }
        }
    }

    /// Like `answerOffQueue`, and keeps the client's upload temporary files known (FR-RW20): one `beginWrite` made is kept
    /// until `finishWrite` succeeds or `abortWrite` runs (`settles`), and one made for a client already gone is removed.
    private func answerWrite(_ requestID: UInt64?, directory: String, settles temp: String? = nil, _ work: @escaping @Sendable () -> BrokerMessage) {
        let asker = client
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let message = work()
            let orphan: @Sendable () -> Void = { if case .writeStarted(let made) = message { BrokerRemoteWrite.abort(directory: directory, temp: made) } }
            guard let server = self else { return orphan() }
            server.queue.async {
                guard let asker, server.client === asker else { return DispatchQueue.global(qos: .utility).async { orphan() } }
                switch message {
                case .writeStarted(let made): asker.uploads.insert(Upload(directory: directory, temp: made))
                case .ok: if let temp { asker.uploads.remove(Upload(directory: directory, temp: temp)) }
                default: break
                }
                server.reply(requestID, message)
            }
        }
    }

    private static func answer(_ result: Result<Void, BrokerRemoteWrite.Failure>) -> BrokerMessage {
        switch result {
        case .success: .ok
        case .failure(let failure): .failed(code: failure.rawValue, errno: 0)
        }
    }

    /// A reply too large for one frame fails alone; sent, it would end the connection and every session's link with it.
    private func reply(_ requestID: UInt64?, _ message: BrokerMessage) {
        guard
            let frame = (try? BrokerFrame.control(BrokerEnvelope(requestID: requestID, message: message)))
                ?? requestID.flatMap({ try? BrokerFrame.control(BrokerEnvelope(requestID: $0, message: .failed(code: "TOO_LARGE", errno: 0))) })
        else { return }
        enqueue([frame])
    }

    private func setPaused(_ value: Bool) {
        guard paused != value else { return }
        paused = value
        if !value { for session in sessions.values where !session.readArmed { readPTY(session) } }
    }

    private func handle(_ frame: BrokerFrame, from connection: Client) {
        if frame.kind == .stopAll { stopEverything(); return }
        guard connection.greeted else {
            guard let envelope = frame.envelope, case .hello(let version, let features, let maximum, let clientID) = envelope.message else { dropClient(); return }
            connection.features = Set(features ?? [])
            var answer = BrokerCore.hello(version, maximumVersion: maximum, brokerPID: ownPID, info: hostInfo)
            if case .remote(let expected, _) = configuration.mode, case .welcome(let negotiated, _, _) = answer {
                // A remote broker serves only v2 clients of the Mac it was started for.
                if negotiated < 2 { answer = .refused(reason: "PROTOCOL_VERSION_MISMATCH") } else if clientID != expected { answer = .refused(reason: "CLIENT_MISMATCH") }
            }
            reply(envelope.requestID, answer)
            if case .welcome(let negotiated, _, _) = answer {
                connection.greeted = true
                connection.version = negotiated
            } else {
                connection.closing = true
            }
            return
        }
        switch frame.kind {
        case .input:
            guard let (id, bytes) = frame.stream, let session = sessions[id] else { return }
            write(bytes, to: session)
        case .control:
            guard let envelope = frame.envelope else { dropClient(); return }
            respond(to: envelope)
        default: dropClient()
        }
    }

    private func respond(to envelope: BrokerEnvelope) {
        let id = envelope.requestID
        let remote = isRemote && client?.version ?? 0 >= 2
        let writes = isRemote && client?.version ?? 0 >= BrokerProtocol.writeVersion
        switch envelope.message {
        case .spawn(let request):
            reply(id, spawn(request))
        case .spawnLogin(let request) where remote:
            reply(id, spawnLogin(request))
        case .ping(let value) where client?.version ?? 0 >= 2:
            reply(id, .pong(value))
        case .stat(let paths) where remote:
            reply(id, BrokerRemoteFiles.describe(paths).map { .pathInfo($0) } ?? .failed(code: "INVALID_REQUEST", errno: EINVAL))
        case .readFile(let path, let limit) where remote:
            switch BrokerRemoteFiles.read(path, limit: limit) {
            case .success(let data): reply(id, .fileData(data))
            case .failure(let failure): reply(id, .failed(code: failure.rawValue, errno: 0))
            }
        case .gitStatus(let path) where remote && client?.version ?? 0 >= 3:
            // Off the server queue: git may take up to its limit, and sessions keep flowing meanwhile. Answered only to the
            // client that asked: a takeover's request IDs start again, so a late reply could resolve its unrelated request.
            let environment = baseEnvironment, asker = client
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let status = BrokerGit.status(directory: path, environment: environment)
                guard let server = self else { return }
                server.queue.async {
                    guard let asker, server.client === asker else { return }
                    server.reply(id, .gitState(status))
                }
            }
        case .listDirectories(let paths) where remote && client?.version ?? 0 >= BrokerProtocol.browseVersion:
            // Off the server queue, like git: a slow network folder must not hold up sessions.
            answerOffQueue(id) { BrokerRemoteBrowse.list(paths).map { .directories($0) } ?? .failed(code: "INVALID_REQUEST", errno: EINVAL) }
        case .readFileChunk(let path, let offset, let length) where remote && client?.version ?? 0 >= BrokerProtocol.browseVersion:
            answerOffQueue(id) {
                switch BrokerRemoteBrowse.read(path, offset: offset, length: length) {
                case .success(let chunk): .fileChunk(data: chunk.data, size: chunk.size, modified: chunk.modified)
                case .failure(let failure): .failed(code: failure.rawValue, errno: 0)
                }
            }
        case .makeDirectory(let path, let mode) where writes:
            answerOffQueue(id) { Self.answer(BrokerRemoteWrite.makeDirectory(path, mode: mode)) }
        case .beginWrite(let directory) where writes:
            let sweep = sweptFolders.insert(directory).inserted
            answerWrite(id, directory: directory) {
                switch BrokerRemoteWrite.begin(directory: directory, sweep: sweep) {
                case .success(let temp): .writeStarted(temp: temp)
                case .failure(let failure): .failed(code: failure.rawValue, errno: 0)
                }
            }
        case .writeFileChunk(let directory, let temp, let offset, let data) where writes:
            answerOffQueue(id) { Self.answer(BrokerRemoteWrite.write(directory: directory, temp: temp, offset: offset, data: data)) }
        case .finishWrite(let directory, let temp, let name, let mode, let size, let replace) where writes:
            answerWrite(id, directory: directory, settles: temp) {
                Self.answer(BrokerRemoteWrite.finish(directory: directory, temp: temp, name: name, mode: mode, size: size, replace: replace))
            }
        case .abortWrite(let directory, let temp) where writes:
            answerWrite(id, directory: directory, settles: temp) {
                BrokerRemoteWrite.abort(directory: directory, temp: temp)
                return .ok
            }
        case .renamePath(let from, let to) where writes:
            answerOffQueue(id) { Self.answer(BrokerRemoteWrite.rename(from: from, to: to)) }
        case .list:
            reply(id, .sessions(sessions.values.map(\.record).sorted { $0.sessionID.uuidString < $1.sessionID.uuidString }))
        case .attach(let sessionID, let columns, let rows, let since):
            guard let session = sessions[sessionID] else { reply(id, .failed(code: "NOT_FOUND", errno: 0)); return }
            resize(session, columns: columns, rows: rows)
            let ring = rings[sessionID] ?? OutputRing()
            let v2 = client?.version ?? 0 >= 2
            let (replay, resumed) = ring.replay(since: v2 ? since : nil)
            if !replay.isEmpty { enqueue(BrokerFrame.stream(.replay, sessionID: sessionID, bytes: replay)) }
            session.attached = true
            session.idleHungUpAt = nil; session.idleForced = false
            reply(
                id,
                .attached(
                    BrokerAttachment(
                        record: session.record, nonce: session.nonce, passwordPrompt: session.promptActive, truncated: ring.truncated,
                        offset: v2 ? ring.appendedTotal : nil, resumed: v2 ? resumed : nil, agentEvent: session.agentEvent,
                        agentInfo: client?.features.contains(BrokerProtocol.agentInfoFeature) == true ? session.agentInfo : nil,
                        agentConversation: client?.features.contains(BrokerProtocol.agentConversationFeature) == true ? session.agentConversation : nil)))
            // Full-screen programs redraw for the newly attached view.
            if session.waitStatus == nil, !session.readEnded {
                let group = tcgetpgrp(session.descriptor)
                if group > 0 { kill(-group, SIGWINCH) }
            }
        case .resize(let sessionID, let columns, let rows):
            if let session = sessions[sessionID] { resize(session, columns: columns, rows: rows) }
        case .signal(let sessionID, let number):
            reap(sessions[sessionID])
            guard BrokerCore.permitsSignal(number), let session = sessions[sessionID], session.waitStatus == nil, let identity = session.identity,
                identity.permitsSignal(current: Self.identity(session.pid), ownerPID: ownPID)
            else { reply(id, .failed(code: "SIGNAL_REFUSED", errno: 0)); return }
            kill(-session.pid, number)
            reply(id, .ok)
        case .release(let sessionID):
            guard let session = sessions[sessionID] else { reply(id, .ok); return }
            guard session.finished else { reply(id, .failed(code: "SESSION_RUNNING", errno: 0)); return }
            sessions.removeValue(forKey: sessionID)
            rings.removeValue(forKey: sessionID)
            reply(id, .ok)
        case .detach:
            detachSessions()
            reply(id, .ok)
        case .configure(let timeout) where client?.version ?? 0 >= 4:
            if let timeout {
                let value = TimeInterval(min(max(timeout, 0), BrokerProtocol.sessionIdleTimeoutLimit))
                // A changed limit counts from here: a session already silent past it is never ended before the client that
                // just set it (on connecting, ahead of its attaches) can show it.
                if value != sessionIdleTimeout { let now = now(); for session in sessions.values where session.idleHungUpAt == nil { session.lastActivity = now } }
                sessionIdleTimeout = value
            }
            reply(id, .ok)
        default:
            reply(id, .failed(code: "UNSUPPORTED", errno: 0))
        }
    }

    // MARK: Sessions

    static func identity(_ pid: Int32) -> BrokerProcessIdentity? {
        let value = trellis_read_process_identity(pid)
        guard value.valid != 0 else { return nil }
        return BrokerProcessIdentity(
            pid: pid, parentPID: value.parent_pid, groupID: value.group_id, startedSeconds: value.started_seconds, startedMicroseconds: value.started_microseconds)
    }

    private func spawn(_ request: BrokerSpawnRequest) -> BrokerMessage {
        guard !stopping, sessions[request.sessionID] == nil, !request.arguments.isEmpty, request.columns > 0, request.rows > 0, request.executable.hasPrefix("/"),
            request.directory.hasPrefix("/")
        else { return .failed(code: "INVALID_REQUEST", errno: EINVAL) }
        let arguments = request.arguments.map { strdup($0) }
        let environment = request.environment.map { strdup($0) }
        defer {
            arguments.forEach { free($0) }
            // Environment values may carry nonces; clear the C copies before freeing them.
            for value in environment { if let value { memset(value, 0, strlen(value)) }; free(value) }
        }
        guard arguments.allSatisfy({ $0 != nil }), environment.allSatisfy({ $0 != nil }) else { return .failed(code: "SPAWN_FAILED", errno: ENOMEM) }
        let result = request.executable.withCString { executable in
            request.directory.withCString { directory in
                (arguments + [nil]).withUnsafeBufferPointer { argv in
                    (environment + [nil]).withUnsafeBufferPointer { envp in
                        trellis_spawn_pty(executable, argv.baseAddress, envp.baseAddress, directory, request.columns, request.rows)
                    }
                }
            }
        }
        guard result.error_code == 0 else { return .failed(code: "SPAWN_FAILED", errno: result.error_code) }
        let prefix = BrokerProtocol.nonceVariable + "="
        let nonce = request.environment.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        let agentPrefix = BrokerProtocol.agentNonceVariable + "="
        let agentNonce = request.environment.first { $0.hasPrefix(agentPrefix) }.map { String($0.dropFirst(agentPrefix.count)) }.flatMap { AgentHook.isNonce($0) ? $0 : nil }
        let session = Session(
            id: request.sessionID, pid: result.pid, identity: Self.identity(result.pid), descriptor: result.master_fd, nonce: nonce, agentNonce: agentNonce, now: now())
        let fd = result.master_fd
        let io = DispatchIO(type: .stream, fileDescriptor: fd, queue: queue) { _ in close(fd) }
        io.setLimit(lowWater: 1)
        io.setLimit(highWater: BrokerProtocol.chunkLimit)
        session.io = io
        #if canImport(Darwin)
            let exit = DispatchSource.makeProcessSource(identifier: result.pid, eventMask: .exit, queue: queue)
            exit.setEventHandler { [weak self, weak session] in self?.reap(session) }
            session.exitSource = exit
            exit.resume()
        #endif
        sessions[session.id] = session
        rings[session.id] = OutputRing()
        readPTY(session)
        reap(session)
        return .spawned(sessionID: session.id, processID: session.pid)
    }

    /// v2: a login shell planned here (FR-RW04, FR-RW05). Unusable shells and directories fall back to the account's;
    /// an integration rewrite applies only to the shell it was planned for and only when its script is readable.
    private func spawnLogin(_ request: BrokerLoginRequest) -> BrokerMessage {
        guard let account else { return .failed(code: "UNSUPPORTED", errno: 0) }
        func valid(_ pair: (key: String, value: String)) -> Bool { !pair.key.isEmpty && !pair.key.contains("=") && !pair.key.contains("\0") && !pair.value.contains("\0") }
        guard request.environment.allSatisfy({ valid($0) && !BrokerCore.isControlKey($0.key) }) else { return .failed(code: "INVALID_REQUEST", errno: EINVAL) }
        let shell = request.shell.flatMap { BrokerHost.isExecutableFile($0) ? $0 : nil } ?? account.shell
        let directory = request.directory.flatMap { BrokerHost.isUsableDirectory($0) ? $0 : nil } ?? (BrokerHost.isUsableDirectory(account.home) ? account.home : "/")
        var environment = baseEnvironment
        environment["HOME"] = account.home
        environment["USER"] = account.user
        environment["LOGNAME"] = account.user
        environment["SHELL"] = shell
        environment.merge(request.environment) { _, requested in requested }
        if request.agentHooks == true, let receiver = agentReceiver {
            environment[BrokerProtocol.agentSocketVariable] = receiver.path
            environment[BrokerProtocol.agentNonceVariable] = AgentHook.makeNonce()
        }
        var arguments = [shell, "-l"]
        var executable = shell
        if let command = request.command {
            // csh and tcsh take -l only as their sole flag, so their setup runs in a POSIX login shell.
            guard client?.version ?? 0 >= 3, !command.contains("\0"), command.utf8.count <= BrokerProtocol.commandLimit else {
                return .failed(code: "INVALID_REQUEST", errno: EINVAL)
            }
            if ["csh", "tcsh"].contains(shell.split(separator: "/").last.map(String.init) ?? "") { executable = "/bin/sh" }
            arguments = [executable, "-l", "-c", command]
        } else if let integration = request.integration, integration.shell == shell, BrokerHost.isReadableFile(integration.scriptPath),
            integration.arguments.allSatisfy({ !$0.contains("\0") }), integration.environment.allSatisfy(valid)
        {
            environment.merge(integration.environment) { _, injected in injected }
            arguments = [shell] + integration.arguments
        }
        return spawn(
            BrokerSpawnRequest(
                sessionID: request.sessionID, executable: executable, arguments: arguments, environment: environment.keys.sorted().map { "\($0)=\(environment[$0]!)" },
                directory: directory, columns: request.columns, rows: request.rows))
    }

    private func readPTY(_ session: Session) {
        guard !session.readEnded, !paused, !session.readArmed, let io = session.io else { return }
        session.readArmed = true
        io.read(offset: 0, length: BrokerProtocol.chunkLimit, queue: queue) { [weak self] done, data, error in
            guard let self, !session.readEnded else { return }
            if let data, !data.isEmpty { self.output(Data(data), from: session) }
            if error != 0 || (done && (data?.isEmpty ?? true)) {
                session.readArmed = false
                self.endReading(session)
            } else if done {
                session.readArmed = false
                self.readPTY(session)
            }
        }
    }

    private func output(_ data: Data, from session: Session) {
        session.lastActivity = now()
        rings[session.id]?.append(data)
        OutputBudget.enforce(&rings)
        if session.attached, client?.greeted == true { enqueue(BrokerFrame.stream(.output, sessionID: session.id, bytes: data)) }
        schedulePromptCheck(session)
    }

    private func write(_ bytes: Data, to session: Session) {
        guard session.waitStatus == nil, !session.readEnded, let io = session.io, !bytes.isEmpty else { return }
        if session.rejectingInput, session.pendingInput == 0 { session.rejectingInput = false }
        guard !session.rejectingInput, session.pendingInput + bytes.count <= Self.inputLimit else {
            // Told once per overflow; the rest of that paste is dropped too, never written around a gap.
            if !session.rejectingInput, session.attached, client?.greeted == true, client?.features.contains(BrokerProtocol.inputRejectedFeature) == true {
                reply(nil, .inputRejected(sessionID: session.id))
            }
            session.rejectingInput = true
            return
        }
        session.pendingInput += bytes.count
        session.lastActivity = now()
        let payload = bytes.withUnsafeBytes { DispatchData(bytes: $0) }
        io.write(offset: 0, data: payload, queue: queue) { done, _, error in
            if done || error != 0 { session.pendingInput -= bytes.count }
        }
        schedulePromptCheck(session)
    }

    private func resize(_ session: Session, columns: UInt16, rows: UInt16) {
        guard columns > 0, rows > 0, !session.readEnded else { return }
        _ = trellis_set_window_size(session.descriptor, columns, rows)
    }

    /// Echo off with canonical input on is a readpassphrase-style prompt, as in `PTYProcess`; coalesced to 100 ms.
    private func schedulePromptCheck(_ session: Session) {
        guard !session.promptCheckScheduled, !session.readEnded else { return }
        session.promptCheckScheduled = true
        queue.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
            guard let self else { return }
            session.promptCheckScheduled = false
            guard !session.readEnded else { return }
            var modes = termios()
            let active = tcgetattr(session.descriptor, &modes) == 0 && modes.c_lflag & tcflag_t(ECHO) == 0 && modes.c_lflag & tcflag_t(ICANON) != 0
            guard active != session.promptActive else { return }
            session.promptActive = active
            if session.attached { self.reply(nil, .prompt(sessionID: session.id, active: active)) }
        }
    }

    private func reapAll() { for session in sessions.values where session.waitStatus == nil { reap(session) } }

    private func reap(_ session: Session?) {
        guard let session, session.waitStatus == nil else { return }
        var status: Int32 = 0
        var result: pid_t
        repeat { result = waitpid(session.pid, &status, WNOHANG) } while result < 0 && errno == EINTR
        guard result == session.pid else { return }
        session.waitStatus = status
        #if canImport(Darwin)
            session.exitSource?.cancel()
            session.exitSource = nil
        #endif
        // A detached descendant can hold the PTY open; drain briefly, then let go.
        if !session.readEnded {
            let drain = DispatchWorkItem { [weak self] in self?.endReading(session) }
            session.drainTimer = drain
            queue.asyncAfter(deadline: .now() + .seconds(2), execute: drain)
        }
        finishIfReady(session)
    }

    private func endReading(_ session: Session) {
        guard !session.readEnded else { return }
        session.readEnded = true
        session.io?.close(flags: .stop)
        session.io = nil
        finishIfReady(session)
    }

    private func finishIfReady(_ session: Session) {
        guard !session.finished, session.readEnded, let status = session.waitStatus else { return }
        session.finished = true
        session.endedAt = now()
        session.drainTimer?.cancel()
        session.drainTimer = nil
        if session.attached, client?.greeted == true { reply(nil, .exited(sessionID: session.id, waitStatus: status)) }
    }

    // MARK: Lifetime

    private func checkIdle() {
        if isRemote, let connection = client, now().timeIntervalSince(connection.lastActivity) > configuration.clientTimeout { dropClient() }
        endIdleSessions()
        // A remote session that ended while the Mac was away is kept until its exit is collected (FR-RW09), for at most a day.
        let retained = isRemote ? sessions.values.filter { $0.endedAt.map { now().timeIntervalSince($0) < Self.endedRetention } ?? false }.count : 0
        core.update(runningSessions: sessions.values.filter { $0.waitStatus == nil }.count + retained, now: now())
        if core.shouldExit(now: now()) { exitNow() }
    }

    /// FR-R08: a running session nobody shows that stayed silent past the configured time is hung up, then killed if it
    /// ignores that. Never a reused PID: the same identity check as a requested signal.
    private func endIdleSessions() {
        guard sessionIdleTimeout > 0, !stopping else { return }
        let now = now()
        for session in sessions.values where session.waitStatus == nil && !session.idleForced {
            let action = BrokerCore.idleAction(
                timeout: sessionIdleTimeout, attached: session.attached, lastActivity: session.lastActivity, hungUpAt: session.idleHungUpAt, now: now)
            guard action != .none else { continue }
            reap(session)
            guard session.waitStatus == nil, let identity = session.identity, identity.permitsSignal(current: Self.identity(session.pid), ownerPID: ownPID) else { continue }
            if action == .hangUp { session.idleHungUpAt = now } else { session.idleForced = true }
            kill(-session.pid, action == .hangUp ? SIGHUP : SIGKILL)
        }
    }

    /// SIGTERM or a `stopAll` frame: hang up every session we still own, then exit.
    private func stopEverything() {
        guard !stopping else { return }
        stopping = true
        for session in sessions.values where session.waitStatus == nil {
            if let identity = session.identity, identity.permitsSignal(current: Self.identity(session.pid), ownerPID: ownPID) { kill(-session.pid, SIGHUP) }
        }
        queue.asyncAfter(deadline: .now() + .milliseconds(500)) { [weak self] in self?.exitNow() }
    }

    /// Only a running session's own nonce counts; the event reaches the app only if it said it can decode one.
    private func agentEvent(nonce: String, event: String) {
        guard let session = sessions.values.first(where: { $0.agentNonce == nonce && $0.waitStatus == nil }) else { return }
        guard event.hasPrefix(AgentHook.infoEvent + " ") else {
            session.agentEvent = event
            // A typed agent started again in the same shell (FR-AG18) starts with the app's settings cleared, so the new
            // run's first report must reach it even when it repeats the last run's.
            if event == "start" || event == "end" { session.agentInfo = nil }
            forward(event, of: session)
            return
        }
        // The settings and the conversation are kept, compared and forwarded apart (FR-AG19, FR-AR01), even when one
        // datagram carries both: they repeat with every tool call, so only a change is worth a message.
        let (settings, conversation) = AgentHook.splitInfo(event)
        if let settings, session.agentInfo != settings {
            session.agentInfo = settings
            forward(settings, of: session, needs: BrokerProtocol.agentInfoFeature)
        }
        if let conversation, session.agentConversation != conversation {
            session.agentConversation = conversation
            forward(conversation, of: session, needs: BrokerProtocol.agentConversationFeature)
        }
    }

    /// Only to an attached client that said it can decode the event.
    private func forward(_ event: String, of session: Session, needs feature: String? = nil) {
        guard session.attached, let client, client.greeted, client.features.contains(BrokerProtocol.agentEventsFeature),
            feature.map(client.features.contains) ?? true
        else { return }
        reply(nil, .agentEvent(sessionID: session.id, event: event))
    }

    private func exitNow() {
        agentReceiver?.stop()
        for upload in client?.uploads ?? [] { BrokerRemoteWrite.abort(directory: upload.directory, temp: upload.temp) }
        let path = configuration.socketPath
        if BrokerFiles.isOwnedSocket(path) {
            unlink(path)
            rmdir(BrokerFiles.parent(path))
        }
        exit(0)
    }

    /// `trellis-broker --socket <path> --client <app> [--idle-exit <seconds>]` (the app's local broker), or a
    /// subcommand: `remote-broker` and `bridge` (FR-RW03, FR-RW06).
    public static func main(arguments: [String]) -> Int32 {
        trellis_disable_core_dumps()
        signal(SIGPIPE, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        func value(_ name: String) -> String? {
            guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        let idle = value("--idle-exit").flatMap(TimeInterval.init).map { min(max($0, 1), 3600) } ?? 30
        let configuration: Configuration
        switch arguments.dropFirst().first {
        case "bridge": return BrokerBridge.main(arguments: arguments)
        case "agent-hook": return AgentHook.main(arguments: arguments, environment: ProcessInfo.processInfo.environment)
        case "remote-broker":
            guard let socket = value("--socket"), let clientID = value("--client-id"), BrokerBridge.isValidClientID(clientID), let root = value("--install-root") else { return 64 }
            let timeout = value("--client-timeout").flatMap(TimeInterval.init).map { min(max($0, 1), 3600) } ?? BrokerProtocol.remoteClientTimeout
            configuration = Configuration(socketPath: socket, clientPath: "", idleExit: idle, mode: .remote(clientID: clientID, installRoot: root), clientTimeout: timeout)
        default:
            guard let socket = value("--socket"), let client = value("--client").flatMap(BrokerFiles.realPath) else { return 64 }
            configuration = Configuration(socketPath: socket, clientPath: client, idleExit: idle)
        }
        let server = BrokerServer(configuration: configuration)
        do { try server.start() } catch { return 70 }
        withExtendedLifetime(server) { dispatchMain() }
    }
}

public enum BrokerServerError: Error, Equatable, Sendable { case socketDirectory, socket, installRoot }
