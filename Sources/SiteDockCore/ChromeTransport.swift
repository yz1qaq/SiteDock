import Foundation
import Darwin
import ChromePipe

public enum ChromeFailure: LocalizedError {
    case unavailable
    case launch(String)
    case protocolError(String)
    public var errorDescription: String? {
        switch self {
        case .unavailable: return "没有找到 Google Chrome。请在扫描与设置中指定 Google Chrome.app。"
        case .launch(let reason): return "Chrome 没能打开。\(reason)"
        case .protocolError(let reason): return "Chrome 预览连接失败。\(reason)"
        }
    }
}

public enum ChromeLocation {
    public static func executable(_ preferredPath: String = "") -> String? {
        let home = NSHomeDirectory()
        let candidates = preferredPath.isEmpty
            ? ["/Applications/Google Chrome.app", "\(home)/Applications/Google Chrome.app",
               "/Applications/Google Chrome Beta.app", "/Applications/Google Chrome Canary.app"]
            : [preferredPath]
        for bundle in candidates {
            let url = URL(fileURLWithPath: bundle)
            guard url.pathExtension == "app", let app = Bundle(url: url),
                  let bundleID = app.bundleIdentifier,
                  ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
                   "com.google.Chrome.dev"].contains(bundleID), let path = app.executableURL?.path,
                  FileManager.default.isExecutableFile(atPath: path) else { continue }
            return path
        }
        return nil
    }
}

typealias Message = [String: Any]

/// There are no sockets to discover or attach to. Each instance owns two inherited,
/// unidirectional pipes and exactly one child, separate from the user's Chrome windows.
final class ChromeTransport {
    private let process: SDChromeProcess
    private let sendQueue = DispatchQueue(label: "SiteDock.chrome.commands", qos: .userInteractive)
    private let readQueue = DispatchQueue(label: "SiteDock.chrome.events", qos: .userInitiated)
    private let stateQueue = DispatchQueue(label: "SiteDock.chrome.lifecycle")
    private var writerOpen = true   // sendQueue only
    private var reaped = false      // stateQueue only
    private let onMessage: (Message) -> Void
    private let onExit: (Int32) -> Void

    init(executable: String, profile: URL, onMessage: @escaping (Message) -> Void, onExit: @escaping (Int32) -> Void) throws {
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var child = SDChromeProcess()
        let error = sd_chrome_open(executable, profile.path, "zh-CN", &child)
        guard error == 0 else { throw ChromeFailure.launch(String(cString: strerror(error))) }
        self.process = child
        self.onMessage = onMessage
        self.onExit = onExit
        readQueue.async { [self] in receive() }
        stateQueue.async { [self] in poll() }
    }

    func send(_ message: Message) {
        sendQueue.async { [self] in
            guard writerOpen, var bytes = try? JSONSerialization.data(withJSONObject: message) else { return }
            bytes.append(0)
            let code = bytes.withUnsafeBytes { sd_chrome_write(process.writer, $0.baseAddress, $0.count) }
            if code != 0 { closeWriter() }
        }
    }

    private func closeWriter() {
        if writerOpen {
            writerOpen = false
            Darwin.close(process.writer)
        }
    }

    func terminate() {
        sendQueue.async { [self] in closeWriter() }
        stateQueue.asyncAfter(deadline: .now() + 2.0) { [self] in
            guard !reaped else { return }
            kill(process.pid, SIGTERM)
            stateQueue.asyncAfter(deadline: .now() + 2.5) { [self] in
                if !reaped { kill(process.pid, SIGKILL) }
            }
        }
    }

    private func poll() {
        var status: Int32 = 0
        let result = waitpid(process.pid, &status, WNOHANG)
        if result == 0 || (result == -1 && errno == EINTR) {
            stateQueue.asyncAfter(deadline: .now() + 0.18) { [self] in poll() }
        } else {
            reaped = true
            sendQueue.async { [self] in closeWriter() }
            onExit(status)
        }
    }

    private func receive() {
        defer { Darwin.close(process.reader) }
        var bytes = [UInt8](repeating: 0, count: 128 * 1024)
        var message = Data()
        while true {
            let n = Darwin.read(process.reader, &bytes, bytes.count)
            if n == -1 && errno == EINTR { continue }
            if n <= 0 { break }
            var from = 0
            while from < n {
                let delimiter = bytes[from..<n].firstIndex(of: 0) ?? n
                message.append(contentsOf: bytes[from..<delimiter])
                if message.count > 48 * 1024 * 1024 {
                    terminate()
                    return
                }
                if delimiter < n {
                    autoreleasepool {
                        if let result = try? JSONSerialization.jsonObject(with: message) as? Message {
                            onMessage(result)
                        }
                    }
                    message.removeAll(keepingCapacity: true)
                }
                from = delimiter + 1
            }
        }
    }
}
