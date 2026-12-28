import SwiftUI
import AppKit
import SiteDockCore

private struct SettingsRow<Content: View>: View {
    @Environment(\.ink) var ink
    let title: String
    @ViewBuilder let content: () -> Content
    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 15) {
            Text(title).font(.system(size: 13, weight: .medium)).frame(width: 66, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) { content() }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct SettingField: View {
    @Environment(\.ink) var ink
    let label: String
    let prompt: String
    @Binding var value: String
    var mono = false
    @FocusState var editing: Bool
    var body: some View {
        TextField("", text: $value, prompt: Text(prompt).foregroundColor(ink.faint))
            .accessibilityLabel(label)
            .font(.system(size: mono ? 12 : 13, design: mono ? .monospaced : .default))
            .textFieldStyle(.plain)
            .focused($editing)
            .padding(.horizontal, 9).frame(height: 31)
            .background(ink.field.color, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(editing ? ink.accent : ink.separator, lineWidth: editing ? 1.5 : 1))
    }
}
private struct Hint: View {
    @Environment(\.ink) var ink
    let value: String
    init(_ value: String) { self.value = value }
    var body: some View {
        Text(value).font(.system(size: 12)).foregroundStyle(ink.dim).fixedSize(horizontal: false, vertical: true).lineSpacing(3)
    }
}
private struct SheetTitle: View {
    @Environment(\.ink) var ink
    let text: String
    let icon: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 17, weight: .medium)).foregroundStyle(ink.accent)
            Text(text).font(.system(size: 18, weight: .semibold)).lineLimit(1)
            Spacer()
        }
    }
}
private struct SheetActions: View {
    @EnvironmentObject var model: DockModel
    var primary: String
    var disabled = false
    var submit: () -> Void
    var body: some View {
        HStack(spacing: 9) {
            Spacer()
            Button("取消") { model.panel = nil }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(kind: .secondary))
            Button(primary, action: submit).keyboardShortcut(.defaultAction).buttonStyle(ActionStyle(kind: .main)).disabled(disabled)
        }
    }
}

struct TrustSheet: View {
    @EnvironmentObject var model: DockModel
    @Environment(\.ink) var ink
    let site: Site
    let fingerprint: String
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SheetTitle(text: "信任并启动「\(site.shortName)」？", icon: "checkmark.shield")
            Text("这条命令会以当前 Mac 用户的身份执行项目代码。请确认文件来源可信，脚本可能安装依赖或修改文件。")
                .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                Text(site.abbreviatedPath).font(.system(size: 12)).foregroundStyle(ink.dim)
                    .lineLimit(3).truncationMode(.middle).help(site.path)
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        if let api = site.launch.backend {
                            Text("后端 · 端口 " + String(api.port)).font(.system(size: 12)).foregroundStyle(ink.dim)
                            Text(verbatim: api.command.replacingOccurrences(of: "{port}", with: String(api.port)))
                            Text("网页").font(.system(size: 12)).foregroundStyle(ink.dim)
                        }
                        Text(verbatim: site.launch.isStatic ? "内置静态服务" :
                             site.launch.command.replacingOccurrences(of: "{port}", with: site.launch.port.map(String.init) ?? "{port}"))
                    }
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }.frame(maxHeight: 142).scrollBounceBehavior(.basedOnSize)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            .background(ink.control.color, in: RoundedRectangle(cornerRadius: 8))
            Hint("SiteDock 会记住这个项目。启动命令、端口或已检查的入口文件变化后，会再次询问。")
            HStack(spacing: 9) {
                Button("检查设置") { model.edit(site) }.buttonStyle(ActionStyle(kind: .plain))
                Spacer()
                Button("取消") { model.panel = nil }.buttonStyle(ActionStyle(kind: .secondary)).keyboardShortcut(.cancelAction)
                Button("信任并启动") { model.confirmTrust(site.id, fingerprint: fingerprint) }
                    .buttonStyle(ActionStyle(kind: .main))
            }
        }
        .padding(25).frame(width: 476).fixedSize(horizontal: false, vertical: true)
    }
}

struct ProjectEditor: View {
    @EnvironmentObject var model: DockModel
    @Environment(\.ink) var ink
    @State private var draft: Site
    @State private var tagString: String
    @State private var port: String
    @State private var command: String
    @State private var entry: String
    @State private var isStatic: Bool
    @State private var needsAPI: Bool
    @State private var apiCommand: String
    @State private var apiPort: String
    @State private var locationError: String?
    @State private var clearTrust = false
    @State private var confirmStorage = false

    init(site: Site) {
        _draft = State(initialValue: site)
        _tagString = State(initialValue: site.tags.joined(separator: "，"))
        _port = State(initialValue: site.launch.port.map(String.init) ?? "")
        _command = State(initialValue: site.launch.command)
        _entry = State(initialValue: site.launch.entryPath)
        _isStatic = State(initialValue: site.launch.isStatic)
        _needsAPI = State(initialValue: site.launch.backend != nil)
        _apiCommand = State(initialValue: site.launch.backend?.command ?? site.detection.suggestedBackend ?? "")
        _apiPort = State(initialValue: site.launch.backend.map { String($0.port) } ?? "")
    }
    private var settings: LaunchSettings {
        .init(isStatic: isStatic, command: isStatic ? "" : command.trimmingCharacters(in: .whitespacesAndNewlines),
              port: Int(port), entryPath: entry.isEmpty ? "/" : entry,
              backend: needsAPI ? Backend(command: apiCommand.trimmingCharacters(in: .whitespacesAndNewlines), port: Int(apiPort) ?? 0) : nil)
    }
    private var active: Bool { model.status(draft.id).active }
    private var validation: String? {
        if !port.isEmpty && Int(port) == nil { return "端口应为 1 到 65535 之间的整数，也可以留空自动选择。" }

        if draft.name.count > 100 || draft.note.count > 400 || tagString.count > 180 {
            return "名称最多 100 字，备注最多 400 字，标签合计最多 180 字。"
        }
        if !isStatic && settings.command.isEmpty && draft.inferred.command.isEmpty && !needsAPI {
            var incomplete = settings
            incomplete.isStatic = true
            return incomplete.validationMessage
        }
        return settings.validationMessage
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SheetTitle(text: "项目设置", icon: "slider.horizontal.3")
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    SettingsRow("显示名称") { SettingField(label: "显示名称", prompt: draft.detection.title, value: $draft.name) }
                    SettingsRow("备注") { SettingField(label: "项目备注", prompt: "这个网站用来做什么？", value: $draft.note) }
                    SettingsRow("标签") { SettingField(label: "项目标签", prompt: "用逗号分隔，例如学习、工具", value: $tagString) }
                    SettingsRow("项目目录") {
                        HStack {
                            Text(draft.abbreviatedPath).lineLimit(1).truncationMode(.middle)
                                .font(.system(size: 12)).help(draft.path).textSelection(.enabled)
                            Spacer()
                            Button("重新定位…", action: locate).buttonStyle(ActionStyle(kind: .secondary)).disabled(active)
                        }
                        if let locationError { Text(locationError).font(.system(size: 12)).foregroundStyle(ink.red) }
                    }
                    Hairline()
                    HStack {
                        Text("启动与预览").font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Button("恢复识别结果") { resetLaunch(draft.inferred) }
                            .buttonStyle(ActionStyle(kind: .plain)).disabled(active)
                    }
                    launchFields.disabled(active)
                    if active { Hint("服务正在运行。停止后可修改目录与启动方式。") }
                    else if !draft.detection.reason.isEmpty { Hint(draft.detection.reason) }
                    if draft.trustedFingerprint != nil {
                        Toggle("下次启动时重新确认信任", isOn: $clearTrust).disabled(active)
                    }
                    if let message = validation { Text(message).foregroundStyle(ink.red).font(.system(size: 12)) }
                    Hairline()
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("独立浏览数据").fontWeight(.medium)
                            Hint("仅限此项目的 Chrome 登录状态和网站存储。")
                        }
                        Spacer()
                        Button("清除…") { confirmStorage = true }
                            .buttonStyle(ActionStyle(kind: .secondary)).disabled(active || draft.lastOpened == nil)
                    }
                }.padding(.trailing, 6).padding(.vertical, 2)
            }.scrollBounceBehavior(.basedOnSize)
            SheetActions(primary: "保存设置", disabled: validation != nil || locationError != nil) { apply() }
        }
        .padding(24).frame(width: 562, height: min(622, max(468, (model.window?.frame.height ?? 740) - 62)))
        .confirmationDialog("清除此项目的 Chrome 数据？", isPresented: $confirmStorage, titleVisibility: .visible) {
            Button("清除浏览数据", role: .destructive) { model.eraseProfile(draft.id) }
            Button("取消", role: .cancel) {}
        } message: { Text("登录状态、表单和只保存在项目浏览器中的数据将永久丢失。日常 Chrome 不受影响。") }
    }

    private var launchFields: some View {
        VStack(alignment: .leading, spacing: 15) {
            SettingsRow("启动方式") {
                Picker("启动方式", selection: $isStatic) {
                    Text("项目命令").tag(false)
                    Text("静态网页").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 195)
            }
            if !isStatic {
                SettingsRow("启动命令") {
                    SettingField(label: "启动命令", prompt: "npm run dev 或 make run", value: $command, mono: true)
                    Hint("从项目目录运行前台命令。可用 {port} 传入端口。请勿在命令里填写密钥，也不要使用后台启动参数。")
                }
            }
            SettingsRow("预览端口") {
                HStack(spacing: 10) {
                    SettingField(label: "预览端口", prompt: "自动", value: $port, mono: true).frame(width: 95)
                    Hint("留空时自动选择，命令可读取 PORT。")
                }
            }
            SettingsRow("入口路径") {
                SettingField(label: "入口路径", prompt: "/", value: $entry, mono: true)
            }
            Toggle("同时启动后端服务", isOn: $needsAPI)
            if needsAPI {
                SettingsRow("后端命令") {
                    SettingField(label: "后端命令", prompt: "例如 npm run backend", value: $apiCommand, mono: true)
                    Hint("同一项目目录下的前台 HTTP 服务，可先用 cd 切换目录。后端就绪后再启动网页，停止时一起关闭。")
                }
                SettingsRow("后端端口") {
                    HStack(spacing: 10) {
                        SettingField(label: "后端端口", prompt: "必填", value: $apiPort, mono: true).frame(width: 95)
                        Hint("与前端实际访问的 API 端口一致。")
                    }
                }
            }
        }
    }

    private func locate() {
        model.folderPanel("重新定位", multiple: false) { urls in
            guard let url = urls.first else { return }
            let path = url.resolvingSymlinksInPath().path
            if model.library.sites.contains(where: { $0.id != draft.id && $0.path == path }) {
                locationError = "该目录已在项目库中，请选择原项目移动后的位置。"
                return
            }
            locationError = nil
            draft.detection = ProjectScanner().detect(at: path) ?? Detection(path: path, title: url.lastPathComponent, framework: "自定义", command: "")
            if draft.settings == nil { resetLaunch(draft.inferred) }
        }
    }
    private func resetLaunch(_ value: LaunchSettings) {
        isStatic = value.isStatic; command = value.command; entry = value.entryPath
        port = value.port.map(String.init) ?? ""
        needsAPI = value.backend != nil
        apiCommand = value.backend?.command ?? draft.detection.suggestedBackend ?? ""
        apiPort = value.backend.map { String($0.port) } ?? ""
    }
    private func apply() {
        guard validation == nil else { return }
        draft.settings = settings == draft.inferred ? nil : settings
        var tags = Set<String>()
        draft.tags = tagString.components(separatedBy: CharacterSet(charactersIn: ",，、"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && tags.insert($0).inserted }
        if clearTrust { model.clearTrust(draft.id) }
        model.saveEdits(draft)
    }
}

struct Preferences: View {
    @EnvironmentObject var model: DockModel
    @Environment(\.ink) var ink
    @State private var draft: Library
    @State private var tab = 0
    init(library: Library) { _draft = State(initialValue: library) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SheetTitle(text: "扫描与设置", icon: "gearshape")
            Picker("设置页面", selection: $tab) {
                Text("扫描范围").tag(0)
                Text("浏览与存储").tag(1)
                Text("快捷键").tag(2)
            }.labelsHidden().pickerStyle(.segmented)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch tab {
                    case 0: folders
                    case 1: browser
                    default: keys
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 5).padding(.vertical, 2)
            }.scrollBounceBehavior(.basedOnSize)
            SheetActions(primary: draft.roots != model.library.roots || draft.excluded != model.library.excluded ? "保存并扫描" : "保存设置",
                         disabled: !draft.chromePath.isEmpty && ChromeLocation.executable(draft.chromePath) == nil) {
                model.configure(draft)
            }
        }
        .frame(width: 480, height: 480).padding(24)
    }

    private var folders: some View {
        Group {
            Toggle("每次打开 SiteDock 时更新项目目录", isOn: $draft.scanOnOpen)
            directoryList("扫描文件夹", folders: $draft.roots, adding: "添加目录", empty: "尚未选择扫描范围，仍可手动添加项目。")
            Hint("主目录扫描跳过系统、隐藏、依赖和生成目录。桌面、文稿、下载及公共文件夹需单独添加。移除扫描范围只会隐藏其中的自动发现项。")
            Hairline()
            directoryList("忽略的文件夹", folders: $draft.excluded, adding: "忽略目录", empty: "没有额外忽略的文件夹。")
            if !model.scanSummary.isEmpty { Hint(model.scanSummary) }
            else if let date = model.library.lastScan { Hint("上次扫描于 " + date.formatted()) }
        }
    }
    private func directoryList(_ label: String, folders: Binding<[String]>, adding: String, empty: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(label).font(.system(size: 14, weight: .semibold))
                Spacer()
                Button {
                    model.folderPanel(adding, multiple: true) { urls in
                        for url in urls {
                            let path = url.resolvingSymlinksInPath().path
                            if !folders.wrappedValue.contains(path) { folders.wrappedValue.append(path) }
                        }
                    }
                } label: { Label(adding + "…", systemImage: "plus") }.buttonStyle(ActionStyle(kind: .secondary))
            }
            if folders.wrappedValue.isEmpty { Hint(empty) }
            ForEach(folders.wrappedValue, id: \.self) { folder in
                HStack(spacing: 9) {
                    Image(systemName: folder == NSHomeDirectory() ? "house" : "folder").foregroundStyle(ink.dim)
                    Text(folder == NSHomeDirectory() ? "用户主目录  (\(folder))" : (folder as NSString).abbreviatingWithTildeInPath)
                        .font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle).help(folder)
                    Spacer()
                    GlyphButton("minus.circle", "移除 \(folder)", size: 13) { folders.wrappedValue.removeAll { $0 == folder } }
                }.padding(.leading, 11).padding(.trailing, 3).frame(height: 35)
                    .background(ink.control.color, in: RoundedRectangle(cornerRadius: 7))
            }
        }
    }
    private var browser: some View {
        Group {
            Text("Google Chrome").font(.system(size: 14, weight: .semibold))
            HStack {
                Text(draft.chromePath.isEmpty ? "自动检测本机 Chrome" : draft.chromePath)
                    .lineLimit(1).truncationMode(.middle).help(draft.chromePath)
                Spacer()
                if !draft.chromePath.isEmpty { Button("自动检测") { draft.chromePath = "" }.buttonStyle(ActionStyle(kind: .plain)) }
                Button("选择应用…") { model.chooseChrome { draft.chromePath = $0 } }.buttonStyle(ActionStyle(kind: .secondary))
            }
            if ChromeLocation.executable(draft.chromePath) == nil {
                Text("未找到可用的 Google Chrome.app。").font(.system(size: 12)).foregroundStyle(ink.red)
            } else { Hint("内置预览使用本机 Google Chrome，每个项目单独保存浏览数据。日常 Chrome 的账号、扩展和历史不会自动带入。") }
            Hairline()
            Toggle("在切换或停止项目时保存上次预览图", isOn: $draft.keepSnapshots)
            Hint("预览图可能包含页面中的个人信息。关闭后会保留已有图片，可在每个项目的更多菜单中移除。")
            HStack {
                Button("在访达中查看本地数据") {
                    NSWorkspace.shared.open(model.store.base)
                }.buttonStyle(ActionStyle(kind: .secondary))
                Spacer()
            }
        }
    }
    private var keys: some View {
        VStack(spacing: 12) {
            ForEach([["搜索项目","⌘ K"],["添加项目","⌘ O"],["启动或停止项目","⌘ ↩"],["重新启动项目","⌥ ⌘ R"],
                     ["显示或隐藏日志","⌘ J"],["打开项目设置","⌘ I"],["重新扫描","⇧ ⌘ R"],["编辑预览地址","⌘ L"],
                     ["外部 Chrome","⇧ ⌘ O"],["切换相邻项目","⌥ ⌘ ↑ / ↓"],["隐藏或显示项目目录","⌘ \\"]], id: \.first) { pair in
                HStack { Text(pair[0]); Spacer(); Text(pair[1]).foregroundStyle(ink.dim).monospaced() }
            }
        }
    }
}
