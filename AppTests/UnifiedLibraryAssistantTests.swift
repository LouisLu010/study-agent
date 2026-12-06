import Foundation
import StudyKit
import SwiftData
import Testing
@testable import StudyAgent

func assistantCall(_ name: String, _ fields: JSONValue) -> ToolCall {
    ToolCall(id: UUID().uuidString, name: name, arguments: fields.jsonString)
}

private func libraryRead(_ id: UUID) -> ChatStreamEvent {
    .toolCall(assistantCall("read_cards", ["ids": [.string(id.uuidString)]]))
}

private func libraryUpdate(_ request: ChatRequest, id: UUID) -> ChatStreamEvent {
    let result = request.messages.last?.toolResults.first?.content ?? ""
    let revision = JSONValue.parse(result)?["cards"]?.arrayValue?.first?["revision"]?.stringValue ?? "missing"
    return .toolCall(assistantCall("update_cards", ["updates": [[
        "id": .string(id.uuidString), "revision": .string(revision), "title": "导数定义", "content": "精简后的定义与必要条件。",
        "example": "", "subject": "数学", "topic": "导数",
    ]]]))
}

@MainActor
@Suite struct UnifiedLibraryAssistantTests {
    private func request() -> ChatRequest {
        ChatRequest(model: "test", messages: [.init(role: .user, text: "整理资料")])
    }

    @Test func unifiedReplySavesChangesReferencesAndUsageAndUndoSurvivesReopening() async throws {
        let fixture = try StudyAssistantFixture()
        let id = fixture.card.id
        let original = fixture.card.content
        let service = StudyAssistantService { request, index in
            switch index {
            case 0: .events([libraryRead(id), .usage(input: 100, output: 20)])
            case 1: .events([libraryUpdate(request, id: id), .usage(input: 200, output: 40)])
            default: .events([.text("已整理，可撤销。"), .usage(input: 300, output: 10)])
            }
        }
        let reply = fixture.reply()
        #expect(try await fixture.runner(reply).run(service: service, request: request()))
        #expect(reply.content == "已整理，可撤销。")
        #expect(fixture.card.content == "精简后的定义与必要条件。")
        #expect(service.requests.count == 3 && service.requests.first?.tools == StudyAssistantTools.tools)
        #expect(abs((reply.costCNY ?? 0) - 0.00148) < 0.0000001)
        #expect(reply.studyReferences.first?.recordID == id)
        try fixture.context.save()
        let reopened = ModelContext(fixture.container)
        let conversation = try #require(reopened.fetch(FetchDescriptor<Conversation>()).first { $0.id == fixture.current.id })
        let history = try StudyAssistantChange.history(in: conversation)
        #expect(history.count == 1 && history[0].replyID == reply.id)
        try StudyAssistantChange.undoLatest(in: conversation, context: reopened)
        #expect(try StudyAssistantChange.history(in: conversation).allSatisfy(\.undone))
        #expect(try ModelContext(fixture.container).fetch(FetchDescriptor<ConceptCard>()).first?.content == original)
    }

    @Test func nextTurnCannotReuseAReadOrExposeToolTranscripts() async throws {
        let fixture = try StudyAssistantFixture()
        let id = fixture.card.id
        let service = StudyAssistantService { _, index in
            switch index {
            case 0: .events([libraryRead(id)])
            case 1: .events([.text("已读取。")])
            case 2: .events([.toolCall(assistantCall("update_cards", ["updates": [[
                "id": .string(id.uuidString), "revision": "old", "title": "错误", "content": "不应写入",
                "example": "", "subject": "数学", "topic": "导数",
            ]]]))])
            default: .events([.text("需要重新读取。")])
            }
        }
        let generation = GenerationCenter(service: service)
        try generation.send("读取", in: fixture.current, context: fixture.context)
        try await wait(generation, fixture.current)
        try generation.send("整理", in: fixture.current, context: fixture.context)
        try await wait(generation, fixture.current)
        #expect(service.requests[2].messages.allSatisfy { $0.toolCalls.isEmpty && $0.toolResults.isEmpty && $0.thinking.isEmpty })
        #expect(!service.requests[2].messages.contains { $0.text.contains(fixture.card.content) })
        #expect(fixture.card.title == "单调性")
        #expect(try StudyAssistantChange.history(in: fixture.current).isEmpty)
        #expect(service.requests.last?.messages.last?.toolResults.first?.content.contains("error") == true)
    }

    @Test(arguments: [false, true])
    func failureOrCancellationPreservesCommittedChanges(cancel: Bool) async throws {
        let fixture = try StudyAssistantFixture()
        let id = fixture.card.id
        let service = StudyAssistantService { request, index in
            switch index {
            case 0: .events([libraryRead(id)])
            case 1: .events([libraryUpdate(request, id: id)])
            default: cancel ? .hold : .failure(.server(message: "测试服务中断"))
            }
        }
        let generation = GenerationCenter(service: service)
        try generation.send("整理", in: fixture.current, context: fixture.context)
        for _ in 0..<300 where service.requests.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
        if cancel { generation.stop(fixture.current) }
        try await wait(generation, fixture.current)
        #expect(fixture.current.sortedMessages.last?.status == (cancel ? .stopped : .failed))
        #expect(service.requests.count == 3)
        #expect(try StudyAssistantChange.history(in: fixture.current).count == 1)
        try StudyAssistantChange.undoLatest(in: fixture.current, context: fixture.context)
        #expect(fixture.card.title == "单调性")
    }

    @Test func regenerationCannotRepeatWritesAndVersionsKeepTheJournal() async throws {
        let fixture = try StudyAssistantFixture()
        let id = fixture.card.id
        let service = StudyAssistantService { request, index in
            switch index {
            case 0: .events([libraryRead(id)])
            case 1: .events([libraryUpdate(request, id: id)])
            default: .events([.text("已整理。")])
            }
        }
        let generation = GenerationCenter(service: service)
        try generation.send("整理", in: fixture.current, context: fixture.context)
        try await wait(generation, fixture.current)
        let reply = try #require(fixture.current.sortedMessages.last)
        try generation.regenerate(reply, in: fixture.current, context: fixture.context)
        try await wait(generation, fixture.current)
        #expect(service.requests.last?.tools == StudyAssistantTools.readOnlyTools)
        #expect(service.requests.last?.messages.last?.text.contains("已保存") == true)
        #expect(try StudyAssistantChange.history(in: fixture.current).count == 1)
        generation.selectVersion(0, of: reply, in: fixture.current, context: fixture.context)
        #expect(try StudyAssistantChange.history(in: fixture.current).count == 1)
        try StudyAssistantChange.undoLatest(in: fixture.current, context: fixture.context)
        #expect(fixture.card.title == "单调性")
    }

    @Test func intermediateChunksStayTogetherAndBufferedTextSurvivesFailure() async throws {
        let fixture = try StudyAssistantFixture()
        let id = fixture.card.id
        let service = StudyAssistantService { _, index in
            switch index {
            case 0: .events([.text("先读取。"), libraryRead(id)])
            case 1: .events([.text("已读完，"), .text("继续查看。"), .toolCall(studySearch())])
            default: .failure(.server(message: "中断"))
            }
        }
        let reply = fixture.reply()
        await #expect(throws: ChatServiceError.self) { try await fixture.runner(reply).run(service: service, request: request()) }
        #expect(reply.content == "先读取。\n\n已读完，继续查看。")
    }

    @Test func libraryReadsShareTheContentBudgetWithoutACallCountCap() async throws {
        let fixture = try StudyAssistantFixture()
        let id = fixture.card.id
        let service = StudyAssistantService { _, index in
            index < 30 ? .events([libraryRead(id)]) : .events([.text("已完成。")])
        }
        #expect(try await fixture.runner(fixture.reply()).run(service: service, request: request()))
        #expect(service.requests.count == 31)
        fixture.card.content = String(repeating: "a", count: 110_000)
        try fixture.context.save()
        let large = StudyAssistantService { _, _ in .events([libraryRead(id)]) }
        let reply = fixture.reply()
        #expect(try await !fixture.runner(reply).run(service: large, request: request()))
        #expect(large.requests.count == 2 && reply.content.contains("读取内容已达到上限"))
    }

    @Test func longRepliesPublishInBatchesWithoutLosingText() async throws {
        let fixture = try StudyAssistantFixture()
        let chunk = "中文👨‍👩‍👧‍👦 $x^2$\n"
        let count = 2_000
        let service = StudyAssistantService { _, _ in .events((0..<count).map { _ in .text(chunk) } + [.reasoning("完整思考")]) }
        let reply = fixture.reply()
        var publications = 0
        let runner = StudyAssistantReply(reply: reply, context: fixture.context, conversationID: fixture.current.id, price: nil, rate: 1,
                                         onProgress: { publications += 1 })
        #expect(try await runner.run(service: service, request: request()))
        #expect(reply.content == String(repeating: chunk, count: count))
        #expect(reply.reasoning == "完整思考")
        #expect(publications < count / 10)
        #expect(publications >= 2)
        print("学习助手流式验证：\(count) 个片段，\(publications) 次文字发布，\(reply.content.count) 个字符完整保留。")
    }

    @Test func unsupportedToolsHaveTheUnifiedErrorAndMissingModelDoesNotCallService() async throws {
        let fixture = try StudyAssistantFixture()
        let service = StudyAssistantService { _, _ in .failure(.http(status: 400, message: "tools are unsupported")) }
        let generation = GenerationCenter(service: service)
        try generation.send("整理", in: fixture.current, context: fixture.context)
        try await wait(generation, fixture.current)
        #expect(fixture.current.sortedMessages.last?.errorText?.contains("学习助手") == true)
        fixture.current.model = nil
        #expect(throws: GenerationError.noModel) { try generation.send("继续", in: fixture.current, context: fixture.context) }
        #expect(service.requests.count == 1)
    }

    private func wait(_ generation: GenerationCenter, _ conversation: Conversation) async throws {
        for _ in 0..<500 {
            if !generation.isGenerating(conversation) { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("生成没有及时结束")
        generation.stop(conversation)
    }
}
