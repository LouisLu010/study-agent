import Foundation
import StudyKit
import SwiftData
import Testing
@testable import StudyAgent

private final class AnswerWriterService: ChatService, @unchecked Sendable {
    private let lock = NSLock()
    private var captured: [ChatRequest] = []
    private let reply: @Sendable (ChatRequest) -> String
    private let beforeReply: (@MainActor @Sendable () -> Void)?

    init(beforeReply: (@MainActor @Sendable () -> Void)? = nil, reply: @escaping @Sendable (ChatRequest) -> String) {
        self.beforeReply = beforeReply
        self.reply = reply
    }

    var requests: [ChatRequest] { lock.withLock { captured } }

    func streamChat(_ request: ChatRequest) -> AsyncThrowingStream<ChatStreamEvent, any Error> {
        lock.withLock { captured.append(request) }
        let text = reply(request)
        let beforeReply = beforeReply
        return AsyncThrowingStream { continuation in
            Task { @MainActor in
                beforeReply?()
                continuation.yield(.text(text))
                continuation.finish()
            }
        }
    }

    static func answers(_ request: ChatRequest, unavailable: Bool = false) -> String {
        let candidates = JSONValue.parse(request.messages.first?.text ?? "")?.arrayValue ?? []
        return JSONValue.object(["items": .array(candidates.map { candidate in
            ["id": candidate["id"] ?? "", "answer": .string(unavailable ? "" : #"答案：$x=\pm2$。由 $x^{2}=4$ 开方可得。"#),
             "reason": .string(unavailable ? "条件不足，无法确定" : "")]
        })]).jsonString
    }
}

@MainActor
@Suite(.serialized) struct CompilationAnswerWriterTests {
    private func fixture(count: Int = 1) throws -> (ModelContext, Compilation) {
        let container = try ModelContainer(for: Compilation.self, ExamQuestion.self, StoredImage.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let compilation = Compilation(request: "圆锥曲线")
        context.insert(compilation)
        for number in 1...count {
            let question = ExamQuestion(paperTitle: "数学卷", year: "2026", number: String(number), index: number - 1)
            question.content = "求 $x^{2}=4$ 的解。"
            context.insert(question)
            question.compilation = compilation
            CompilationQuestionReviewer.markReviewed(question)
        }
        try context.save()
        return (context, compilation)
    }

    private func writer(_ compilation: Compilation, _ context: ModelContext, _ service: AnswerWriterService) -> CompilationAnswerWriter {
        CompilationAnswerWriter(session: CompilationBatchSession(
            compilation: compilation, model: ChatModel(modelID: "test"), service: service, log: { _, _ in }
        ), context: context)
    }

    @Test func fillsOnlyMissingAnswersAndCachesCompletedWork() async throws {
        let (context, compilation) = try fixture(count: 6)
        let original = compilation.sortedQuestions[0]
        original.answer = "网站原答案"
        original.answerKind = .site
        original.answerSite = "试卷站"
        CompilationQuestionReviewer.markReviewed(original)
        compilation.pdfData = Data("old".utf8)
        let service = AnswerWriterService { AnswerWriterService.answers($0) }
        let filler = writer(compilation, context, service)
        try await filler.ensureAnswers()
        try await filler.ensureAnswers()
        #expect(service.requests.count == 2)
        #expect(service.requests.allSatisfy { !$0.webSearch && $0.tools.isEmpty })
        #expect(original.answer == "网站原答案" && original.answerKind == .site && original.answerSite == "试卷站")
        #expect(compilation.sortedQuestions.dropFirst().allSatisfy { !$0.answer.isEmpty && $0.answerKind == .ai && CompilationQuestionReviewer.isReviewed($0) })
        #expect(compilation.pdfData == nil)
        let saved = try #require(ModelContext(context.container).fetch(FetchDescriptor<Compilation>()).first)
        #expect(saved.sortedQuestions.allSatisfy { !$0.answer.isEmpty })
    }

    @Test func disabledAppendixMakesNoModelRequest() async throws {
        let (context, compilation) = try fixture()
        compilation.includeAnswers = false
        let service = AnswerWriterService { _ in "{}" }
        try await writer(compilation, context, service).ensureAnswers()
        #expect(service.requests.isEmpty)
        #expect(compilation.sortedQuestions[0].answer.isEmpty)
    }

    @Test func malformedReplyDoesNotSaveAPartialAnswer() async throws {
        let (context, compilation) = try fixture(count: 2)
        let service = AnswerWriterService { _ in #"{"items":["# }
        await #expect(throws: CompilationQuestionReview.ParseError.self) { try await writer(compilation, context, service).ensureAnswers() }
        #expect(compilation.sortedQuestions.allSatisfy { $0.answer.isEmpty })
    }

    @Test func modelCannotSolveQuestionReportsReasonAndLeavesAnswerEmpty() async throws {
        let (context, compilation) = try fixture()
        let service = AnswerWriterService { AnswerWriterService.answers($0, unavailable: true) }
        await #expect(throws: CompilationAnswerWriter.WriteError.self) { try await writer(compilation, context, service).ensureAnswers() }
        #expect(compilation.sortedQuestions[0].answer.isEmpty)
        #expect(compilation.sortedQuestions[0].answerKind == .none)
    }

    @Test func missingImagesAreNotSilentlySolvedFromPlaceholders() async throws {
        let (context, compilation) = try fixture()
        let question = compilation.sortedQuestions[0]
        question.content += "\n![](sa-asset:\(UUID()))"
        CompilationQuestionReviewer.markReviewed(question)
        let service = AnswerWriterService { AnswerWriterService.answers($0) }
        await #expect(throws: CompilationAnswerWriter.WriteError.self) { try await writer(compilation, context, service).ensureAnswers() }
        #expect(service.requests.isEmpty && question.answer.isEmpty)
    }

    @Test func editsWhileGeneratingAreNeverOverwritten() async throws {
        let (context, compilation) = try fixture()
        let question = compilation.sortedQuestions[0]
        let service = AnswerWriterService(beforeReply: {
            question.answer = "用户新补的答案"
            question.answerKind = .official
        }) { AnswerWriterService.answers($0) }
        await #expect(throws: CompilationAnswerWriter.WriteError.changed) { try await writer(compilation, context, service).ensureAnswers() }
        #expect(question.answer == "用户新补的答案" && question.answerKind == .official)
    }

    @Test func deletingQuestionWhileGeneratingCannotRecreateIt() async throws {
        let (context, compilation) = try fixture()
        let question = compilation.sortedQuestions[0]
        let service = AnswerWriterService(beforeReply: { context.delete(question); try? context.save() }) { AnswerWriterService.answers($0) }
        await #expect(throws: CompilationAnswerWriter.WriteError.changed) { try await writer(compilation, context, service).ensureAnswers() }
        #expect(try context.fetchCount(FetchDescriptor<ExamQuestion>()) == 0)
    }

    @Test func switchingOffAnswersWhileGeneratingDoesNotWriteReply() async throws {
        let (context, compilation) = try fixture()
        let service = AnswerWriterService(beforeReply: { compilation.includeAnswers = false }) { AnswerWriterService.answers($0) }
        try await writer(compilation, context, service).ensureAnswers()
        #expect(compilation.sortedQuestions[0].answer.isEmpty)
    }

    @Test func anotherWindowSavingAnswerPreventsStaleModelOverwrite() async throws {
        let (context, compilation) = try fixture()
        let container = context.container
        let id = compilation.sortedQuestions[0].id
        let service = AnswerWriterService(beforeReply: {
            let other = ModelContext(container)
            if let question = try? other.fetch(FetchDescriptor<ExamQuestion>(predicate: #Predicate { $0.id == id })).first {
                question.answer = "另一窗口的答案"
                try? other.save()
            }
        }) { AnswerWriterService.answers($0) }
        await #expect(throws: CompilationAnswerWriter.WriteError.changed) { try await writer(compilation, context, service).ensureAnswers() }
        let saved = try #require(ModelContext(container).fetch(FetchDescriptor<ExamQuestion>()).first)
        #expect(saved.answer == "另一窗口的答案")
    }

    @Test func arrangementCannotOverrideUserAnswerPreference() async throws {
        let (context, compilation) = try fixture()
        let service = AnswerWriterService { _ in "{}" }
        for preference in [true, false] {
            compilation.includeAnswers = preference
            let toolbox = CompilationToolbox(compilation: compilation, context: context, model: ChatModel(modelID: "test"), service: service, phase: .arranging, log: { _, _ in })
            _ = try await toolbox.execute(ToolCall(id: "pdf", name: "make_pdf", arguments: "{\"include_answers\":\(!preference)}"))
            #expect(compilation.includeAnswers == preference)
            #expect(toolbox.pdfRequested)
        }
    }

    @Test func pdfRejectsMissingAnswersBeforeStartingWebView() async throws {
        let document = CompilationPDF.Document(title: "测试", subtitle: "", includeAnswers: true,
            questions: [.init(label: "1", content: "$x^2=4$", answer: "", answerLabel: "", group: "")])
        await #expect(throws: CompilationPDF.GenerationError.missingAnswers) { try await CompilationPDF.make(document) }
    }
}
