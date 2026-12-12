import Foundation
import StudyKit
import SwiftData
import Testing
@testable import StudyAgent

@MainActor
@Suite struct StudyFlowTests {
    @Test func newStandardAnswerConflictsInsteadOfSilentlyReplacingSavedAnswer() throws {
        let container = try ModelContainer(for: Schema(StudyAgentSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let conversation = Conversation()
        let message = Message(role: .assistant, content: "测验", index: 0)
        context.insert(conversation)
        context.insert(message)
        message.conversation = conversation
        let question: [String: Any] = ["type":"number", "question":"18g 水是多少 mol？", "answer":2, "subject":"化学", "topic":"物质的量"]
        StudyCenter.recordQuizResult(["question":question,"answer":["input":"1"],"correct":false], conversation: conversation, message: message, context: context)
        let mistake = try #require(context.fetch(FetchDescriptor<Mistake>()).first)
        #expect(Mistake.quizAnswerText(mistake.questionJSON) == "2")
        var current = question
        current["answer"] = 1
        StudyCenter.recordQuizResult(["question":current,"answer":["input":"1"],"correct":true], conversation: conversation, message: message, context: context)
        #expect(mistake.hasQuizAnswerConflict)
        #expect(Mistake.quizAnswerText(mistake.quizAnswerConflictJSON) == "1")
        #expect(!ReviewSchedule.isDue(mistake))
        #expect(try context.fetchCount(FetchDescriptor<StudyEvent>()) == 1)
        #expect(mistake.correctQuizAnswer("1"))
        #expect(Mistake.quizAnswerText(mistake.questionJSON) == "1")
        #expect(mistake.wrongAnswerJSON.isEmpty)
        #expect(!mistake.hasQuizAnswerConflict)
    }

    @Test func followUpPreservesQuestionOptionsAndImageAttachment() throws {
        let quiz = Mistake(kind: .quiz)
        quiz.questionJSON = #"{"type":"choice","question":"函数的零点？","options":["0","1","2"],"answer":"B"}"#
        #expect(MistakePrompts.similar(to: quiz).contains("\"options\""))
        #expect(MistakePrompts.followUp("为什么？", about: quiz).contains("函数的零点"))
        let manual = Mistake(kind: .manual)
        let bytes = Data([0xFF, 0xD8, 0xFF, 0xD9])
        manual.images = [MistakeImage(data: bytes, index: 0)]
        manual.solution = "原来解答"
        #expect(try MistakePrompts.images(for: manual) == [bytes])
        #expect(MistakePrompts.similar(to: manual).contains("原题见附图"))
        #expect(MistakePrompts.followUp("再讲讲", about: manual).contains("原来解答"))
    }

    @Test func componentAndWholeReplyBookmarksToggleIndependently() throws {
        let container = try ModelContainer(for: Schema(StudyAgentSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let markdown = "```graph\n{\"functions\":[{\"expr\":\"x^2\"}]}\n```"
        let message = Message(role: .assistant, content: "二次函数\n\n" + markdown, index: 0)
        context.insert(message)

        #expect(try StudyCenter.toggleComponentBookmark(message, componentKey: "c0", type: "graph", markdown: "\n" + markdown + "\n", title: "抛物线", context: context))
        #expect(StudyCenter.bookmark(for: message.id, in: context) == nil)
        #expect(StudyCenter.bookmarkedComponentContents(for: message.id, in: context) == [markdown])
        #expect(StudyCenter.toggleBookmark(message, context: context))
        #expect(StudyCenter.bookmark(for: message.id, in: context)?.content == message.content)
        #expect(try context.fetchCount(FetchDescriptor<Bookmark>()) == 2)

        let stillBookmarked = try StudyCenter.toggleComponentBookmark(message, componentKey: "c0", type: "graph", markdown: markdown, title: "抛物线", context: context)
        #expect(!stillBookmarked)
        #expect(StudyCenter.bookmarkedComponentContents(for: message.id, in: context).isEmpty)
        #expect(StudyCenter.bookmark(for: message.id, in: context) != nil)
    }

    @Test func componentBookmarkKeepsItsSnapshotAfterSourceConversationIsDeleted() throws {
        let container = try ModelContainer(for: Schema(StudyAgentSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let conversation = Conversation(title: "抛物线")
        let params = #""params":[{"name":"a","min":0,"max":5,"value":2}]"#
        let first = "```graph\n{\"functions\":[{\"expr\":\"a*x^2\"}],\(params)}\n```"
        let markdown = "```graph\n{\"functions\":[{\"expr\":\"a*x\"}],\(params)}\n```"
        let message = Message(role: .assistant, content: first + "\n\n" + markdown, index: 0)
        context.insert(conversation)
        context.insert(message)
        message.conversation = conversation
        message.componentStateJSON = #"{"c0":{"a":1},"c1":{"a":3}}"#
        let messageID = message.id
        let conversationID = conversation.id

        #expect(try StudyCenter.toggleComponentBookmark(message, componentKey: "c1", type: "graph", markdown: markdown, title: "", context: context))
        message.componentStateJSON = #"{"c1":{"a":4}}"#
        context.delete(conversation)
        try context.save()

        let reopened = ModelContext(container)
        #expect(try reopened.fetchCount(FetchDescriptor<Conversation>()) == 0)
        let savedBookmark = try StudyCenter.componentBookmark(for: messageID, markdown: markdown, in: reopened)
        let bookmark = try #require(savedBookmark)
        #expect(bookmark.sourceConversationID == conversationID)
        #expect(bookmark.title == "抛物线 · 坐标图")
        #expect(bookmark.content == markdown)
        #expect(bookmark.componentStateJSON == #"{"c0":{"a":3}}"#)
    }
}
