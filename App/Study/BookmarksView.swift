import StudyKit
import SwiftData
import SwiftUI

extension StudyCenter {
    static func bookmark(for messageID: UUID, in context: ModelContext) -> Bookmark? {
        let id: UUID? = messageID
        let descriptor = FetchDescriptor<Bookmark>(predicate: #Predicate {
            $0.sourceMessageID == id && $0.sourceComponentKey == ""
        })
        return try? context.fetch(descriptor).first
    }

    /// 收藏一整条回答（独立副本），或者取消收藏。返回操作后是否处于收藏状态。
    @discardableResult
    static func toggleBookmark(_ message: Message, context: ModelContext) -> Bool {
        if let existing = bookmark(for: message.id, in: context) {
            context.delete(existing)
            try? context.save()
            return false
        }
        let conversation = message.conversation
        let bookmark = Bookmark(title: conversation?.title ?? "收藏", content: message.contentWithStudySources)
        bookmark.componentStateJSON = message.componentStateJSON
        bookmark.modelName = conversation?.model?.name ?? ""
        bookmark.sourceConversationID = conversation?.id
        bookmark.sourceMessageID = message.id
        context.insert(bookmark)
        try? context.save()
        classify(bookmark, model: conversation?.model, context: context)
        return true
    }

    static func componentBookmark(for messageID: UUID, markdown: String, in context: ModelContext) throws -> Bookmark? {
        let id: UUID? = messageID
        let fingerprint = Bookmark.componentKey(for: markdown)
        var descriptor = FetchDescriptor<Bookmark>(predicate: #Predicate {
            $0.sourceMessageID == id && $0.sourceComponentKey == fingerprint
        })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    static func bookmarkedComponentContents(for messageID: UUID, in context: ModelContext) -> Set<String> {
        let id: UUID? = messageID
        let descriptor = FetchDescriptor<Bookmark>(predicate: #Predicate {
            $0.sourceMessageID == id && $0.sourceComponentKey != ""
        })
        return Set((try? context.fetch(descriptor).map(\.content)) ?? [])
    }

    static func toggleComponentBookmark(
        _ message: Message, componentKey stateKey: String, type: String, markdown: String, title: String, context: ModelContext
    ) throws -> Bool {
        let conversation = message.conversation
        let added: Bookmark?
        if let existing = try componentBookmark(for: message.id, markdown: markdown, in: context) {
            context.delete(existing)
            added = nil
        } else {
            let content = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
            let bookmark = Bookmark(
                title: Bookmark.componentTitle(type: type, specTitle: title, conversationTitle: conversation?.title ?? ""),
                content: content
            )
            bookmark.componentType = type
            bookmark.sourceComponentKey = Bookmark.componentKey(for: content)
            bookmark.componentStateJSON = ComponentStateStore.subset(message.componentStateJSON, key: stateKey)
            bookmark.modelName = conversation?.model?.name ?? ""
            bookmark.sourceConversationID = conversation?.id
            bookmark.sourceMessageID = message.id
            context.insert(bookmark)
            added = bookmark
        }
        do {
            try context.save()
        } catch {
            if let added { context.delete(added) }
            throw error
        }
        if let added { classify(added, model: conversation?.model, context: context) }
        return added != nil
    }
}

struct BookmarksView: View {
    @Environment(\.modelContext) private var context
    @Environment(ToastCenter.self) private var toasts
    @Query(sort: \Bookmark.createdAt, order: .reverse) private var bookmarks: [Bookmark]
    @State private var subject: Subject?
    @State private var searchText = ""

    private var filtered: [Bookmark] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return bookmarks.filter { bookmark in
            if toasts.isHidden(bookmark) { return false }
            if let subject, bookmark.subject != subject { return false }
            guard !query.isEmpty else { return true }
            return bookmark.title.localizedStandardContains(query)
                || bookmark.topic.localizedStandardContains(query)
                || bookmark.content.localizedStandardContains(query)
                || (bookmark.isComponent && bookmark.componentTypeLabel.localizedStandardContains(query))
        }
    }

    private var subjects: [Subject] {
        let present = Set(bookmarks.compactMap(\.subject))
        return Subject.allCases.filter(present.contains)
    }

    var body: some View {
        List {
            if !subjects.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        SubjectChip(title: "全部科目", isSelected: subject == nil) { subject = nil }
                        ForEach(subjects) { item in
                            SubjectChip(title: item.rawValue, isSelected: subject == item) { subject = item }
                        }
                    }
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: Theme.Spacing.xs, leading: Theme.Spacing.l, bottom: Theme.Spacing.xs, trailing: Theme.Spacing.l))
            }
            ForEach(filtered) { bookmark in
                NavigationLink {
                    BookmarkDetailView(bookmark: bookmark)
                } label: {
                    LibraryRow(
                        title: bookmark.title,
                        subject: bookmark.subject?.rawValue ?? "分类中…",
                        summary: String(PlainTextExporter.previewText(from: bookmark.content).prefix(120)),
                        meta: [bookmark.topic, bookmark.createdAt.formatted(.dateTime.month().day())]
                            .filter { !$0.isEmpty }.joined(separator: " · ")
                    ) {
                        if bookmark.isComponent {
                            Label(bookmark.componentTypeLabel, systemImage: "bookmark.fill")
                                .font(.caption2.weight(.semibold))
                                .fixedSize()
                                .foregroundStyle(.tint)
                                .padding(.horizontal, Theme.Spacing.s)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                    }
                }
            }
            .onDelete { offsets in
                let items = offsets.map { filtered[$0] }
                toasts.delete(items, scope: .bookmarks) { [context] in
                    items.forEach(context.delete)
                    try? context.save()
                }
            }
        }
        .listStyle(.insetGrouped)
        .toastBar(.bookmarks)
        .overlay {
            if bookmarks.allSatisfy({ toasts.isHidden($0) }) {
                OrbEmptyState(title: "还没有收藏")
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
        }
        .searchable(text: $searchText, prompt: "搜索收藏")
        .navigationTitle("收藏")
    }
}

struct BookmarkDetailView: View {
    @Bindable var bookmark: Bookmark

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(GenerationCenter.self) private var generation
    @Environment(AppNavigation.self) private var navigation
    @Environment(ToastCenter.self) private var toasts
    @State private var errorMessage: String?
    @State private var shareItem: ShareItem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Picker("科目", selection: Binding(get: { bookmark.subject ?? .other }, set: { bookmark.subject = $0 })) {
                        ForEach(Subject.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    TextField("知识点", text: $bookmark.topic)
                        .textFieldStyle(.roundedBorder)
                }
                RenderedContentView(
                    id: bookmark.id,
                    content: bookmark.content,
                    componentStateJSON: bookmark.componentStateJSON,
                    onComponentState: { key, state in
                        bookmark.componentStateJSON = ComponentStateStore.updating(bookmark.componentStateJSON, key: key, state: state)
                        try? context.save()
                    },
                    onAsk: { text in
                        do {
                            try StudyCenter.startConversation(
                                title: "提问：" + bookmark.title, prompt: text,
                                context: context, generation: generation, navigation: navigation
                            )
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                )
                if bookmark.isComponent || !bookmark.modelName.isEmpty {
                    Text([
                        bookmark.isComponent ? "\(bookmark.componentTypeLabel)组件" : nil,
                        bookmark.modelName.isEmpty ? nil : "来自 \(bookmark.modelName)",
                        "收藏于 \(bookmark.createdAt.formatted(date: .abbreviated, time: .shortened))",
                    ].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding()
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(bookmark.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("复制", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = PlainTextExporter.plainText(from: bookmark.content)
                    }
                    if bookmark.sourceConversationID != nil {
                        Button("查看原会话", systemImage: "bubble.left.and.text.bubble.right") {
                            if !navigation.open(conversationID: bookmark.sourceConversationID, in: context) {
                                errorMessage = "原会话已经删除了。"
                            }
                        }
                    }
                    Button("取消收藏", systemImage: "bookmark.slash", role: .destructive) {
                        toasts.delete([bookmark], scope: .bookmarks, message: "已取消收藏") { [context] in
                            context.delete(bookmark)
                            try? context.save()
                        }
                        dismiss()
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .onDisappear { try? context.save() }
        .alert("提示", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }
}
