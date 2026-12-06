import StudyKit
import SwiftData
import SwiftUI

/// 回答卡的正文（第十七版）：显示对应会话里最新的回答，生成中边写边显示；生成完存一份到卡上。
/// 会话删了就显示存在卡上的那份。
struct CanvasAnswerContent: View {
    @Bindable var item: CanvasItem
    var updatesMeasuredHeight = false
    @Environment(\.modelContext) private var context
    @Environment(AppNavigation.self) private var navigation
    @Query private var conversations: [Conversation]
    @State private var height: CGFloat
    @State private var errorText: String?

    init(item: CanvasItem, updatesMeasuredHeight: Bool = false) {
        self.item = item
        self.updatesMeasuredHeight = updatesMeasuredHeight
        let id = item.answerConversationID ?? UUID()
        _conversations = Query(filter: #Predicate<Conversation> { $0.id == id })
        _height = State(initialValue: item.measuredHeight > CanvasItemContent.padding * 2 + 36
                        ? item.measuredHeight - CanvasItemContent.padding * 2 - 36 : 120)
    }

    private var conversation: Conversation? { conversations.first }
    private var reply: Message? { conversation.flatMap { StudyCanvasStore.latestReply(in: $0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let conversation, let reply {
                live(reply, in: conversation)
            } else if conversation == nil && !item.content.isEmpty {
                CanvasItemContent(item: item, updatesMeasuredHeight: updatesMeasuredHeight)
            } else {
                Text(conversation == nil ? "这次提问的会话已经删除了。" : "正在准备回答…")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(CanvasItemContent.padding)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: reply?.statusRaw) { snapshotIfFinished() }
        .studyError($errorText)
    }

    @ViewBuilder
    private func live(_ reply: Message, in conversation: Conversation) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if reply.content.isEmpty {
                    HStack(spacing: 8) {
                        ActivityOrb(activity: reply.status == .streaming ? .working : .reasoning, size: 18)
                        Text(reply.status == .streaming ? "正在回答…" : (reply.errorText ?? "没有生成回答。"))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                } else {
                    MessageWebView(messageID: reply.id, content: reply.content, isStreaming: reply.status == .streaming,
                                   componentStateJSON: reply.componentStateJSON, height: $height,
                                   onComponentState: { key, state in
                        reply.componentStateJSON = ComponentStateStore.updating(reply.componentStateJSON, key: key, state: state)
                        item.componentStateJSON = reply.componentStateJSON
                        do { try context.save() } catch { errorText = ChatErrorDescription.describe(error) }
                    }, groupedSurface: true)
                    .id(reply.id)
                    .frame(height: height)
                }
                if reply.status == .failed || reply.status == .interrupted {
                    Text(reply.errorText ?? "回答没有生成完。").font(.caption).foregroundStyle(.orange)
                }
                Button("继续追问", systemImage: "bubble.left.and.text.bubble.right") {
                    navigation.selection = .conversation(conversation)
                }
                .font(.subheadline)
                .buttonStyle(.borderless)
                .frame(height: 28)
            }
            .padding(CanvasItemContent.padding)
        }
        .onChange(of: height) { _, value in
            guard updatesMeasuredHeight else { return }
            // 正文加上"继续追问"一行和留白。
            let measured = Double(value + CanvasItemContent.padding * 2 + 36)
            if abs(item.measuredHeight - measured) > 4 { item.measuredHeight = measured }
        }
    }

    private func snapshotIfFinished() {
        guard let reply else { return }
        if StudyCanvasStore.snapshot(reply, into: item) {
            do { try context.save() } catch { errorText = ChatErrorDescription.describe(error) }
        }
    }
}

/// 这张画布问过的所有会话（第十七版）。
struct CanvasConversationsSheet: View {
    let canvasID: UUID
    @Environment(\.dismiss) private var dismiss
    @Environment(ToastCenter.self) private var toasts
    @Environment(AppNavigation.self) private var navigation
    @Query private var conversations: [Conversation]

    init(canvasID: UUID) {
        self.canvasID = canvasID
        let id: UUID? = canvasID
        _conversations = Query(filter: #Predicate<Conversation> { $0.sourceCanvasID == id },
                               sort: \Conversation.createdAt, order: .reverse)
    }

    private var visible: [Conversation] { conversations.filter { !toasts.isHidden($0) } }

    var body: some View {
        NavigationStack {
            List(visible) { conversation in
                Button {
                    dismiss()
                    navigation.selection = .conversation(conversation)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(question(in: conversation)).font(.headline).foregroundStyle(.primary).lineLimit(2)
                        Text("\(conversation.sortedMessages.count) 条消息 · \(conversation.createdAt.formatted(.relative(presentation: .named)))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .overlay {
                if visible.isEmpty {
                    ContentUnavailableView("还没有提问", systemImage: "bubble.left.and.text.bubble.right",
                                           description: Text("选中几张卡，点“提问”，回答会放在画布上。"))
                }
            }
            .navigationTitle("问答记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }

    /// 提问时用户写的问题（在发给模型的材料后面）。
    private func question(in conversation: Conversation) -> String {
        guard let first = conversation.sortedMessages.first(where: { $0.role == .user })?.content else { return conversation.title }
        if let range = first.range(of: "我的问题：\n", options: .backwards) {
            return String(first[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return first
    }
}
