import SwiftUI
import SiteDockCore

struct ProjectOverview: View {
    @EnvironmentObject var model: DockModel
    @Environment(\.ink) var ink
    let site: Site
    var status: RunStatus { model.status(site.id) }
    var missing: Bool { model.missingSites.contains(site.id) }
    var needsSetup: Bool { site.launch.validationMessage != nil }
    var hasSnapshot: Bool { model.currentImage != nil && site.snapshotDate != nil && status.message == nil }
    private var evidence: String {
        if site.settings != nil { return "使用自定义启动设置" }
        if !site.detection.reason.isEmpty { return site.detection.reason }
        return "使用项目默认设置"
    }
    var body: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing: 0) {
                    if hasSnapshot, let image = model.currentImage, let date = site.snapshotDate {
                        recent(image: image, date: date, space: space.size)
                    } else {
                        details(compact: space.size.height < 510)
                    }
                }.frame(maxWidth: .infinity)
                    .frame(minHeight: max(1, space.size.height-2))
            }.scrollBounceBehavior(.basedOnSize)
        }
    }

    private func details(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 18 : 27) {
            HStack(alignment: .center, spacing: 18) {
                SiteIcon(site: site, size: compact ? 56 : 68)
                VStack(alignment: .leading, spacing: 5) {
                    Text(site.shortName)
                        .font(.system(size: compact ? 22 : 26, weight: .semibold))
                        .lineLimit(2).truncationMode(.middle).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled).help(site.title)
                    if !site.subtitle.isEmpty {
                        Text(site.subtitle).font(.system(size: 14)).foregroundStyle(ink.dim).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true).help(site.subtitle)
                    } else {
                        Text(site.folder).font(.system(size: 13, design: .monospaced)).foregroundStyle(ink.dim)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if !site.tags.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(site.tags.prefix(4)), id: \.self) { tag in
                        Text(tag).font(.system(size: 11.5, weight: .medium)).foregroundStyle(ink.dim)
                            .lineLimit(1).padding(.horizontal, 8).padding(.vertical, 4)
                            .background(ink.control.color, in: RoundedRectangle(cornerRadius: 5))
                    }
                }
            }
            VStack(spacing: compact ? 12 : 16) {
                Hairline().padding(.bottom, 2)
                DetailLine(icon: "square.stack.3d.up", label: "项目类型") {
                    Text(site.launch.isStatic ? "静态网页" : site.detection.framework).lineLimit(1)
                    if let port = site.launch.port {
                        Text("·").foregroundStyle(ink.faint)
                        Text("端口 \(String(port))").monospacedDigit().lineLimit(1)
                    } else { Text("·  自动端口").foregroundStyle(ink.dim) }
                }
                DetailLine(icon: "terminal", label: "启动方式") {
                    if site.launch.isStatic {
                        Text("内置静态服务器")
                    } else if site.launch.command.isEmpty {
                        Text("待设置命令").foregroundStyle(ink.accent)
                    } else {
                        let command = site.launch.command.replacingOccurrences(of: "{port}", with: site.launch.port.map(String.init) ?? "{port}")
                        Text(command).font(.system(size: 12.4, design: .monospaced))
                            .lineLimit(1).truncationMode(.middle).help(command).textSelection(.enabled)
                    }
                }
                if let api = site.launch.backend {
                    DetailLine(icon: "server.rack", label: "后端服务") {
                        Text("联动启动 · 端口 " + String(api.port)).lineLimit(1)
                    }
                }
                DetailLine(icon: "clock", label: "最近使用") {
                    if let last = site.lastOpened {
                        Text(ago(last)).help(last.formatted())
                    } else { Text("尚未在 SiteDock 中打开") }
                }
                if let modified = site.detection.modified {
                    DetailLine(icon: "calendar", label: "入口更新") {
                        Text(modified.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).year().month().day()))
                            .help("按本次识别的入口文件计算")
                    }
                }
                Hairline().padding(.top, 2)
            }
            if let info = issue {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: status.message != nil || missing ? "exclamationmark.circle" : "info.circle")
                        .font(.system(size: 13, weight: .medium)).padding(.top, 2)
                    Text(info).font(.system(size: 12.5)).lineSpacing(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }.foregroundStyle(status.message != nil || missing ? ink.red : ink.dim)
            }
            actions
        }
        .frame(maxWidth: 440, alignment: .leading)
        .padding(.horizontal, 40)
        .padding(.vertical, compact ? 22 : 36)
    }

    private var issue: String? {
        if missing { return "原文件夹已经移动。请在项目设置中选择新的位置。" }
        if site.archived { return "项目已归档，原文件仍保留在本机。" }
        if let message = status.message { return message }
        if status == .starting { return "正在等待本地网页响应，启动输出可在日志中查看。" }
        if model.pausedSites.contains(site.id) { return "本次扫描没有识别出原入口。已保留原来的设置，请检查后再启动。" }
        if site.settings == nil, needsSetup || evidence.contains("后端") || evidence.contains("需要") || evidence.contains("依赖") || evidence.contains("构建") {
            return evidence
        }
        return nil
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 11) {
            if site.archived {
                Button { model.archive(site) } label: { Label("恢复项目", systemImage: "arrow.uturn.backward") }
                    .buttonStyle(ActionStyle(kind: .main, large: true))
            } else if missing || needsSetup {
                Button { model.edit(site) } label: {
                    Label(missing ? "重新定位" : "设置启动方式", systemImage: "slider.horizontal.3")
                }.buttonStyle(ActionStyle(kind: .main, large: true))
            } else if status.active {
                Button { model.stop(site.id) } label: {
                    if status == .stopping { Text("正在停止…") } else { Label("取消启动", systemImage: "stop.fill").imageScale(.small) }
                }.buttonStyle(ActionStyle(kind: .stop, large: true)).disabled(status == .stopping)
                Button("查看日志") { model.logsVisible = true }.buttonStyle(ActionStyle(kind: .secondary, large: true))
            } else {
                if let message = status.message, !message.hasPrefix("后端"), message.contains("端口"), site.launch.port != nil,
                   (site.launch.command.contains("{port}") || site.launch.isStatic || site.launch.command.hasPrefix("make ")) {
                    Button { model.useAutomaticPort(site) } label: { Label("改用空闲端口", systemImage: "arrow.triangle.2.circlepath") }
                        .buttonStyle(ActionStyle(kind: .main, large: true))
                } else {
                    Button { model.start(site) } label: {
                        Label(status.message == nil ? "启动并预览" : "重新启动", systemImage: "play.fill").imageScale(.small)
                    }.buttonStyle(ActionStyle(kind: .main, large: true)).help("启动并预览  ⌘↩")
                }
                if status.message != nil {
                    Button("查看日志") { model.logsVisible = true }.buttonStyle(ActionStyle(kind: .secondary, large: true))
                } else {
                    Button { model.edit(site) } label: { Label("编辑项目", systemImage: "square.and.pencil").imageScale(.small) }
                        .buttonStyle(ActionStyle(kind: .secondary, large: true))
                }
            }
        }
    }

    private func recent(image: NSImage, date: Date, space: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 19) {
            HStack(spacing: 13) {
                SiteIcon(site: site, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(site.shortName).font(.system(size: 19, weight: .semibold)).lineLimit(1)
                    Text(site.subtitle.isEmpty ? site.folder : site.subtitle)
                        .font(.system(size: 12)).foregroundStyle(ink.dim).lineLimit(1)
                }
                Spacer()
                if site.archived {
                    Button("恢复项目") { model.archive(site) }.buttonStyle(ActionStyle(kind: .main))
                } else if missing || needsSetup {
                    Button("项目设置") { model.edit(site) }.buttonStyle(ActionStyle(kind: .main))
                } else {
                    Button { model.toggle(site) } label: {
                        Label(status.active ? "取消启动" : "启动并预览", systemImage: status.active ? "stop.fill" : "play.fill")
                            .imageScale(.small)
                    }.buttonStyle(ActionStyle(kind: status.active ? .stop : .main)).disabled(status == .stopping)
                }
            }
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "photo").font(.system(size: 12))
                    Text("上次预览图").fontWeight(.medium)
                    Text("·  " + ago(date)).help(date.formatted())
                    Spacer()
                    Text("静态画面").font(.system(size: 11))
                }
                .font(.system(size: 12)).foregroundStyle(ink.dim)
                .frame(height: 33).padding(.horizontal, 13).background(ink.control.color)
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: max(145,space.height-212))
                    .background(ink.sidebar).accessibilityLabel("上次保存的网页快照")
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(ink.separator, lineWidth: 0.8))
            if let info = issue { Text(info).foregroundStyle(ink.dim).font(.system(size: 12)) }
        }.frame(maxWidth: min(space.width - 64, 1080)).padding(.vertical, 28)
    }
}

private struct DetailLine<Content: View>: View {
    @Environment(\.ink) var ink
    let icon: String
    let label: String
    @ViewBuilder var content: () -> Content
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 13)).frame(width: 17).foregroundStyle(ink.dim)
            Text(label).frame(width: 83, alignment: .leading).foregroundStyle(ink.dim)
            HStack(spacing: 7) { content() }.frame(maxWidth: .infinity, alignment: .leading)
        }.font(.system(size: 13)).frame(minHeight: 18)
    }
}
