import Darwin
import Foundation

/// One job per project, with all callbacks delivered on the main actor. Launching and
/// inspecting child processes, reading output and serving files run off the UI thread.
@MainActor
final class ProcessPool {
    public var onStatus: ((UUID, RunStatus) -> Void)?
    public var onLog: ((UUID, String) -> Void)?
    private var jobs = [UUID: RunnerSession]()
    private let ports = RunnerPortPool()
    private var stopping = Set<UUID>()
    private var completions = [() -> Void]()

    public init() {}

    public func start(_ request: LaunchRequest) {
        let id = request.id
        guard jobs[id] == nil, completions.isEmpty else { return }
        let token = UUID()
        let session = RunnerSession(request, token: token, ports: ports, log: { [weak self] text in
            DispatchQueue.main.async {
                guard let self, self.jobs[id]?.token == token else { return }
                self.onLog?(id, text)
            }
        }, status: { [weak self] status in
            DispatchQueue.main.async {
                guard let self, self.jobs[id]?.token == token else { return }
                switch status {
                case .idle, .failed:
                    self.jobs[id] = nil
                    let userStopped = self.stopping.remove(id) != nil
                    self.onStatus?(id, userStopped ? .idle : status)
                    self.completeIfIdle()
                default:
                    if !self.stopping.contains(id) { self.onStatus?(id, status) }
                }
            }
        })
        jobs[id] = session
        onStatus?(id, .starting)
        session.start()
    }

    public func stop(_ id: UUID) {
        guard let session = jobs[id], stopping.insert(id).inserted else { return }
        onStatus?(id, .stopping)
        session.stop()
    }

    public func stopAll(completion: @escaping () -> Void) {
        completions.append(completion)
        for id in Array(jobs.keys) { stop(id) }
        completeIfIdle()
    }

    private func completeIfIdle() {
        guard jobs.isEmpty, !completions.isEmpty else { return }
        let callbacks = completions
        completions.removeAll()
        DispatchQueue.main.async { callbacks.forEach { $0() } }
    }
}

/// A second project can be started while the first project is still compiling and
/// hasn't bound its socket yet. Reserve the chosen port across all session queues.
private final class RunnerPortPool {
    private var reserved = Set<Int>()
    private let lock = NSLock()

    func acquire(_ request: LaunchRequest) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        let port = try RunnerSocket.choosePort(request, reserved: reserved)
        reserved.insert(port)
        return port
    }

    func release(_ port: Int) {
        lock.lock()
        defer { lock.unlock() }
        reserved.remove(port)
    }
}

/// A readiness check only needs the first HTTP response. Never follow a project
/// redirect, send cookies, store credentials, or download its page in the probe.
private final class RunnerProbe: NSObject, URLSessionTaskDelegate {
    static let shared: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 2
        config.timeoutIntervalForResource = 3
        return URLSession(configuration: config, delegate: RunnerProbe(), delegateQueue: nil)
    }()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private final class RunnerSession: @unchecked Sendable {
    let token: UUID
    private let request: LaunchRequest
    private let ports: RunnerPortPool
    private let queue: DispatchQueue
    private let log: (String) -> Void
    private let status: (RunStatus) -> Void
    private var group: RunnerGroup?
    private var outputSource: DispatchSourceRead?
    private var staticServer: RunnerStatic?
    private var webTask: URLSessionDataTask?
    private var pending = Data()
    private var skippedOutput = false
    private var preferredPort = 0
    private var advertised = [Int: Bool]()
    private var started: TimeInterval = 0
    private var nextCheck: TimeInterval = 0
    private var stopDeadline: TimeInterval?
    private var failedReason: String?
    private var target: RunnerSocket?
    private var trial = 0
    private var portHint: String?
    private var finished = false
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(_ request: LaunchRequest, token: UUID, ports: RunnerPortPool,
         log: @escaping (String) -> Void, status: @escaping (RunStatus) -> Void) {
        self.request = request
        self.token = token
        self.ports = ports
        self.log = log
        self.status = status
        queue = DispatchQueue(label: "local.sitedock.run.\(token)", qos: .userInitiated)
    }

    func start() {
        queue.async { [self] in
            guard !finished else { return }
            do {
                var directory: ObjCBool = false
                guard request.path.hasPrefix("/"), !request.path.contains("\0"),
                      FileManager.default.fileExists(atPath: request.path, isDirectory: &directory),
                      directory.boolValue else { throw RunnerFailure("找不到项目文件夹，请检查路径。") }
                preferredPort = try ports.acquire(request)
                started = now
                if request.isStatic {
                    let server = try RunnerStatic(directory: request.path, port: preferredPort, queue: queue)
                    staticServer = server
                    server.start(ready: { [weak self] in
                        guard let self, self.stopDeadline == nil, !self.finished else { return }
                        self.checkHTTP(.init(host: "127.0.0.1", port: self.preferredPort))
                    }, failed: { [weak self] message in self?.shutdown(failure: message) })
                    log("使用内置静态服务器，仅在本机监听。\n")
                } else {
                    let command = request.command.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !command.isEmpty, !command.contains("\0") else { throw RunnerFailure("请先设置项目的前台启动命令。") }
                    guard request.stopCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw RunnerFailure("请使用前台启动命令，移除独立停止命令。SiteDock 只停止自己启动的进程组。")
                    }
                    let child = try RunnerGroup(directory: request.path, command: command, port: preferredPort)
                    group = child
                    observeOutput(child)
                    log("已启动本地进程组 \(child.pid)，正在等待网页响应。\n")
                }
                tick()
            } catch {
                shutdown(failure: error.localizedDescription)
            }
        }
    }

    func stop() { queue.async { [self] in shutdown(failure: nil) } }

    private func observeOutput(_ child: RunnerGroup) {
        let source = DispatchSource.makeReadSource(fileDescriptor: child.output, queue: queue)
        source.setEventHandler { [weak self] in self?.readOutput() }
        // Keep the descriptor alive until Dispatch has actually detached the source.
        source.setCancelHandler { [child] in withExtendedLifetime(child) {} }
        outputSource = source
        source.resume()
    }

    private func readOutput() {
        guard let group, outputSource != nil else { return }
        var bytes = [UInt8](repeating: 0, count: 8192)
        for _ in 0..<32 {
            let count = Darwin.read(group.output, &bytes, bytes.count)
            if count <= 0 {
                if count == 0 || (errno != EAGAIN && errno != EINTR) {
                    outputSource?.cancel()
                    outputSource = nil
                }
                break
            }
            if pending.count + count <= 65536 { pending.append(contentsOf: bytes.prefix(count)) }
            else { skippedOutput = true }
        }
    }

    private func flushOutput(final: Bool = false) {
        guard !pending.isEmpty else { return }
        let end: Data.Index
        if final || skippedOutput { end = pending.endIndex }
        else if let i = pending.lastIndex(where: { $0 == 10 || $0 == 13 }) { end = pending.index(after: i) }
        else { return }
        let text = RunnerLog.clean(String(decoding: pending[..<end], as: UTF8.self))
        pending.removeSubrange(..<end)
        if target == nil {
            let line = text as NSString
            for match in RunnerLog.address.matches(in: text, range: NSRange(location: 0, length: line.length)) {
                if let port = Int(line.substring(with: match.range(at: 2))), (1...65535).contains(port), advertised.count < 32 {
                    advertised[port] = line.substring(with: match.range(at: 1)).lowercased() == "https"
                }
            }
        }
        log(text + (skippedOutput ? "\n[输出过多，已省略部分内容]\n" : ""))
        skippedOutput = false
    }

    private func tick() {
        guard !finished else { return }
        flushOutput()
        let current = now
        if let deadline = stopDeadline {
            if let group {
                let exited = group.exitReason() != nil
                if exited && !group.members().contains(where: { $0 != group.pid }) {
                    complete(); return
                }
                if current >= deadline {
                    log("项目未在等待时间内退出，正在结束本次启动的进程组。\n")
                    group.signal(SIGKILL)
                    queue.asyncAfter(deadline: .now() + 0.12) { [weak self] in self?.complete() }
                    return
                }
            } else { complete(); return }
        } else if let reason = group?.exitReason() {
            shutdown(failure: reason)
        } else if target == nil, current - started > 100 {
            let expected = request.port.map { "指定端口 \($0)" } ?? "本地端口"
            shutdown(failure: portHint ?? "等待网页超时。请检查日志，确认项目在\(expected)提供 HTTP 服务。")
        } else if let group, current >= nextCheck, webTask == nil {
            let sockets = group.listeners()
            if let target {
                if !sockets.contains(target) {
                    shutdown(failure: "项目已停止监听端口 \(target.port)，已关闭预览。")
                }
                nextCheck = current + 1.2
            } else {
                if let candidate = chooseSocket(from: sockets) {
                    portHint = nil
                    checkHTTP(candidate)
                } else if let port = request.port, !sockets.isEmpty, current - started > 2 {
                    // A backend can become ready before a frontend. Don't switch the
                    // preview or terminate a multiprocess app on the first mismatch.
                    let actual = Set(sockets.map(\.port)).sorted().prefix(5).map(String.init).joined(separator: "、")
                    let hint = "项目正在监听 \(actual)，尚未监听指定端口 \(port)。可将预览端口改为自动，或在启动命令里使用 {port}。"
                    if hint != portHint { log(hint + "\n"); portHint = hint }
                } else {
                    portHint = nil
                }
                nextCheck = current + (current - started < 4 ? 0.2 : 0.6)
            }
        }
        // NWListener delivers its own state changes. A ready static site needs no polling.
        if staticServer != nil, target != nil { return }
        let cadence = stopDeadline != nil ? 0.06 : (target == nil ? 0.1 : 0.35)
        if !finished { queue.asyncAfter(deadline: .now() + cadence) { [weak self] in self?.tick() } }
    }

    private func chooseSocket(from sockets: Set<RunnerSocket>) -> RunnerSocket? {
        let candidates = sockets.filter { socket in
            if let configured = request.port { return socket.port == configured }
            // A multiprocess project may also start caches, debuggers and databases.
            return advertised[socket.port] != nil || ![22, 25, 3306, 5432, 6379, 9229, 27017].contains(socket.port)
        }.sorted { a, b in
            func rank(_ socket: RunnerSocket) -> Int {
                if socket.port == preferredPort { return 0 }
                if advertised[socket.port] != nil { return 1 }
                return [5173, 4173, 4321, 3000, 8080, 8000].contains(socket.port) ? 2 : 3
            }
            return (rank(a), a.port, a.host) < (rank(b), b.port, b.host)
        }
        return candidates.isEmpty ? nil : candidates[trial % candidates.count]
    }

    private func checkHTTP(_ socket: RunnerSocket) {
        guard let url = socket.url(path: request.entryPath, secure: advertised[socket.port] == true) else {
            shutdown(failure: "网页入口路径无效，请检查项目设置。"); return
        }
        var probe = URLRequest(url: url)
        probe.httpMethod = "HEAD"
        probe.setValue("close", forHTTPHeaderField: "Connection")
        let task = RunnerProbe.shared.dataTask(with: probe) { [weak self] _, response, _ in
            let code = (response as? HTTPURLResponse)?.statusCode
            self?.queue.async { [weak self] in
                guard let self, !self.finished, self.stopDeadline == nil else { return }
                self.webTask = nil
                guard let code else {
                    if self.staticServer != nil { self.shutdown(failure: "静态网站未能响应，请检查预览端口。") }
                    else { self.trial += 1 }
                    return
                }
                if self.staticServer != nil {
                    guard (200..<400).contains(code) else {
                        self.shutdown(failure: "找不到静态网页入口，请检查 index.html 或项目设置中的路径。"); return
                    }
                } else {
                    guard let group = self.group, group.exitReason() == nil,
                          group.listeners().contains(socket) else { return }
                }
                self.target = socket
                self.log("本地网页已就绪 · 端口 \(socket.port) · HTTP \(code)\n")
                self.status(.running(url))
            }
        }
        webTask = task
        task.resume()
    }

    private func shutdown(failure: String?) {
        guard !finished, stopDeadline == nil else { return }
        failedReason = failure
        stopDeadline = now + 2.5
        webTask?.cancel()
        webTask = nil
        if let group {
            group.signal(SIGTERM)
        } else {
            complete()
        }
    }

    private func complete() {
        guard !finished else { return }
        finished = true
        readOutput()
        flushOutput(final: true)
        outputSource?.cancel()
        outputSource = nil
        group?.reap()
        group = nil
        if let staticServer {
            staticServer.stop { [weak self] in self?.publishCompletion() }
        } else {
            publishCompletion()
        }
    }

    private func publishCompletion() {
        staticServer = nil
        if preferredPort != 0 { ports.release(preferredPort) }
        if let failedReason { log(failedReason + "\n"); status(.failed(failedReason)) }
        else { log("项目已停止。\n"); status(.idle) }
    }
}

private enum RunnerLog {
    static let address = try! NSRegularExpression(
        pattern: #"(?i)\b(https?)://(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\]|\[::\]):([0-9]{1,5})\b"#)

    private static let patterns: [(NSRegularExpression, String)] = [
        (#"(?i)(\b(?:authorization|proxy-authorization|cookie|set-cookie)\s*[:=]\s*)[^\r\n]+"#, "$1•••"),
        (#"(?i)(\b[\w-]{0,64}(?:token|secret|password|passwd|api[_-]?key|access[_-]?key|private[_-]?key)[\w-]{0,32}[\"']?\s*[:=]\s*)[^\r\n]+"#, "$1•••"),
        (#"(?i)([a-z][a-z0-9+.-]{0,15}://)[^\s/@]+:[^\s/@]+@"#, "$1•••@"),
        (#"(?i)(\bBearer\s+)[^\s]+"#, "$1•••"),
        (#"\b(?:sk-|ghp_|github_pat_)[A-Za-z0-9_-]{10,}"#, "•••")
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    static func clean(_ text: String) -> String {
        patterns.reduce(LogCleaner.clean(text)) { string, pattern in
            pattern.0.stringByReplacingMatches(in: string, range: NSRange(string.startIndex..., in: string), withTemplate: pattern.1)
        }
    }
}
