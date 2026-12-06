import StudyKit
import SwiftData
import SwiftUI

struct ChatView: View {
    @Bindable var conversation: Conversation

    @Environment(\.modelContext) private var context
    @Environment(GenerationCenter.self) private var generation
    @State private var draft = ""
    @State private var draftImages: [PendingImage] = []
    @State private var errorMessage: String?
    @State private var editingMessage: Message?
    @State private var noteDraft: NoteDraftRequest?
    @State private var canvasDraft: CanvasDraft?
    @State private var showInstructions = false
    @State private var shareItem: ShareItem?
    /// 正在写备注的错题。
    @State private var notingMistake: Mistake?
    @Environment(ToastCenter.self) private var toasts
    @Environment(AppNavigation.self) private var navigation
    @AppStorage(AppSettingsKey.defaultPersonaID) private var defaultPersonaID = Persona.standardID
    /// 往上翻超过一屏时显示"回到底部"按钮。
    @State private var showJumpToBottom = false
    /// 停在底部附近。只有这时来新内容才跟着滚到底，往上翻着看时不动（第九版）。
    @State private var isNearBottom = true
    /// 每发一条消息加一，用来触发震动。
    @State private var sendCount = 0
    /// 测验答完一道题，用来触发答对或答错的震动。
    @State private var quizFeedback: QuizFeedback?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 聊天列表的滚动位置。"回到底部"和发新消息时用它滚到内容的底边。
    /// 以前用 ScrollViewReader 滚到列表末尾那个 id：中间的回答在 LazyVStack 里还没建出来、高度是估的，
    /// 离得远时滚不到底，看起来像按钮没反应。按边滚不依赖某一行是否已经建出来。
    @State private var scrollPosition = ScrollPosition(edge: .bottom)

    /// 消息出现的动画。打开"减弱动态效果"后不用动画。
    private var messageAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.35)
    }

    var body: some View {
        let messages = conversation.sortedMessages
        let isGenerating = generation.isGenerating(conversation)
        let lastAssistantID = messages.last(where: { $0.role == .assistant })?.id
        let lastReplyCompleted = messages.last?.status == .complete

        Group {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                    ForEach(messages) { message in
                        MessageRow(
                            message: message,
                            canRegenerate: !isGenerating && message.id == lastAssistantID,
                            canEdit: !isGenerating,
                            onRegenerate: { regenerate(message) },
                            onContinue: { perform { try generation.continueReply(message, in: conversation, context: context) } },
                            onEdit: { editingMessage = message },
                            onAsk: ask,
                            onSelectVersion: { index in
                                generation.selectVersion(index, of: message, in: conversation, context: context)
                            },
                            onQuizResult: { payload in
                                quizFeedback = QuizFeedback(correct: (payload["correct"] as? NSNumber)?.boolValue ?? false)
                                StudyCenter.recordQuizResult(payload, conversation: conversation, message: message, context: context)
                            },
                            onAddToMistakes: solution(for: message).map { reply in
                                { addMistake(question: message, solution: reply) }
                            }
                        )
                        .transition(
                            message.role == .user
                                ? AnyTransition.move(edge: .bottom).combined(with: .opacity)
                                : AnyTransition.opacity
                        )
                    }
                    if conversation.isStudyAssistant {
                        StudyAssistantChangesView(conversation: conversation, isGenerating: isGenerating)
                    }
                }
                .padding()
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity)
            }
            .scrollPosition($scrollPosition)
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            // 内容变高时：停在底部附近就贴着底边，往上翻着看时贴着顶边，看的内容不动。
            .defaultScrollAnchor(isNearBottom ? .bottom : .top, for: .sizeChanges)
            .onChange(of: messages.count) {
                if isNearBottom { scrollToBottom() }
            }
            // 自己发的消息总是滚到底。
            .onChange(of: sendCount) {
                scrollToBottom()
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentSize.height - geometry.visibleRect.maxY > geometry.containerSize.height
            } action: { _, isFar in
                withAnimation(reduceMotion ? nil : .snappy) { showJumpToBottom = isFar }
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentSize.height - geometry.visibleRect.maxY < 120
            } action: { _, near in
                isNearBottom = near
            }
            .overlay {
                if messages.isEmpty {
                    if conversation.isStudyAssistant {
                        VStack(spacing: Theme.Spacing.l) {
                            Text("学习助手").font(.title2.bold())
                            ForEach(StudyAssistantExamples.prompts, id: \.self) { prompt in
                                Button(prompt) { draft = prompt }
                                    .buttonStyle(.bordered)
                            }
                        }
                        .padding()
                    } else {
                        EmptyChatView { draft = $0 }
                    }
                }
            }
            .overlay(alignment: .bottom) {
                // 底部有提示条时先不显示，免得叠在一起。
                if showJumpToBottom && !messages.isEmpty && toasts.current?.scope != .chat {
                    jumpToBottomButton
                        .padding(.bottom, Theme.Spacing.s)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .toastBar(.chat)
            .bottomBar {
                composer(isGenerating: isGenerating)
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: sendCount)
        .sensoryFeedback(.success, trigger: isGenerating) { wasGenerating, nowGenerating in
            // 回答正常生成完时轻震一下；停止或失败时不震。
            wasGenerating && !nowGenerating && lastReplyCompleted
        }
        .sensoryFeedback(trigger: quizFeedback) { _, feedback in
            feedback.map { $0.correct ? SensoryFeedback.success : SensoryFeedback.error }
        }
        .navigationTitle(conversation.isStudyAssistant && conversation.title == Conversation.defaultTitle ? "学习助手" : conversation.title)
        .navigationBarTitleDisplayMode(.inline)
        // 模型名在输入框里（第八版），导航栏右边不放东西。
        // 点导航栏标题弹出的菜单：会话级别的操作。
        .toolbarTitleMenu {
            ConversationPersonaMenu(
                personaID: Binding(
                    get: { conversation.personaID },
                    set: { conversation.personaID = $0; try? context.save() }
                ),
                defaultPersona: Persona.resolve(conversationID: "", defaultID: defaultPersonaID)
            )
            Button(
                conversation.instructions.isEmpty ? "添加会话提示词" : "编辑会话提示词",
                systemImage: "text.badge.star"
            ) {
                showInstructions = true
            }
            Button("整理成资料", systemImage: "doc.text.magnifyingglass") {
                noteDraft = .conversation(conversation)
            }
            .disabled(conversation.sortedMessages.isEmpty || isGenerating)
            Button("加入画布…", systemImage: "rectangle.3.group") {
                canvasDraft = CanvasDraft(materials: StudyMaterialStore.messages(of: conversation))
            }
            .disabled(conversation.sortedMessages.isEmpty || isGenerating)
            Button("导出为 Markdown", systemImage: "square.and.arrow.up") {
                do {
                    shareItem = ShareItem(items: [try ConversationExporter.markdownFile(for: conversation)])
                } catch {
                    errorMessage = "导出失败：\(error.localizedDescription)"
                }
            }
            .disabled(conversation.sortedMessages.isEmpty)
            let total = conversation.usageTotal
            if let usage = UsageFormatting.summary(
                input: total.input > 0 ? total.input : nil,
                output: total.output > 0 ? total.output : nil,
                cost: total.cost,
                searches: total.searches
            ) {
                Section("本会话用量") {
                    Text(usage)
                }
            }
        }
        .toolbar {
            // 从画布提问产生的会话：回到画布，定位到这次的回答卡（第十七版）。
            if let canvasID = conversation.sourceCanvasID {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("回到画布", systemImage: "rectangle.3.group") { returnToCanvas(canvasID) }
                }
            }
        }
        .sheet(item: $noteDraft) { request in
            NoteDraftSheet(request: request)
        }
        .addToCanvasSheet($canvasDraft)
        .sheet(isPresented: $showInstructions) {
            ConversationInstructionsSheet(conversation: conversation)
        }
        .sheet(item: $notingMistake) { mistake in
            MistakeNoteSheet(mistake: mistake)
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: item.items)
                .presentationDetents([.medium, .large])
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .sheet(item: $editingMessage) { message in
            EditMessageSheet(originalText: message.content, hasImages: !message.imageData.isEmpty) { newText in
                perform { try generation.resend(message, newText: newText, in: conversation, context: context) }
            }
        }
    }

    private func returnToCanvas(_ canvasID: UUID) {
        let conversationID: UUID? = conversation.id
        let answer = try? context.fetch(FetchDescriptor<CanvasItem>(predicate: #Predicate { $0.answerConversationID == conversationID })).first
        navigation.openCanvas(canvasID, item: answer?.id)
    }

    /// 滚到底。中间的回答滚进屏幕时才建出 WebView、量出真实高度，内容会跟着变长，
    /// 所以等这些高度报上来以后再补滚一次（不带动画），保证停在最底下。
    private func scrollToBottom() {
        withAnimation(messageAnimation) { scrollPosition.scrollTo(edge: .bottom) }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            scrollPosition.scrollTo(edge: .bottom)
        }
    }

    private var jumpToBottomButton: some View {
        Button {
            scrollToBottom()
        } label: {
            Image(systemName: "arrow.down")
                .font(.headline)
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .glassSurface(in: Circle(), interactive: true)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("回到底部")
    }

    private func composer(isGenerating: Bool) -> some View {
        ComposerView(
            text: $draft,
            images: $draftImages,
            imagesAllowed: conversation.model?.supportsImages ?? false,
            isGenerating: isGenerating,
            canSend: canSend,
            onSend: send,
            onStop: { generation.stop(conversation) },
            onImagesNotAllowed: { errorMessage = GenerationError.modelDoesNotSupportImages.localizedDescription },
            webSearchEnabled: $conversation.webSearchEnabled,
            webSearchAllowed: !conversation.isStudyAssistant && (conversation.model?.supportsWebSearch ?? false),
            onWebSearchNotAllowed: {
                errorMessage = "当前模型不支持联网搜索。请切换到支持的模型，或在设置里为这个模型打开\"支持联网搜索\"。"
            },
            model: $conversation.model,
            autoFocus: conversation.messages?.isEmpty ?? true,
            autoOpenCamera: navigation.cameraConversationID == conversation.id,
            onCameraOpened: { navigation.cameraConversationID = nil },
            showsWebSearch: !conversation.isStudyAssistant
        )
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
    }

    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSend: Bool {
        (!trimmedDraft.isEmpty || !draftImages.isEmpty) && conversation.model != nil
    }

    private func send() {
        guard canSend else { return }
        let text = trimmedDraft
        let images = draftImages.map(\.data)
        perform {
            try withAnimation(messageAnimation) {
                try generation.send(text, images: images, in: conversation, context: context)
            }
            draft = ""
            draftImages = []
            sendCount += 1
        }
    }

    /// 用户消息后面紧跟的那条已经生成完的 AI 回答，作为错题的解答。生成中或失败时返回 nil。
    private func solution(for message: Message) -> Message? {
        guard message.role == .user else { return nil }
        let messages = conversation.sortedMessages
        guard let index = messages.firstIndex(where: { $0.id == message.id }), index + 1 < messages.count else { return nil }
        let reply = messages[index + 1]
        guard reply.role == .assistant, [.complete, .stopped, .interrupted].contains(reply.status), !reply.content.isEmpty else {
            return nil
        }
        return reply
    }

    /// 组件里的"问问 AI"：直接发出，不经过输入框。
    /// 长按提问选"加入错题本"：直接加入，提示条上可以接着写备注。
    private func addMistake(question: Message, solution: Message) {
        let mistake = StudyCenter.addManualMistake(question: question, solution: solution, conversation: conversation, context: context)
        toasts.show("已加入错题本", scope: .chat, actionTitle: "写备注") {
            notingMistake = mistake
        }
    }

    private func ask(_ text: String) {
        if generation.isGenerating(conversation) {
            errorMessage = "请等当前回答生成完再提问。"
            return
        }
        perform {
            try withAnimation(messageAnimation) {
                try generation.send(text, in: conversation, context: context)
            }
            sendCount += 1
        }
    }

    private func regenerate(_ message: Message) {
        perform { try generation.regenerate(message, in: conversation, context: context) }
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// 编辑一条用户消息的文字，确认后删掉它之后的消息并重新发送。
private struct EditMessageSheet: View {
    let originalText: String
    let hasImages: Bool
    let onSubmit: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @FocusState private var isFocused: Bool

    init(originalText: String, hasImages: Bool, onSubmit: @escaping (String) -> Void) {
        self.originalText = originalText
        self.hasImages = hasImages
        self.onSubmit = onSubmit
        _text = State(initialValue: originalText)
    }

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 160)
                        .focused($isFocused)
                } footer: {
                    Text("重新发送会删掉这条之后的所有内容" + (hasImages ? "，图片保留。" : "。"))
                }
            }
            .navigationTitle("编辑消息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("发送") {
                        dismiss()
                        onSubmit(trimmed)
                    }
                    .disabled(trimmed.isEmpty && !hasImages)
                }
            }
            .onAppear { isFocused = true }
        }
        .presentationDetents([.medium, .large])
    }
}

/// 编辑只对这个会话生效的提示词，接在用户提示词后面发送。
private struct ConversationInstructionsSheet: View {
    @Bindable var conversation: Conversation

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 160)
                }
            }
            .navigationTitle("会话提示词")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        conversation.instructions = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        try? context.save()
                        dismiss()
                    }
                }
            }
            .onAppear { text = conversation.instructions }
        }
        .presentationDetents([.medium, .large])
    }
}

/// 测验答完一道题的结果。每次都是新的 id，同样的对错连续出现也会触发震动。
private struct QuizFeedback: Equatable {
    let id = UUID()
    let correct: Bool
}

/// 给刚加入错题本的题写备注（第九版：加入不再先弹这个面板，提示条上点"写备注"才打开）。
private struct MistakeNoteSheet: View {
    @Bindable var mistake: Mistake

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var note = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("例如：符号判断错了", text: $note, axis: .vertical)
                        .lineLimit(2...5)
                }
            }
            .navigationTitle("备注")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        mistake.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
                        try? context.save()
                        dismiss()
                    }
                }
            }
            .onAppear { note = mistake.note }
        }
        .presentationDetents([.medium])
    }
}
