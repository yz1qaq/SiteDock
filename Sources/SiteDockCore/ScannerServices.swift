import Foundation

extension String {
    var pythonListeningPort: Int? {
        detectedPort(#"["']--port["'][^)]{0,160}?\bdefault\s*=\s*(\d{1,5})\b"#)
            ?? detectedPort(#"["']--port["'][^)]{0,160}?\bdefault\s*=\s*int\(os\.(?:environ\.get|getenv)\(["'][^"']+["'],\s*["']?(\d{1,5})\b"#)
            ?? detectedPort(#"(?m)\b(?:run|launch)\s*\([^)]{0,500}?(?:server_)?port\s*=\s*(\d{1,5})\b"#)
            ?? detectedPort(#"(?m)^\s*(?:PORT|SERVER_PORT|DEFAULT_PORT)\s*=\s*(\d{1,5})\b"#)
            ?? detectedPort(#"HTTPServer\s*\(\s*\(\s*["'][^"']*["']\s*,\s*(\d{1,5})\b"#)
    }

    var nodeListeningPort: Int? {
        detectedPort(#"\b(?:const|let|var)\s+(?:port|PORT)\s*=\s*(?:Number|parseInt)\s*\(\s*process\.env\.\w+\s*(?:\|\||\?\?)\s*(\d{1,5})\b"#)
            ?? detectedPort(#"\.listen\s*\(\s*(?:process\.env\.PORT\s*(?:\|\||\?\?)\s*)?(\d{1,5})\b"#)
            ?? detectedPort(#"\b(?:const|let|var)\s+(?:port|PORT)\s*=\s*(?:process\.env\.PORT\s*(?:\|\||\?\?)\s*)?(\d{1,5})\b"#)
    }
}

extension ScannerDirectory {
    func serviceProject(explicitRoot: Bool, siblings: [String]) -> Detection? {
        if let project = pythonProject(siblings: siblings) { return project }
        for file in Self.nodeFiles where files.contains(file) {
            let code = text(file)
            guard code.matches(#"\.listen\s*\("#),
                  code.matches(#"(?i)(?:\b(?:express|fastify|koa)\s*\(|\bcreateServer\s*\()"#) else { continue }
            return project("Node.js", "node " + file, port: code.nodeListeningPort,
                           reason: "检测到 \(file) 中的 HTTP 服务。")
        }
        if files.contains("go.mod") && !hasFrontEndChild {
            for file in ["main.go", "cmd/server/main.go", "cmd/web/main.go"] {
                let code = text(file)
                guard code.matches(#"\b(?:ListenAndServe|ListenAndServeTLS)\s*\("#)
                    || (code.matches(#"(?:gin-gonic/gin|labstack/echo|gofiber/fiber)"#) && code.matches(#"\.(?:Run|Start|Listen)\s*\("#)) else { continue }
                // A listening socket alone also describes pure RPC examples. Include
                // those when selected directly, not during a full home scan.
                if !explicitRoot {
                    let htmlFiles = files.contains("index.html") || children.contains { ["public", "static", "templates", "web", "www", "views"].contains($0) }
                    let htmlServer = code.matches(#"(?i)\b(?:FileServer|ServeFile|ServeContent|LoadHTMLGlob|ExecuteTemplate|html/template|text/html)\b|<(?:!doctype html|html|body|head|h1)\b|(?:Handle|HandleFunc|GET|Static)\s*\(\s*["']/["']"#)
                    let rpc = code.matches(#"(?i)\b(?:grpc|go-kit)\b|Handler\s*:\s*api\.|\b(?:Handle|HandleFunc)\s*\(\s*["']/[^"']+"#)
                    if rpc && !htmlFiles && !htmlServer { continue }
                }
                let destination = file == "main.go" ? "." : "./" + String(file.dropLast("/main.go".count))
                let port = code.detectedPort(#"(?:ListenAndServe|Run|Listen|Start)\s*\(\s*["'][^"']*:(\d{1,5})["']"#)
                return project("Go", "go run " + destination, port: port, reason: "已在 \(file) 找到 HTTP 入口。")
            }
        }
        if files.contains("artisan") && text("artisan").contains("Illuminate") {
            return project("Laravel", "php artisan serve --host=127.0.0.1 --port={port}", port: 8000, reason: "已识别 Laravel 的 artisan 入口。")
        }
        if files.contains("index.php") && text("index.php").matches(#"(?i)<\?(?:php|=)|<!doctype html|<html"#) {
            return project("PHP", "php -S 127.0.0.1:{port}", port: 8000, reason: "检测到 index.php，使用 PHP 内置服务。")
        }
        if files.contains("Gemfile") && text("Gemfile").matches(#"(?m)^\s*gem\s+["']rails["']"#) && !text("config/routes.rb").isEmpty {
            return project("Rails", "bundle exec rails server -b 127.0.0.1 -p {port}", port: 3000,
                           reason: "已识别 Rails 路由与 Gemfile。")
        }
        return nil
    }

    private func pythonProject(siblings: [String]) -> Detection? {
        let python = virtualPython() ?? (files.contains("uv.lock") ? "uv run python" : "python3")
        if files.contains("manage.py") && text("manage.py").contains("django.core.management") {
            return project("Django", "\(python) manage.py runserver 127.0.0.1:{port} --noreload", port: 8000,
                           reason: "已识别 Django 的 manage.py 入口。")
        }
        for file in ["server.py", "serve.py", "app.py", "main.py", "run.py", "streamlit_app.py"] where files.contains(file) {
            let code = text(file)
            guard !code.isEmpty else { continue }
            let module = String(file.dropLast(3))
            let port = code.pythonListeningPort
            if code.matches(#"(?m)^\s*(?:from\s+streamlit\s+import|import\s+streamlit\b)"#) {
                return project("Streamlit", "\(python) -m streamlit run \(file) --server.headless true --server.address 127.0.0.1 --server.port {port}",
                               port: port ?? 8501, reason: "检测到 \(file) 中的 Streamlit 应用。")
            }
            if code.matches(#"(?m)^(?:from\s+fastapi\s+import|import\s+fastapi\b)"#),
               let identifier = code.capture(#"(?m)^(app|api|application)\s*(?::[^=\n]+)?=\s*(?:fastapi\.)?FastAPI\s*\("#) {
                let name = code.capture(#"\bFastAPI\s*\(\s*title\s*=\s*["']([^"']+)["']"#)
                return project("FastAPI", "\(python) -m uvicorn \(module):\(identifier) --host 127.0.0.1 --port {port}",
                               port: port ?? 8000, reason: "检测到 \(file) 中的 FastAPI 应用。", name: name)
            }
            if code.matches(#"(?m)^(?:from\s+flask\s+import|import\s+flask\b)"#),
               let identifier = code.capture(#"(?m)^(app|server|application)\s*=\s*(?:flask\.)?Flask\s*\("#) {
                return project("Flask", "\(python) -m flask --app \(module):\(identifier) run --host 127.0.0.1 --port {port} --no-reload",
                               port: port ?? 5000, reason: "检测到 \(file) 中的 Flask 应用。")
            }
            let hasHTTP = code.matches(#"\b(?:HTTPServer|ThreadingHTTPServer|BaseHTTPRequestHandler|SimpleHTTPRequestHandler)\b"#)
                && code.matches(#"\.serve_forever\s*\("#)
            let gradio = code.matches(#"(?m)^\s*(?:from\s+gradio\s+import|import\s+gradio\b)"#) && code.contains(".launch(")
            guard hasHTTP || gradio || code.matches(#"\buvicorn\.run\s*\("#) else { continue }
            let supportsFlag = code.matches(#"\.add_argument\s*\(\s*["']--port["']"#)
            let host = code.matches(#"\.add_argument\s*\(\s*["']--host["']"#) ? " --host 127.0.0.1" : ""
            let framework = gradio ? "Gradio" : "Python"
            let flags = host + (supportsFlag ? " --port {port}" : "")
            if let folder = code.capture(#"\bdefault\s*=\s*Path\(\s*["']([A-Za-z0-9_\-]+)/[^"']+["']\s*\)"#),
               !children.contains(folder), code.contains("FileNotFoundError") {
                let service = (path as NSString).lastPathComponent
                if python == "python3", hasHTTP, folder != service, siblings.contains(folder),
                   service.matches(#"\A[A-Za-z0-9_][A-Za-z0-9_.-]{0,120}\z"#) {
                    return project(framework, "cd .. && python3 -u \(service)/\(file)" + flags,
                                   port: port, reason: "需要从上级目录启动以读取相邻的数据目录。请确认工作目录和数据来源。")
                }
                return project(framework, "", port: port, reason: "服务引用了当前目录之外的相对路径，请按项目说明设置启动命令和工作目录。")
            }
            return project(framework, "\(python) -u \(file)" + flags,
                           port: port ?? (gradio ? 7860 : nil), reason: "检测到 \(file) 的 Web 服务。")
        }
        return nil
    }
}
