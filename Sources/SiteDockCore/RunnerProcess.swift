import Foundation
import Darwin

struct RunnerFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Finder-launched apps see a minimal PATH. Resolve installed toolchains without sourcing
/// a login shell or any scripts in the project. Never inherit the caller's credentials.
enum RunnerEnvironment {
    static func make(directory: String, port: Int) -> [String: String] {
        let fm = FileManager.default
        let user = ProcessInfo.processInfo.environment
        let home = fm.homeDirectoryForCurrentUser.path
        var env = user.filter {
            ["USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "TZ"].contains($0.key)
        }
        env["HOME"] = home
        env["PWD"] = directory
        env["PORT"] = String(port)
        env["SHELL"] = "/bin/zsh"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["TERM"] = "dumb"
        env["NO_COLOR"] = "1"
        env["BROWSER"] = "none"
        env["PYTHONUNBUFFERED"] = "1"
        let nvm = user["NVM_DIR"] ?? home + "/.nvm"
        let versionsRoot = nvm + "/versions/node"
        let versions = ((try? fm.contentsOfDirectory(atPath: versionsRoot)) ?? [])
            .filter { $0.first == "v" && fm.isExecutableFile(atPath: versionsRoot + "/" + $0 + "/bin/node") }
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        let alias = (try? String(contentsOfFile: nvm + "/alias/default", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let prefix = alias.hasPrefix("v") ? alias : "v" + alias
        let selected = versions.first { $0 == prefix || $0.hasPrefix(prefix + ".") } ?? versions.first
        var paths = [user["NVM_BIN"], selected.map { versionsRoot + "/" + $0 + "/bin" }].compactMap { $0 }
        paths += ["/.local/bin", "/.volta/bin", "/.bun/bin", "/Library/pnpm", "/.goenv/shims",
                  "/go/bin", "/.pyenv/shims", "/.cargo/bin"].map { home + $0 }
        paths += ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "/usr/local/go/bin",
                  "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        paths += (user["PATH"] ?? "").split(separator: ":").map(String.init)
        var seen = Set<String>()
        env["PATH"] = paths.filter { $0.first == "/" && seen.insert($0).inserted }.joined(separator: ":")
        return env
    }
}

struct RunnerSocket: Hashable {
    let host: String
    let port: Int
    var isIPv4: Bool { host == "127.0.0.1" }

    func url(path: String, secure: Bool) -> URL? {
        let scheme = secure ? "https" : "http"
        let suffix = path.hasPrefix("/") ? path : "/" + path
        guard let result = URL(string: "\(scheme)://\(host):\(port)\(suffix)"),
              result.host == (isIPv4 ? "127.0.0.1" : "::1") || result.host == host, result.port == port else { return nil }
        return result
    }

    static func available(_ port: Int) -> Bool {
        guard (1...65535).contains(port) else { return false }
        // With SO_REUSEADDR Darwin can bind a specific address beside a wildcard
        // listener. Probe both so an existing all-interfaces server cannot be hidden.
        return canBindLoopback(port) && canBindLoopback(port, wildcard: true)
    }

    private static func canBindLoopback(_ port: Int, wildcard: Bool = false) -> Bool {
        let p = UInt16(port).bigEndian
        var v4 = sockaddr_in()
        v4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        v4.sin_family = sa_family_t(AF_INET)
        v4.sin_addr.s_addr = wildcard ? INADDR_ANY : in_addr_t(INADDR_LOOPBACK).bigEndian
        v4.sin_port = p
        var v6 = sockaddr_in6()
        v6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        v6.sin6_family = sa_family_t(AF_INET6)
        v6.sin6_addr = wildcard ? in6addr_any : in6addr_loopback
        v6.sin6_port = p
        return canBind(AF_INET, address: &v4) && canBind(AF_INET6, address: &v6)
    }

    private static func canBind<T>(_ family: Int32, address: inout T) -> Bool {
        let fd = socket(family, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var value: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &value, socklen_t(MemoryLayout<Int32>.size))
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<T>.size)) == 0
            }
        }
    }

    /// Stable origins preserve localStorage for automatically assigned projects across relaunches.
    static func choosePort(_ request: LaunchRequest, reserved: Set<Int>) throws -> Int {
        if let value = request.port {
            guard (1...65535).contains(value) else { throw RunnerFailure("端口必须在 1 到 65535 之间。") }
            guard !reserved.contains(value) else {
                throw RunnerFailure("端口 \(value) 已由另一个项目预留，请更换端口或先停止该项目。")
            }
            guard available(value) else {
                throw RunnerFailure("端口 \(value) 已被占用或不可用。请更换端口，或在原来的应用中停止服务。")
            }
            return value
        }
        let seed = request.id.uuidString.utf8.reduce(0) { ($0 * 31 + Int($1)) % 16000 }
        for n in 0..<128 {
            let candidate = 30000 + (seed + n) % 16000
            if !reserved.contains(candidate), available(candidate) { return candidate }
        }
        throw RunnerFailure("找不到空闲的本地端口，请手动指定。")
    }

    /// Inspect only file descriptors held by our launch group. A line in stdout, or
    /// another application listening on the requested port, is never proof of ownership.
    static func listeners(of pid: pid_t) -> Set<RunnerSocket> {
        let size = MemoryLayout<proc_fdinfo>.stride
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return [] }
        var descriptors = Array(repeating: proc_fdinfo(), count: min(Int(needed) / size + 16, 65536))
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors, Int32(descriptors.count * size))
        guard bytes > 0 else { return [] }
        var result = Set<RunnerSocket>()
        for fd in descriptors.prefix(Int(bytes) / size) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
            var socket = socket_fdinfo()
            let length = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &socket, length) == length,
                  socket.psi.soi_kind == SOCKINFO_TCP else { continue }
            let tcp = socket.psi.soi_proto.pri_tcp
            guard tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            let port = Int(UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport).bigEndian)
            let local = tcp.tcpsi_ini.insi_laddr
            switch socket.psi.soi_family {
            case AF_INET:
                let address = local.ina_46.i46a_addr4.s_addr
                guard address == 0 || address == in_addr_t(INADDR_LOOPBACK).bigEndian else { continue }
                // A more specific loopback listener would win over our wildcard.
                if address == 0 && !canBindLoopback(port) { continue }
                result.insert(.init(host: "127.0.0.1", port: port))
            case AF_INET6:
                var address = local.ina_6
                let isLocal = withUnsafeBytes(of: &address) {
                    $0.prefix(15).allSatisfy { $0 == 0 } && ($0.last == 0 || $0.last == 1)
                }
                guard isLocal else { continue }
                let wildcard = withUnsafeBytes(of: &address) { $0.allSatisfy { $0 == 0 } }
                if wildcard && !canBindLoopback(port) { continue }
                result.insert(.init(host: "[::1]", port: port))
            default:
                continue
            }
        }
        return result
    }
}

/// Owns one foreground command and its dedicated process group. The leader is left
/// waitable until cleanup is complete, so the group ID cannot be recycled mid-stop.
final class RunnerGroup {
    private(set) var pid: pid_t = 0
    private(set) var output: Int32 = -1

    init(directory: String, command: String, port: Int) throws {
        let environment = RunnerEnvironment.make(directory: directory, port: port)
        var pair = [Int32](repeating: -1, count: 2)
        guard pipe(&pair) == 0 else { throw RunnerFailure("无法打开项目输出管道。") }
        defer { close(pair[1]); if pid == 0 { close(pair[0]) } }
        guard fcntl(pair[0], F_SETFL, O_NONBLOCK) == 0 else { throw RunnerFailure("无法设置日志管道。") }
        for fd in pair { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        func check(_ status: Int32) throws {
            if status != 0 { throw RunnerFailure("启动命令失败：\(String(cString: strerror(status)))") }
        }
        var actions: posix_spawn_file_actions_t?
        var attrs: posix_spawnattr_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawnattr_init(&attrs))
        defer { posix_spawnattr_destroy(&attrs) }
        if #available(macOS 26, *) {
            try check(posix_spawn_file_actions_addchdir(&actions, directory))
        } else {
            try check(posix_spawn_file_actions_addchdir_np(&actions, directory))
        }
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        try check(posix_spawn_file_actions_adddup2(&actions, pair[1], STDOUT_FILENO))
        try check(posix_spawn_file_actions_adddup2(&actions, pair[1], STDERR_FILENO))
        try check(posix_spawnattr_setpgroup(&attrs, 0))
        var mask: sigset_t = 0
        try check(posix_spawnattr_setsigmask(&attrs, &mask))
        for signal in [SIGINT, SIGTERM, SIGHUP, SIGPIPE, SIGCHLD] { sigaddset(&mask, signal) }
        try check(posix_spawnattr_setsigdefault(&attrs, &mask))
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
        try check(posix_spawnattr_setflags(&attrs, Int16(flags)))
        let args = ["/bin/zsh", "-fc", command.replacingOccurrences(of: "{port}", with: String(port))]
        var argv = args.map { strdup($0) } + [nil]
        var envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for p in argv { free(p) }
            for p in envp { free(p) }
        }
        var child: pid_t = 0
        try check(posix_spawn(&child, "/bin/zsh", &actions, &attrs, &argv, &envp))
        pid = child
        output = pair[0]
    }

    /// waitid(WNOWAIT) detects exits including an immediate command failure without
    /// relinquishing ownership before the last signal to this group.
    func exitReason() -> String? {
        guard pid > 1 else { return "进程已结束。" }
        var info = siginfo_t()
        guard waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 else {
            if errno == ECHILD {
                pid = 0
                return "项目进程已退出。"
            }
            return nil
        }
        guard info.si_pid == pid else { return nil }
        if info.si_code != CLD_EXITED { return "项目进程被信号 \(info.si_status) 终止。" }
        switch info.si_status {
        case 0: return "命令已结束。请使用保持前台运行的 Web 服务命令。"
        case 127: return "找不到命令。请检查运行环境和项目依赖。"
        default: return "项目启动命令已退出（状态码 \(info.si_status)），请查看日志。"
        }
    }

    func members() -> [pid_t] {
        guard pid > 1 else { return [] }
        var buffer = [pid_t](repeating: 0, count: 512)
        let count = proc_listpgrppids(pid, &buffer, Int32(buffer.count * MemoryLayout<pid_t>.stride))
        guard count > 0 else { return [] }
        return buffer.prefix(Int(count)).filter { $0 > 1 && getpgid($0) == pid }
    }

    func listeners() -> Set<RunnerSocket> {
        members().reduce(into: Set<RunnerSocket>()) { $0.formUnion(RunnerSocket.listeners(of: $1)) }
    }

    func signal(_ value: Int32) {
        guard pid > 1, pid != getpgrp() else { return }
        kill(-pid, value)
    }

    /// Call after the entire group exits or is forcibly terminated.
    func reap() {
        guard pid > 1 else { return }
        var status: Int32 = 0
        let child = pid
        pid = 0
        var result: pid_t
        repeat { result = waitpid(child, &status, WNOHANG) } while result == -1 && errno == EINTR
        if result == 0 {
            DispatchQueue.global(qos: .utility).async {
                var s: Int32 = 0
                while waitpid(child, &s, 0) == -1 && errno == EINTR {}
            }
        }
    }

    deinit {
        if pid > 1 { signal(SIGKILL); reap() }
        if output >= 0 { close(output) }
    }
}
