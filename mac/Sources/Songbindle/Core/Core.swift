import AppKit
import Foundation

/// The error a core call failed with: the engine's own message, written for people.
struct CoreError: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

/// Core runs the Go engine (songbindle-core) as a child process and talks to
/// it over newline-delimited JSON (see cmd/songbindle-core/main.go). Every
/// method of the engine's ui.App is reachable with `call`; the engine's events
/// (sync progress and the like) are delivered to the handlers set with `on`.
@MainActor
final class Core {
    static let shared = Core()

    private var process: Process?
    private var stdin: FileHandle?
    private var nextID: Int64 = 0
    private var pending: [Int64: CheckedContinuation<JSON, Error>] = [:]
    private var handlers: [String: [UUID: (JSON) -> Void]] = [:]
    private var readyWaiters: [CheckedContinuation<Void, Error>] = []
    private(set) var isReady = false
    private(set) var startError: String?

    /// The local address preview audio is served from (MediaURL paths go after it).
    private(set) var mediaBase = ""
    private(set) var version = ""

    /// Where the engine binary is: inside the app bundle, or $SONGBINDLE_CORE when developing.
    static func corePath() -> String? {
        if let env = ProcessInfo.processInfo.environment["SONGBINDLE_CORE"], !env.isEmpty { return env }
        let inBundle = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/songbindle-core").path
        if FileManager.default.isExecutableFile(atPath: inBundle) { return inBundle }
        let beside = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("songbindle-core").path
        if FileManager.default.isExecutableFile(atPath: beside) { return beside }
        return nil
    }

    func start() {
        guard process == nil else { return }
        guard let path = Self.corePath() else {
            fail("The Songbindle engine (songbindle-core) is missing from the app. Rebuild it with mac/build.sh.")
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = FileHandle.standardError
        p.terminationHandler = { [weak self] proc in
            Task { @MainActor in self?.terminated(status: proc.terminationStatus) }
        }
        do { try p.run() } catch {
            fail("Could not start the Songbindle engine: \(error.localizedDescription)")
            return
        }
        process = p
        stdin = inPipe.fileHandleForWriting
        let reader = outPipe.fileHandleForReading
        Thread.detachNewThread { [weak self] in
            var buffer = Data()
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let line = buffer.subdata(in: buffer.startIndex..<nl)
                    buffer.removeSubrange(buffer.startIndex...nl)
                    guard !line.isEmpty, let msg = try? JSONDecoder().decode(JSON.self, from: line) else { continue }
                    Task { @MainActor in self?.receive(msg) }
                }
            }
        }
    }

    func stop() {
        try? stdin?.close()
        process?.terminate()
    }

    private func fail(_ message: String) {
        startError = message
        for w in readyWaiters { w.resume(throwing: CoreError(message: message)) }
        readyWaiters.removeAll()
    }

    private func terminated(status: Int32) {
        process = nil
        isReady = false
        let err = CoreError(message: "The Songbindle engine stopped (status \(status)). Quit and open Songbindle again.")
        for (_, c) in pending { c.resume(throwing: err) }
        pending.removeAll()
        fail(err.message)
    }

    /// Waits until the engine has said it is ready.
    func ready() async throws {
        if isReady { return }
        if let e = startError { throw CoreError(message: e) }
        try await withCheckedThrowingContinuation { readyWaiters.append($0) }
    }

    private func receive(_ msg: JSON) {
        if !msg["id"].isNull {
            let id = msg["id"].int64
            guard let c = pending.removeValue(forKey: id) else { return }
            if let e = msg["error"].stringOrNil { c.resume(throwing: CoreError(message: e)) }
            else { c.resume(returning: msg["result"]) }
            return
        }
        if !msg["req"].isNull {
            answer(request: msg)
            return
        }
        let event = msg["event"].string
        let data = msg["data"]
        switch event {
        case "ready":
            mediaBase = data[0]["mediaBase"].string
            version = data[0]["version"].string
            isReady = true
            for w in readyWaiters { w.resume() }
            readyWaiters.removeAll()
        case "core:openURL":
            if let u = URL(string: data[0].string), u.scheme == "https" || u.scheme == "http" { NSWorkspace.shared.open(u) }
        default:
            break
        }
        for h in handlers[event]?.values ?? [:].values { h(data) }
    }

    /// The engine asks for something only the app can do (a folder dialog).
    private func answer(request msg: JSON) {
        let id = msg["req"].int64
        switch msg["kind"].string {
        case "pickDir":
            let panel = NSOpenPanel()
            panel.message = msg["title"].string
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.canCreateDirectories = true
            let dir = panel.runModal() == .OK ? (panel.url?.path ?? "") : ""
            send(["reply": .number(Double(id)), "result": .string(dir)])
        default:
            send(["reply": .number(Double(id)), "result": .null])
        }
    }

    private func send(_ msg: JSON) {
        guard let stdin, var data = try? JSONEncoder().encode(msg) else { return }
        data.append(0x0A)
        try? stdin.write(contentsOf: data)
    }

    /// Calls one engine method and returns its answer as JSON.
    @discardableResult
    func call(_ method: String, _ params: JSON...) async throws -> JSON {
        try await callArgs(method, params)
    }

    func callArgs(_ method: String, _ params: [JSON]) async throws -> JSON {
        try await ready()
        nextID += 1
        let id = nextID
        return try await withCheckedThrowingContinuation { c in
            pending[id] = c
            send(["id": .number(Double(id)), "method": .string(method), "params": .array(params)])
        }
    }

    /// Calls one engine method and decodes its answer.
    func call<T: Decodable>(_ type: T.Type, _ method: String, _ params: JSON...) async throws -> T {
        try await callArgs(method, params).decode(T.self)
    }

    /// Listens for an engine event. Keep the token and pass it to `off` to stop.
    @discardableResult
    func on(_ event: String, _ handler: @escaping (JSON) -> Void) -> UUID {
        let id = UUID()
        handlers[event, default: [:]][id] = handler
        return id
    }

    func off(_ event: String, _ id: UUID) {
        handlers[event]?[id] = nil
    }

    /// Full address of a preview-audio path from MediaURL.
    func mediaURL(_ path: String) -> URL? {
        if path.hasPrefix("http") { return URL(string: path) }
        return URL(string: mediaBase + (path.hasPrefix("/") ? path : "/" + path))
    }
}
