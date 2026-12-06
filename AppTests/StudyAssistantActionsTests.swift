import Foundation
import StudyKit
import SwiftData
import Testing
@testable import StudyAgent

@MainActor
@Suite struct StudyAssistantActionsTests {
    private func execute(_ toolbox: StudyAssistantToolbox, _ name: String, _ fields: JSONValue) async throws -> JSONValue {
        let result = try await toolbox.execute(assistantCall(name, fields))
        return try #require(JSONValue.parse(result.content))
    }

    private func read(_ toolbox: StudyAssistantToolbox, _ kind: StudyRecordKind, _ id: UUID) async throws -> String {
        let result = try await toolbox.execute(studyRead(kind: kind, id: id))
        return try #require(JSONValue.parse(result.content)?["revision"]?.stringValue)
    }

    private func rename(_ toolbox: StudyAssistantToolbox, kind: StudyRecordKind, id: UUID, revision: String, title: String) async throws {
        _ = try await execute(toolbox, "rename_study_record", ["kind": .string(kind.rawValue), "id": .string(id.uuidString),
                                                                 "revision": .string(revision), "title": .string(title)])
    }

    @Test(arguments: [StudyRecordKind.conversation, .compilation, .canvas])
    func renamesRealRecordsAndRestoresFields(kind: StudyRecordKind) async throws {
        let fixture = try StudyAssistantFixture()
        let record: StudyRecord = switch kind {
        case .conversation: .conversation(fixture.conversation)
        case .compilation: .compilation(fixture.compilation)
        default: .canvas(fixture.canvas)
        }
        let original = try StudyAssistantChange.Metadata(record)
        let toolbox = fixture.toolbox()
        let revision = try await read(toolbox, kind, record.id)
        try await rename(toolbox, kind: kind, id: record.id, revision: revision, title: "新的名称")
        #expect(record.title == "新的名称")
        if kind == .conversation { #expect(!fixture.conversation.titleIsAutomatic) }
        let stored = try StudyRecordStore.find(kind: kind, id: record.id, in: ModelContext(fixture.container))
        let saved = try #require(stored)
        #expect(saved.title == "新的名称")
        try StudyAssistantChange.undoLatest(in: fixture.current, context: fixture.context)
        #expect(try StudyAssistantChange.Metadata(record) == original)
        #expect(try StudyAssistantChange.history(in: fixture.current).allSatisfy(\.undone))
    }

    @Test func mistakeUpdatesLeaveQuestionsAndReviewProgressIntact() async throws {
        let fixture = try StudyAssistantFixture()
        let toolbox = fixture.toolbox()
        let revision = try await read(toolbox, .mistake, fixture.mistake.id)
        let originalQuestion = fixture.mistake.questionJSON
        let originalNote = fixture.mistake.note
        _ = try await execute(toolbox, "update_study_mistake", ["id": .string(fixture.mistake.id.uuidString), "revision": .string(revision),
                                                               "subject": "物理", "topic": "受力分析", "note": "先画受力图"])
        #expect(fixture.mistake.subject == .physics && fixture.mistake.topic == "受力分析" && fixture.mistake.note == "先画受力图")
        #expect(fixture.mistake.questionJSON == originalQuestion && fixture.mistake.reviewCount == 2)
        fixture.mistake.reviewCount = 3
        try fixture.context.save()
        try StudyAssistantChange.undoLatest(in: fixture.current, context: fixture.context)
        #expect(fixture.mistake.subject == .math && fixture.mistake.note == originalNote)
        #expect(fixture.mistake.reviewCount == 3 && fixture.mistake.questionJSON == originalQuestion)
    }

    @Test func createCanvasCopyImagesAvoidDuplicatesAndUndoInOrder() async throws {
        let fixture = try StudyAssistantFixture()
        let image = StoredImage(data: Data([1, 2, 3]), contentType: "image/png")
        fixture.context.insert(image)
        fixture.card.content += "\n![](sa-asset:\(image.id.uuidString))"
        try fixture.context.save()
        let toolbox = fixture.toolbox()
        let created = try await execute(toolbox, "create_study_canvas", ["title": "专题画布"])
        let id = try #require(created["id"]?.stringValue.flatMap(UUID.init(uuidString:)))
        let revision = try #require(created["revision"]?.stringValue)
        let cardRevision = try await read(toolbox, .card, fixture.card.id)
        var fields: [String: JSONValue] = ["canvas_id": .string(id.uuidString), "canvas_revision": .string(revision), "kind": "card",
                                          "id": .string(fixture.card.id.uuidString), "revision": .string(cardRevision)]
        let added = try await execute(toolbox, "add_record_to_canvas", .object(fields))
        let canvas = try #require(fixture.context.fetch(FetchDescriptor<StudyCanvas>()).first { $0.id == id })
        let item = try #require(canvas.sortedItems.first)
        let copy = try #require(item.images?.first)
        #expect(copy.id != image.id && copy.data == image.data)
        #expect(item.content.contains(copy.id.uuidString) && !item.content.contains(image.id.uuidString))
        #expect(item.sourceReference?.recordID == fixture.card.id)
        fields["canvas_revision"] = added["revision"]
        _ = try await execute(toolbox, "add_record_to_canvas", .object(fields))
        #expect(canvas.sortedItems.count == 1)
        #expect(try StudyAssistantChange.history(in: fixture.current).count == 2)
        try StudyAssistantChange.undoLatest(in: fixture.current, context: fixture.context)
        #expect(canvas.sortedItems.isEmpty)
        try StudyAssistantChange.undoLatest(in: fixture.current, context: fixture.context)
        #expect(try fixture.context.fetch(FetchDescriptor<StudyCanvas>()).allSatisfy { $0.id != id })
        #expect(image.data == Data([1, 2, 3]))
    }

    @Test func noteAndConversationCopiesKeepImagesComponentsAndSourceEntries() async throws {
        let fixture = try StudyAssistantFixture()
        let image = StoredImage(data: Data([4, 5, 6]), contentType: "image/png")
        fixture.context.insert(image)
        fixture.note.content += "\n![](sa-asset:\(image.id.uuidString))"
        fixture.note.componentStateJSON = "{\"note\":true}"
        let message = try #require(fixture.conversation.sortedMessages.first)
        message.componentStateJSON = "{\"choice\":1}"
        let attachment = Attachment(data: Data([7, 8, 9]), index: 0)
        fixture.context.insert(attachment)
        attachment.message = message
        try fixture.context.save()
        let toolbox = fixture.toolbox()
        for record in [StudyRecord.note(fixture.note), .conversation(fixture.conversation)] {
            let sourceRevision = try await read(toolbox, record.kind, record.id)
            let canvasRevision = try await read(toolbox, .canvas, fixture.canvas.id)
            _ = try await execute(toolbox, "add_record_to_canvas", ["canvas_id": .string(fixture.canvas.id.uuidString),
                                                                    "canvas_revision": .string(canvasRevision), "kind": .string(record.kind.rawValue),
                                                                    "id": .string(record.id.uuidString), "revision": .string(sourceRevision)])
        }
        let items = fixture.canvas.sortedItems
        #expect(items.count == 2 && items.allSatisfy { $0.images?.count == 1 })
        #expect(items[0].componentStateJSON == fixture.note.componentStateJSON)
        // 会话按消息拆开（第十七版），组件状态跟着那条消息的卡走。
        #expect(items[1].componentStateJSON == message.componentStateJSON)
        #expect(items[1].sourceRecordID == fixture.conversation.id && items[1].sourceLocation.contains("第 1 条"))
        #expect(toolbox.references.contains { $0.kind == .note })
        #expect(toolbox.references.contains { $0.kind == .canvas })
    }

    @Test func conversationIsSplitIntoPlacedCardsAndUndoneTogether() async throws {
        let fixture = try StudyAssistantFixture()
        let reply = Message(role: .assistant, content: "导数小于零时函数递减。", index: 1)
        fixture.context.insert(reply)
        reply.conversation = fixture.conversation
        let existing = try StudyCanvasStore.add(.init(title: "已有", content: "已有内容"), to: fixture.canvas,
                                                at: MapPoint(x: 0, y: 0), context: fixture.context)
        try fixture.context.save()
        let toolbox = fixture.toolbox()
        let sourceRevision = try await read(toolbox, .conversation, fixture.conversation.id)
        let canvasRevision = try await read(toolbox, .canvas, fixture.canvas.id)
        _ = try await execute(toolbox, "add_record_to_canvas", ["canvas_id": .string(fixture.canvas.id.uuidString),
                                                                "canvas_revision": .string(canvasRevision), "kind": "conversation",
                                                                "id": .string(fixture.conversation.id.uuidString), "revision": .string(sourceRevision)])
        let added = fixture.canvas.sortedItems.filter { $0.id != existing.id }
        #expect(added.count == 2)
        #expect(added.allSatisfy { $0.sourceRecordID == fixture.conversation.id })
        let frames = fixture.canvas.sortedItems.map(\.frame)
        for (index, frame) in frames.enumerated() {
            for other in frames[(index + 1)...] { #expect(!frame.intersects(other)) }
        }
        #expect(added.allSatisfy { $0.x > existing.frame.maxX })
        try StudyAssistantChange.undoLatest(in: fixture.current, context: fixture.context)
        #expect(fixture.canvas.sortedItems.map(\.id) == [existing.id])
    }

    @Test func createCardSavesConversationSourceAndCanBeUndone() async throws {
        let fixture = try StudyAssistantFixture()
        let toolbox = fixture.toolbox()
        let result = try await execute(toolbox, "create_study_card", ["title": "新知识", "content": "必要条件与公式 $x^2$。",
                                                                    "example": "例子", "subject": "数学", "topic": "函数"])
        let id = try #require(result["id"]?.stringValue.flatMap(UUID.init(uuidString:)))
        let created = try #require(fixture.context.fetch(FetchDescriptor<ConceptCard>()).first { $0.id == id })
        #expect(created.sourceConversationID == fixture.current.id && created.sources.isEmpty)
        #expect(created.example == "例子" && created.subject == .math)
        try StudyAssistantChange.undoLatest(in: fixture.current, context: fixture.context)
        #expect(try fixture.context.fetch(FetchDescriptor<ConceptCard>()).allSatisfy { $0.id != id })
        await #expect(throws: StudyAssistantTools.ArgumentError.self) {
            try await execute(toolbox, "create_study_card", ["title": "伪造图片", "content": .string("![](sa-asset:\(UUID().uuidString))"),
                                                             "example": "", "subject": "", "topic": ""])
        }
    }

    @Test func rejectsUnreadHiddenCurrentChangedAndExternallyChangedRecords() async throws {
        let fixture = try StudyAssistantFixture()
        let toolbox = fixture.toolbox()
        await #expect(throws: StudyAssistantTools.ArgumentError.self) {
            try await rename(toolbox, kind: .conversation, id: fixture.conversation.id, revision: "guess", title: "错误")
        }
        await #expect(throws: StudyAssistantTools.ArgumentError.self) { try await read(toolbox, .conversation, fixture.current.id) }
        let revision = try await read(toolbox, .conversation, fixture.conversation.id)
        fixture.conversation.title = "用户刚修改"
        await #expect(throws: StudyAssistantTools.ArgumentError.self) {
            try await rename(toolbox, kind: .conversation, id: fixture.conversation.id, revision: revision, title: "错误")
        }
        let latest = try await read(toolbox, .conversation, fixture.conversation.id)
        let other = ModelContext(fixture.container)
        let external = try #require(other.fetch(FetchDescriptor<Conversation>()).first { $0.id == fixture.conversation.id })
        external.title = "其他窗口编辑"
        try other.save()
        await #expect(throws: StudyAssistantTools.ArgumentError.self) {
            try await rename(toolbox, kind: .conversation, id: fixture.conversation.id, revision: latest, title: "错误")
        }
        let hidden = fixture.toolbox(hiddenIDs: { [fixture.card.persistentModelID, fixture.note.persistentModelID] })
        await #expect(throws: LibraryAssistantTools.ArgumentError.self) {
            try await execute(hidden, "read_cards", ["ids": [.string(fixture.card.id.uuidString)]])
        }
        await #expect(throws: LibraryAssistantTools.ArgumentError.self) {
            try await execute(hidden, "read_note", ["id": .string(fixture.note.id.uuidString)])
        }
        let cards = try await execute(hidden, "list_cards", ["query": "", "subject": "", "offset": 0, "limit": 10])
        let notes = try await execute(hidden, "list_notes", ["query": "", "offset": 0, "limit": 10])
        #expect(cards["total"] == 0 && notes["total"] == 0)
        #expect(try StudyAssistantChange.history(in: fixture.current).isEmpty)
    }

    @Test func undoRejectsExternalEditsAndKeepsTheHistory() async throws {
        let fixture = try StudyAssistantFixture()
        let toolbox = fixture.toolbox()
        let revision = try await read(toolbox, .canvas, fixture.canvas.id)
        try await rename(toolbox, kind: .canvas, id: fixture.canvas.id, revision: revision, title: "助手命名")
        let other = ModelContext(fixture.container)
        let canvas = try #require(other.fetch(FetchDescriptor<StudyCanvas>()).first)
        canvas.title = "用户新名称"
        try other.save()
        #expect(throws: LibraryAssistantChange.UndoError.changedSinceOperation) {
            try StudyAssistantChange.undoLatest(in: fixture.current, context: fixture.context)
        }
        #expect(try StudyAssistantChange.history(in: fixture.current).first?.undone == false)
        #expect(try ModelContext(fixture.container).fetch(FetchDescriptor<StudyCanvas>()).first?.title == "用户新名称")
    }

    @Test func corruptJournalAndReadOnlyModeRejectAllWrites() async throws {
        let fixture = try StudyAssistantFixture()
        fixture.current.assistantChangesData = Data("broken".utf8)
        try fixture.context.save()
        await #expect(throws: StudyAssistantTools.ArgumentError.self) {
            try await execute(fixture.toolbox(), "create_study_canvas", ["title": "不应创建"])
        }
        #expect(try fixture.context.fetch(FetchDescriptor<StudyCanvas>()).count == 1)
        #expect(fixture.current.assistantChangesData == Data("broken".utf8))
        fixture.current.assistantChangesData = nil
        let readonly = StudyAssistantToolbox(context: fixture.context, conversationID: fixture.current.id, allowsChanges: false)
        await #expect(throws: StudyAssistantTools.ArgumentError.self) {
            try await execute(readonly, "create_study_canvas", ["title": "不应创建"])
        }
        await #expect(throws: StudyAssistantTools.ArgumentError.self) {
            try await execute(readonly, "update_cards", ["updates": []])
        }
    }

    @Test func failedJournalRecordingRollsBackLibraryMutation() async throws {
        let fixture = try StudyAssistantFixture()
        let original = fixture.card.content
        let library = LibraryAssistantToolbox(context: fixture.context, modelName: "test", onChange: { _ in
            throw StudyAssistantTools.ArgumentError("模拟日志保存失败")
        })
        let read = try await library.execute(assistantCall("read_cards", ["ids": [.string(fixture.card.id.uuidString)]]))
        let revision = try #require(JSONValue.parse(read.content)?["cards"]?.arrayValue?.first?["revision"]?.stringValue)
        await #expect(throws: StudyAssistantTools.ArgumentError.self) {
            try await library.execute(assistantCall("update_cards", ["updates": [["id": .string(fixture.card.id.uuidString),
                "revision": .string(revision), "title": "错误", "content": "不应写入", "example": "", "subject": "数学", "topic": "导数"]]]))
        }
        let restored = try #require(fixture.context.fetch(FetchDescriptor<ConceptCard>()).first)
        #expect(restored.content == original)
        #expect(!fixture.context.hasChanges)
        #expect(fixture.card.content == original)
        #expect(try ModelContext(fixture.container).fetch(FetchDescriptor<ConceptCard>()).first?.content == original)
    }
}
