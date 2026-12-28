import Foundation

/// Script *contents* are evidence only. Executable and target identifiers in
/// generated commands come from closed lists, never from the manifest itself.
struct NodeManifest {
    let name: String?
    let packageManager: String?
    let scripts: [String: String]
    let framework: String?

    init?(_ json: String) {
        guard !json.isEmpty, let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return nil }
        name = (object["displayName"] ?? object["productName"] ?? object["name"]) as? String
        let manager = (object["packageManager"] as? String)?.split(separator: "@").first.map(String.init)
        packageManager = manager.flatMap { ["npm", "pnpm", "yarn", "bun"].contains($0) ? $0 : nil }
        scripts = (object["scripts"] as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
        var dependencies = Set<String>()
        for group in ["dependencies", "devDependencies"] {
            if let packages = object[group] as? [String: Any] { dependencies.formUnion(packages.keys) }
        }
        let packages: [(String, String)] = [
            ("next", "Next.js"), ("nuxt", "Nuxt"), ("astro", "Astro"), ("@sveltejs/kit", "SvelteKit"),
            ("@remix-run/dev", "Remix"), ("gatsby", "Gatsby"), ("@angular/core", "Angular"),
            ("@vue/cli-service", "Vue"), ("react-scripts", "React"), ("vite", "Vite"),
            ("@docusaurus/core", "Docusaurus"), ("vitepress", "VitePress"),
            ("express", "Express"), ("@nestjs/core", "NestJS"), ("fastify", "Fastify"), ("koa", "Koa")
        ]
        framework = packages.first { dependencies.contains($0.0) }?.1
    }

    static func commandFramework(_ body: String) -> String? {
        guard let tool = body.capture(#"(?:^|[\s/@])(?:npx\s+)?(next|nuxt|nuxi|astro|vite|vitepress|gatsby|ng|react-scripts|vue-cli-service|docusaurus|webpack-dev-server|parcel|http-server|live-server|serve|remix)(?:\s|$)"#) else { return nil }
        switch tool {
        case "next": return "Next.js"
        case "nuxt", "nuxi": return "Nuxt"
        case "ng": return "Angular"
        case "react-scripts": return "React"
        case "vue-cli-service": return "Vue"
        case "vitepress": return "VitePress"
        case "webpack-dev-server": return "Webpack"
        case "http-server", "live-server", "serve": return "Node.js"
        default: return tool.capitalized
        }
    }

    static func port(for framework: String?) -> Int? {
        switch framework {
        case "Vite", "SvelteKit", "VitePress": return 5173
        case "React", "Next.js", "Nuxt", "Remix", "Docusaurus": return 3000
        case "Astro": return 4321
        case "Angular": return 4200
        case "Gatsby": return 8000
        case "Webpack", "Vue": return 8080
        case "Parcel": return 1234
        default: return nil
        }
    }
}

extension ScannerDirectory {
    var hasFrontEndChild: Bool {
        for child in children where ["web", "frontend", "client", "admin", "ui"].contains(child) {
            if !text(child + "/package.json").isEmpty || !text(child + "/index.html").isEmpty { return true }
            if child == "web" && !text("web/admin/package.json").isEmpty { return true }
        }
        return false
    }

    private var viteConfig: String {
        for suffix in ["ts", "js", "mjs", "mts", "cjs", "cts"] {
            let name = "vite.config." + suffix
            if files.contains(name) { return text(name) }
        }
        return ""
    }

    private var viteServerPort: Int? {
        let config = viteConfig
        return config.detectedPort(#"\bserver\s*:\s*\{[^}]{0,1600}?\bport\s*:\s*(\d{1,5})\b"#)
            ?? config.detectedPort(#"(?i)\b(?:frontend|server)port\s*=\s*[^\n,]+,\s*(\d{1,5})\s*\)"#)
    }

    private func packageRunner(_ manifest: NodeManifest) -> String {
        let locked = [("pnpm-lock.yaml", "pnpm"), ("yarn.lock", "yarn"), ("bun.lock", "bun"), ("bun.lockb", "bun")]
        return manifest.packageManager ?? locked.first(where: { files.contains($0.0) })?.1 ?? "npm"
    }

    /// A container-first project may also have a complete, foreground local
    /// entry point. Require both a plain Vite build and a real HTTP listener.
    private func builtNodeSite(_ manifest: NodeManifest) -> Detection? {
        let scripts = manifest.scripts
        guard scripts["build"] == "vite build", files.contains("index.html"),
              ["prebuild", "postbuild", "prestart", "poststart"].allSatisfy({ scripts[$0] == nil }),
              let start = scripts["start"],
              let file = start.capture(#"\Anode\s+(?:\./)?((?:server/)?(?:main|index|server|app)\.[cm]?[jt]s)\z"#)
        else { return nil }
        let server = text(file)
        guard server.matches(#"\.listen\s*\("#), server.matches(#"\b(?:createServer|express|fastify|koa)\s*\("#),
              let port = server.nodeListeningPort else { return nil }
        let manager = packageRunner(manifest)
        let name = server.capture(#"\b(?:const|let|var)\s+(?:port|PORT)\s*=\s*(?:Number|parseInt)\s*\(\s*process\.env\.([A-Z][A-Z0-9_]{0,35}_PORT)\s*(?:\|\||\?\?)\s*\d{1,5}\b"#)
        let setPort = name.map { $0 + "={port} " } ?? ""
        return project("Vite + Node.js", "\(manager) run build && \(setPort)\(manager) run start", port: port,
                       reason: "先构建网页，再启动本地 Node.js 服务。构建会更新项目输出目录。", name: manifest.name)
    }

    func nodeProject(_ manifest: NodeManifest) -> Detection? {
        let manager = packageRunner(manifest)
        let index = files.contains("index.html") || children.contains("public") && !text("public/index.html").isEmpty
        for target in ["dev", "start", "serve", "web:dev", "dev:web", "start:dev", "web", "develop", "preview"] {
            if target == "start", let local = builtNodeSite(manifest) { return local }
            guard let script = manifest.scripts[target]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !script.isEmpty, !script.matches(#"(?i)^(?:tsc\b|eslint\b|vitest\b|jest\b|electron\b|tauri\b)|\b(?:vite|astro|nuxt|next|tsc)\s+(?:build|check|lint|test)\b"#) else { continue }
            let direct = NodeManifest.commandFramework(script)
            let knownServer = script.matches(#"(?:^|\s)(?:node|tsx|nodemon|ts-node)\s+(?:\./)?(?:server|app|index)(?:\.[cm]?[jt]s)\b"#)
            let source = (Self.nodeFiles + ["server.ts", "index.ts"]).first(where: { files.contains($0) })
            let sourceText = source.map { text($0) } ?? ""
            let hasNodeServer = knownServer && sourceText.matches(#"\.listen\s*\(|\.createServer\s*\("#)
            let hasWebScript = direct != nil || hasNodeServer || script.matches(#"\b(?:webpack\s+serve|nest\s+start|svelte-kit\s+dev|react-router\s+dev)\b"#)
            guard hasWebScript || (manifest.framework != nil && (index || knownServer || children.contains("pages"))) else { continue }
            let framework = manifest.framework == "SvelteKit" ? "SvelteKit" : (direct ?? manifest.framework ?? "Node.js")
            let explicit = script.detectedPort(#"(?:^|\s)(?:--port[= ]+|-p\s+|PORT=)["']?(\d{1,5})\b"#)
            let isVite = direct == "Vite" || framework == "SvelteKit"
            let isPreview = script.matches(#"\b(?:vite|astro)\s+preview\b"#)
            let configPort = isVite ? (isPreview ? 4173 : viteServerPort) : nil
            let port = explicit ?? configPort ?? sourceText.nodeListeningPort ?? NodeManifest.port(for: framework)
            if script.isDetachedLaunch || manifest.scripts["pre" + target]?.isDetachedLaunch == true {
                return project(framework, "", port: port, reason: "脚本会启动后台服务，请填写可在前台运行的命令。", name: manifest.name)
            }
            var command = "\(manager) run \(target)"
            let plain = !script.matches(#"[;&|<>]|\$\(|(?:^|\s)(?:--port|-p|--host|--hostname)(?:[=\s]|$)"#)
            if explicit == nil && plain {
                let separator = manager == "npm" ? " --" : ""
                switch direct {
                case "Vite":
                    command += separator + " --host 127.0.0.1 --port {port} --strictPort"
                case "Next.js":
                    command += separator + " --hostname 127.0.0.1 --port {port}"
                case "Astro", "Nuxt", "Vue", "Angular":
                    command += separator + " --host 127.0.0.1 --port {port}"
                default: break
                }
            }
            var reason = "已识别 package.json 的 \(target) 脚本。"
            if manifest.scripts["backend"] != nil {
                reason += "需要后端时，可在项目设置中启用联动启动。"
            } else if viteConfig.matches(#"\bproxy\s*:"#) {
                reason += "前端配置了代理，部分功能需要后端服务。"
            }
            if isPreview { reason += "预览前需完成构建。" }
            if script.matches(#"(?:^|\s)--host(?:[=\s]+(?:0\.0\.0\.0|::)\b|\s+--|$)"#) {
                reason += "脚本可能允许局域网访问，请核对监听地址。"
            }
            let entry = isVite ? viteConfig.capture(#"\bbase:\s*["'](/[\w.\-]+(?:/[\w.\-]+)*/?)["']"#) : nil
            var result = project(framework, command, port: port, reason: reason, entry: entry ?? "/", name: manifest.name)
            if let backend = manifest.scripts["backend"], !backend.isDetachedLaunch {
                result.suggestedBackend = "\(manager) run backend"
            }
            return result
        }
        return nil
    }

    func makeProject(_ source: String, manifest: NodeManifest?) -> Detection? {
        guard !source.isEmpty else { return nil }
        let targets = ["run", "dev", "start", "serve", "web-dev", "web", "up"]
        var recipes = [String: String]()
        var active: [String] = []
        for line in source.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("\t") {
                for name in active { recipes[name, default: ""] += line + "\n" }
                continue
            }
            guard !line.hasPrefix("#"), let colon = line.firstIndex(of: ":") else { active = []; continue }
            active = line[..<colon].split(whereSeparator: \.isWhitespace).map(String.init).filter { targets.contains($0) }
        }
        let declared = source.detectedPort(#"(?m)^ *(?:export\s+)?PORT\s*[:?]?=\s*(\d{1,5})\b"#)
        for target in targets {
            guard let body = recipes[target] else { continue }
            let direct = NodeManifest.commandFramework(body)
            let python = body.matches(#"(?i)(?:\b(?:uvicorn|flask|streamlit|http\.server|runserver)\b|(?:server|app|serve)\.py\b)"#)
            let script = body.matches(#"(?i)\b(?:npm|pnpm|yarn|bun)\b[^\n]{0,100}\b(?:dev|start|serve|preview)\b|\bnode\b[^\n]{0,80}\b(?:server|start|manage)\.[cm]?js\b"#)
            let address = body.matches(#"(?i)https?://(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\$\()|--port\b"#)
            let managed = manifest?.framework != nil && script
            let isHTML = files.contains("index.html") || files.contains("index.htm")
            guard direct != nil || address || managed || (python && isHTML) || (script && isHTML)
                || body.matches(#"\b(?:uvicorn|flask|streamlit|http\.server|runserver)\b"#) else { continue }
            let framework = manifest?.framework ?? direct ?? (python ? "Python" : "Make")
            let port = declared ?? body.detectedPort(#"(?:--port[= ]+|(?:localhost|127\.0\.0\.1|0\.0\.0\.0):|http\.server\s+)["']?(\d{1,5})\b"#)
                ?? (python ? text("server.py").pythonListeningPort : nil)
                ?? (framework == "Vite" ? viteServerPort : nil) ?? NodeManifest.port(for: framework)
            let manual = body.isDetachedLaunch || body.matches(#"(?i)\b(?:docker|podman|migrate|compose)\b"#)
            if manual {
                if let manifest, let foreground = builtNodeSite(manifest) { return foreground }
                if hasFrontEndChild { continue }
                return project(framework, "", port: port, reason: "make \(target) 涉及后台服务或部署步骤，请设置前台启动命令。", name: manifest?.name)
            }
            // If the only evidence lives in a child app, prefer its own executable
            // and working directory over the parent's API or deployment targets.
            if !isHTML && manifest == nil && hasFrontEndChild { continue }
            let override = declared != nil || body.contains("$(PORT)") ? " PORT={port}" : ""
            return project(framework, "make " + target + override, port: port,
                           reason: "已识别 Makefile 的 \(target) 入口。", name: manifest?.name)
        }
        return nil
    }
}
