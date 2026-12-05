import Foundation
import StudyKit
import SwiftData

/// 操作历史属于会话；回答重试、版本切换与消息编辑不改变已经保存的操作。
@MainActor
struct StudyAssistantChange: Identifiable, Codable {
    enum Payload: Codable {
        case library(LibraryAssistantChange)
        case metadata(kind: StudyRecordKind, id: UUID, before: Metadata, after: Metadata)
        case createdCanvas(id: UUID, revision: String)
        case addedMaterial(canvasID: UUID, itemID: UUID, revision: String, beforeDate: Date, afterDate: Date)
        /// 一次加入多张卡（整段会话按消息拆开，第十七版）；撤销时一起撤掉。
        case addedMaterials(canvasID: UUID, items: [AddedItem], beforeDate: Date, afterDate: Date)
    }

    struct AddedItem: Codable, Equatable {
        var id: UUID
        var revision: String
    }

    struct Metadata: Equatable, Codable {
        var title: String?
        var automatic: Bool?
        var updatedAt: Date?
        var subject: String?
        var topic: String?
        var note: String?

        init(_ record: StudyRecord) throws {
            switch record {
            case let .conversation(value):
                title = value.title; automatic = value.titleIsAutomatic; updatedAt = value.updatedAt
            case let .compilation(value): title = value.title; updatedAt = value.updatedAt
            case let .canvas(value): title = value.title; updatedAt = value.updatedAt
            case let .mistake(value): subject = value.subjectRaw; topic = value.topic; note = value.note
            default: throw StudyAssistantTools.ArgumentError("此内容不支持修改这些字段。")
            }
        }

        func apply(to record: StudyRecord) {
            switch record {
            case let .conversation(value):
                if let title { value.title = title }
                if let automatic { value.titleIsAutomatic = automatic }
                if let updatedAt { value.updatedAt = updatedAt }
            case let .compilation(value):
                if let title { value.title = title }
                if let updatedAt { value.updatedAt = updatedAt }
                value.pdfData = nil
                value.pdfGeneratedAt = nil
            case let .canvas(value):
                if let title { value.title = title }
                if let updatedAt { value.updatedAt = updatedAt }
            case let .mistake(value):
                if let subject { value.subjectRaw = subject }
                if let topic { value.topic = topic }
                if let note { value.note = note }
            default: break
            }
        }
    }

    let id: UUID
    let replyID: UUID
    let date: Date
    let summary: String
    let payload: Payload
    var undone = false

    var recordDirectory: String {
        switch payload {
        case let .library(value):
            return value.changedCardIDs.map { "card id=\($0.uuidString)" }.sorted().joined(separator: "\n")
        case let .metadata(kind, id, _, _): return "\(kind.rawValue) id=\(id.uuidString)"
        case let .createdCanvas(id, _): return "canvas id=\(id.uuidString)"
        case let .addedMaterial(id, _, _, _, _): return "canvas id=\(id.uuidString)"
        case let .addedMaterials(id, _, _, _): return "canvas id=\(id.uuidString)"
        }
    }

    init(replyID: UUID, summary: String, payload: Payload) {
        id = UUID()
        date = .now
        self.replyID = replyID
        self.summary = summary
        self.payload = payload
    }

    static func history(in conversation: Conversation) throws -> [Self] {
        guard let data = conversation.assistantChangesData else { return [] }
        do { return try JSONDecoder().decode([Self].self, from: data) }
        catch { throw StudyAssistantTools.ArgumentError("操作记录无法读取，已保留原数据。") }
    }

    /// 调用方把日志与实际修改放在同一次 save 中。
    static func append(_ change: Self, to conversation: Conversation) throws {
        var history = try history(in: conversation)
        history.append(change)
        conversation.assistantChangesData = try JSONEncoder().encode(history)
    }

    static func undoLatest(in conversation: Conversation, context: ModelContext,
                           hiddenIDs: Set<PersistentIdentifier> = []) throws {
        var history = try history(in: conversation)
        guard let index = history.lastIndex(where: { !$0.undone }) else { return }
        let change = history[index]
        let fresh = ModelContext(context.container)
        fresh.autosaveEnabled = false
        let conversationID = conversation.id
        guard !conversation.isDeleted, !hiddenIDs.contains(conversation.persistentModelID),
              let saved = try fresh.fetch(FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == conversationID })).first,
              saved.assistantChangesData == conversation.assistantChangesData
        else { throw LibraryAssistantChange.UndoError.changedSinceOperation }
        history[index].undone = true
        let updated = try JSONEncoder().encode(history)
        if case let .library(value) = change.payload {
            for (kind, ids) in [(StudyRecordKind.card, value.changedCardIDs), (.note, value.changedNoteIDs)] {
                for id in ids {
                    if let record = try StudyRecordStore.find(kind: kind, id: id, in: context),
                       !record.isAvailable(hiddenIDs: hiddenIDs) { throw LibraryAssistantChange.UndoError.changedSinceOperation }
                }
            }
            try value.undo(in: context, persist: { try $0.save() }, afterApply: { conversation.assistantChangesData = updated })
            return
        }
        try change.validate(in: context, hiddenIDs: hiddenIDs)
        try change.validate(in: fresh, hiddenIDs: hiddenIDs)
        try context.save()
        do {
            switch change.payload {
            case let .metadata(kind, id, before, _):
                guard let record = try StudyRecordStore.find(kind: kind, id: id, in: context) else {
                    throw LibraryAssistantChange.UndoError.changedSinceOperation
                }
                before.apply(to: record)
            case let .createdCanvas(id, _):
                if case let .canvas(value)? = try StudyRecordStore.find(kind: .canvas, id: id, in: context) { context.delete(value) }
            case let .addedMaterial(canvasID, itemID, _, beforeDate, afterDate):
                if case let .canvas(value)? = try StudyRecordStore.find(kind: .canvas, id: canvasID, in: context),
                   let item = value.sortedItems.first(where: { $0.id == itemID }) {
                    context.delete(item)
                    if value.updatedAt == afterDate { value.updatedAt = beforeDate }
                }
            case let .addedMaterials(canvasID, added, beforeDate, afterDate):
                if case let .canvas(value)? = try StudyRecordStore.find(kind: .canvas, id: canvasID, in: context) {
                    let ids = Set(added.map(\.id))
                    for item in value.sortedItems where ids.contains(item.id) { context.delete(item) }
                    if value.updatedAt == afterDate { value.updatedAt = beforeDate }
                }
            case .library: break
            }
            conversation.assistantChangesData = updated
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    private func validate(in context: ModelContext, hiddenIDs: Set<PersistentIdentifier>) throws {
        let valid: Bool
        switch payload {
        case let .metadata(kind, id, _, after):
            if let record = try StudyRecordStore.find(kind: kind, id: id, in: context), record.isAvailable(hiddenIDs: hiddenIDs) {
                valid = try Metadata(record) == after
            } else { valid = false }
        case let .createdCanvas(id, revision):
            let record = try StudyRecordStore.find(kind: .canvas, id: id, in: context)
            let dependents = try context.fetch(FetchDescriptor<Conversation>()).contains { $0.sourceCanvasID == id }
            valid = record?.isAvailable(hiddenIDs: hiddenIDs) == true && record?.revision == revision && !dependents
        case let .addedMaterial(canvasID, itemID, revision, _, _):
            if case let .canvas(value)? = try StudyRecordStore.find(kind: .canvas, id: canvasID, in: context),
               !value.isDeleted, !hiddenIDs.contains(value.persistentModelID),
               let item = value.sortedItems.first(where: { $0.id == itemID }), !hiddenIDs.contains(item.persistentModelID) {
                valid = StudyRecord.itemRevision(item) == revision
            } else { valid = false }
        case let .addedMaterials(canvasID, added, _, _):
            if case let .canvas(value)? = try StudyRecordStore.find(kind: .canvas, id: canvasID, in: context),
               !value.isDeleted, !hiddenIDs.contains(value.persistentModelID) {
                let items = value.sortedItems
                valid = added.allSatisfy { entry in
                    guard let item = items.first(where: { $0.id == entry.id }), !hiddenIDs.contains(item.persistentModelID) else { return false }
                    return StudyRecord.itemRevision(item) == entry.revision
                }
            } else { valid = false }
        case .library: valid = false
        }
        guard valid else { throw LibraryAssistantChange.UndoError.changedSinceOperation }
    }
}
