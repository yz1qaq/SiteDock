import Foundation
import Darwin
import Network

/// Static previews require neither Python nor a package install. No command or project
/// script is executed on the host. Requests and callbacks live on the session queue.
final class RunnerStatic: @unchecked Sendable {
    private let queue: DispatchQueue
    private let root: Int32
    private let listener: NWListener
    private let port: Int
    private var requests = [UUID: StaticRequest]()
    private var isClosed = false
    private var onClosed: (@Sendable () -> Void)?

    init(directory: String, port: Int, queue: DispatchQueue) throws {
        self.queue = queue
        self.port = port
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port))!)
        listener = try NWListener(using: parameters)
        root = open(directory, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard root >= 0 else { throw RunnerFailure("无法打开静态网站目录，请检查路径和访问权限。") }
    }

    func start(ready: @escaping @Sendable () -> Void, failed: @escaping @Sendable (String) -> Void) {
        dispatchPrecondition(condition: .onQueue(queue))
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if self.isClosed {
                if case .cancelled = state { self.finishClose() }
                return
            }
            switch state {
            case .ready: ready()
            case .failed(let err): failed("静态网站监听失败：\(err.localizedDescription)")
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, !self.isClosed, self.requests.count < 48 else { connection.cancel(); return }
            let id = UUID()
            let request = StaticRequest(connection, root: self.root, port: self.port) { [weak self] in
                self?.requests[id] = nil
            }
            self.requests[id] = request
            request.start(on: self.queue)
        }
        listener.start(queue: queue)
    }

    /// NWListener.cancel() only requests shutdown. Sending .idle immediately permits
    /// a synchronous restart to race the old listener on its own fixed port.
    func stop(completion: @escaping @Sendable () -> Void) {
        dispatchPrecondition(condition: .onQueue(queue))
        onClosed = completion
        let previous = listener.state
        closeListener()
        switch previous {
        case .failed, .cancelled: finishClose()
        default: break
        }
    }

    private func finishClose() {
        let callback = onClosed
        onClosed = nil
        callback?()
    }

    private func closeListener() {
        guard !isClosed else { return }
        isClosed = true
        listener.cancel()
        let active = Array(requests.values)
        requests.removeAll()
        for request in active { request.closeConnection() }
        close(root)
    }

    deinit { closeListener() }
}

/// Each connection is created, read, streamed and closed on the listener's serial queue.
private final class StaticRequest: @unchecked Sendable {
    private let connection: NWConnection
    private let root: Int32
    private let port: Int
    private let onClose: () -> Void
    private var buffer = Data()
    private var file: Int32 = -1
    private var remaining: Int64 = 0
    private var closed = false

    init(_ connection: NWConnection, root: Int32, port: Int, onClose: @escaping () -> Void) {
        self.connection = connection
        self.root = root
        self.port = port
        self.onClose = onClose
    }

    func start(on queue: DispatchQueue) {
        connection.start(queue: queue)
        receive()
        queue.asyncAfter(deadline: .now() + 10) { [weak self] in
            if let self, self.file == -1 { self.closeConnection() }
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, complete, error in
            guard let self, !self.closed else { return }
            guard error == nil, let data else { self.closeConnection(); return }
            self.buffer.append(data)
            guard self.buffer.count <= 32768 else { self.reject("431 Request Header Fields Too Large"); return }
            if let end = self.buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.respond(to: String(decoding: self.buffer[..<end.lowerBound], as: UTF8.self))
            } else if complete {
                self.closeConnection()
            } else {
                self.receive()
            }
        }
    }

    private func respond(to request: String) {
        let lines = request.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count == 3, first[0] == "HEAD" || first[0] == "GET" else {
            reject("405 Method Not Allowed"); return
        }
        var headers = [String: String]()
        for line in lines.dropFirst() {
            guard let separator = line.firstIndex(of: ":") else { continue }
            let name = line[..<separator].lowercased()
            headers[name] = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
        }
        guard let host = headers["host"]?.lowercased(),
              host == "127.0.0.1:\(port)" || host == "localhost:\(port)" else {
            reject("403 Forbidden"); return
        }
        let raw = String(first[1].prefix { $0 != "?" })
        guard let path = raw.removingPercentEncoding, let (mime, size) = openAsset(path) else {
            reject("404 Not Found"); return
        }

        var status = "200 OK", extra = ""
        remaining = size
        if let requested = headers["range"], requested.hasPrefix("bytes=") {
            let pair = requested.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            guard pair.count == 2, size > 0 else { reject("416 Range Not Satisfiable"); return }
            let start: Int64, end: Int64
            if pair[0].isEmpty, let suffix = Int64(pair[1]), suffix > 0 {
                start = size - min(size, suffix)
                end = size - 1
            } else {
                start = Int64(pair[0]) ?? -1
                end = pair[1].isEmpty ? size - 1 : min(Int64(pair[1]) ?? -1, size - 1)
            }
            guard start >= 0, end >= start, lseek(file, start, SEEK_SET) == start else {
                reject("416 Range Not Satisfiable"); return
            }
            status = "206 Partial Content"
            remaining = end - start + 1
            extra = "Content-Range: bytes \(start)-\(end)/\(size)\r\n"
        }
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(mime)\r\nContent-Length: \(remaining)\r\n" +
            extra + "Accept-Ranges: bytes\r\nX-Content-Type-Options: nosniff\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        let headOnly = first[0] == "HEAD"
        connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] error in
            guard let self, !self.closed else { return }
            if headOnly || error != nil { self.closeConnection() } else { self.sendChunk() }
        })
    }

    /// Resolve one component at a time relative to open directory descriptors. Even
    /// replacing a component with a symlink between requests cannot escape this root.
    private func openAsset(_ path: String) -> (String, Int64)? {
        guard path.first == "/", !path.contains("\\"), !path.contains("\0") else { return nil }
        var parts = path.split(separator: "/").map(String.init)
        if path.hasSuffix("/") { parts.append("index.html") }
        guard !parts.isEmpty, parts.count <= 64, !parts.contains(where: { $0.hasPrefix(".") }),
              let last = parts.last?.lowercased(), let ext = last.split(separator: ".").last,
              let mime = Self.mime[String(ext)],
              !["package.json","package-lock.json","tsconfig.json","composer.json","credentials.json",
                "secrets.json","auth.json","config.local.json"].contains(last) else { return nil }
        var dir = root
        defer { if dir != root { close(dir) } }
        for part in parts.dropLast() {
            let next = openat(dir, part, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
            guard next >= 0 else { return nil }
            if dir != root { close(dir) }
            dir = next
        }
        file = openat(dir, parts[parts.count - 1], O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        var info = stat()
        guard file >= 0, fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1 else { return nil }
        return (mime, info.st_size)
    }

    private func sendChunk() {
        guard remaining > 0 else { closeConnection(); return }
        var bytes = Data(count: Int(min(65536, remaining)))
        let count = bytes.withUnsafeMutableBytes { read(file, $0.baseAddress, $0.count) }
        guard count > 0 else { closeConnection(); return }
        bytes.count = count
        remaining -= Int64(count)
        connection.send(content: bytes, completion: .contentProcessed { [weak self] error in
            guard let self, !self.closed else { return }
            if error != nil { self.closeConnection() } else { self.sendChunk() }
        })
    }

    private func reject(_ status: String) {
        let header = "HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] _ in self?.closeConnection() })
    }

    func closeConnection() {
        guard !closed else { return }
        closed = true
        if file >= 0 { close(file); file = -1 }
        connection.cancel()
        onClose()
    }

    private static let mime = [
        "html":"text/html; charset=utf-8", "htm":"text/html; charset=utf-8", "css":"text/css; charset=utf-8",
        "js":"text/javascript; charset=utf-8", "mjs":"text/javascript; charset=utf-8", "json":"application/json",
        "wasm":"application/wasm", "webmanifest":"application/manifest+json", "xml":"application/xml",
        "txt":"text/plain; charset=utf-8", "md":"text/markdown; charset=utf-8", "csv":"text/csv",
        "svg":"image/svg+xml", "ico":"image/x-icon", "png":"image/png", "jpg":"image/jpeg", "jpeg":"image/jpeg",
        "gif":"image/gif", "webp":"image/webp", "avif":"image/avif", "bmp":"image/bmp", "pdf":"application/pdf",
        "woff":"font/woff", "woff2":"font/woff2", "ttf":"font/ttf", "otf":"font/otf", "mp3":"audio/mpeg",
        "wav":"audio/wav", "ogg":"audio/ogg", "m4a":"audio/mp4", "mp4":"video/mp4", "webm":"video/webm",
        "mov":"video/quicktime", "vtt":"text/vtt", "glb":"model/gltf-binary", "gltf":"model/gltf+json", "bin":"application/octet-stream"
    ]
}
