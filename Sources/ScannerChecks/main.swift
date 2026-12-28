import Foundation
import SiteDockCore

private enum CheckError: Error {
    case mismatch(String)
}
private let fs = FileManager.default
private let scanner = ProjectScanner()
private var checks = 0
private func expect(_ condition: @autoclosure () -> Bool, _ description: String) throws {
    guard condition() else { throw CheckError.mismatch(description) }
    checks += 1
}

private func verify() throws {
    let root = fs.temporaryDirectory.appendingPathComponent("SiteDock Scanner \(UUID().uuidString)", isDirectory: true)
    try fs.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fs.removeItem(at: root) }

    func url(_ relative: String) -> URL { root.appendingPathComponent(relative, isDirectory: false) }
    func add(_ file: String, _ data: String) throws {
        let path = url(file)
        try fs.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(data.utf8).write(to: path)
    }
    func site(_ folder: String, _ title: String = "我的网站") throws {
        try add("\(folder)/index.html", "<!doctype html><head><title>\(title)</title></head><body>Ready</body>")
    }
    func detect(_ dir: String) throws -> Detection {
        guard let project = scanner.detect(at: url(dir).path) else {
            throw CheckError.mismatch("Expected project at \(dir)")
        }
        return project
    }
    let vite = #"{"name":"web","scripts":{"dev":"vite","build":"vite build"},"devDependencies":{"vite":"^7"}}"#
    try site("题册 项目", "题册 · 问题 &amp; 答案")
    try add("题册 项目/Makefile", "PORT ?= 8765\nrun start ai dev: check-python\n\t@python3 -u server.py --port $(PORT)\n")
    try add("题册 项目/server.py", "from http.server import HTTPServer\nserver.serve_forever()")
    let python = try detect("题册 项目")
    try expect(python.title == "题册 · 问题 & 答案", "Chinese titles and HTML entities")
    try expect(python.command.hasPrefix("make run") && python.port == 8765 && !python.isStatic, "Make before bare HTML")
    try expect(python.stopCommand.isEmpty, "do not infer arbitrary stop commands")

    try add("学习工具/package.json", #"{"scripts":{"dev":"node scripts/manage.mjs run"},"devDependencies":{"vite":"7"}}"#)
    try add("学习工具/Makefile", ".PHONY: run stop restart\nrun:\n\tnode scripts/manage.mjs run\nstop:\n\tnode scripts/manage.mjs stop")
    try site("学习工具", "词汇 · 练习")
    let languageApp = try detect("学习工具")
    try expect(languageApp.command.hasPrefix("make run") && languageApp.port == 5173 && languageApp.framework == "Vite", "Make Vite manager")
    try site("漫游/web", "漫游")
    try add("漫游/package.json", vite)
    try add("漫游/Makefile", "PORT ?= 5173\nrun: dist/index.html\n\tPORT=$(PORT) node server/start.js\n")
    let nestedWeb = try detect("漫游")
    try expect(nestedWeb.title == "漫游" && nestedWeb.command.hasPrefix("make run") && nestedWeb.port == 5173, "nested web index")
    try add("仓库/web/admin/package.json", vite)
    try add("仓库/web/admin/pnpm-lock.yaml", "")
    try add("仓库/web/admin/vite.config.ts", "export default {server:{host:'localhost',port:15174,proxy:{'/api':'http://localhost:8000'}}, preview:{port:4000}}")
    try site("仓库/web/admin", "Example Dashboard")
    try add("仓库/Makefile", "run:\n\tgo run ./cmd/server\nup:\n\tdocker compose up -d\n")
    try add("仓库/go.mod", "module example.org/example")
    try add("仓库/cmd/server/main.go", #"package main; import "net/http"; func main(){ http.ListenAndServe(":8000", nil) }"#)
    let viteSite = try detect("仓库/web/admin")
    try expect(viteSite.port == 15174 && viteSite.command.hasPrefix("pnpm run dev") && viteSite.command.contains("{port}"), "Vite port and package manager")
    try expect(viteSite.reason.contains("后端"), "proxy advisory")
    try add("站点集/apps/网站一/package.json", #"{"name":"website","scripts":{"dev":"next dev -p 4012"},"dependencies":{"next":"15"},"packageManager":"yarn@4.1.0"}"#)
    try add("站点集/apps/网站一/app/layout.tsx", "export const metadata = {title: '一号网站'}")
    let next = try detect("站点集/apps/网站一")
    try expect(next.port == 4012 && next.command == "yarn run dev" && next.title == "一号网站", "Next metadata and declared port")
    try add("站点集/apps/网站二/package.json", #"{"name":"my-astro-blog","scripts":{"dev":"astro dev"},"dependencies":{"astro":"^5"}}"#)
    try add("站点集/apps/网站二/bun.lock", "")
    let astro = try detect("站点集/apps/网站二")
    try expect(astro.port == 4321 && astro.command.hasPrefix("bun run dev") && astro.framework == "Astro", "Astro")
    try site("纯页面", "  Hello\n世界   &#x2665; ")
    let html = try detect("纯页面")
    try expect(html.title == "Hello 世界 ♥" && html.isStatic && html.command.isEmpty, "static page without command")
    try add("旧网页/index.htm", "<html><title>Old &middot; Site</title></html>")
    let htm = try detect("旧网页")
    try expect(htm.entryPath == "/index.htm" && htm.isStatic, "index.htm opening path")
    try add("学堂/serve.py", "from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer\nparser.add_argument(\"--port\", type=int, default=8766)\nserver.serve_forever()")
    try site("学堂", "课程")
    let course = try detect("学堂")
    try expect(course.port == 8766 && course.command.contains("serve.py") && course.command.contains("{port}"), "Python argparse")
    try add("服务/main.py", "from fastapi import FastAPI\napp = FastAPI()\n")
    try add("服务/uv.lock", "")
    let fastapi = try detect("服务")
    try expect(fastapi.command.contains("uvicorn main:app") && fastapi.command.contains("{port}"), "FastAPI ASGI")
    try add("小应用/app.py", "from flask import Flask\napp = Flask(__name__)\nif __name__ == '__main__': app.run(port=5006)")
    let flask = try detect("小应用")
    try expect(flask.framework == "Flask" && flask.port == 5006 && flask.command.contains("app"), "Flask")
    try add("管理后台/manage.py", "from django.core.management import execute_from_command_line")
    let django = try detect("管理后台")
    try expect(django.command.contains("manage.py runserver") && django.port == 8000, "Django")
    try add("客服/server.js", "const http = require('http'); http.createServer(() => {}).listen(8188)")
    let node = try detect("客服")
    try expect(node.command == "node server.js" && node.port == 8188, "Standalone Node server")
    try add("Go网页/go.mod", "module example.org/web")
    try add("Go网页/main.go", #"package main; import "net/http"; func main(){ http.ListenAndServe("127.0.0.1:8400", http.FileServer(http.Dir("www"))) }"#)
    let go = try detect("Go网页")
    try expect(go.command == "go run ." && go.port == 8400, "Standalone Go server")
    try add("后台服务/Makefile", "run:\n\tdocker compose up --build -d\n\t@echo http://127.0.0.1:8090\nstop:\n\tdocker compose down\n")
    let detached = try detect("后台服务")
    try expect(detached.command.isEmpty && detached.stopCommand.isEmpty && !detached.isStatic, "detached Compose is manual")
    try add("后台前端/package.json", #"{"scripts":{"dev":"vite &"},"dependencies":{"vite":"7"}}"#)
    let detachedFrontend = try detect("后台前端")
    try expect(detachedFrontend.command.isEmpty && detachedFrontend.reason.contains("后台"), "detached Node script is manual")
    try add("自定义/package.json", #"{"name":"$(touch UNSAFE)","scripts":{"dev; touch UNSAFE":"vite","dev":"vite --port 3981"},"packageManager":"bash -c 'echo unsafe'"}"#)
    let custom = try detect("自定义")
    try expect(custom.command == "npm run dev" && custom.port == 3981, "no shell commands copied from manifests")
    try add("自定义/Makefile", "never:\n\t@touch \(url("SHOULD-NOT-EXIST").path)\n")
    try add("路径带 '..' 空格/package.json", vite)
    try site("路径带 '..' 空格", "Vite + React")
    let escaped = try detect("路径带 '..' 空格")
    try expect(!escaped.command.contains("'") && !escaped.title.contains("Vite + React"), "paths not interpolated, starter titles ignored")
    try site("跳过/内部")
    for ignored in ["node_modules/lib", ".cache/secret", "docs", "examples", "dist", "build", "site-packages/flask", "templates", "Foo.app/Contents", "tests/data", "vendor", "venv"] {
        try site("忽略/\(ignored)")
    }
    try site("忽略/副本")
    try add("忽略/副本/.git", "gitdir: /some/location/.git/worktrees/checkout\n")
    try add("忽略/库/package.json", #"{"name":"ui-library","scripts":{"dev":"tsc -w","build":"vite build"},"devDependencies":{"vite":"7"}}"#)
    try add("忽略/脚本/main.py", "print('Hello')")
    try add("忽略/任务/Makefile", "run:\n\tpython3 main.py\n")
    try add("忽略/损坏/package.json", "{bad json")
    try add("忽略/微服务/go.mod", "module example.org/svc")
    try add("忽略/微服务/main.go", #"package main; import "net/http"; func main(){ http.Handle("/rpc", rpc); http.ListenAndServe(":8080", nil) }"#)
    try expect(scanner.scan(roots: [url("忽略/微服务").path]).projects.count == 1, "directly selected API")
    try add("忽略/定制/界面 #1.html", "<html><title>单文件页面</title></html>")
    let single = try detect("忽略/定制")
    try expect(single.isStatic && single.entryPath.hasSuffix("%20%231.html") && single.title == "单文件页面", "single named HTML entry")
    try add("忽略/链接/other", "")
    try fs.createSymbolicLink(at: url("忽略/链接/index.html"), withDestinationURL: url("纯页面/index.html"))
    try fs.createSymbolicLink(at: url("忽略/循环"), withDestinationURL: root)
    try fs.createSymbolicLink(at: url("忽略/web"), withDestinationURL: url("纯页面"))
    try expect(scanner.detect(at: url("忽略/web").path) == nil, "no symlink directory")
    let ignored = scanner.scan(roots: [url("忽略").path])
    try expect(ignored.projects.isEmpty, "reject false positives \(ignored.projects.map(\.path))")
    try expect(scanner.scan(roots: [url("忽略/.cache/secret").path]).projects.count == 1, "manually chosen hidden directory")
    try expect(scanner.scan(roots: [url("忽略/副本").path]).projects.count == 1, "manually chosen worktree")

    var latest = (-1, -1)
    let all = scanner.scan(roots: [root.path, root.path, url("纯页面").path], excluding: [url("跳过").path], progress: { latest = ($0, $1) })
    try expect(!all.projects.contains(where: { $0.path.contains("/跳过/") }), "explicit exclusion")
    try expect(all.projects.filter { $0.path.contains("/漫游") }.count == 1, "make web index coalesced")
    try expect(all.projects.filter { $0.path.contains("/仓库/") || $0.path.hasSuffix("/仓库") }.count == 1, "API and UI share one project")
    try expect(all.projects.filter { $0.path.contains("/站点集/") }.count == 2, "monorepo retains independent frontends")
    try expect(all.projects.count == 18 && Set(all.projects.map(\.path)).count == all.projects.count, "expected unique projects, found \(all.projects.map(\.title))")
    try expect(all.visited == latest.0 && all.projects.count == latest.1 && !all.limited, "progress is final and complete")
    try expect(!fs.fileExists(atPath: url("SHOULD-NOT-EXIST").path), "never execute a project")
    try expect(scanner.scan(roots: [root.path], isCancelled: { true }).visited == 0, "cancel before traversal")
    try expect(scanner.scan(roots: [url("missing").path]).unreadable == 1, "missing root")
    let entryNode = #"{"scripts":{"start":"node server/main.ts","build":"vite build"},"devDependencies":{"vite":"7"}}"#
    try add("本地前台/Makefile", "run:\n\tdocker compose up -d\n\t@echo http://127.0.0.1:2168\n")
    try site("本地前台")
    try add("本地前台/package.json", entryNode)
    try add("本地前台/server/main.ts", "const port=Number(process.env.SITE_PORT||2168)\ncreateServer(root).listen(port)")
    let local = try detect("本地前台")
    try expect(local.command == "npm run build && SITE_PORT={port} npm run start" && local.port == 2168, "prefer a known local Node HTTP entry over a detached launch")
    try add("本地前台/package.json", entryNode.replacingOccurrences(of: #""build":"vite build""#, with: #""build":"vite build","postbuild":"docker compose up -d""#))
    let buildHook = try detect("本地前台")
    try expect(buildHook.command.isEmpty, "build hooks with background steps do not become a foreground recipe")
    try add("本地前台/package.json", entryNode)
    try add("本地前台/server/main.ts", "console.log('node program')")
    let invalid = try detect("本地前台")
    try expect(invalid.command.isEmpty, "do not infer server when no HTTP listener was found")
    let nestedServer = """
        from http.server import ThreadingHTTPServer
        parser.add_argument("--port", default=8765)
        parser.add_argument("--input", default=Path("DATA/doc.json"))
        raise FileNotFoundError()
        server.serve_forever()
        """
    try add("带数据的工具/review/server.py", nestedServer)
    try add("带数据的工具/DATA/doc.json", "{}")
    let dataRoot = url("带数据的工具").path
    let withData = scanner.scan(roots: [dataRoot])
    try expect(withData.projects.first?.command == "cd .. && python3 -u review/server.py --port {port}", "sibling path detected from in-scope folder list")
    let withoutData = scanner.scan(roots: [dataRoot], excluding: [url("带数据的工具/DATA").path])
    try expect(withoutData.projects.first?.command == "", "no parent command for excluded sibling")
    let rootOnly = try detect("带数据的工具/review")
    try expect(rootOnly.command.isEmpty, "a single manually selected root cannot inspect siblings")
    try add("带数据的工具/invalid;echo hi/server.py", nestedServer)
    let untrustedName = scanner.scan(roots: [dataRoot]).projects.first { $0.path.hasSuffix("invalid;echo hi") }
    try expect(untrustedName?.command == "", "do not put shell syntax from a folder name in suggested commands")
    try add("虚拟环境/.venv/bin/python", "")
    try add("虚拟环境/main.py", "from fastapi import FastAPI\napi = FastAPI()")
    let environment = try detect("虚拟环境")
    try expect(environment.command.hasPrefix(".venv/bin/python ") && environment.command.contains("main:api"), "project virtual environment")
    try add("嵌套/Makefile", "run:\n\tpython3 -m http.server 8781")
    try site("嵌套/web", "Excluded content")
    let nested = scanner.scan(roots: [url("嵌套").path], excluding: [url("嵌套/web").path])
    try expect(nested.projects.first?.title == "嵌套", "excluded child cannot affect the parent metadata")
    try site("路径局部/网站")
    try site("路径局部/网站新")
    let partial = scanner.scan(roots: [url("路径局部").path], excluding: [url("路径局部/网站").path])
    try expect(partial.projects.count == 1 && partial.projects[0].path.hasSuffix("网站新"), "exclusion is path-component aware")
    try site("隐私测试/Downloads/小工具")
    try expect(scanner.scan(roots: [url("隐私测试/Downloads").path]).projects.count == 1, "a chosen protected folder still works")
    try add("fast/site/README.md", "")
    let tooDeep = "fast/" + String(repeating: "layer/", count: 15) + "tooDeep"
    try site(tooDeep)
    let limited = scanner.scan(roots: [url("fast").path])
    try expect(limited.limited && limited.projects.isEmpty, "bounded traversal reports incompleteness")
    let normal = try detect("虚拟环境")
    let noVenv = scanner.scan(roots: [url("虚拟环境").path], excluding: [url("虚拟环境/.venv").path])
    try expect(normal.command != noVenv.projects.first?.command && noVenv.projects.first?.command.hasPrefix("python3 ") == true, "ignored interpreter path")
    try add("空环境/.venv/placeholder", "")
    try add("空环境/app.py", "from flask import Flask\napp = Flask(__name__)")
    let incomplete = try detect("空环境")
    try expect(incomplete.command.hasPrefix("python3 "), "incomplete environment does not override the system interpreter")
    try add("端口/serve.py", """
        from http.server import HTTPServer
        parser.add_argument(
            "--port",
            type=int,
            default=8952
        )
        parser.add_argument("--host", default="127.0.0.1")
        server.serve_forever()
        """)
    try add("端口/.env", "PORT=8787\n")
    try site("端口/static", "项目面板")
    let port = try detect("端口")
    try expect(port.port == 8952 && port.command.contains("--host 127.0.0.1") && port.title == "项目面板", "argparse flags and title, .env ignored")
    try add("前置/package.json", #"{"scripts":{"predev":"docker compose up -d","dev":"vite"}}"#)
    let predev = try detect("前置")
    try expect(predev.command.isEmpty, "prelaunch script starts detached services")
    try add("代理脚本/package.json", #"{"scripts":{"dev":"vite --host 0.0.0.0","backend":"python3 server.py"}}"#)
    let exposed = try detect("代理脚本")
    try expect(exposed.reason.contains("局域网") && exposed.reason.contains("后端") && exposed.command == "npm run dev", "explicit host guidance")
    try add("PHP站点/index.php", "<?php echo 'hello world';")
    let php = try detect("PHP站点")
    try expect(php.command == "php -S 127.0.0.1:{port}" && php.port == 8000, "PHP")
    try add("Rails网站/Gemfile", "gem 'rails'")
    try add("Rails网站/config/routes.rb", "Rails.application.routes.draw do\nend")
    let rails = try detect("Rails网站")
    try expect(rails.framework == "Rails" && rails.command.contains("127.0.0.1"), "Rails")
    try add("可视化/streamlit_app.py", "import streamlit as st\nst.title('Hello')")
    let dashboard = try detect("可视化")
    try expect(dashboard.port == 8501 && dashboard.command.contains("--server.headless true"), "Streamlit")
    try add("别名网页/package.json", vite)
    try fs.createSymbolicLink(at: url("别名网页/web"), withDestinationURL: url("纯页面"))
    let linkedTitle = try detect("别名网页")
    try expect(linkedTitle.title != html.title, "do not read metadata through symlinked subdirectories")
    try add("无效脚本/package.json", #"{"scripts":{"dev":"vite build --watch"},"dependencies":{"vite":"^5"}}"#)
    try expect(scanner.detect(at: url("无效脚本").path) == nil, "build-only scripts cannot launch a web server")
    try add("重复/一级/二级/package.json", vite)
    let first = scanner.scan(roots: [url("重复").path])
    let second = scanner.scan(roots: [url("重复").path + "/", url("重复/一级").path, url("重复/一级/二级").path])
    try expect(first.projects == second.projects && second.visited == 3, "stable, idempotent discovery across overlapping roots")
    var interrupted = false
    let partialScan = scanner.scan(roots: [root.path], isCancelled: { interrupted }, progress: { _, count in
        if count >= 2 { interrupted = true }
    })
    try expect(interrupted && partialScan.projects.count == 2, "cancellation during traversal")
    print("ScannerChecks: \(checks) assertions passed")
}

do {
    if CommandLine.arguments.count > 2 && CommandLine.arguments[1] == "--scan" {
        let start = Date()
        let report = scanner.scan(roots: Array(CommandLine.arguments.dropFirst(2)))
        for site in report.projects {
            let shortPath = (site.path as NSString).abbreviatingWithTildeInPath
            print("\(shortPath) | \(site.title) | \(site.framework) | \(site.command) | \(site.port ?? 0) | \(site.reason)")
        }
        print("\(report.projects.count) projects / \(report.visited) directories / \(report.unreadable) unreadable / limited=\(report.limited) / \(Date().timeIntervalSince(start))s")
    } else {
        try verify()
    }
} catch {
    FileHandle.standardError.write(Data("ScannerChecks failed: \(error)\n".utf8))
    exit(1)
}
