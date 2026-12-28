import SwiftUI
import AppKit
import SiteDockCore

struct Workspace: View {
    @EnvironmentObject var model: DockModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("siteDock.sidebarWidth") private var railWidth = 267.0
    @State private var dragOrigin: CGFloat?
    @State private var logHeight: CGFloat = 196
    @State private var logOrigin: CGFloat?
    private var ink: Ink { Ink(scheme == .dark) }
    var body: some View {
        GeometryReader { bounds in
            HStack(spacing: 0) {
                if model.sidebarVisible {
                    ProjectRail()
                        .frame(width: min(railWidth, max(229, bounds.size.width - 530)))
                    Hairline(vertical: true).overlay {
                        Rectangle().fill(Color.clear).frame(width: 6).contentShape(Rectangle())
                            .onHover { $0 ? NSCursor.resizeLeftRight.push() : NSCursor.pop() }
                            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                .onChanged { value in
                                    if dragOrigin == nil { dragOrigin = railWidth }
                                    railWidth = max(229, min(390, (dragOrigin ?? 267) + value.translation.width))
                                }.onEnded { _ in dragOrigin = nil })
                    }.zIndex(1)
                }
                VStack(spacing: 0) {
                    BrowserBar(browser: model.browser)
                    Hairline()
                    if let error = model.persistentError {
                        Text(error).font(.system(size: 12)).foregroundStyle(ink.red).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(12).background(ink.dangerSurface.color)
                    }
                    Group {
                        if let site = model.selected {
                            if model.status(site.id).url != nil {
                                BrowserContent(browser: model.browser).id(ObjectIdentifier(model.browser))
                            } else {
                                ProjectOverview(site: site).id(site.id)
                            }
                        } else {
                            EmptyWorkspace()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .overlay(alignment: .bottom) {
                        if let notice = model.notice {
                            HStack(spacing: 8) {
                                Image(systemName: "info.circle")
                                Text(notice).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                                Button { model.notice = nil } label: { Image(systemName: "xmark").font(.system(size: 10)) }
                                    .buttonStyle(.plain).accessibilityLabel("关闭通知")
                            }
                            .font(.system(size: 12.5, weight: .medium))
                            .padding(.horizontal, 13).padding(.vertical, 10)
                            .foregroundStyle(ink.bg).background(ink.fg, in: RoundedRectangle(cornerRadius: 9))
                            .padding(.horizontal, 22).padding(.bottom, 14)
                            .transition(.opacity)
                        }
                    }
                    if model.logsVisible, model.selected != nil {
                        Hairline().overlay {
                            Rectangle().fill(Color.clear).frame(height: 7).contentShape(Rectangle())
                                .onHover { $0 ? NSCursor.resizeUpDown.push() : NSCursor.pop() }
                                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { value in
                                    if logOrigin == nil { logOrigin = logHeight }
                                    logHeight = max(112, min(bounds.size.height*0.59, (logOrigin ?? 196) - value.translation.height))
                                }.onEnded { _ in logOrigin = nil })
                        }.zIndex(1)
                        LogDrawer().frame(height: min(logHeight, bounds.size.height*0.59))
                    }
                    Hairline()
                    WorkspaceFooter()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ink.bg)
            }
            .foregroundStyle(ink.fg)
            .font(.system(size: 13))
            .background(ink.bg)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: model.notice != nil)
        }
        .ignoresSafeArea()
        .sheet(item: $model.panel) { panel in
            Group {
                switch panel {
                case .preferences: Preferences(library: model.library)
                case .edit(let id): if let site = model.site(id) { ProjectEditor(site: site) }
                case .trust(let id, let key): if let site = model.site(id) { TrustSheet(site: site, fingerprint: key) }
                }
            }
            .environmentObject(model)
            .environment(\.ink, ink)
            .foregroundStyle(ink.fg)
            .background(ink.bg)
        }
        .tint(ink.accent)
        .environment(\.ink, ink)
        .onAppear { syncAppearance() }
        .onChange(of: scheme) { _,_ in syncAppearance() }
        .onChange(of: reduceMotion) { _,_ in syncAppearance() }
    }
    private func syncAppearance() {
        model.setBrowserAppearance(dark: scheme == .dark, reduceMotion: reduceMotion)
    }
}

struct BrowserBar: View {
    @EnvironmentObject var model: DockModel
    @Environment(\.ink) var ink
    @ObservedObject var browser: ChromePreview
    @FocusState private var editing: Bool
    @State private var location = ""
    var body: some View {
        HStack(spacing: 8) {
            if !model.sidebarVisible { Spacer().frame(width: 70) }
            GlyphButton("sidebar.left", model.sidebarVisible ? "隐藏项目目录  ⌘\\" : "显示项目目录  ⌘\\", size: 15) {
                model.sidebarVisible.toggle()
            }
            if let site = model.selected {
                let state = model.status(site.id)
                if state.url != nil {
                    HStack(spacing: 0) {
                        GlyphButton("chevron.left", "后退  ⌘[", size: 13) { browser.goBack() }.disabled(!browser.canGoBack)
                        GlyphButton("chevron.right", "前进  ⌘]", size: 13) { browser.goForward() }.disabled(!browser.canGoForward)
                        GlyphButton("arrow.clockwise", "刷新预览  ⌘R") { browser.reload() }
                    }
                    address
                    GlyphButton("arrow.up.right.square", "在外部 Google Chrome 中打开  ⇧⌘O", size: 15) {
                        if let url = model.visibleURL { model.openChrome(url) }
                    }
                    Button { model.stop(site.id) } label: {
                        Label("停止", systemImage: "stop.fill").imageScale(.small)
                    }.buttonStyle(ActionStyle(kind: .stop)).help("停止项目  ⌘↩")
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "folder").font(.system(size: 13))
                        Text(site.abbreviatedPath).font(.system(size: 12, weight: .medium))
                            .lineLimit(1).truncationMode(.middle)
                    }.help(site.path).foregroundStyle(ink.dim)
                    Spacer(minLength: 10)
                    if !site.archived {
                        GlyphButton(site.favorite ? "star.fill" : "star", site.favorite ? "取消收藏" : "收藏项目",
                                    active: site.favorite) { model.toggleFavorite(site) }
                    }
                    GlyphButton("folder", "在访达中显示  ⇧⌘F") { model.reveal(site) }
                }
                Menu { ProjectActions(site: site) } label: {
                    Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold))
                        .frame(width: 24, height: 25).contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("更多项目操作").accessibilityLabel("更多项目操作")
            } else {
                Text("SiteDock").font(.system(size: 13, weight: .semibold))
                Spacer()
            }
        }
        .padding(.horizontal, 14).frame(height: 48)
        .background(WindowGrab())
        .onChange(of: browser.address) { _, value in if !editing { location = value } }
        .onChange(of: editing) { _, isEditing in if !isEditing { location = browser.address } }
        .onChange(of: model.addressFocus) { _, _ in if model.visibleURL != nil { editing = true } }
    }
    private var address: some View {
        HStack(spacing: 7) {
            if browser.loading && browser.error == nil {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "globe").font(.system(size: 12)).foregroundStyle(ink.dim)
            }
            TextField("项目地址", text: $location)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($editing)
                .onSubmit { browser.visit(location); editing = false }
                .onExitCommand { location = browser.address; editing = false }
                .onAppear { location = browser.address }
                .help("输入当前项目下的地址或 / 路径  ⌘L")
            Button {
                if let address = model.visibleURL { model.copy(address.absoluteString, message: "已复制预览地址。") }
            } label: { Image(systemName: "doc.on.doc").font(.system(size: 12)).foregroundStyle(ink.dim) }
            .buttonStyle(.plain).help("复制预览地址").accessibilityLabel("复制预览地址")
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity).frame(height: 29)
        .background(ink.control.color, in: RoundedRectangle(cornerRadius: 8))
        .overlay { if editing { RoundedRectangle(cornerRadius: 8).strokeBorder(ink.accent,lineWidth: 1.5) } }
    }
}

struct BrowserContent: View {
    @ObservedObject var browser: ChromePreview
    @EnvironmentObject var model: DockModel
    @Environment(\.ink) var ink
    var body: some View {
        ZStack {
            PreviewSurface(browser: browser)
            if let error = browser.error {
                VStack(spacing: 15) {
                    Image(systemName: "macwindow.badge.plus").font(.system(size: 33, weight: .light)).foregroundStyle(ink.dim)
                    Text("暂时无法预览").font(.system(size: 18, weight: .semibold))
                    Text(error).multilineTextAlignment(.center).foregroundStyle(ink.dim).frame(maxWidth: 390)
                    HStack {
                        Button("重新连接") { model.reconnectPreview() }.buttonStyle(ActionStyle(kind: .main))
                        Button("检查设置") { model.panel = .preferences }.buttonStyle(ActionStyle(kind: .secondary))
                        Button("查看日志") { model.logsVisible = true }.buttonStyle(ActionStyle(kind: .secondary))
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).background(ink.bg)
            } else if !browser.hasFrame {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 9) {
                        ProgressView().controlSize(.small)
                        Text("正在连接本机 Chrome…").foregroundStyle(ink.dim)
                    }
                    RoundedRectangle(cornerRadius: 5).fill(ink.control.color).frame(width: 178, height: 16)
                    ForEach(0..<3, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 4).fill(ink.control.color).frame(maxWidth: i == 2 ? 210 : 350).frame(height: 8)
                    }
                }.padding(36).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(ink.bg)
            }
        }
    }
}

struct WorkspaceFooter: View {
    @EnvironmentObject var model: DockModel
    @Environment(\.ink) var ink
    var body: some View {
        HStack(spacing: 14) {
            if let site = model.selected {
                let state = model.status(site.id)
                StatusMark(state: state)
                if let port = state.url?.port {
                    Text(":\(String(port))").font(.system(size: 11.5, design: .monospaced))
                    if !model.sidebarVisible { Text(site.shortName).lineLimit(1).font(.system(size: 12,weight: .medium)) }
                } else {
                    Text(site.detection.framework).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                }
                Spacer(minLength: 4)
                if state.url != nil {
                    GlyphButton("camera", "保存当前预览图", size: 13) { model.savePreview() }
                    GlyphButton("arrow.triangle.2.circlepath", "重新启动项目  ⌥⌘R", size: 13) { model.restart(site) }
                }
                Button { model.logsVisible.toggle() } label: {
                    Label("日志", systemImage: "terminal").labelStyle(CompactLabel(gap: 5))
                        .foregroundStyle(model.logsVisible ? ink.accent : ink.dim)
                        .padding(.vertical, 6).contentShape(Rectangle())
                }.buttonStyle(.plain).help("显示或隐藏启动日志  ⌘J")
                Button { model.edit(site) } label: {
                    Label("项目设置", systemImage: "slider.horizontal.3").labelStyle(CompactLabel(gap: 5))
                        .padding(.vertical, 6).contentShape(Rectangle())
                }.buttonStyle(.plain).help("名称、备注与启动命令  ⌘I")
            } else {
                Text(model.scanActive ? model.scanDetail : "本地项目库")
                Spacer()
            }
        }
        .font(.system(size: 12, weight: .regular))
        .foregroundStyle(ink.dim)
        .padding(.horizontal, 16)
        .frame(height: 34)
        .background(ink.bg)
    }
}

private struct LogDrawer: View {
    @EnvironmentObject var model: DockModel
    @Environment(\.ink) var ink
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "terminal")
                Text("运行日志").fontWeight(.semibold)
                if let site = model.selected { Text(site.shortName).lineLimit(1).foregroundStyle(ink.dim) }
                Spacer()
                GlyphButton("doc.on.doc", "复制日志", size: 12) { model.copy(model.selectedLog, message: "已复制当前日志。") }
                    .disabled(model.selectedLog.isEmpty)
                GlyphButton("trash", "清空日志", size: 12) { model.clearLog() }
                    .disabled(model.selectedLog.isEmpty)
                GlyphButton("xmark", "关闭日志", size: 11) { model.logsVisible = false }
            }.font(.system(size: 12)).padding(.leading, 17).padding(.trailing, 10).frame(height: 35)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if model.selectedLog.isEmpty {
                            Text("启动后会在这里显示服务输出。").foregroundStyle(ink.dim).font(.system(size: 12))
                        } else {
                            Text(verbatim: model.selectedLog).font(.system(size: 11.8, design: .monospaced))
                                .lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                        Color.clear.frame(height: 4).id("end")
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.bottom, 6)
                }
                .onChange(of: model.logVersion) { _, _ in proxy.scrollTo("end") }
                .onAppear { proxy.scrollTo("end") }
            }
        }.background(ink.sidebar)
    }
}

private struct EmptyWorkspace: View {
    @EnvironmentObject var model: DockModel
    @Environment(\.ink) var ink
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: model.scanActive ? "doc.text.magnifyingglass" : model.shelf == .all ? "folder.badge.plus" : model.shelf.icon)
                .font(.system(size: 41, weight: .light)).foregroundStyle(ink.accent).padding(.bottom, 3)
            Text(heading).font(.system(size: 21, weight: .semibold))
            Text(message).font(.system(size: 13)).foregroundStyle(ink.dim)
                .multilineTextAlignment(.center).lineSpacing(4).frame(maxWidth: 340)
            HStack(spacing: 10) {
                if model.scanActive {
                    Button("取消扫描") { model.cancelScan() }.buttonStyle(ActionStyle(kind: .secondary))
                } else if model.shelf == .all {
                    Button("添加项目") { model.chooseProject() }.buttonStyle(ActionStyle(kind: .main, large: true))
                    Button("设置扫描范围") { model.panel = .preferences }.buttonStyle(ActionStyle(kind: .secondary, large: true))
                } else {
                    Button("查看全部项目") { model.chooseShelf(.all) }.buttonStyle(ActionStyle(kind: .main, large: true))
                }
            }.padding(.top, 5)
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    var heading: String {
        if model.scanActive { return "正在查找本地网站" }
        switch model.shelf {
        case .all: return "把本地网站加入 SiteDock"
        case .running: return "没有正在运行的项目"
        case .favorites: return "还没有收藏项目"
        case .rediscover: return "最近都看过了"
        case .archive: return "归档中没有项目"
        }
    }
    var message: String {
        if model.scanActive { return model.scanDetail }
        switch model.shelf {
        case .all: return "拖入一个项目文件夹，或选择要扫描的开发目录。扫描只会读取项目特征，不会启动服务。"
        case .running: return "从项目目录启动网站后，可以在这里来回切换。"
        case .favorites: return "在项目名的右键菜单中选择「收藏项目」，下次就能快速找到。"
        case .rediscover: return "从未在这里打开，或超过 14 天没用过的项目会列在这里。"
        case .archive: return "右键归档后，项目会移到这里，源文件仍留在原处。"
        }
    }
}
