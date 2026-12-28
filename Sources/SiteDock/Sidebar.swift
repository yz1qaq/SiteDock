import SwiftUI
import AppKit
import SiteDockCore

struct ProjectRail: View {
    @EnvironmentObject var model: DockModel
    @Environment(\.ink) var ink
    @FocusState private var searching: Bool
    @State private var isDropping = false
    @State private var rowCursor: UUID?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                Spacer().frame(width: 78)
                Text("SiteDock").font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 1)
                GlyphButton(model.scanActive ? "xmark" : "arrow.triangle.2.circlepath",
                            model.scanActive ? "取消扫描" : "重新扫描  ⇧⌘R", size: 14) {
                    if model.scanActive { model.cancelScan() } else { model.scan() }
                }
                GlyphButton("plus", "添加项目  ⌘O", size: 15) { model.chooseProject() }
            }
            .padding(.trailing, 11)
            .frame(height: 48)
            .background(WindowGrab())
            searchBar
                .padding(.horizontal, 13)
                .padding(.bottom, 12)
            filters
                .padding(.horizontal, 9)
            Hairline().padding(.horizontal, 14).padding(.vertical, 10)
            listTitle
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
            list
            footer
        }
        .background(ink.sidebar)
        .overlay {
            if isDropping {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(ink.bg.opacity(0.94))
                    RoundedRectangle(cornerRadius: 10).strokeBorder(ink.accent, style: StrokeStyle(lineWidth: 1.5, dash: [6,5]))
                    Label("松开以添加项目", systemImage: "folder.badge.plus").font(.headline)
                }.padding(10)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            for url in urls where url.isFileURL { model.addFolder(url) }
            return true
        } isTargeted: { isDropping = $0 }
        .onChange(of: model.searchFocus) { _, _ in searching = true }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .medium)).foregroundStyle(ink.dim)
            TextField("", text: $model.query, prompt: Text("搜索项目").foregroundColor(ink.faint))
                .textFieldStyle(.plain).font(.system(size: 13)).focused($searching)
                .accessibilityLabel("搜索项目、路径、标签和端口")
                .onSubmit {
                    if let first = (model.displayed.first { $0.id == rowCursor } ?? model.displayed.first) { model.select(first.id); searching = false }
                }
                .onExitCommand {
                    if model.query.isEmpty { searching = false } else { model.query = "" }
                }
                .onKeyPress(.downArrow) { advanceCursor(1); return .handled }
                .onKeyPress(.upArrow) { advanceCursor(-1); return .handled }
            if !model.query.isEmpty {
                Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(ink.faint) }
                    .buttonStyle(.plain).accessibilityLabel("清除搜索")
            } else {
                Text("⌘K").font(.system(size: 11, weight: .medium)).foregroundStyle(ink.faint)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 32)
        .background(ink.field.color, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(searching ? ink.accent : ink.separator, lineWidth: searching ? 1.5 : 0.75))
        .onChange(of: model.query) { _, value in rowCursor = value.isEmpty ? nil : model.displayed.first?.id }
    }

    private func advanceCursor(_ step: Int) {
        let items = model.displayed
        guard !items.isEmpty else { return }
        let index = items.firstIndex { $0.id == (rowCursor ?? model.selection) } ?? -1
        rowCursor = items[min(max(0, index + step), items.count-1)].id
    }

    private var filters: some View {
        VStack(spacing: 2) {
            ForEach([Shelf.all, .running, .favorites, .rediscover], id: \.self) { category in
                FilterRow(category: category, count: model.count(category), isCurrent: model.shelf == category) {
                    model.chooseShelf(category)
                }
            }
        }
    }

    private var listTitle: some View {
        HStack(spacing: 7) {
            Text(model.query.isEmpty ? (model.shelf == .all ? "项目目录" : model.shelf.rawValue) : "搜索结果")
                .font(.system(size: 12, weight: .semibold))
            if !model.query.isEmpty { Text("\(model.displayed.count)").font(.system(size: 11, design: .rounded)) }
            if model.shelf == .rediscover {
                Image(systemName: "info.circle").font(.system(size: 11)).help("从未在 SiteDock 打开，或 14 天以上没有使用的项目。")
            }
            Spacer()
            Menu {
                Button { model.library.sortByName = false; model.save() } label: {
                    Label("按最近使用和修改时间", systemImage: !model.library.sortByName ? "checkmark" : "clock")
                }
                Button { model.library.sortByName = true; model.save() } label: {
                    Label("按项目名称", systemImage: model.library.sortByName ? "checkmark" : "textformat.abc")
                }
                Divider()
                Button { model.chooseShelf(.archive) } label: { Label("已归档 (\(model.count(.archive)))", systemImage: "archivebox") }
            } label: { Image(systemName: "arrow.up.arrow.down").font(.system(size: 11, weight: .medium)).frame(width: 20, height: 18) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("排序与归档").accessibilityLabel("排序与归档")
        }
        .foregroundStyle(ink.dim)
    }

    private var list: some View {
        let items = model.displayed
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if items.isEmpty {
                        if model.scanActive {
                            ForEach(0..<6, id: \.self) { i in
                                HStack(spacing: 10) {
                                    RoundedRectangle(cornerRadius: 8).fill(ink.hover.color).frame(width: 31, height: 31)
                                    VStack(alignment: .leading, spacing: 7) {
                                        Capsule().fill(ink.hover.color).frame(width: CGFloat(78 + i%3*30), height: 9)
                                        Capsule().fill(ink.hover.color).frame(width: 112, height: 6)
                                    }
                                    Spacer()
                                }.padding(9)
                            }
                        } else { empty }
                    }
                    ForEach(items) { item in
                        SiteRow(site: item, selected: item.id == model.selection,
                                highlighted: searching && rowCursor == item.id)
                        .id(item.id)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
            .onAppear { if let id = model.selection { proxy.scrollTo(id, anchor: .center) } }
            .onChange(of: model.selection) { _, id in if let id { proxy.scrollTo(id) } }
            .onChange(of: rowCursor) { _, id in if let id { proxy.scrollTo(id) } }
            .onChange(of: model.shelf) { _, _ in if let first = items.first { proxy.scrollTo(first.id, anchor: .top) } }
        }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Text(model.query.isEmpty ? "这里还没有项目" : "没找到匹配的项目")
                .font(.system(size: 12.5, weight: .medium))
            if !model.query.isEmpty {
                Button("清除搜索") { model.query = "" }.buttonStyle(ActionStyle(kind: .secondary))
            } else if model.shelf != .all {
                Button("查看全部项目") { model.chooseShelf(.all) }.buttonStyle(ActionStyle(kind: .secondary))
            } else {
                Button("添加项目") { model.chooseProject() }.buttonStyle(ActionStyle(kind: .secondary))
            }
        }.padding(.top, 32).foregroundStyle(ink.dim)
    }
    private var footer: some View {
        VStack(spacing: 0) {
            if model.scanActive {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.mini)
                    Text(model.scanDetail).lineLimit(1).font(.system(size: 11))
                    Spacer(minLength: 0)
                }.padding(.vertical, 6).padding(.horizontal, 14).foregroundStyle(ink.dim)
            }
            Hairline()
            HStack(spacing: 7) {
                Button { model.panel = .preferences } label: {
                    Label("扫描与设置", systemImage: "gearshape")
                        .font(.system(size: 12.5, weight: .medium)).labelStyle(CompactLabel(gap: 7))
                        .foregroundStyle(ink.dim).padding(.vertical, 8).contentShape(Rectangle())
                }.buttonStyle(.plain).help("扫描与设置  ⌘,")
                Spacer()
                GlyphButton("archivebox", "已归档的项目", size: 13, active: model.shelf == .archive) { model.chooseShelf(.archive) }
            }.padding(.leading, 18).padding(.trailing, 11).frame(height: 44)
        }
    }
}

private struct FilterRow: View {
    @Environment(\.ink) var ink
    @State var hovering = false
    let category: Shelf
    let count: Int
    let isCurrent: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: category.icon)
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 18)
                    .foregroundStyle(category == .running && count > 0 ? ink.green : ink.dim)
                Text(category.rawValue).font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
                Spacer()
                Text("\(count)").font(.system(size: 11.5, weight: .medium, design: .rounded)).monospacedDigit()
                    .foregroundStyle(ink.dim)
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background(isCurrent ? ink.hover.color : hovering ? ink.hover.color.opacity(0.56) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
        .help(category == .rediscover ? "从未在 SiteDock 中打开，或已超过 14 天未使用" : category.rawValue)
    }
}

private struct SiteRow: View {
    @EnvironmentObject var model: DockModel
    @Environment(\.ink) var ink
    @State private var hover = false
    let site: Site
    let selected: Bool
    let highlighted: Bool

    private var secondary: String {
        if model.missingSites.contains(site.id) { return "找不到原文件夹" }
        if let port = model.status(site.id).url?.port { return "运行中 · \(port)" }
        if model.status(site.id) != .idle { return model.status(site.id).name }
        if model.shelf == .rediscover {
            return site.lastOpened.map { "上次使用 · " + ago($0) } ?? "未在 SiteDock 中打开"
        }
        return String(site.abbreviatedPath.dropFirst(site.abbreviatedPath.hasPrefix("~/") ? 2 : 0))
    }
    var body: some View {
        let state = model.status(site.id)
        HStack(spacing: 0) {
            Button { model.select(site.id) } label: {
                HStack(spacing: 10) {
                    SiteIcon(site: site, size: 31)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.rowTitle(site)).font(.system(size: 13, weight: selected ? .semibold : .medium)).lineLimit(1)
                        Text(secondary).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(model.missingSites.contains(site.id) ? ink.red : ink.status(state))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, 10).frame(height: 49).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityLabel(site.title + "，" + secondary)
            Group {
                if hover && !site.archived {
                    Button { model.toggle(site) } label: {
                        Image(systemName: state.active ? "stop.fill" : "play.fill").font(.system(size: 11))
                            .foregroundStyle(state.active ? ink.red : ink.fg)
                            .frame(width: 25, height: 25)
                            .background(ink.field.color, in: Circle()).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(state == .stopping)
                    .help(state.active ? "停止项目" : "启动并预览")
                    .accessibilityLabel(state.active ? "停止项目" : "启动并预览")
                } else if state.url != nil {
                    Circle().fill(ink.green).frame(width: 7, height: 7)
                } else if state == .starting || state == .stopping {
                    ProgressView().controlSize(.small)
                } else if state.message != nil || model.missingSites.contains(site.id) {
                    Image(systemName: "exclamationmark.circle").font(.system(size: 13)).foregroundStyle(ink.red)
                } else if site.favorite {
                    Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(ink.accent)
                } else { Color.clear }
            }.frame(width: 32, height: 29).padding(.trailing, 3)
        }
        .background(selected ? ink.selection.color : (hover || highlighted ? ink.hover.color : Color.clear),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(highlighted ? ink.accent : Color.clear, lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .help(site.title + "\n" + site.abbreviatedPath)
        .contextMenu { ProjectActions(site: site) }
    }
}

struct ProjectActions: View {
    @EnvironmentObject var model: DockModel
    let site: Site
    var body: some View {
        let state = model.status(site.id)
        if !site.archived {
            Button { model.toggle(site) } label: {
                Label(state.active ? "停止项目" : "启动并预览", systemImage: state.active ? "stop.fill" : "play.fill")
            }.disabled(state == .stopping)
            if let url = state.url {
                Button { model.restart(site) } label: { Label("重新启动", systemImage: "arrow.clockwise") }
                Button { model.openChrome(url) } label: { Label("在 Chrome 中打开", systemImage: "arrow.up.right.square") }
            }
            Button { model.toggleFavorite(site) } label: {
                Label(site.favorite ? "取消收藏" : "收藏项目", systemImage: site.favorite ? "star.slash" : "star")
            }
            Divider()
        }
        Button { model.edit(site) } label: { Label("项目设置…", systemImage: "slider.horizontal.3") }
        Button { model.reveal(site) } label: { Label("在访达中显示", systemImage: "folder") }
        if let editor = model.editorURL() {
            Button { model.openFolder(site, with: editor) } label: {
                Label("用 \(editor.deletingPathExtension().lastPathComponent) 打开", systemImage: "chevron.left.forwardslash.chevron.right")
            }
        }
        Button { model.copy(site.path, message: "已复制项目路径。") } label: { Label("复制项目路径", systemImage: "doc.on.doc") }
        Divider()
        if site.snapshotDate != nil {
            Button { model.removeSnapshot(site.id) } label: { Label("移除上次预览图", systemImage: "photo.badge.minus") }
        }
        Button { model.archive(site) } label: {
            Label(site.archived ? "恢复项目" : "归档项目", systemImage: site.archived ? "arrow.uturn.backward" : "archivebox")
        }.disabled(state.active)
    }
}
