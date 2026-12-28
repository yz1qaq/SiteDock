import AppKit

let targets = NSRunningApplication.runningApplications(withBundleIdentifier: "local.sitedock.mac")
if targets.isEmpty {
    print("SiteDock 未运行。")
} else {
    for app in targets { app.terminate() }
    let deadline = Date().addingTimeInterval(12)
    while targets.contains(where: { !$0.isTerminated }) && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    }
    guard targets.allSatisfy({ $0.isTerminated }) else {
        fputs("应用尚未退出，请检查 SiteDock 窗口。未强制结束任何进程。\n", stderr)
        exit(1)
    }
    print("SiteDock 已退出。")
}
