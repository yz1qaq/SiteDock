import Darwin
import Foundation
import SiteDockCore

private struct CheckError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@MainActor
private final class Checks {
    let runner = ProjectRunner()
    let fm = FileManager.default
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SiteDock 站点 ' & \(UUID())", isDirectory: true)
    let http = URLSession(configuration: .ephemeral)
    var statuses = [UUID: [RunStatus]]()
    var logs = [UUID: String]()
    var passed = 0

    init() {
        runner.onStatus = { [weak self] id, status in
            self?.statuses[id, default: []].append(status)
        }
        runner.onLog = { [weak self] id, text in self?.logs[id, default: ""] += text }
    }

    func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw CheckError(message) }
        passed += 1
    }

    func wait(_ id: UUID, for predicate: (RunStatus) -> Bool, timeout: TimeInterval = 10) async throws -> RunStatus {
        let limit = Date().addingTimeInterval(timeout)
        while Date() < limit {
            if let state = statuses[id]?.last {
                if predicate(state) { return state }
                if case .failed = state { break }
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        throw CheckError("Unexpected lifecycle \(statuses[id] ?? [])\n\(logs[id] ?? "")")
    }

    func start(_ request: LaunchRequest) async throws -> URL {
        runner.start(request)
        let state = try await wait(request.id, for: { if case .running = $0 { return true }; return false })
        guard case .running(let url) = state else { throw CheckError("Missing URL") }
        return url
    }

    func expectFailure(_ request: LaunchRequest) async throws -> String {
        runner.start(request)
        let state = try await wait(request.id, for: { if case .failed = $0 { return true }; return false })
        guard case .failed(let reason) = state else { throw CheckError("Missing failure") }
        return reason
    }

    func stop(_ id: UUID) async throws {
        runner.stop(id)
        _ = try await wait(id, for: { $0 == .idle })
    }

    func stopAll() async {
        await withCheckedContinuation { continuation in runner.stopAll { continuation.resume() } }
    }

    func get(_ url: URL, status: Int = 200, method: String = "GET", range: String? = nil) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2)
        request.httpMethod = method
        request.setValue(range, forHTTPHeaderField: "Range")
        let (data, response) = try await http.data(for: request)
        let actual = (response as? HTTPURLResponse)?.statusCode
        try check(actual == status, "\(method) \(url) yielded \(String(describing: actual)), expected \(status)")
        return data
    }

    func unreachable(_ url: URL) async -> Bool {
        do {
            _ = try await http.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 1))
            return false
        } catch { return true }
    }

    func write(_ file: String, _ string: String) throws {
        try string.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
    }

    func read(_ file: String) throws -> String {
        try String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Mirrors the app's Restart action: dispatch the next launch from the idle
    /// callback itself. A polling delay here would hide asynchronous listener cleanup.
    func immediateRestarts(port: Int?) async throws {
        let rapid = ProjectRunner()
        let request = LaunchRequest(id: UUID(), path: dir.path, command: "", port: port, isStatic: true)
        var completed = 0
        var error: String?
        rapid.onStatus = { [weak rapid] id, state in
            switch state {
            case .running: rapid?.stop(id)
            case .idle:
                completed += 1
                if completed < 40 { rapid?.start(request) }
            case .failed(let message): error = message
            default: break
            }
        }
        rapid.start(request)
        for _ in 0..<200 {
            if completed == 40 || error != nil { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        rapid.onStatus = nil
        await withCheckedContinuation { continuation in rapid.stopAll { continuation.resume() } }
        try check(completed == 40, "synchronous restart failed at \(completed): \(error ?? "timeout")")
    }

    func run() async throws {
        try fm.createDirectory(at: dir.appendingPathComponent("子目录"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("empty"), withIntermediateDirectories: true)
        try write("index.html", "hello 本地网页")
        try write("子目录/index.html", "second page")
        try write("package.json", "private")
        try write(".hidden.txt", "private")
        try write("app.js", String(repeating: "0123456789", count: 31000))
        try fm.createSymbolicLink(atPath: dir.appendingPathComponent("link.txt").path,
                                  withDestinationPath: dir.appendingPathComponent(".hidden.txt").path)
        try fm.createSymbolicLink(atPath: dir.appendingPathComponent("linked").path,
                                  withDestinationPath: dir.appendingPathComponent("子目录").path)
        let staticSite = LaunchRequest(id: UUID(), path: dir.path, command: "exit 1", isStatic: true)
        let home = try await start(staticSite)
        try check(home.host == "127.0.0.1", "static server binds the wrong host")
        try check(try await get(home) == Data("hello 本地网页".utf8), "wrong static bytes")
        let nested = home.appendingPathComponent("子目录", isDirectory: true)
        try check(try await get(nested) == Data("second page".utf8), "unicode path was lost")
        for path in [".hidden.txt", "package.json", "link.txt", "linked/index.html", "empty/", "missing.txt"] {
            _ = try await get(home.appendingPathComponent(path), status: 404)
        }
        _ = try await get(URL(string: home.absoluteString + "%2e%2e%2findex.html")!, status: 404)
        _ = try await get(home, status: 405, method: "POST")
        let asset = home.appendingPathComponent("app.js")
        try check(try await get(asset).count == 310000, "partial chunked transfer")
        try check(try await get(asset, status: 206, range: "bytes=32-35") == Data("2345".utf8), "wrong byte range")
        _ = try await get(asset, status: 416, range: "bytes=500000-")
        try await stop(staticSite.id)
        try check(await unreachable(home), "static server still listening")
        let restoredHome = try await start(staticSite)
        try check(restoredHome == home, "automatic static port changed on restart")
        let secondStatic = LaunchRequest(id: UUID(), path: dir.path, command: "", isStatic: true)
        let firstAddress = try await start(secondStatic)
        try await stop(secondStatic.id)
        try await immediateRestarts(port: firstAddress.port)
        runner.start(secondStatic)
        try await stop(secondStatic.id)
        try check(statuses[secondStatic.id]?.last == .idle, "static early stop never completed")
        let waiting = LaunchRequest(id: UUID(), path: dir.path, command: "echo preparing > reserved; sleep 20", port: firstAddress.port)
        runner.start(waiting)
        for _ in 0..<80 {
            if (try? read("reserved")) != nil { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        let concurrent = LaunchRequest(id: UUID(), path: dir.path, command: "touch should-not-launch; exit 6", port: firstAddress.port)
        try check(try await expectFailure(concurrent).contains("端口"), "a second job raced a pending launch on the same port")
        try check(!fm.fileExists(atPath: dir.appendingPathComponent("should-not-launch").path), "ran duplicate port command")
        try await stop(waiting.id)

        // Simulate a completely independent server. Explicit conflicts must fail
        // before running any user command. Misleading output must not become a preview.
        let foreign = Process()
        foreign.currentDirectoryURL = dir
        foreign.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        foreign.arguments = ["-I", "-u", "-c", """
        from http.server import ThreadingHTTPServer, SimpleHTTPRequestHandler
        server = ThreadingHTTPServer(("127.0.0.1",0), SimpleHTTPRequestHandler)
        with open("external-port","w") as f: f.write(str(server.server_port))
        server.serve_forever()
        """]
        foreign.standardOutput = FileHandle.nullDevice
        foreign.standardError = FileHandle.nullDevice
        try foreign.run()
        defer { if foreign.isRunning { foreign.terminate(); foreign.waitUntilExit() } }
        for _ in 0..<120 {
            if let value = try? read("external-port"), !value.isEmpty { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        let occupied = try read("external-port")
        guard let busy = Int(occupied), let foreignURL = URL(string: "http://127.0.0.1:\(busy)/") else {
            throw CheckError("couldn't start isolated external server")
        }
        let collision = LaunchRequest(id: UUID(), path: dir.path, command: "touch should-not-exist", port: busy)
        try check(try await expectFailure(collision).contains(String(busy)), "missing port conflict detail")
        try check(!fm.fileExists(atPath: dir.appendingPathComponent("should-not-exist").path), "ran before preflight")
        let misleading = LaunchRequest(id: UUID(), path: dir.path, command: "echo '\(foreignURL)'; sleep 0.6; exit 9")
        try check(try await expectFailure(misleading).contains("9"), "lost exit status")
        try check(statuses[misleading.id]?.count == 2, "accepted the wrong server")
        _ = try await get(foreignURL)

        // Darwin allows a 127.0.0.1 bind beside 0.0.0.0 when SO_REUSEADDR is
        // enabled. A reserved wildcard port must still fail the launch preflight.
        let wildcard = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        var length = socklen_t(address.sin_len)
        let result = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(wildcard, $0, length) == 0 && getsockname(wildcard, $0, &length) == 0
            }
        }
        try check(result, "could not reserve a test port")
        let reserved = Int(address.sin_port.bigEndian)
        let reservedJob = LaunchRequest(id: UUID(), path: dir.path, command: "exit 2", port: reserved)
        try check(try await expectFailure(reservedJob).contains("占用"), "missed an occupied wildcard port")
        close(wildcard)

        let bad = LaunchRequest(id: UUID(), path: dir.path, command: """
        printf '\\033]0;redact_me\\a'
        echo 'API_KEY=redact_me'
        echo 'Authorization: Bearer redact_me' >&2
        echo 'postgresql://tester:redact_me@localhost/test'
        echo '实际错误' >&2
        exit 7
        """)
        try check(try await expectFailure(bad).contains("7"), "lost a short-lived exit")
        let output = logs[bad.id] ?? ""
        try check(output.contains("实际错误") && !output.contains("redact_me"), "lost stderr or leaked credential")
        let nonexistent = LaunchRequest(id: UUID(), path: dir.path + "/gone", command: "exit 1")
        _ = try await expectFailure(nonexistent)
        _ = try await expectFailure(.init(id: UUID(), path: dir.path, command: "   "))
        _ = try await expectFailure(.init(id: UUID(), path: dir.path, command: "true", port: 65536))
        _ = try await expectFailure(.init(id: UUID(), path: dir.path, command: "true", stopCommand: "touch bad-stop"))
        _ = try await expectFailure(.init(id: UUID(), path: dir.path, command: "", isStatic: true, entryPath: "/gone"))
        try check(!fm.fileExists(atPath: dir.appendingPathComponent("bad-stop").path), "untrusted stop command executed")

        // This fixture uses an adjacent data directory and a parent path that
        // contains spaces, quotes and an ampersand. No metadata or code is read
        // from a real user's repository.
        let review = dir.appendingPathComponent("nested/review")
        try fm.createDirectory(at: review, withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("nested/DATA"), withIntermediateDirectories: true)
        try write("nested/DATA/index.html", "separate data")
        try write("nested/review/server.py", """
        import argparse
        from pathlib import Path
        from http.server import ThreadingHTTPServer, SimpleHTTPRequestHandler
        from functools import partial
        parser = argparse.ArgumentParser()
        parser.add_argument("--port", type=int, default=8765)
        parser.add_argument("--source", default=Path("DATA/index.html"))
        args = parser.parse_args()
        if not args.source.exists(): raise FileNotFoundError()
        ThreadingHTTPServer(("127.0.0.1", args.port), partial(SimpleHTTPRequestHandler, directory="DATA")).serve_forever()
        """)
        let found = ProjectScanner().scan(roots: [dir.appendingPathComponent("nested").path])
        guard var site = found.projects.first(where: { $0.path.hasSuffix("/review") }) else {
            throw CheckError("did not discover parent-root application")
        }
        site.port = nil
        let nestedRequest = Site(site).request
        let dataURL = try await start(nestedRequest)
        try check(try await get(dataURL) == Data("separate data".utf8), "inferred Python working directory was incorrect")
        try await stop(nestedRequest.id)
        try check(await unreachable(dataURL), "nested Python service continued after stop")

        try write("Makefile", """
        run:
        \t@echo "port=$(PORT)"
        \t@/bin/sh -c 'echo $$$$ > child; exec /usr/bin/python3 -I -u -m http.server $(PORT) --bind 127.0.0.1'
        """)
        let make = LaunchRequest(id: UUID(), path: dir.path, command: "make run PORT={port}", entryPath: "/index.html?demo=1")
        let madeURL = try await start(make)
        try check(madeURL.path == "/index.html" && madeURL.query == "demo=1", "entry path lost")
        try check(try await get(madeURL) == Data("hello 本地网页".utf8), "make didn't run in the project folder")
        try check(logs[make.id]?.contains("port=\(madeURL.port!)") == true, "missing or incorrect substituted port")
        runner.start(make)
        try check(statuses[make.id]?.count == 2, "started a second copy")
        let child = try read("child")
        try await stop(make.id)
        try check(await unreachable(madeURL), "make left the child service listening")
        if let pid = Int32(child) { try check(kill(pid, 0) == -1, "make child survived") }
        let pinned = LaunchRequest(id: UUID(), path: dir.path,
            command: "/usr/bin/python3 -I -u -m http.server $PORT --bind 127.0.0.1", port: madeURL.port)
        let pinnedURL = try await start(pinned)
        try check(pinnedURL.port == madeURL.port, "could not immediately reuse the requested port")

        let automatic = LaunchRequest(id: UUID(), path: dir.path,
            command: "echo '\(foreignURL)'; /usr/bin/python3 -I -u -m http.server 0 --bind 127.0.0.1")
        let dynamic = try await start(automatic)
        try check(dynamic.port != busy, "preview followed a foreign log URL")
        _ = try await get(dynamic)

        // A stale fixed-port recipe must neither silently select another listener nor
        // stop a different app. Keep the command alive until the user requests a stop.
        let unused = try await start(secondStatic)
        try await stop(secondStatic.id)
        let stale = LaunchRequest(id: UUID(), path: dir.path,
            command: "/usr/bin/python3 -I -u -m http.server 0 --bind 127.0.0.1", port: unused.port)
        runner.start(stale)
        for _ in 0..<80 {
            if logs[stale.id]?.contains("尚未监听指定端口") == true { break }
            try await Task.sleep(nanoseconds: 60_000_000)
        }
        try check(statuses[stale.id] == [.starting] && logs[stale.id]?.contains("尚未监听指定端口") == true, "wrong port silently accepted")
        try await stop(stale.id)

        // A command wrapper may outlive its failed Web child. The runner should notice
        // socket loss, clean up the group and publish the failure without user input.
        try write("drops.py", """
        from http.server import HTTPServer, SimpleHTTPRequestHandler
        import time
        s = HTTPServer(("127.0.0.1", 0), SimpleHTTPRequestHandler)
        s.handle_request()
        time.sleep(0.4)
        s.server_close()
        time.sleep(20)
        """)
        let drops = LaunchRequest(id: UUID(), path: dir.path, command: "python3 -I drops.py")
        let lost = try await start(drops)
        _ = try await wait(drops.id, for: { if case .failed = $0 { return true }; return false })
        try check(await unreachable(lost), "reported failure before cleaning up a lost listener")
        try check(logs[drops.id]?.contains("已停止监听") == true, "lost listener didn't trigger a diagnosis")

        // An exited group leader must never orphan its background child.
        let wrapper = LaunchRequest(id: UUID(), path: dir.path,
            command: "sleep 20 & echo $! > stray-child; sleep 0.3; exit 11")
        try check(try await expectFailure(wrapper).contains("11"), "lost the command wrapper exit status")
        let orphan = try read("stray-child")
        if let pid = Int32(orphan) { try check(kill(pid, 0) == -1, "exited wrapper left a child") }
        try write("listen.cjs", """
        const http = require('node:http');
        const server = http.createServer((req,res)=>res.end('node loopback'));
        server.listen(0, '::1', () => console.log('http://[::1]:' + server.address().port));
        """)
        try write("package.json", #"{"name":"test-site","private":true,"scripts":{"dev":"node listen.cjs"}}"#)
        let node = LaunchRequest(id: UUID(), path: dir.path, command: "npm run dev")
        let nodeURL = try await start(node)
        try check(["::1", "[::1]"].contains(nodeURL.host ?? ""), "ignored IPv6 loopback")
        try check(try await get(nodeURL) == Data("node loopback".utf8), "didn't load Node site")
        // Two foreground HTTP services, with launch order and cleanup on either failure.
        let freeSlot = try await start(secondStatic)
        try await stop(secondStatic.id)
        let apiPort = freeSlot.port!
        let api = Backend(command: "/usr/bin/python3 -I -u -m http.server {port} --bind 127.0.0.1", port: apiPort)
        let pair = LaunchRequest(id: UUID(), path: dir.path, command: "", isStatic: true, backend: api)
        let webAddress = try await start(pair)
        try check(webAddress.port != apiPort, "web preview points at backend")
        try check(try await get(freeSlot) == Data("hello 本地网页".utf8), "backend inaccessible")
        try check(try await get(webAddress) == Data("hello 本地网页".utf8), "webpage inaccessible")
        try check(logs[pair.id]?.contains("[后端]") == true && logs[pair.id]?.contains("[网页]") == true, "combined logs lost service names")
        try await stop(pair.id)
        try check(await unreachable(freeSlot), "group stop left API alive")
        try check(await unreachable(webAddress), "group stop left website alive")
        try check(statuses[pair.id] == [.starting, .running(webAddress), .stopping, .idle], "inconsistent pair state")
        let brokenFront = LaunchRequest(id: UUID(), path: dir.path, command: "exit 12", backend: api)
        try check(try await expectFailure(brokenFront).contains("12"), "lost failed frontend code")
        try check(await unreachable(freeSlot), "failed frontend left backend alive")
        let collisionPair = LaunchRequest(id: UUID(), path: dir.path, command: "touch forbidden-web",
                                          backend: Backend(command: "touch forbidden-api", port: busy))
        try check(try await expectFailure(collisionPair).contains("后端"), "failed backend didn't stop web startup")
        try check(!fm.fileExists(atPath: dir.appendingPathComponent("forbidden-web").path), "started web before API")
        try check(!fm.fileExists(atPath: dir.appendingPathComponent("forbidden-api").path), "ignored busy backend port")
        let slowPair = LaunchRequest(id: UUID(), path: dir.path, command: "touch forbidden-web",
                                     backend: Backend(command: "sleep 30", port: apiPort))
        runner.start(slowPair)
        try await stop(slowPair.id)
        try check(statuses[slowPair.id] == [.starting, .stopping, .idle], "early paired cancellation race")
        let pairedActive = LaunchRequest(id: UUID(), path: dir.path, command: "", isStatic: true, backend: api)
        let activeWeb = try await start(pairedActive)
        let impatient = LaunchRequest(id: UUID(), path: dir.path, command: "sleep 20")
        runner.start(impatient)
        runner.stop(impatient.id)
        runner.stop(impatient.id)
        _ = try await wait(impatient.id, for: { $0 == .idle })
        try check(statuses[impatient.id] == [.starting, .stopping, .idle], "race on early stop")
        let stubborn = LaunchRequest(id: UUID(), path: dir.path, command: "trap '' TERM; echo $$ > stubborn; sleep 60")
        runner.start(stubborn)
        for _ in 0..<100 {
            if (try? read("stubborn")) != nil { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        let stubbornPID = try read("stubborn")
        await stopAll()
        for url in [home, nodeURL, dynamic, pinnedURL, activeWeb, freeSlot] { try check(await unreachable(url), "still listening at \(url)") }
        for id in [staticSite.id, node.id, automatic.id, pinned.id, stubborn.id, pairedActive.id] {
            try check(statuses[id]?.last == .idle, "stopAll returned before status for \(id)")
        }
        try check(logs[stubborn.id]?.contains("等待时间") == true, "did not exercise forced termination")
        if let pid = Int32(stubbornPID) { try check(kill(pid, 0) == -1, "stubborn child remains") }
        try check(foreign.isRunning, "stopped an unrelated process")
        _ = try await get(foreignURL)
        await stopAll()
        print("RunnerChecks: \(passed) assertions passed")
    }
}

Task { @MainActor in
    let checks = Checks()
    var result: Int32 = 0
    do { try await checks.run() }
    catch { FileHandle.standardError.write(Data("RunnerChecks failed: \(error)\n".utf8)); result = 1 }
    await checks.stopAll()
    try? FileManager.default.removeItem(at: checks.dir)
    exit(result)
}
dispatchMain()
