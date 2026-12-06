import Foundation
import Observation
import StudyKit
import SwiftData

/// 侧边栏里选中的项目。
enum SidebarItem: Hashable {
    /// 今天（见 GLOSSARY「今天」），打开 App 默认进这里。
    case today
    case assistant
    case canvases
    case investigations
    case conversation(Conversation)
    case mistakes
    case review
    case bookmarks
    case stats
    case notes
    case compilations
}

/// 侧边栏的选择放在环境里，错题本、收藏等页面也能跳到某个会话。
@MainActor
@Observable
final class AppNavigation {
    var selection: SidebarItem? = .today
    /// 是否显示引导。
    var showsOnboarding = false
    /// 在设置里点了"重新查看引导"：等设置关掉后再显示引导。
    var onboardingAfterSettings = false
    /// 从快捷菜单"拍题"新建的会话：打开后直接弹出相机，用一次就清掉。
    var cameraConversationID: UUID?
    /// 刚整理好的资料（第十版）：资料页最上面先列出这次整理出的知识卡。
    var recentNoteID: UUID?
    /// 资料页要在关系图里看的那张知识卡（弹窗里点了"在关系图里看"）。
    var mapFocusCardID: UUID?
    /// 要打开的画布和要移到视野中间的卡片（第十七版："加入画布"后打开、会话页"回到画布"）。
    var canvasFocus: CanvasFocus?

    struct CanvasFocus: Equatable {
        var canvasID: UUID
        var itemID: UUID?
    }

    func openCanvas(_ canvasID: UUID, item itemID: UUID? = nil) {
        canvasFocus = CanvasFocus(canvasID: canvasID, itemID: itemID)
        selection = .canvases
    }

    func open(conversationID: UUID?, in context: ModelContext) -> Bool {
        guard let id = conversationID else { return false }
        let descriptor = FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == id })
        guard let conversation = try? context.fetch(descriptor).first else { return false }
        selection = .conversation(conversation)
        return true
    }
}

/// 错题本和学习记录的写入：测验作答、手动加入错题、给错题和收藏补科目。
@MainActor
enum StudyCenter {
    // MARK: - 测验作答

    /// 会话里的测验答完一道题：记一条学习记录；答错时加入错题本（同一道题不重复加入，只重置档位）。
    static func recordQuizResult(
        _ payload: [String: Any],
        conversation: Conversation,
        message: Message,
        context: ModelContext
    ) {
        guard let question = payload["question"] as? [String: Any],
              JSONSerialization.isValidJSONObject(question),
              let questionData = try? JSONSerialization.data(withJSONObject: question, options: [.sortedKeys]),
              let answer = payload["answer"] as? [String: Any],
              let answerData = try? JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys])
        else { return }
        let correct = (payload["correct"] as? NSNumber)?.boolValue ?? false
        let subject = Subject.normalize(question["subject"] as? String ?? "")
        let topic = (question["topic"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let questionJSON = String(decoding: questionData, as: UTF8.self)
        let key = Mistake.dedupeKey(forQuestionJSON: questionJSON)
        let descriptor = FetchDescriptor<Mistake>(predicate: #Predicate { $0.dedupeKey == key })
        let existing = try? context.fetch(descriptor).first
        if let existing, !Mistake.quizAnswersAgree(existing.questionJSON, questionJSON) {
            // 不能盲信后一个模型答案，也不能继续按前一个答案判分；交给用户核对。
            existing.quizAnswerConflictJSON = questionJSON
            ReviewSchedule.reset(existing)
            try? context.save()
            ReviewReminder.reschedule(in: context)
            return
        }
        if existing?.hasQuizAnswerConflict == true { return }
        context.insert(StudyEvent(kind: .quiz, correct: correct, subject: subject?.rawValue ?? "", topic: topic))
        guard !correct else {
            try? context.save()
            return
        }
        if let existing {
            existing.wrongAnswerJSON = String(decoding: answerData, as: UTF8.self)
            ReviewSchedule.reset(existing)
            try? context.save()
            ReviewReminder.reschedule(in: context)
            return
        }

        let mistake = Mistake(kind: .quiz)
        mistake.questionJSON = questionJSON
        mistake.wrongAnswerJSON = String(decoding: answerData, as: UTF8.self)
        mistake.dedupeKey = key
        mistake.subject = subject
        mistake.topic = topic
        mistake.sourceConversationID = conversation.id
        mistake.sourceMessageID = message.id
        ReviewSchedule.reset(mistake)
        context.insert(mistake)
        try? context.save()
        ReviewReminder.reschedule(in: context)

        if subject == nil || topic.isEmpty {
            classify(mistake, content: question["question"] as? String ?? "", model: conversation.model, context: context)
        }
    }

    // MARK: - 手动加入

    /// 把用户的一条提问和后面那条 AI 解答加入错题本。
    @discardableResult
    static func addManualMistake(
        question: Message,
        solution: Message,
        note: String = "",
        conversation: Conversation,
        context: ModelContext
    ) -> Mistake {
        let mistake = Mistake(kind: .manual)
        mistake.questionText = question.content
        mistake.solution = solution.contentWithStudySources
        mistake.solutionStateJSON = solution.componentStateJSON
        mistake.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        mistake.sourceConversationID = conversation.id
        mistake.sourceMessageID = question.id
        ReviewSchedule.reset(mistake)
        context.insert(mistake)
        for (index, data) in question.imageData.enumerated() {
            let image = MistakeImage(data: data, index: index)
            context.insert(image)
            image.mistake = mistake
        }
        try? context.save()
        ReviewReminder.reschedule(in: context)

        let content = question.content.isEmpty
            ? "（题目是一张图片）解答：\n" + solution.content
            : question.content + "\n\n解答：\n" + solution.content
        classify(mistake, content: content, model: conversation.model, context: context)
        return mistake
    }

    // MARK: - 从汇编加入

    /// 把汇编里的一道原题加入错题本：题目、答案和图片都复制一份（见 docs/adr/0009）。
    static func addExamQuestion(_ question: ExamQuestion, context: ModelContext) {
        let mistake = Mistake(kind: .manual)
        var content = question.content
        var answer = question.answer
        context.insert(mistake)
        // 图片换成新的副本，删掉汇编后错题里的图仍然在。
        for image in question.images ?? [] {
            guard let data = image.data else { continue }
            let copy = StoredImage(data: data, contentType: image.contentType)
            context.insert(copy)
            copy.mistake = mistake
            content = content.replacingOccurrences(of: image.id.uuidString, with: copy.id.uuidString)
            answer = answer.replacingOccurrences(of: image.id.uuidString, with: copy.id.uuidString)
        }
        mistake.questionText = "**\(question.label)**\n\n" + content
        mistake.solution = answer.isEmpty ? "（这道题还没有答案，可以在汇编里点\"写 AI 解析\"。）" : answer
        mistake.note = question.answerKind == .ai ? "解答是 AI 解析" : ""
        mistake.subject = question.compilation?.subject
        ReviewSchedule.reset(mistake)
        try? context.save()
        ReviewReminder.reschedule(in: context)
        classify(mistake, content: CompilationCenter.textForModel(content), model: ModelLookup.defaultModel(in: context), context: context)
    }

    // MARK: - 补科目和知识点

    static func classify(_ mistake: Mistake, content: String, model: ChatModel?, context: ModelContext) {
        Task {
            let result = await classification(for: content, model: model ?? ModelLookup.defaultModel(in: context))
            if mistake.subject == nil { mistake.subject = result?.subject ?? .other }
            if mistake.topic.isEmpty { mistake.topic = result?.topic ?? "未分类" }
            try? context.save()
        }
    }

    static func classify(_ bookmark: Bookmark, model: ChatModel?, context: ModelContext) {
        Task {
            let content = PlainTextExporter.plainText(from: bookmark.content)
            let result = await classification(for: content, model: model ?? ModelLookup.defaultModel(in: context))
            if bookmark.subject == nil { bookmark.subject = result?.subject ?? .other }
            if bookmark.topic.isEmpty { bookmark.topic = result?.topic ?? "未分类" }
            try? context.save()
        }
    }

    /// 请模型分类。没有模型、请求失败或输出看不懂时返回 nil。
    private static func classification(for content: String, model: ChatModel?) async -> (subject: Subject, topic: String)? {
        guard let model, let provider = model.provider,
              let service = try? ChatServiceFactory.makeService(
                  kind: provider.kind,
                  baseURL: provider.baseURL,
                  apiKey: KeychainStore.apiKey(for: provider.id) ?? ""
              )
        else { return nil }
        var raw = ""
        do {
            for try await event in service.streamChat(SubjectClassifier.request(model: model.modelID, content: content)) {
                if case let .text(delta) = event { raw += delta }
                if raw.count > 400 { break }
            }
        } catch {
            return nil
        }
        return SubjectClassifier.parse(raw)
    }

    // MARK: - 新会话

    /// 新建一个会话并发出一条消息，例如"再来几道类似的"。返回 false 表示没有可用的模型。
    @discardableResult
    static func startConversation(
        title: String,
        prompt: String,
        images: [Data] = [],
        context: ModelContext,
        generation: GenerationCenter,
        navigation: AppNavigation
    ) throws -> Bool {
        guard let model = ModelLookup.defaultModel(in: context) else { throw GenerationError.noModel }
        guard images.isEmpty || model.supportsImages else { throw GenerationError.modelDoesNotSupportImages }
        let conversation = Conversation(title: title)
        conversation.titleIsAutomatic = false
        context.insert(conversation)
        conversation.model = model
        try context.save()
        try generation.send(prompt, images: images, in: conversation, context: context)
        navigation.selection = .conversation(conversation)
        return true
    }
}
