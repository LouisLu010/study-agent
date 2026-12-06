import Foundation
import StudyKit
import SwiftData

/// 统一查找、整理与本地操作；每轮授权独立，所有修改都有持久化撤销记录。
@MainActor
final class StudyAssistantToolbox {
    private let context: ModelContext
    private let conversationID: UUID?
    private let hiddenIDs: @MainActor () -> Set<PersistentIdentifier>
    private let replyID: UUID
    private let modelName: String
    private let allowsChanges: Bool
    private(set) var references: [StudyReference]
    private var resultBytes = 0
    private lazy var library = LibraryAssistantToolbox(context: context, modelName: modelName, hiddenIDs: hiddenIDs) { [unowned self] change in
        try recordChange(change.summary, .library(change))
    }
    private lazy var actions = StudyAssistantActions(context: context, conversationID: conversationID, modelName: modelName,
                                                     hiddenIDs: hiddenIDs) { [unowned self] summary, payload in
        try recordChange(summary, payload)
    }

    init(context: ModelContext, conversationID: UUID? = nil, references: [StudyReference] = [],
         replyID: UUID = UUID(), modelName: String = "", allowsChanges: Bool = true,
         hiddenIDs: @escaping @MainActor () -> Set<PersistentIdentifier> = { [] }) {
        self.context = context
        self.conversationID = conversationID
        self.references = references
        self.hiddenIDs = hiddenIDs
        self.replyID = replyID
        self.modelName = modelName
        self.allowsChanges = allowsChanges
    }

    func execute(_ call: ToolCall) async throws -> ToolLoop.Outcome {
        try Task.checkCancellation()
        var value: JSONValue
        let previousReferences = references
        let isRead = StudyAssistantTools.readOnlyTools.contains { $0.name == call.name }
        guard isRead || allowsChanges else { throw StudyAssistantTools.ArgumentError("此次重新生成只更新回答，不重复执行已保存的操作。") }
        // 写入前留出结果空间，避免写入成功后被内容上限吞掉结果。
        if !isRead {
            guard resultBytes < StudyAssistantTools.maxToolBytes - 8_000 else {
                return ToolLoop.Outcome(["error": "本轮读取内容已达到上限，请在下一条消息继续操作。"], stop: true)
            }
            _ = try journalConversation()
        }
        if StudyAssistantTools.readTools.contains(where: { $0.name == call.name }) {
            switch try StudyAssistantTools.parse(call) {
            case let .search(kind, query, subject, since, offset, limit):
                value = try search(kind: kind, query: query, subject: subject, since: since, offset: offset, limit: limit)
            case let .read(kind, id, offset, limit):
                value = try read(kind: kind, id: id, offset: offset, limit: limit)
            }
        } else if LibraryAssistantTools.tools.contains(where: { $0.name == call.name }) {
            let result = try await library.execute(call)
            guard let parsed = JSONValue.parse(result.content) else { throw StudyAssistantTools.ArgumentError("无法读取操作结果。") }
            value = try citedLibraryResult(parsed, name: call.name)
        } else {
            value = try actions.execute(StudyAssistantMutationTools.parse(call))
            if let kind = value["kind"]?.stringValue.flatMap(StudyRecordKind.init(rawValue:)),
               let id = value["id"]?.stringValue.flatMap(UUID.init(uuidString:)),
               let record = try StudyRecordStore.find(kind: kind, id: id, in: context), var fields = value.objectValue {
                fields["citation"] = .string(reference(for: record).citation)
                value = .object(fields)
            }
        }
        try Task.checkCancellation()
        let content = value.jsonString
        guard !isRead || resultBytes + content.utf8.count <= StudyAssistantTools.maxToolBytes else {
            references = previousReferences
            return ToolLoop.Outcome(["error": "本轮读取内容已达到上限，请缩小问题范围。"], stop: true)
        }
        resultBytes += content.utf8.count
        return ToolLoop.Outcome(content: content)
    }

    private func journalConversation() throws -> Conversation {
        guard let id = conversationID,
              case let .conversation(value)? = try StudyRecordStore.find(kind: .conversation, id: id, in: context),
              value.isStudyAssistant, !value.isDeleted, !hiddenIDs().contains(value.persistentModelID)
        else { throw StudyAssistantTools.ArgumentError("学习助手会话已不存在，无法保存操作记录。") }
        _ = try StudyAssistantChange.history(in: value)
        let fresh = ModelContext(context.container)
        fresh.autosaveEnabled = false
        guard case let .conversation(saved)? = try StudyRecordStore.find(kind: .conversation, id: id, in: fresh),
              saved.assistantChangesData == value.assistantChangesData
        else { throw StudyAssistantTools.ArgumentError("操作记录已在其他窗口变化，请重新打开会话后继续。") }
        return value
    }

    private func recordChange(_ summary: String, _ payload: StudyAssistantChange.Payload) throws {
        try StudyAssistantChange.append(.init(replyID: replyID, summary: summary, payload: payload), to: journalConversation())
    }

    private func reference(for record: StudyRecord) -> StudyReference {
        if let existing = references.first(where: { $0.kind == record.kind && $0.recordID == record.id }) { return existing }
        let value = StudyReference(number: (references.map(\.number).max() ?? 0) + 1, kind: record.kind, recordID: record.id, title: String(record.title.prefix(160)))
        references.append(value)
        return value
    }

    private func citedLibraryResult(_ value: JSONValue, name: String) throws -> JSONValue {
        guard var fields = value.objectValue else { return value }
        func cited(_ value: JSONValue, kind: StudyRecordKind) throws -> JSONValue {
            guard var fields = value.objectValue, let id = fields["id"]?.stringValue.flatMap(UUID.init(uuidString:)),
                  let record = try StudyRecordStore.find(kind: kind, id: id, in: context) else { return value }
            fields["citation"] = .string(reference(for: record).citation)
            return .object(fields)
        }
        if name == "read_cards", let cards = fields["cards"]?.arrayValue {
            fields["cards"] = .array(try cards.map { try cited($0, kind: .card) })
        }
        if name == "read_note", let note = fields["note"] { fields["note"] = try cited(note, kind: .note) }
        return .object(fields)
    }

    private func search(kind: StudyRecordKind?, query: String, subject: Subject?, since: Date?, offset: Int, limit: Int) throws -> JSONValue {
        var matches: [(record: StudyRecord, snippet: String, readOffset: Int)] = []
        let hidden = hiddenIDs()
        for kind in kind.map({ [$0] }) ?? StudyRecordKind.allCases {
            for record in try StudyRecordStore.all(kind, in: context) {
                try Task.checkCancellation()
                guard record.isAvailable(hiddenIDs: hidden, excluding: conversationID) else { continue }
                if let since, record.date < since { continue }
                let text = record.text
                if let subject {
                    if kind == .conversation {
                        guard (record.title + "\n" + text).localizedStandardContains(subject.rawValue) else { continue }
                    } else if (record.subject.isEmpty ? Subject.other.rawValue : record.subject) != subject.rawValue { continue }
                }
                let range = query.isEmpty ? nil : text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive])
                guard query.isEmpty || range != nil || [record.title, record.topic].contains(where: { $0.localizedStandardContains(query) }) else { continue }
                let location = range.map { text.distance(from: text.startIndex, to: $0.lowerBound) } ?? 0
                let start = max(0, location - 80)
                matches.append((record, String(text.dropFirst(start).prefix(240)), start))
            }
        }
        matches.sort {
            if $0.record.date != $1.record.date { return $0.record.date > $1.record.date }
            return $0.record.kind.rawValue + $0.record.id.uuidString < $1.record.kind.rawValue + $1.record.id.uuidString
        }
        let page = matches.dropFirst(offset).prefix(limit).map { item -> JSONValue in
            let record = item.record
            return ["kind": .string(record.kind.rawValue), "id": .string(record.id.uuidString),
                    "title": .string(String(record.title.prefix(160))), "subject": .string(record.subject), "topic": .string(String(record.topic.prefix(160))),
                    "date": .string(record.date.ISO8601Format()), "snippet": .string(item.snippet), "read_offset": .number(Double(item.readOffset))]
        }
        let next = offset + page.count
        return ["records": .array(page), "total": .number(Double(matches.count)),
                "next_offset": next < matches.count ? .number(Double(next)) : .null]
    }

    private func read(kind: StudyRecordKind, id: UUID, offset: Int, limit: Int) throws -> JSONValue {
        guard let record = try StudyRecordStore.find(kind: kind, id: id, in: context),
              record.isAvailable(hiddenIDs: hiddenIDs(), excluding: conversationID)
        else { throw StudyAssistantTools.ArgumentError("记录不存在、已删除或不能读取，请重新查找。") }
        let text = record.text
        guard offset <= text.count else { throw StudyAssistantTools.ArgumentError("读取位置超过正文长度，请重新查找。") }
        try context.save()
        let reference = reference(for: record)
        let content = String(text.dropFirst(offset).prefix(limit))
        let next = offset + content.count
        return ["kind": .string(kind.rawValue), "id": .string(id.uuidString), "title": .string(reference.title),
                "citation": .string(reference.citation), "subject": .string(record.subject), "topic": .string(record.topic),
                "revision": .string(actions.didRead(record)),
                "content": .string(content), "offset": .number(Double(offset)), "total_characters": .number(Double(text.count)),
                "next_offset": next < text.count ? .number(Double(next)) : .null]
    }
}
