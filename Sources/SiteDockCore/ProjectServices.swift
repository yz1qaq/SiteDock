import Foundation

/// A project has one visible URL. With a configured API we own two foreground
/// services, starting the website only after the API answers over HTTP.
/// The user receives one terminal state, after both process groups have exited.
@MainActor public final class ProjectRunner {
    public var onStatus: ((UUID, RunStatus) -> Void)?
    public var onLog: ((UUID, String) -> Void)?
    private let pool = ProcessPool()
    private final class Pair {
        let request: LaunchRequest
        let apiID = UUID()
        var apiAlive = true
        var webAlive = false
        var stopping = false
        var failure: String?
        init(_ request: LaunchRequest) { self.request = request }
    }
    private var links = [UUID: Pair]()
    private var active = Set<UUID>()
    private var draining = 0

    public init() {
        pool.onLog = { [weak self] id, text in
            guard let self else { return }
            if let pair = self.links[id] {
                self.onLog?(pair.request.id, (id == pair.apiID ? "[后端] " : "[网页] ") + text)
            } else { self.onLog?(id, text) }
        }
        pool.onStatus = { [weak self] id, state in self?.received(id, state) }
    }

    public func start(_ request: LaunchRequest) {
        guard draining == 0, !active.contains(request.id), links[request.id] == nil else { return }
        active.insert(request.id)
        guard let api = request.backend else { pool.start(request); return }
        guard api.port != request.port, (1...65535).contains(api.port), !api.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            active.remove(request.id)
            onStatus?(request.id, .failed("请检查后端命令，并为网页和后端设置不同端口。"))
            return
        }
        let pair = Pair(request)
        links[request.id] = pair
        links[pair.apiID] = pair
        pool.start(.init(id: pair.apiID, path: request.path, command: api.command, port: api.port))
    }

    public func stop(_ id: UUID) {
        guard let pair = links[id] else { pool.stop(id); return }
        stopPair(pair)
    }

    public func stopAll(completion: @escaping () -> Void) {
        draining += 1
        for id in Array(active) where links[id] != nil { stop(id) }
        pool.stopAll { [weak self] in
            if let self { self.draining -= 1 }
            completion()
        }
    }

    private func stopPair(_ pair: Pair) {
        if !pair.stopping {
            pair.stopping = true
            onStatus?(pair.request.id, .stopping)
        }
        if pair.webAlive { pool.stop(pair.request.id) }
        if pair.apiAlive { pool.stop(pair.apiID) }
    }

    private func received(_ id: UUID, _ state: RunStatus) {
        guard let pair = links[id] else {
            switch state { case .failed, .idle: active.remove(id); default: break }
            onStatus?(id, state)
            return
        }
        let webID = pair.request.id
        let api = id == pair.apiID
        switch state {
        case .starting:
            if api { onStatus?(webID, .starting) }
        case .running(let url):
            guard !pair.stopping else { return }
            if api {
                pair.webAlive = true
                pool.start(pair.request)
            } else { onStatus?(webID, .running(url)) }
        case .stopping: break
        case .idle, .failed:
            if api { pair.apiAlive = false } else { pair.webAlive = false }
            if !pair.stopping, case .failed(let reason) = state {
                pair.failure = (api ? "后端" : "网页") + "启动或运行失败。" + reason
            }
            if pair.webAlive || pair.apiAlive { stopPair(pair); return }
            links[webID] = nil
            links[pair.apiID] = nil
            active.remove(webID)
            onStatus?(webID, pair.failure.map(RunStatus.failed) ?? .idle)
        }
    }
}
