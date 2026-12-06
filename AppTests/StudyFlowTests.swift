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
}
