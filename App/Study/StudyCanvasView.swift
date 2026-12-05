import StudyKit
import SwiftData
import SwiftUI

struct StudyCanvasesView: View {
    @Environment(\.modelContext) private var context
    @Environment(ToastCenter.self) private var toasts
    @Environment(AppNavigation.self) private var navigation
    /// 从别的页面要求打开的画布（"加入画布"后打开、会话页"回到画布"）。
    @State private var opened: StudyCanvas?
    @State private var focusItemID: UUID?
    @Query(sort: \StudyCanvas.updatedAt, order: .reverse) private var canvases: [StudyCanvas]
    @State private var title = ""
    @State private var creating = false
    @State private var errorText: String?
    private var visible: [StudyCanvas] { canvases.filter { !toasts.isHidden($0) } }

    var body: some View {
        List {
            ForEach(visible) { canvas in
                NavigationLink { StudyCanvasView(canvas: canvas) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(canvas.title).font(.headline)
                        Text("\(canvas.sortedItems.count) 份内容 · \(canvas.updatedAt.formatted(.relative(presentation: .named)))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { offsets in
                let removed = offsets.map { visible[$0] }
                toasts.delete(removed, scope: .canvases) {
                    for canvas in removed { context.delete(canvas) }; save()
                }
            }
        }
        .overlay { if visible.isEmpty { ContentUnavailableView("建立一个专题空间", systemImage: "rectangle.3.group", description: Text("把原题、图表、知识卡和手写放在一起。")) } }
        .toastBar(.canvases)
        .navigationTitle("学习画布")
        .toolbar { Button("新建画布", systemImage: "plus") { title = ""; creating = true } }
        .alert("新建画布", isPresented: $creating) {
            TextField("专题名称", text: $title)
            Button("取消", role: .cancel) {}
            Button("创建") {
                let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                context.insert(StudyCanvas(title: name.isEmpty ? "学习画布" : name)); save()
            }
        }
        .navigationDestination(item: $opened) { StudyCanvasView(canvas: $0, focusItemID: focusItemID) }
        .onAppear(perform: openFocusedCanvas)
        .onChange(of: navigation.canvasFocus) { openFocusedCanvas() }
        .studyError($errorText)
    }

    private func openFocusedCanvas() {
        guard let focus = navigation.canvasFocus else { return }
        navigation.canvasFocus = nil
        let id = focus.canvasID
        guard let canvas = try? context.fetch(FetchDescriptor<StudyCanvas>(predicate: #Predicate { $0.id == id })).first,
              !toasts.isHidden(canvas) else {
            errorText = "这张画布已经删除了。"
            return
        }
        focusItemID = focus.itemID
        opened = canvas
    }

    private func save() {
        do { try context.save() } catch { errorText = ChatErrorDescription.describe(error) }
    }
}

private enum CanvasSheet: Identifiable {
    case material, text(CanvasItem?), drawing(CanvasItem?), ask, source(StudyReference), preview(CanvasItem), conversations
    var id: String {
        switch self {
        case .material: "material"
        case .conversations: "conversations"
        case let .text(item): "text-\(item?.id.uuidString ?? "new")"
        case let .drawing(item): "drawing-\(item?.id.uuidString ?? "new")"
        case .ask: "ask"
        case let .source(ref): "source-\(ref.id)"
        case let .preview(item): "preview-\(item.id)"
        }
    }
}

/// 画布的两种模式（第十七版）：整理时摆卡片、连线、提问；书写时在整张画布上写，不能平移缩放。
private enum CanvasMode: Hashable {
    case arrange, write
}

/// 双指缩放开始时的缩放和偏移。
private struct ZoomStart {
    var zoom: Double
    var offset: MapPoint
}

struct StudyCanvasView: View {
    @Bindable var canvas: StudyCanvas
    /// 打开时移到视野中间的卡片。
    var focusItemID: UUID?
    @Environment(\.modelContext) private var context
    @Environment(ToastCenter.self) private var toasts
    @Environment(AppNavigation.self) private var navigation
    @State private var selection: Set<UUID> = []
    @State private var selecting = false
    /// 激活的卡片：正文可以操作（做测验、拖坐标图）。其他卡整张都能拖（第十七版）。
    @State private var active: UUID?
    @State private var box: CGRect?
    @State private var panStart: MapPoint?
    @State private var zoomStart: ZoomStart?
    @State private var sheet: CanvasSheet?
    @State private var errorText: String?
    @State private var renaming = false
    @State private var name = ""
    @State private var viewSize = CGSize.zero
    @State private var mode = CanvasMode.arrange
    @State private var inkController: CanvasInkController?
    /// 笔迹每改一次加一，手写层按它重新渲染。
    @State private var inkVersion = 0
    /// 正在连线：从这张卡出发，点另一张卡完成。
    @State private var linkingFrom: UUID?
    /// 正在选标签的连线（刚连好，或点了线上的标签）。
    @State private var editingLink: CanvasLink?
    @State private var customLabelLink: CanvasLink?
    @State private var customLabel = ""
    /// 卡片菜单"删除连线"：列出这张卡的线。
    @State private var linksOf: CanvasItem?
    private var visibleItems: [CanvasItem] { canvas.sortedItems.filter { !toasts.isHidden($0) } }
    private var offset: MapPoint { MapPoint(x: canvas.offsetX, y: canvas.offsetY) }

    var body: some View {
        dialogs(page)
    }

    private var page: some View {
        VStack(spacing: 0) {
            controls
            GeometryReader { proxy in
                canvasArea(proxy)
                    .onChange(of: proxy.size) { viewSize = proxy.size }
            }
        }
        .navigationTitle(canvas.title)
        .toastBar(.canvases)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu {
                Button("已有内容", systemImage: "books.vertical") { sheet = .material }
                Button("文字", systemImage: "text.alignleft") { sheet = .text(nil) }
                Button("手写", systemImage: "pencil.tip") { sheet = .drawing(nil) }
                Divider()
                Button("问答记录", systemImage: "bubble.left.and.text.bubble.right") { sheet = .conversations }
                Button("重命名", systemImage: "pencil") { name = canvas.title; renaming = true }
            } label: { Label("添加内容", systemImage: "plus") }
        }
        .sheet(item: $sheet) { route in
            switch route {
            case .material: StudyMaterialPicker { add($0) }
            case let .text(item): CanvasTextSheet(item: item) { title, text, keepsState in
                if let item {
                    item.title = title; item.content = text
                    if !keepsState { item.componentStateJSON = "" }
                    save()
                } else { add(StudyMaterial(title: title, content: text)) }
            }
            case let .drawing(item):
                HandwritingSheet(onDone: { _ in }, initialDrawing: item?.drawingData, onDrawingDone: { drawing, jpeg in
                    if let item {
                        for image in item.images ?? [] { context.delete(image) }
                        let image = StoredImage(data: jpeg, contentType: "image/jpeg")
                        context.insert(image); image.canvasItem = item
                        item.content = "![](sa-asset:\(image.id.uuidString))"
                        item.drawingData = drawing; save()
                    } else if let item = add(StudyMaterial(title: "手写", content: "", images: [.init(data: jpeg)])) {
                        item.drawingData = drawing; save()
                    }
                })
            case .ask: CanvasAskSheet(canvas: canvas, selected: selection) { answerID in
                selection = []
                focus(on: answerID)
                save()
            }
            case .conversations: CanvasConversationsSheet(canvasID: canvas.id)
            case let .source(reference): StudyReferenceSheet(reference: reference)
            case let .preview(item): CanvasItemSheet(item: item)
            }
        }
        .alert("重命名画布", isPresented: $renaming) {
            TextField("专题名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("保存") {
                let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { canvas.title = name; save() }
            }
        }
        .studyError($errorText)
    }

    /// 画布区域：背景、连线、卡片、手写层。
    private func canvasArea(_ proxy: GeometryProxy) -> some View {
        ZStack(alignment: .topLeading) {
            Color(.systemGroupedBackground)
                .contentShape(Rectangle())
                .onTapGesture { active = nil }
                .gesture(backgroundDrag)
            CanvasLinkLayer(links: visibleLinks, frames: frames, zoom: canvas.zoom, offset: offset, size: proxy.size,
                            onTapLabel: labelTapAction)
            ForEach(visibleItems) { item in
                tile(item, size: proxy.size)
            }
            if mode == .arrange {
                CanvasInkImage(inkData: canvas.inkData, inkVersion: inkVersion, zoom: canvas.zoom, offset: offset, size: proxy.size)
            }
            if let box {
                Rectangle().fill(Color.accentColor.opacity(0.12))
                    .overlay(Rectangle().stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1, dash: [5])))
                    .frame(width: box.width, height: box.height).position(x: box.midX, y: box.midY)
                    .allowsHitTesting(false)
            }
            if visibleItems.isEmpty {
                ContentUnavailableView("添加你的学习内容", systemImage: "plus.rectangle.on.rectangle", description: Text("添加原题、知识卡、会话消息或手写，再拖动卡片自由摆放。"))
                    .frame(width: proxy.size.width, height: proxy.size.height).allowsHitTesting(false)
            }
            if mode == .write, let inkController {
                CanvasInkEditor(controller: inkController, inkData: canvas.inkData, zoom: canvas.zoom, offset: offset,
                                size: proxy.size) { data in
                    canvas.inkData = data
                    inkVersion += 1
                    save()
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .clipped()
        .contentShape(Rectangle())
        .simultaneousGesture(magnify(in: proxy.size), including: mode == .write ? .none : .all)
        .overlay(alignment: .top) { if linkingFrom != nil { linkingBanner } }
        .onAppear {
            viewSize = proxy.size
            StudyCanvasStore.pruneLinks(in: canvas)
            if let focusItemID { focus(on: focusItemID) }
        }
    }

    /// 模式切换和连线相关的弹窗。
    private func dialogs<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: selecting) { if selecting { active = nil; linkingFrom = nil } }
            .onChange(of: mode) { _, newMode in switchMode(to: newMode) }
            .onDisappear { inkController?.hideToolPicker() }
            .confirmationDialog("连线标签", isPresented: Binding(get: { editingLink != nil }, set: { if !$0 { editingLink = nil } }),
                                titleVisibility: .visible, presenting: editingLink) { link in
                ForEach(CanvasLinks.suggestedLabels, id: \.self) { label in
                    Button(label) { setLabel(label, of: link) }
                }
                Button("自定义…") { customLabel = link.label; customLabelLink = link }
                Button("不加标签") { setLabel("", of: link) }
                Button("删除这条线", role: .destructive) { removeLink(link) }
            }
            .alert("自定义标签", isPresented: Binding(get: { customLabelLink != nil }, set: { if !$0 { customLabelLink = nil } })) {
                TextField("例如：推出", text: $customLabel)
                Button("取消", role: .cancel) {}
                Button("保存") { if let link = customLabelLink { setLabel(customLabel, of: link) } }
            }
            .confirmationDialog("删除连线", isPresented: Binding(get: { linksOf != nil }, set: { if !$0 { linksOf = nil } }),
                                titleVisibility: .visible, presenting: linksOf) { item in
                ForEach(canvas.links.filter { $0.fromID == item.id || $0.toID == item.id }) { link in
                    Button("删除与「\(partnerTitle(of: link, for: item))」的连线", role: .destructive) { removeLink(link) }
                }
            }
    }

    private func tile(_ item: CanvasItem, size: CGSize) -> some View {
        let center = screenPoint(MapPoint(x: item.x, y: item.y), in: size)
        let onScreen = isOnScreen(item, size: size)
        return CanvasTile(
            item: item, selected: selection.contains(item.id) || linkingFrom == item.id, selecting: selecting || linkingFrom != nil,
            active: active == item.id,
            detailed: onScreen && canvas.zoom >= CanvasLayout.summaryZoom,
            zoom: canvas.zoom, magnifying: zoomStart != nil,
            onSelect: {
                if let from = linkingFrom { finishLink(from: from, to: item.id) } else { toggle(item.id) }
            },
            onActivate: { active = item.id },
            onOpen: { sheet = .preview(item) },
            onEdit: { sheet = item.drawingData == nil ? .text(item) : .drawing(item) },
            onFollowUp: { openConversation(of: item) },
            onStartLink: { active = nil; linkingFrom = item.id },
            onManageLinks: manageLinksAction(for: item),
            onMoved: { from in moveInk(with: item, from: from); save() },
            onResized: save,
            onDelete: {
                selection.remove(item.id)
                if active == item.id { active = nil }
                toasts.delete([item], scope: .canvases) {
                    context.delete(item)
                    StudyCanvasStore.pruneLinks(in: canvas)
                    save()
                }
            })
            .scaleEffect(canvas.zoom)
            .position(x: center.x, y: center.y)
            .zIndex(active == item.id ? 1 : 0)
    }

    private var controls: some View {
        HStack {
            Picker("模式", selection: $mode) {
                Text("整理").tag(CanvasMode.arrange)
                Text("书写").tag(CanvasMode.write)
            }
            .pickerStyle(.segmented)
            .fixedSize()
            if mode == .arrange {
                Button(selecting ? "完成选择" : "选择", systemImage: "selection.pin.in.out") { selecting.toggle() }
                    .labelStyle(.iconOnly)
                    .accessibilityLabel(selecting ? "完成选择" : "选择")
                Spacer()
                Button("缩小", systemImage: "minus.magnifyingglass") { zoomByButton(1 / 1.2) }.labelStyle(.iconOnly)
                Button("居中") { canvas.offsetX = 0; canvas.offsetY = 0; canvas.zoom = 1; save() }.font(.caption)
                Button("放大", systemImage: "plus.magnifyingglass") { zoomByButton(1.2) }.labelStyle(.iconOnly)
                Button("提问 \(selection.count)", systemImage: "sparkles") { sheet = .ask }.disabled(selection.isEmpty)
            } else {
                Spacer()
                Button("撤销", systemImage: "arrow.uturn.backward") { inkController?.undo() }
                Button("清空手写", systemImage: "trash", role: .destructive) {
                    // 书写层清空后会通过 onChange 把画布上的笔迹也清掉。
                    inkController?.clear()
                }
                .disabled(canvas.inkData == nil)
            }
        }
        .font(.subheadline).padding(.horizontal).padding(.vertical, 10)
    }

    private var labelTapAction: ((CanvasLink) -> Void)? {
        guard mode == .arrange, !selecting else { return nil }
        return { link in editingLink = link }
    }

    private func manageLinksAction(for item: CanvasItem) -> (() -> Void)? {
        guard canvas.links.contains(where: { $0.fromID == item.id || $0.toID == item.id }) else { return nil }
        return { linksOf = item }
    }

    private var linkingBanner: some View {
        HStack(spacing: Theme.Spacing.m) {
            Text("点另一张卡完成连线").font(.callout)
            Button("取消") { linkingFrom = nil }.font(.callout.bold())
        }
        .padding(.horizontal, Theme.Spacing.l).padding(.vertical, Theme.Spacing.s)
        .background(.regularMaterial, in: Capsule())
        .padding(.top, Theme.Spacing.s)
    }

    private func switchMode(to newMode: CanvasMode) {
        active = nil
        selecting = false
        linkingFrom = nil
        if newMode == .write {
            inkController = CanvasInkController()
        } else {
            inkController?.hideToolPicker()
            inkController = nil
        }
    }

    private func finishLink(from: UUID, to: UUID) {
        linkingFrom = nil
        guard from != to else { return }
        let link = CanvasLink(fromID: from, toID: to)
        canvas.links = CanvasLinks.adding(link, to: canvas.links)
        save()
        editingLink = canvas.links.first { $0.fromID == from && $0.toID == to }
    }

    private func setLabel(_ label: String, of link: CanvasLink) {
        var updated = link
        updated.label = label
        canvas.links = CanvasLinks.adding(updated, to: canvas.links)
        save()
    }

    private func removeLink(_ link: CanvasLink) {
        canvas.links = canvas.links.filter { $0.id != link.id }
        save()
    }

    private func partnerTitle(of link: CanvasLink, for item: CanvasItem) -> String {
        let other = link.fromID == item.id ? link.toID : link.fromID
        return canvas.sortedItems.first { $0.id == other }?.title ?? "已删除的卡"
    }

    /// 卡片拖走以后，完全落在它原来范围里的笔迹跟着移过去。
    private func moveInk(with item: CanvasItem, from: MapPoint) {
        let size = item.size
        let old = CanvasRect(center: from, width: size.width, height: size.height)
        if let moved = CanvasInk.moving(canvas.inkData, inside: old, by: MapPoint(x: item.x - from.x, y: item.y - from.y)) {
            canvas.inkData = moved
            inkVersion += 1
        }
    }

    /// 按钮缩放以视图中心为准，中心那一点不动。
    private func zoomByButton(_ factor: Double) {
        let half = MapPoint(x: viewSize.width / 2, y: viewSize.height / 2)
        let result = CanvasLayout.anchoredZoom(anchor: half, viewSize: half * 2, zoom: canvas.zoom, offset: offset,
                                               newZoom: canvas.zoom * factor)
        canvas.zoom = result.zoom; canvas.offsetX = result.offset.x; canvas.offsetY = result.offset.y
        save()
    }

    /// 双指缩放，手指下的那一点不动。缩放时不平移，免得两个手势抢偏移。
    private func magnify(in size: CGSize) -> some Gesture {
        MagnifyGesture().onChanged { value in
            if zoomStart == nil {
                zoomStart = ZoomStart(zoom: canvas.zoom, offset: offset)
                panStart = nil
            }
            guard let start = zoomStart else { return }
            let result = CanvasLayout.anchoredZoom(
                anchor: MapPoint(x: value.startLocation.x, y: value.startLocation.y),
                viewSize: MapPoint(x: size.width, y: size.height),
                zoom: start.zoom, offset: start.offset, newZoom: start.zoom * value.magnification)
            canvas.zoom = result.zoom; canvas.offsetX = result.offset.x; canvas.offsetY = result.offset.y
        }.onEnded { _ in
            zoomStart = nil
            panStart = nil
            save()
        }
    }

    private var backgroundDrag: some Gesture {
        DragGesture(minimumDistance: 4).onChanged { value in
            guard mode == .arrange else { return }
            if selecting {
                box = CGRect(x: min(value.startLocation.x, value.location.x), y: min(value.startLocation.y, value.location.y),
                             width: abs(value.location.x - value.startLocation.x), height: abs(value.location.y - value.startLocation.y))
            } else {
                guard zoomStart == nil else { return }
                if panStart == nil { panStart = MapPoint(x: canvas.offsetX - value.translation.width, y: canvas.offsetY - value.translation.height) }
                canvas.offsetX = (panStart?.x ?? 0) + value.translation.width
                canvas.offsetY = (panStart?.y ?? 0) + value.translation.height
            }
        }.onEnded { value in
            if selecting {
                let origin = MapPoint(x: canvas.offsetX + viewSize.width / 2, y: canvas.offsetY + viewSize.height / 2)
                selection = CanvasSelection.selected(
                    items: visibleItems.map { .init(id: $0.id, center: MapPoint(x: $0.x, y: $0.y), width: $0.size.width, height: $0.size.height) },
                    from: CanvasSelection.world(MapPoint(x: value.startLocation.x, y: value.startLocation.y), offset: origin, zoom: canvas.zoom),
                    to: CanvasSelection.world(MapPoint(x: value.location.x, y: value.location.y), offset: origin, zoom: canvas.zoom))
                box = nil
            } else { panStart = nil; save() }
        }
    }

    /// 两头都还显示着的连线（等着撤销删除的卡上的线先不画）。
    private var visibleLinks: [CanvasLink] {
        CanvasLinks.pruned(canvas.links, keeping: Set(visibleItems.map(\.id)))
    }

    private var frames: [UUID: CanvasRect] {
        Dictionary(visibleItems.map { ($0.id, $0.frame) }, uniquingKeysWith: { a, _ in a })
    }

    private func openConversation(of item: CanvasItem) {
        guard let id = item.answerConversationID,
              navigation.open(conversationID: id, in: context) else {
            errorText = "这次提问的会话已经删除了。"
            return
        }
    }

    private func toggle(_ id: UUID) { if !selection.insert(id).inserted { selection.remove(id) } }

    private func screenPoint(_ world: MapPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: world.x * canvas.zoom + canvas.offsetX + size.width / 2,
                y: world.y * canvas.zoom + canvas.offsetY + size.height / 2)
    }

    private func isOnScreen(_ item: CanvasItem, size: CGSize) -> Bool {
        let center = screenPoint(MapPoint(x: item.x, y: item.y), in: size)
        let itemSize = item.size
        let halfWidth = itemSize.width * canvas.zoom / 2, halfHeight = itemSize.height * canvas.zoom / 2
        return center.x + halfWidth > 0 && center.x - halfWidth < size.width &&
            center.y + halfHeight > 0 && center.y - halfHeight < size.height
    }

    /// 新内容放在视野中心附近的空位（第十七版），不再叠在一起。
    @discardableResult private func add(_ material: StudyMaterial) -> CanvasItem? {
        do {
            let item = try StudyCanvasStore.addPlaced([material], to: canvas, context: context).first
            canvas.updatedAt = .now
            return item
        } catch { errorText = ChatErrorDescription.describe(error); return nil }
    }

    /// 把一张卡移到视野中间并激活它。
    private func focus(on id: UUID) {
        guard let item = canvas.sortedItems.first(where: { $0.id == id }) else { return }
        let offset = CanvasLayout.normalized(MapPoint(x: -item.x * canvas.zoom, y: -item.y * canvas.zoom))
        canvas.offsetX = offset.x
        canvas.offsetY = offset.y
        active = id
    }

    private func save() {
        canvas.updatedAt = .now
        do { try context.save() } catch { errorText = ChatErrorDescription.describe(error) }
    }
}

/// 拖动改大小开始时卡片的大小和位置。
private struct ResizeStart {
    var width: Double
    var height: Double
    var x: Double
    var y: Double
}

private struct CanvasTile: View {
    @Bindable var item: CanvasItem
    let selected: Bool
    let selecting: Bool
    let active: Bool
    /// 显示正文（WebView）。缩得太小或在屏幕外时只显示摘要。
    let detailed: Bool
    let zoom: Double
    let magnifying: Bool
    let onSelect: () -> Void
    let onActivate: () -> Void
    let onOpen: () -> Void
    let onEdit: () -> Void
    /// 回答卡的"继续追问"。
    let onFollowUp: () -> Void
    let onStartLink: () -> Void
    /// 这张卡有连线时可以删；没有时为 nil。
    let onManageLinks: (() -> Void)?
    /// 拖动结束，参数是拖动前的中心。
    let onMoved: (MapPoint) -> Void
    let onResized: () -> Void
    let onDelete: () -> Void
    @State private var start: MapPoint?
    @State private var resizeStart: ResizeStart?

    /// 缩小后标题和摘要按比例放大，缩到 0.3 倍也能认出是哪张卡。
    private var textScale: Double { max(1, CanvasLayout.summaryZoom / max(zoom, 0.01)) }
    private var contentInteractive: Bool { active && detailed && !selecting }

    var body: some View {
        let size = item.size
        VStack(spacing: 0) {
            header
            Divider()
            Group {
                if detailed && item.isAnswer { CanvasAnswerContent(item: item, updatesMeasuredHeight: true) }
                else if detailed { CanvasItemContent(item: item, updatesMeasuredHeight: true) }
                else { CanvasItemSummary(item: item, textScale: textScale) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(contentInteractive)
            .overlay {
                // 没激活时整张卡都能拖；点一下激活（缩小时直接打开）。
                if !contentInteractive {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture {
                            if selecting { onSelect() } else if detailed { onActivate() } else { onOpen() }
                        }
                        .gesture(move, including: selecting ? .none : .all)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(borderColor, lineWidth: selected || active ? 2 : 1))
        .overlay(alignment: .bottomTrailing) { if active && !selecting { resizeHandle } }
        .shadow(color: .black.opacity(active ? 0.12 : 0), radius: 10, y: 3)
        .accessibilityIdentifier("canvas-item-\(item.id)")
    }

    private var borderColor: Color {
        if selected { return .accentColor }
        if active { return .accentColor.opacity(0.6) }
        return .secondary.opacity(0.3)
    }

    private var header: some View {
        HStack {
            Button(action: onSelect) { Image(systemName: selected ? "checkmark.circle.fill" : "circle") }.accessibilityLabel("选择\(item.title)")
            if item.isAnswer {
                Image(systemName: "sparkles").foregroundStyle(.tint).accessibilityHidden(true)
            }
            Text(item.title)
                .font(.system(size: 17 * textScale, weight: .semibold))
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { if selecting { onSelect() } else { onActivate() } }
                .gesture(move, including: selecting ? .none : .all)
            Menu {
                Button("打开", systemImage: "arrow.up.left.and.arrow.down.right", action: onOpen)
                if item.isAnswer {
                    Button("继续追问", systemImage: "bubble.left.and.text.bubble.right", action: onFollowUp)
                } else {
                    Button("编辑副本", systemImage: "pencil", action: onEdit)
                }
                Button("连线到…", systemImage: "arrow.right", action: onStartLink)
                if let onManageLinks {
                    Button("删除连线…", systemImage: "line.diagonal", action: onManageLinks)
                }
                Divider()
                Button("移除", systemImage: "trash", role: .destructive, action: onDelete)
            } label: { Image(systemName: "ellipsis").frame(width: 28, height: 28).contentShape(Rectangle()) }
                .accessibilityLabel("内容操作")
        }
        .padding(.horizontal, 12)
        .frame(height: CanvasLayout.headerHeight - 1)
    }

    private var move: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global).onChanged { value in
            guard !magnifying else { return }
            if start == nil { start = MapPoint(x: item.x, y: item.y) }
            guard let start else { return }
            item.x = start.x + value.translation.width / zoom
            item.y = start.y + value.translation.height / zoom
        }.onEnded { _ in
            if let start { onMoved(start) }
            start = nil
        }
    }

    /// 右下角拖动改大小，左上角不动；双击恢复自动高度。
    private var resizeHandle: some View {
        Image(systemName: "arrow.down.right")
            .font(.caption.weight(.bold))
            .foregroundStyle(.secondary)
            .frame(width: 30, height: 30)
            .background(.regularMaterial, in: Circle())
            .padding(4)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                item.manualHeight = 0
                onResized()
            }
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global).onChanged { value in
                if resizeStart == nil {
                    let size = item.size
                    resizeStart = ResizeStart(width: size.width, height: size.height, x: item.x, y: item.y)
                }
                guard let start = resizeStart else { return }
                let width = CanvasLayout.clampWidth(start.width + value.translation.width / zoom)
                let height = CanvasLayout.clampManualHeight(start.height + value.translation.height / zoom)
                item.width = width
                item.manualHeight = height
                item.x = start.x + (width - start.width) / 2
                item.y = start.y + (height - start.height) / 2
            }.onEnded { _ in
                resizeStart = nil
                onResized()
            })
            .accessibilityLabel("调整大小")
            .accessibilityHint("拖动改变卡片大小，连按两下恢复自动高度")
    }
}

/// 缩小或在屏幕外时的卡片正文：一段摘要，不加载 WebView。
private struct CanvasItemSummary: View {
    let item: CanvasItem
    let textScale: Double
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text.isEmpty && item.isAnswer ? "回答生成后显示摘要" : text)
                .font(.system(size: 15 * textScale))
                .foregroundStyle(.secondary)
            if let count = item.images?.count, count > 0 {
                Label("\(count) 张图片", systemImage: "photo")
                    .font(.system(size: 12 * textScale))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .task(id: item.content) {
            text = String(PlainTextExporter.previewText(from: item.content).prefix(400))
        }
    }
}

struct CanvasItemContent: View {
    let item: CanvasItem
    /// 画布上的卡片把量到的高度存回去，卡片按它定高；预览页里宽度不同，不存。
    var updatesMeasuredHeight = false
    @Environment(\.modelContext) private var context
    @State private var height: CGFloat
    @State private var handle = WebViewHandle()
    @State private var errorText: String?

    /// 正文上下的留白。
    static let padding: CGFloat = 10

    init(item: CanvasItem, updatesMeasuredHeight: Bool = false) {
        self.item = item
        self.updatesMeasuredHeight = updatesMeasuredHeight
        _height = State(initialValue: item.measuredHeight > Self.padding * 2 ? item.measuredHeight - Self.padding * 2 : 180)
    }

    var body: some View {
        ScrollView {
            MessageWebView(messageID: item.id, content: item.content, isStreaming: false, componentStateJSON: item.componentStateJSON,
                           height: $height, onComponentState: { key, state in
                item.componentStateJSON = ComponentStateStore.updating(item.componentStateJSON, key: key, state: state)
                do { try context.save() } catch { errorText = ChatErrorDescription.describe(error) }
            }, groupedSurface: true, handle: handle)
            .id(item.content)
            .frame(height: height).padding(Self.padding)
        }
        .onChange(of: item.componentStateJSON) { old, new in
            let keys = Set(ComponentStateStore.decode(old).keys).union(ComponentStateStore.decode(new).keys)
            for key in keys { handle.applyState(key: key, stateJSON: new) }
        }
        .onChange(of: height) { _, value in
            guard updatesMeasuredHeight else { return }
            let measured = Double(value + Self.padding * 2)
            if abs(item.measuredHeight - measured) > 4 { item.measuredHeight = measured }
        }
        .studyError($errorText)
    }
}

private struct CanvasItemSheet: View {
    let item: CanvasItem
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            VStack {
                if let reference = item.sourceReference { StudyReferenceStrip(references: [reference]).padding(.horizontal) }
                if !item.sourceLocation.isEmpty { Text(item.sourceLocation).font(.caption).foregroundStyle(.secondary) }
                if item.isAnswer { CanvasAnswerContent(item: item) } else { CanvasItemContent(item: item) }
            }
            .navigationTitle(item.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
        }
    }
}

/// 编辑文字副本。代码块（测验、坐标图等组件）显示成占位行，不能在这里改；组件都留着时保留组件状态。
private struct CanvasTextSheet: View {
    let item: CanvasItem?
    /// (标题, 正文, 组件状态是否还能用)
    let onSave: (String, String, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var content = ""
    @State private var blocks: [CanvasLockedBlocks.Block] = []
    var body: some View {
        NavigationStack {
            Form {
                TextField("标题", text: $title)
                Section {
                    TextEditor(text: $content).frame(minHeight: 260).accessibilityLabel("正文")
                } footer: {
                    if !blocks.isEmpty {
                        Text("“〔组件 1：quiz〕”这样的行是测验、坐标图等组件，在这里不能修改；删掉这一行就去掉这个组件。")
                    }
                }
            }
            .navigationTitle(item == nil ? "添加文字" : "编辑副本")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") {
                    let restored = CanvasLockedBlocks.unlock(content, blocks: blocks)
                    onSave(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "文字" : title, restored.content, restored.unchanged)
                    dismiss()
                }.disabled(content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
            }
            .onAppear {
                title = item?.title ?? ""
                let locked = CanvasLockedBlocks.lock(item?.content ?? "")
                content = locked.text
                blocks = locked.blocks
            }
        }
    }
}

private struct CanvasAskSheet: View {
    let canvas: StudyCanvas
    let selected: Set<UUID>
    /// 提问发出去了，参数是新放上的回答卡。
    let onAsked: (UUID) -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(GenerationCenter.self) private var generation
    @State private var question = ""
    @State private var model: ChatModel?
    @State private var errorText: String?
    @State private var hasInk = false
    @State private var includeInk = true

    var body: some View {
        NavigationStack {
            Form {
                Section("选中的材料") {
                    ForEach(canvas.sortedItems.filter { selected.contains($0.id) }) { item in Text(item.title) }
                    if hasInk {
                        Toggle("附上这些卡上的手写", isOn: $includeInk)
                    }
                }
                Section("你的问题") { TextEditor(text: $question).frame(minHeight: 120) }
                ModelPickerMenu(selection: $model)
                Text("选中内容的文字和图片将发送给所选模型。回答放在画布上，提问也会保存为独立会话，可以继续追问。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .navigationTitle("对选中内容提问")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("提问") {
                    guard let model else { return }
                    do {
                        let conversation = try StudyCanvasStore.ask(question, selected: selected, canvas: canvas, model: model,
                                                                   context: context, generation: generation,
                                                                   includeInk: hasInk && includeInk)
                        dismiss()
                        if let answer = canvas.sortedItems.first(where: { $0.answerConversationID == conversation.id }) {
                            onAsked(answer.id)
                        }
                    } catch { errorText = ChatErrorDescription.describe(error) }
                }.disabled(model == nil || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
            }
            .task {
                model = ModelLookup.defaultModel(in: context)
                hasInk = StudyCanvasStore.hasInk(selected: selected, canvas: canvas)
            }
            .studyError($errorText)
        }
    }
}

extension View {
    func studyError(_ message: Binding<String?>) -> some View {
        alert("提示", isPresented: Binding(get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(message.wrappedValue ?? "") }
    }
}

/// 卡片之间的连线：带箭头的线，线上有标签时显示在中间（第十七版）。
private struct CanvasLinkLayer: View {
    let links: [CanvasLink]
    let frames: [UUID: CanvasRect]
    let zoom: Double
    let offset: MapPoint
    let size: CGSize
    var onTapLabel: ((CanvasLink) -> Void)?

    private func screen(_ point: MapPoint) -> CGPoint {
        CGPoint(x: point.x * zoom + offset.x + size.width / 2, y: point.y * zoom + offset.y + size.height / 2)
    }

    private func ends(_ link: CanvasLink) -> (start: CGPoint, end: CGPoint)? {
        guard let from = frames[link.fromID], let to = frames[link.toID],
              let ends = CanvasLinks.endpoints(from: from, to: to) else { return nil }
        return (screen(ends.start), screen(ends.end))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for link in links {
                    guard let ends = ends(link) else { continue }
                    let color = link.label == CanvasLinks.questionLabel ? Color.accentColor.opacity(0.55) : Color.secondary
                    var line = Path()
                    line.move(to: ends.start)
                    line.addLine(to: ends.end)
                    context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                    context.fill(Self.arrowHead(at: ends.end, from: ends.start), with: .color(color))
                }
            }
            .allowsHitTesting(false)
            ForEach(links.filter { !$0.label.isEmpty }) { link in
                if let ends = ends(link) {
                    Text(link.label)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.regularMaterial, in: Capsule())
                        .position(x: (ends.start.x + ends.end.x) / 2, y: (ends.start.y + ends.end.y) / 2)
                        .onTapGesture { onTapLabel?(link) }
                        .allowsHitTesting(onTapLabel != nil)
                }
            }
        }
        .frame(width: size.width, height: size.height)
    }

    static func arrowHead(at end: CGPoint, from start: CGPoint) -> Path {
        let angle = atan2(end.y - start.y, end.x - start.x)
        let length: CGFloat = 9, spread: CGFloat = .pi / 7
        var path = Path()
        path.move(to: end)
        path.addLine(to: CGPoint(x: end.x - length * cos(angle - spread), y: end.y - length * sin(angle - spread)))
        path.addLine(to: CGPoint(x: end.x - length * cos(angle + spread), y: end.y - length * sin(angle + spread)))
        path.closeSubpath()
        return path
    }
}
