import Foundation

/// An error the helper returned for a request, or a failure of the pipe itself.
public struct HelperError: Error, Equatable, Sendable, LocalizedError {
    public var code: String
    public var message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? { message }

    public static let helperExited = HelperError(code: "helper_exited", message: "Relay's connection engine stopped.")
    public static let timedOut = HelperError(code: "timeout", message: "Your phone didn't answer in time.")
}

/// One unsolicited event from the helper: its name and its raw `data` JSON.
public struct HelperEvent: Sendable {
    public var name: String
    public var data: Data

    public init(name: String, data: Data) {
        self.name = name
        self.data = data
    }

    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(T.self, from: data)
    }
}

/// Something that can carry newline-delimited JSON both ways. The real one is a
/// child process; tests use an in-memory pair.
public protocol LineTransport: Sendable {
    /// Writes one line (without the newline).
    func send(_ line: Data) throws
    /// Every line the other side writes, ending when it goes away.
    var lines: AsyncStream<Data> { get }
    func close()
}

/// The app's end of the helper protocol (docs/PROTOCOL.md): numbered requests,
/// one response each, and a stream of events.
public actor HelperConnection {
    private let transport: LineTransport
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    private var readerTask: Task<Void, Never>?
    private let eventContinuation: AsyncStream<HelperEvent>.Continuation
    public nonisolated let events: AsyncStream<HelperEvent>
    private var closed = false

    public init(transport: LineTransport) {
        self.transport = transport
        var continuation: AsyncStream<HelperEvent>.Continuation!
        events = AsyncStream(bufferingPolicy: .unbounded) { continuation = $0 }
        eventContinuation = continuation
    }

    /// Starts reading the helper's output. Call once.
    public func run() {
        guard readerTask == nil else { return }
        let lines = transport.lines
        readerTask = Task { [weak self] in
            for await line in lines {
                await self?.handle(line: line)
            }
            await self?.finish()
        }
    }

    /// Sends a request and waits for its `result` JSON.
    public func requestRaw(_ method: String, params: some Encodable, timeout: Duration = .seconds(60)) async throws -> Data {
        if closed { throw HelperError.helperExited }
        let id = nextID
        nextID += 1
        let line = try JSONEncoder.relay.encode(RequestFrame(id: id, method: method, params: params))
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            do {
                try transport.send(line)
            } catch {
                pending.removeValue(forKey: id)
                continuation.resume(throwing: HelperError.helperExited)
                return
            }
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                await self?.expire(id)
            }
        }
    }

    public func request<Result: Decodable>(_ method: String, params: some Encodable = EmptyParams(),
                                           as type: Result.Type, timeout: Duration = .seconds(60)) async throws -> Result {
        let data = try await requestRaw(method, params: params, timeout: timeout)
        return try JSONDecoder().decode(Result.self, from: data)
    }

    /// A request whose answer carries nothing the caller needs.
    public func call(_ method: String, params: some Encodable = EmptyParams(), timeout: Duration = .seconds(60)) async throws {
        _ = try await requestRaw(method, params: params, timeout: timeout)
    }

    public func close() {
        transport.close()
        finish()
    }

    private func expire(_ id: Int) {
        pending.removeValue(forKey: id)?.resume(throwing: HelperError.timedOut)
    }

    private func handle(line: Data) {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: line) else { return }
        if let id = envelope.id {
            guard let continuation = pending.removeValue(forKey: id) else { return }
            if let error = envelope.error {
                continuation.resume(throwing: HelperError(code: error.code, message: error.message))
            } else {
                continuation.resume(returning: Self.member("result", of: line) ?? Data("{}".utf8))
            }
        } else if let name = envelope.event {
            eventContinuation.yield(HelperEvent(name: name, data: Self.member("data", of: line) ?? Data("{}".utf8)))
        }
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        for continuation in pending.values {
            continuation.resume(throwing: HelperError.helperExited)
        }
        pending.removeAll()
        eventContinuation.finish()
    }

    /// The raw JSON of one top-level member, re-serialized. Decoding the whole
    /// frame into a typed result happens at the call site.
    static func member(_ key: String, of line: Data) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let value = object[key], !(value is NSNull) else { return nil }
        return try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
    }

    private struct Envelope: Decodable {
        var id: Int?
        var event: String?
        var error: ErrorBody?
    }

    private struct ErrorBody: Decodable {
        var code: String
        var message: String
    }

    private struct RequestFrame<Params: Encodable>: Encodable {
        var id: Int
        var method: String
        var params: Params
    }
}

public struct EmptyParams: Codable, Sendable {
    public init() {}
}

public struct EmptyResult: Codable, Sendable {}

extension JSONEncoder {
    /// Compact, one line, no escaped slashes.
    static let relay: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return encoder
    }()
}

// MARK: - The real transport: a child process

/// Runs `relay-core` from inside the app bundle and speaks to it over its
/// stdin and stdout. stderr is the helper's log, kept in memory only.
public final class ProcessTransport: LineTransport, @unchecked Sendable {
    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let writeLock = NSLock()
    public let lines: AsyncStream<Data>
    private let lineContinuation: AsyncStream<Data>.Continuation
    private let logSink: @Sendable (String) -> Void

    public init(executable: URL, logSink: @escaping @Sendable (String) -> Void) throws {
        self.logSink = logSink
        var continuation: AsyncStream<Data>.Continuation!
        lines = AsyncStream(bufferingPolicy: .unbounded) { continuation = $0 }
        lineContinuation = continuation

        process.executableURL = executable
        process.arguments = []
        // A clean, minimal environment: nothing from the user's shell leaks in.
        process.environment = ["HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory()]
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let output = continuation!
        let outSplitter = LineSplitter()
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                output.finish()
                return
            }
            for line in outSplitter.feed(chunk) { output.yield(line) }
        }
        let errSplitter = LineSplitter()
        stderrPipe.fileHandleForReading.readabilityHandler = { [logSink] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            for line in errSplitter.feed(chunk) { logSink(String(decoding: line, as: UTF8.self)) }
        }
        process.terminationHandler = { _ in output.finish() }
        // A helper that dies mid-write must not take Relay down with SIGPIPE:
        // the write fails with EPIPE instead, and the request with helper_exited.
        _ = fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
    }

    public func send(_ line: Data) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard process.isRunning else { throw HelperError.helperExited }
        var framed = line
        framed.append(0x0A)
        do {
            try stdinPipe.fileHandleForWriting.write(contentsOf: framed)
        } catch {
            throw HelperError.helperExited
        }
    }

    public func close() {
        writeLock.lock()
        try? stdinPipe.fileHandleForWriting.close()
        writeLock.unlock()
        // The helper exits on EOF; make sure of it.
        let process = self.process
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            if process.isRunning { process.terminate() }
        }
    }

    deinit {
        if process.isRunning { process.terminate() }
    }
}

/// Cuts a byte stream into newline-terminated lines. Each pipe has its own,
/// fed only from that pipe's single readability handler.
final class LineSplitter: @unchecked Sendable {
    private var buffer = Data()
    /// How far into `buffer` has already been searched for a newline, so a
    /// 100 MB line arriving in 64 KB chunks is scanned once, not once per chunk.
    private var scanned = 0
    private let lock = NSLock()

    func feed(_ chunk: Data) -> [Data] {
        lock.withLock {
            buffer.append(chunk)
            var lines: [Data] = []
            var lineStart = buffer.startIndex
            var searchFrom = buffer.startIndex + scanned
            while let newline = buffer[searchFrom...].firstIndex(of: 0x0A) {
                if newline > lineStart { lines.append(Data(buffer[lineStart..<newline])) }
                lineStart = newline + 1
                searchFrom = lineStart
            }
            if lineStart > buffer.startIndex {
                buffer = Data(buffer[lineStart...])
            }
            scanned = buffer.count
            return lines
        }
    }
}
