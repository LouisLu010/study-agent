import Foundation
import StudyKit
import SwiftData

/// 每轮读取授权独立；操作与撤销记录在同一事务内提交。
@MainActor
final class StudyAssistantActions {
    private let context: ModelContext
    private let conversationID: UUID?
    private let modelName: String
    private let hiddenIDs: @MainActor () -> Set<PersistentIdentifier>
    private let recordChange: @MainActor (String, StudyAssistantChange.Payload) throws -> Void
    private var revisions: [String: String] = [:]

    init(context: ModelContext, conversationID: UUID?, modelName: String,
         hiddenIDs: @escaping @MainActor () -> Set<PersistentIdentifier>,
         recordChange: @escaping @MainActor (String, StudyAssistantChange.Payload) throws -> Void) {
        self.context = context
        self.conversationID = conversationID
        self.modelName = modelName
        self.hiddenIDs = hiddenIDs
        self.recordChange = recordChange
    }

    func didRead(_ record: StudyRecord) -> String {
        let revision = record.revision
        revisions[key(record.kind, record.id)] = revision
        return revision
    }

    func execute(_ action: StudyAssistantMutationTools.Action) throws -> JSONValue {
        switch action {
        case let .rename(kind, id, revision, title):
            let record = try requireRead(kind, id, revision)
            let before = try StudyAssistantChange.Metadata(record)
            if record.title == title { return result(record, message: "标题已相同，无需修改。") }
            try mutate(affected: record) {
                var after = before
                after.title = title
                after.updatedAt = .now
                if kind == .conversation { after.automatic = false }
                after.apply(to: record)
                try recordChange("已重命名\(kind.title)：\(title)", .metadata(kind: kind, id: id, before: before, after: after))
            }
            return result(record, message: "已重命名，可在操作记录中撤销。")
        case let .updateMistake(id, revision, subject, topic, note):
            let record = try requireRead(.mistake, id, revision)
            let before = try StudyAssistantChange.Metadata(record)
            var after = before
            after.subject = subject?.rawValue ?? ""
            after.topic = topic
            after.note = note
            if before != after {
                try mutate(affected: record) {
                    after.apply(to: record)
                    try recordChange("已更新错题分类和备注：\(record.title)", .metadata(kind: .mistake, id: id, before: before, after: after))
                }
            }
            return result(record, message: "错题分类和备注已保存，题目与复习进度保留。")
        case let .createCanvas(title):
            let canvas = StudyCanvas(title: title)
            try mutate(affected: .canvas(canvas)) {
                context.insert(canvas)
                try recordChange("已创建画布：\(title)", .createdCanvas(id: canvas.id, revision: StudyRecord.canvas(canvas).revision))
            }
            return result(.canvas(canvas), message: "画布已创建，可使用返回的 revision 加入材料。")
        case let .addToCanvas(canvasID, canvasRevision, kind, id, revision):
            let target = try requireRead(.canvas, canvasID, canvasRevision)
            let source = try requireRead(kind, id, revision)
            guard case let .canvas(canvas) = target else { throw StudyAssistantTools.ArgumentError("画布不存在。") }
            if canvas.sortedItems.contains(where: { $0.sourceKindRaw == kind.rawValue && $0.sourceRecordID == id }) {
                return result(target, message: "画布已经包含此来源，未重复添加。")
            }
            // 整段会话按消息拆开，每条一张卡（第十七版）；都排在已有内容右边的空位。
            let materials: [StudyMaterial]
            if case let .conversation(conversation) = source {
                materials = StudyMaterialStore.messages(of: conversation)
                guard !materials.isEmpty else { throw StudyAssistantTools.ArgumentError("这个会话还没有可以加入的消息。") }
            } else {
                materials = [StudyMaterialStore.record(source, context: context)]
            }
            let beforeDate = canvas.updatedAt
            let existing = canvas.sortedItems.map(\.frame)
            try mutate(affected: target) {
                let items = try StudyCanvasStore.addPlaced(materials, to: canvas, beside: existing.isEmpty ? nil : existing,
                                                           context: context, save: false)
                let summary = "已把「\(source.title)」加入画布「\(canvas.title)」" + (items.count > 1 ? "（\(items.count) 张卡）" : "")
                if items.count == 1, let item = items.first {
                    try recordChange(summary, .addedMaterial(canvasID: canvasID, itemID: item.id, revision: StudyRecord.itemRevision(item),
                                                             beforeDate: beforeDate, afterDate: canvas.updatedAt))
                } else {
                    try recordChange(summary, .addedMaterials(canvasID: canvasID,
                                                              items: items.map { .init(id: $0.id, revision: StudyRecord.itemRevision($0)) },
                                                              beforeDate: beforeDate, afterDate: canvas.updatedAt))
                }
            }
            return result(target, message: materials.count > 1 ? "会话已按消息拆成 \(materials.count) 张卡加入画布。" : "材料与图片副本已加入画布。")
        case let .createCard(title, content, example, subject, topic):
            guard CompilationCenter.imageIDs(in: content + example).isEmpty,
                  let normalized = ResearchNoteWriter.normalizedCitations(in: content, sources: []),
                  let normalizedExample = ResearchNoteWriter.normalizedCitations(in: example, sources: [])
            else { throw StudyAssistantTools.ArgumentError("新知识卡不能虚构图片或网页出处；请从已有记录复制材料。") }
            let card = ConceptCard(title: title, content: normalized)
            card.example = normalizedExample
            card.subject = subject
            card.topic = topic
            card.sourceConversationID = conversationID
            card.modelName = modelName
            try mutate(affected: .card(card)) {
                let before = try LibraryAssistantSnapshot(context: context)
                context.insert(card)
                let change = try LibraryAssistantChange(before: before, after: LibraryAssistantSnapshot(context: context), summary: "已保存知识卡：\(title)")
                try recordChange(change.summary, .library(change))
            }
            return result(.card(card), message: "知识卡已保存，来源指向当前会话。")
        }
    }

    private func key(_ kind: StudyRecordKind, _ id: UUID) -> String { kind.rawValue + id.uuidString }

    private func requireRead(_ kind: StudyRecordKind, _ id: UUID, _ revision: String) throws -> StudyRecord {
        guard revisions[key(kind, id)] == revision,
              let record = try StudyRecordStore.find(kind: kind, id: id, in: context),
              record.isAvailable(hiddenIDs: hiddenIDs(), excluding: conversationID), record.revision == revision
        else { throw StudyAssistantTools.ArgumentError("记录未在本轮读取、已删除或已经变化，请重新 read_study_record。") }
        if case let .conversation(value) = record, value.sortedMessages.contains(where: { $0.status == .streaming }) {
            throw StudyAssistantTools.ArgumentError("该会话正在生成，请等生成结束再操作。")
        }
        let fresh = ModelContext(context.container)
        fresh.autosaveEnabled = false
        guard let saved = try StudyRecordStore.find(kind: kind, id: id, in: fresh), saved.revision == revision else {
            throw StudyAssistantTools.ArgumentError("内容已在其他窗口更新，请重新打开并读取后操作。")
        }
        return record
    }

    private func mutate(affected record: StudyRecord, _ operation: () throws -> Void) throws {
        let kind = record.kind
        let id = record.id
        try context.save()
        do {
            try operation()
            try context.save()
        } catch {
            context.rollback()
            _ = try? StudyRecordStore.find(kind: kind, id: id, in: context)
            if let conversationID { _ = try? StudyRecordStore.find(kind: .conversation, id: conversationID, in: context) }
            throw error
        }
    }

    private func result(_ record: StudyRecord, message: String) -> JSONValue {
        ["success": true, "kind": .string(record.kind.rawValue), "id": .string(record.id.uuidString),
         "title": .string(record.title), "revision": .string(didRead(record)), "message": .string(message)]
    }
}
