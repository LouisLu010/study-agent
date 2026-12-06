import StudyKit
import SwiftData
import SwiftUI

struct MistakeDetailView: View {
    @Bindable var mistake: Mistake

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(GenerationCenter.self) private var generation
    @Environment(AppNavigation.self) private var navigation
    @Environment(ToastCenter.self) private var toasts
    @State private var showSolution = false
    @State private var errorMessage: String?
    @State private var canvasDraft: CanvasDraft?
    @State private var showCorrection = false
    @State private var correctedAnswer = ""

    var body: some View {
        Form {
            Section("题目") {
                switch mistake.kind {
                case .quiz:
                    // 显示当时答错的样子：错误选项、正确答案和解析。
                    if mistake.hasQuizAnswerConflict {
                        RenderedContentView(id: mistake.id, content: MistakePrompts.questionOnly(mistake))
                    } else {
                        RenderedContentView(
                            id: mistake.id,
                            content: mistake.quizMarkdown,
                            componentStateJSON: wrongAnswerState,
                            onAsk: ask,
                            canRedoQuiz: false
                        )
                    }
                case .manual:
                    ManualQuestionView(mistake: mistake)
                }
            }

            if mistake.kind == .manual {
                Section("解答") {
                    if showSolution {
                        RenderedContentView(
                            id: mistake.id,
                            content: mistake.solution,
                            componentStateJSON: mistake.solutionStateJSON,
                            onComponentState: { key, state in
                                mistake.solutionStateJSON = ComponentStateStore.updating(
                                    mistake.solutionStateJSON, key: key, state: state
                                )
                                try? context.save()
                            },
                            onAsk: ask
                        )
                    } else {
                        Button("显示解答") { showSolution = true }
                    }
                }
            }

            if mistake.kind == .quiz {
                Section("标准答案") {
                    if mistake.hasQuizAnswerConflict {
                        Label("不同回答给出了不一致的答案，已暂停自动复习。请先核对。", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                        LabeledContent("原答案", value: Mistake.quizAnswerText(mistake.questionJSON))
                        LabeledContent("新回答的答案", value: Mistake.quizAnswerText(mistake.quizAnswerConflictJSON))
                        Button("问问 AI 核对", systemImage: "sparkles") { ask("请独立解题，核对两个不同的标准答案，不要根据旧答案倒推。") }
                    } else {
                        LabeledContent("当前答案", value: Mistake.quizAnswerText(mistake.questionJSON))
                    }
                    Button("核对并订正标准答案", systemImage: "pencil") {
                        correctedAnswer = Mistake.quizAnswerText(mistake.questionJSON)
                        showCorrection = true
                    }
                }
            }

            Section("分类") {
                Picker("科目", selection: Binding(
                    get: { mistake.subject ?? .other },
                    set: { mistake.subject = $0 }
                )) {
                    ForEach(Subject.allCases) { Text($0.rawValue).tag($0) }
                }
                TextField("知识点", text: $mistake.topic)
                TextField("备注", text: $mistake.note, axis: .vertical)
            }

            Section("复习") {
                LabeledContent("状态", value: MistakeFormatting.status(mistake))
                LabeledContent("加入时间", value: mistake.createdAt.formatted(date: .abbreviated, time: .shortened))
                if mistake.reviewCount > 0 {
                    LabeledContent("复习次数", value: "\(mistake.reviewCount)")
                }
                Button("再来几道类似的", systemImage: "sparkles", action: practiceSimilar)
                Button("加入画布…", systemImage: "rectangle.3.group") {
                    canvasDraft = CanvasDraft(materials: [StudyMaterialStore.record(.mistake(mistake), context: context)])
                }
                if mistake.sourceConversationID != nil {
                    Button("查看原会话", systemImage: "bubble.left.and.text.bubble.right") {
                        if !navigation.open(conversationID: mistake.sourceConversationID, in: context) {
                            errorMessage = "原会话已经删除了。"
                        }
                    }
                }
            }

            Section {
                // 第九版：不再弹确认，回到错题本后可以撤销。
                Button("从错题本删除", role: .destructive) {
                    toasts.delete([mistake], scope: .mistakes) { [context, mistake] in
                        context.delete(mistake)
                        try? context.save()
                    }
                    dismiss()
                }
            }
        }
        .navigationTitle(mistake.topic.isEmpty ? "错题" : mistake.topic)
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { try? context.save() }
        .addToCanvasSheet($canvasDraft)
        .alert("订正标准答案", isPresented: $showCorrection) {
            TextField("选项字母、数字或分数", text: $correctedAnswer)
            Button("取消", role: .cancel) {}
            Button("确认订正") {
                guard mistake.correctQuizAnswer(correctedAnswer) else {
                    errorMessage = "答案格式不正确。选择题请输入选项字母，数值题请输入数字、分数或科学计数法。"
                    return
                }
                try? context.save()
                ReviewReminder.reschedule(in: context)
            }
        } message: {
            Text("请先确认正确答案。订正后清除旧解析和作答，重新从第一档开始复习。")
        }
        .alert("提示", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    /// 测验组件的状态：第 0 题显示当时的错误作答。
    private var wrongAnswerState: String {
        mistake.wrongAnswerJSON.isEmpty ? "" : "{\"c0\":{\"answers\":{\"0\":\(mistake.wrongAnswerJSON)}}}"
    }

    private func practiceSimilar() {
        run {
            try StudyCenter.startConversation(
                title: "练习：" + (mistake.topic.isEmpty ? "类似题" : mistake.topic),
                prompt: MistakePrompts.similar(to: mistake),
                images: try MistakePrompts.images(for: mistake),
                context: context,
                generation: generation,
                navigation: navigation
            )
        }
    }

    /// 错题里的"问问 AI"：新建会话来问，不打扰原会话。
    private func ask(_ text: String) {
        run {
            try StudyCenter.startConversation(
                title: "提问：" + (mistake.topic.isEmpty ? "错题" : mistake.topic),
                prompt: MistakePrompts.followUp(text, about: mistake),
                images: try MistakePrompts.images(for: mistake),
                context: context,
                generation: generation,
                navigation: navigation
            )
        }
    }

    private func run(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = error.localizedDescription }
    }
}

/// 手动加入的错题：题目文字和图片。
struct ManualQuestionView: View {
    let mistake: Mistake

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let images = mistake.imageData
            if !images.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(images.enumerated()), id: \.offset) { _, data in
                            ThumbnailView(data: data, size: images.count == 1 ? 200 : 110)
                        }
                    }
                }
            }
            if mistake.questionText.contains("sa-asset:") || mistake.questionText.contains("$") {
                // 从汇编加入的原题是 Markdown，里面有公式和原图。
                RenderedContentView(id: mistake.id, content: mistake.questionText)
            } else if !mistake.questionText.isEmpty {
                Text(mistake.questionText)
                    .textSelection(.enabled)
            }
            if !mistake.note.isEmpty {
                Label(mistake.note, systemImage: "note.text")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

@MainActor
enum MistakePrompts {
    static func questionOnly(_ mistake: Mistake) -> String {
        var lines = [mistake.previewText]
        if let options = JSONValue.parse(mistake.questionJSON)?["options"]?.arrayValue {
            for (index, option) in options.prefix(8).enumerated() {
                lines.append("\(Array("ABCDEFGH")[index]). \(option.stringValue ?? "")")
            }
        }
        return lines.joined(separator: "\n\n")
    }

    /// 保留原题、选项和题面图的顺序；旧解答不一定正确，要独立核对。
    static func questionContext(_ mistake: Mistake) -> String {
        switch mistake.kind {
        case .quiz:
            var text = "原测验题（含选项及原标准答案，请独立核对）：\n" + mistake.questionJSON
            if mistake.hasQuizAnswerConflict { text += "\n另一个存在冲突的答案：\n" + mistake.quizAnswerConflictJSON }
            return text
        case .manual:
            let question = mistake.questionText.isEmpty ? "（原题见附图）" : CompilationCenter.textForModel(mistake.questionText)
            return "原题：\n" + question + "\n\n原解答（仅供参考）：\n" + CompilationCenter.textForModel(mistake.solution)
        }
    }

    static func followUp(_ text: String, about mistake: Mistake) -> String {
        questionContext(mistake) + "\n\n我的追问：\n" + text
    }

    /// "再来几道类似的"发给模型的消息。
    static func similar(to mistake: Mistake) -> String {
        var lines = ["我之前做错了下面这道题，请出 3 道考查同一知识点的类似练习题，用测验组件出，难度相近或稍难一点。"]
        if let subject = mistake.subject { lines.append("科目：\(subject.rawValue)") }
        if !mistake.topic.isEmpty { lines.append("知识点：\(mistake.topic)") }
        lines.append(questionContext(mistake))
        return lines.joined(separator: "\n")
    }

    static func images(for mistake: Mistake) throws -> [Data] {
        var images = mistake.imageData
        let byID = Dictionary((mistake.storedImages ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for id in CompilationCenter.imageIDs(in: mistake.questionText) {
            guard let data = byID[id]?.data, let jpeg = ImageCompressor.jpegData(from: data) else {
                throw MistakeImageError.unavailable
            }
            images.append(jpeg)
        }
        return images
    }
}

private enum MistakeImageError: LocalizedError {
    case unavailable
    var errorDescription: String? { "原题有一张图片无法读取或转换，请先核对题目图片。" }
}
