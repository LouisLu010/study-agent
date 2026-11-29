import Foundation
import Testing
@testable import StudyKit

@Suite struct StudyAssistantMutationToolsTests {
    private let id = UUID()

    private var samples: [(String, JSONValue)] { [
        ("rename_study_record", ["kind": "conversation", "id": .string(id.uuidString), "revision": "read", "title": "新标题"]),
        ("update_study_mistake", ["id": .string(id.uuidString), "revision": "read", "subject": "数学", "topic": "函数", "note": "备注"]),
        ("create_study_canvas", ["title": "专题"]),
        ("add_record_to_canvas", ["canvas_id": .string(id.uuidString), "canvas_revision": "canvas", "kind": "note", "id": .string(id.uuidString), "revision": "read"]),
        ("create_study_card", ["title": "定义", "content": "正文", "example": "", "subject": "", "topic": ""]),
    ] }

    private func parse(_ name: String, _ input: JSONValue) throws -> StudyAssistantMutationTools.Action {
        try StudyAssistantMutationTools.parse(ToolCall(id: "test", name: name, arguments: input.jsonString))
    }

    @Test func parsesAllOperations() throws {
        let parsed = try samples.map { try parse($0.0, $0.1) }
        #expect(parsed == [.rename(kind: .conversation, id: id, revision: "read", title: "新标题"),
                           .updateMistake(id: id, revision: "read", subject: .math, topic: "函数", note: "备注"),
                           .createCanvas(title: "专题"), .addToCanvas(canvasID: id, canvasRevision: "canvas", kind: .note, id: id, revision: "read"),
                           .createCard(title: "定义", content: "正文", example: "", subject: nil, topic: "")])
    }

    @Test func rejectsMissingExtraWrongTypesAndInvalidValues() {
        for (name, input) in samples {
            for key in input.objectValue!.keys {
                var fields = input.objectValue!
                fields.removeValue(forKey: key)
                #expect(throws: StudyAssistantTools.ArgumentError.self) { try parse(name, .object(fields)) }
                fields = input.objectValue!
                fields[key] = 1
                #expect(throws: StudyAssistantTools.ArgumentError.self) { try parse(name, .object(fields)) }
            }
            var fields = input.objectValue!
            fields["delete"] = true
            #expect(throws: StudyAssistantTools.ArgumentError.self) { try parse(name, .object(fields)) }
            for key in ["id", "canvas_id", "kind", "subject"] where fields[key] != nil {
                fields = input.objectValue!
                fields[key] = "invalid"
                #expect(throws: StudyAssistantTools.ArgumentError.self) { try parse(name, .object(fields)) }
            }
        }
        for title in ["  ", String(repeating: "字", count: 161)] {
            #expect(throws: StudyAssistantTools.ArgumentError.self) { try parse("create_study_canvas", ["title": .string(title)]) }
        }
        #expect(throws: StudyAssistantTools.ArgumentError.self) { try parse("delete_all", [:]) }
        #expect(throws: StudyAssistantTools.ArgumentError.self) { try parse("create_study_canvas", .null) }
    }

    @Test func schemasAreStrictAndReplayOnlyExposesReads() throws {
        #expect(Set(StudyAssistantMutationTools.tools.map(\.name)) == Set(StudyAssistantMutationTools.Name.allCases.map(\.rawValue)))
        for tool in StudyAssistantMutationTools.tools {
            let properties = try #require(tool.parameters["properties"]?.objectValue)
            let required = try #require(tool.parameters["required"]?.arrayValue)
            #expect(Set(properties.keys) == Set(required.compactMap(\.stringValue)))
            #expect(tool.parameters["additionalProperties"] == false)
        }
        let request = StudyAssistantTools.prepare(ChatRequest(model: "test", messages: []), allowsChanges: false)
        #expect(request.tools == StudyAssistantTools.readOnlyTools)
        #expect(Set(request.tools.map(\.name)).isDisjoint(with: StudyAssistantMutationTools.Name.allCases.map(\.rawValue)))
        #expect(request.systemPrompt?.contains("重新生成已经执行过操作") == true)
    }
}
