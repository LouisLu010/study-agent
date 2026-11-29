import Foundation
import Testing
@testable import StudyKit

@Suite struct CompilationAnswersTests {
    private let first = CompilationAnswers.Candidate(id: "Q1", label: "第 1 题", content: "求 $x^{2}=4$ 的解。")
    private let second = CompilationAnswers.Candidate(id: "Q2", label: "第 2 题", content: "如图所示，求值。")

    private func item(_ id: String, _ answer: String, reason: String = "") -> JSONValue {
        ["id": .string(id), "answer": .string(answer), "reason": .string(reason)]
    }

    @Test func requestsOnlyLocalQuestionsAndPreservesVisionAndReasoningSettings() {
        let request = CompilationAnswers.request(model: "model", candidates: [first], images: [Data([1, 2])], reasoningEffort: .high)
        #expect(!request.webSearch && request.tools.isEmpty)
        #expect(request.reasoningEffort == .high)
        #expect(request.messages.first?.images == [Data([1, 2])])
        #expect(request.messages.first?.text.contains(first.content) == true)
        #expect(request.systemPrompt?.contains("LaTeX") == true)
    }

    @Test func parsesAnswersInInputOrderAndExplicitUnavailability() throws {
        let json: JSONValue = ["items": .array([item("Q2", "", reason: "缺少图中的条件"), item("Q1", #"答案：$x=\pm2$。"#)])]
        let result = try CompilationAnswers.parse("```json\n\(json.jsonString)\n```", candidates: [first, second])
        #expect(result.map(\.id) == ["Q1", "Q2"])
        #expect(result[0].answer == #"答案：$x=\pm2$。"#)
        #expect(result[1].answer.isEmpty && result[1].reason == "缺少图中的条件")
    }

    @Test func rejectsMissingDuplicatedForeignIDsAndPartialJSON() {
        for raw in [
            "{}", "{\"items\":[", JSONValue.object(["items": []]).jsonString,
            JSONValue.object(["items": .array([item("Q1", "2"), item("Q1", "2")])]).jsonString,
            JSONValue.object(["items": .array([item("Q1", "2"), item("Q3", "2")])]).jsonString,
        ] {
            #expect(throws: CompilationQuestionReview.ParseError.self) { try CompilationAnswers.parse(raw, candidates: [first, second]) }
        }
    }

    @Test func rejectsEmptyUnexplainedPlaceholderAndInventedImageAnswers() {
        for answer in ["", "略", "暂无答案", "![](sa-image:0)", "![](https://example.com/new.png)"] {
            let json: JSONValue = ["items": .array([item("Q1", answer)])]
            #expect(throws: CompilationQuestionReview.ParseError.self) { try CompilationAnswers.parse(json.jsonString, candidates: [first]) }
        }
    }
}
