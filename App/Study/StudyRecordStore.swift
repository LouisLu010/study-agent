import Foundation
import CryptoKit
import StudyKit
import SwiftData

/// 本地记录的定位与文字读取，工具和引用页面共用。
@MainActor
enum StudyRecord {
    case conversation(Conversation)
    case mistake(Mistake)
    case card(ConceptCard)
    case compilation(Compilation)
    case question(ExamQuestion)
    case note(ResearchNote)
    case canvas(StudyCanvas)

    var model: any PersistentModel {
        switch self {
        case let .conversation(value): value
        case let .mistake(value): value
        case let .card(value): value
        case let .compilation(value): value
        case let .question(value): value
        case let .note(value): value
        case let .canvas(value): value
        }
    }

    var kind: StudyRecordKind {
        switch self {
        case .conversation: .conversation
        case .mistake: .mistake
        case .card: .card
        case .compilation: .compilation
        case .question: .question
        case .note: .note
        case .canvas: .canvas
        }
    }

    var id: UUID {
        switch self {
        case let .conversation(value): value.id
        case let .mistake(value): value.id
        case let .card(value): value.id
        case let .compilation(value): value.id
        case let .question(value): value.id
        case let .note(value): value.id
        case let .canvas(value): value.id
        }
    }

    var title: String {
        switch self {
        case let .conversation(value): value.title
        case let .mistake(value): String((value.topic.isEmpty ? value.previewText : value.topic).prefix(100))
        case let .card(value): value.title
        case let .compilation(value): value.title
        case let .question(value): value.label
        case let .note(value): value.title
        case let .canvas(value): value.title
        }
    }

    var subject: String {
        switch self {
        case .conversation, .canvas: ""
        case let .mistake(value): value.subjectRaw
        case let .card(value): value.subjectRaw
        case let .compilation(value): value.subjectRaw
        case let .question(value): value.compilation?.subjectRaw ?? ""
        case let .note(value): value.subjectRaw
        }
    }

    var topic: String {
        switch self {
        case .conversation, .compilation, .canvas: ""
        case let .mistake(value): value.topic
        case let .card(value): value.topic
        case let .question(value): value.groupName
        case let .note(value): value.topic
        }
    }

    var date: Date {
        switch self {
        case let .conversation(value): value.updatedAt
        case let .mistake(value): value.createdAt
        case let .card(value): value.updatedAt
        case let .compilation(value): value.updatedAt
        case let .question(value): value.createdAt
        case let .note(value): value.updatedAt
        case let .canvas(value): value.updatedAt
        }
    }

    func isAvailable(hiddenIDs: Set<PersistentIdentifier>, excluding conversationID: UUID? = nil) -> Bool {
        guard !model.isDeleted, !hiddenIDs.contains(model.persistentModelID) else { return false }
        if case let .conversation(value) = self { return value.id != conversationID }
        if case let .question(value) = self {
            guard let parent = value.compilation else { return false }
            return !parent.isDeleted && !hiddenIDs.contains(parent.persistentModelID)
        }
        return true
    }

    /// 仅提供文字和图片存在提示，不把二进制附件伪装成已识别内容。
    var text: String {
        switch self {
        case let .conversation(value):
            return value.sortedMessages.filter { $0.status != .streaming && $0.status != .failed }.map { message in
                let role = message.role == .user ? "用户" : "模型"
                let images = message.attachments?.count ?? 0
                let mark = images > 0 ? "\n[附件：\(images) 张图片，未读取图像]" : ""
                return "\(role)（\(message.createdAt.ISO8601Format())）：\n\(message.content)\(mark)"
            }.joined(separator: "\n\n")
        case let .mistake(value):
            let question = value.kind == .quiz ? value.questionJSON : value.questionText
            let images = (value.images?.count ?? 0) + (value.storedImages?.count ?? 0)
            return """
            题目：\(question)
            当时作答：\(value.wrongAnswerJSON.isEmpty ? "没有保存文字作答" : value.wrongAnswerJSON)
            解答：\(value.solution)
            备注：\(value.note)
            图片：\(images) 张，未读取图像。
            复习方式：\(value.kind == .manual ? "用户自评" : "测验判分")
            已复习 \(value.reviewCount) 次；当前第 \(value.box + 1) 档；\(value.isMastered ? "已掌握" : "待复习")。
            最近复习：\(value.lastReviewedAt?.ISO8601Format() ?? "尚未复习")；下次复习：\(value.dueAt.ISO8601Format())。
            """
        case let .card(value):
            let sources = value.sources.enumerated().map { "[\($0.offset + 1)] \($0.element.title) \($0.element.url)" }.joined(separator: "\n")
            return [value.content, value.example.isEmpty ? "" : "例子：\n" + value.example, sources].filter { !$0.isEmpty }.joined(separator: "\n\n")
        case let .compilation(value):
            let questions = value.sortedQuestions.map { "\($0.label)；id=\($0.id.uuidString)；知识点：\($0.groupName)；状态：\($0.statusRaw)" }
            return (["要求：\(value.request)", "状态：\(value.statusRaw)", "原题目录（使用 question 类型逐题读取）："] + questions).joined(separator: "\n")
        case let .question(value):
            return """
            \(value.label)
            状态：\(value.statusRaw)；\(value.reviewRejected ? "曾被复核拒绝，请核对原文" : "请以所附原文为准")
            复核备注：\(value.reviewNote)
            题目：\(value.content)
            答案与解析（\(value.answerKindRaw)）：\(value.answer)
            出处：\(value.sourceURL)
            图片：\(value.images?.count ?? 0) 张，未读取图像。题干中的 sa-asset 引用仅用于 App 展示。
            """
        case let .note(value):
            return value.content + "\n\n" + value.sources.map { "\($0.title) \($0.url)" }.joined(separator: "\n")
        case let .canvas(value):
            let items = value.sortedItems
            let cards = items.map { item in
                "\(item.title)；id=\(item.id.uuidString)\n\(item.content)\n来源：\(item.sourceKindRaw) \(item.sourceRecordID?.uuidString ?? "")\n\(item.sourceLocation)"
            }.joined(separator: "\n\n")
            // 连线也给学习助手看（第十七版），知道哪些卡是一起想的。
            let links = CanvasLinks.describe(value.links, titles: Dictionary(items.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a }))
            return links.isEmpty ? cards : cards + "\n\n连线：\n" + links
        }
    }

    /// 读取版本涵盖正文、分类及附件；别的窗口保存新内容后，旧授权不能再写入。
    var revision: String {
        var values = [kind.rawValue, id.uuidString, title, subject, topic, text, String(date.timeIntervalSince1970.bitPattern)]
        switch self {
        case let .conversation(value):
            values.append(String(value.titleIsAutomatic))
            for message in value.sortedMessages {
                values += [message.id.uuidString, message.statusRaw, message.componentStateJSON]
                values += message.imageData.map(Self.digest)
            }
        case let .mistake(value):
            values += [value.solutionStateJSON] + value.imageData.map(Self.digest)
            values += Self.imageRevisions(value.storedImages ?? [])
        case let .question(value): values += Self.imageRevisions(value.images ?? [])
        case let .note(value): values += [value.componentStateJSON, value.sourcesJSON]
        case let .card(value): values += [value.sourcesJSON]
        case let .canvas(value):
            values += [String(value.zoom.bitPattern), String(value.offsetX.bitPattern), String(value.offsetY.bitPattern)]
            values += value.sortedItems.map(Self.itemRevision)
        case .compilation: break
        }
        if let context = model.modelContext {
            values += StudyMaterialStore.referencedImages(in: text, context: context).map { image in
                (image.assetID?.uuidString ?? "") + image.contentType + Self.digest(image.data)
            }
        }
        return Self.digest((try? JSONEncoder().encode(values)) ?? Data())
    }

    static func itemRevision(_ item: CanvasItem) -> String {
        let values = [item.id.uuidString, item.title, item.content, item.componentStateJSON,
                      item.sourceKindRaw, item.sourceRecordID?.uuidString ?? "", item.sourceLocation,
                      String(item.x.bitPattern), String(item.y.bitPattern),
                      String(item.createdAt.timeIntervalSince1970.bitPattern),
                      item.drawingData.map(digest) ?? ""] + imageRevisions(item.images ?? [])
        return digest((try? JSONEncoder().encode(values)) ?? Data())
    }

    private static func imageRevisions(_ images: [StoredImage]) -> [String] {
        images.sorted { $0.id.uuidString < $1.id.uuidString }.map {
            $0.id.uuidString + $0.contentType + ($0.data.map(digest) ?? "missing")
        }
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor
enum StudyRecordStore {
    static func all(_ kind: StudyRecordKind, in context: ModelContext) throws -> [StudyRecord] {
        switch kind {
        case .conversation: try context.fetch(FetchDescriptor<Conversation>()).map(StudyRecord.conversation)
        case .mistake: try context.fetch(FetchDescriptor<Mistake>()).map(StudyRecord.mistake)
        case .card: try context.fetch(FetchDescriptor<ConceptCard>()).map(StudyRecord.card)
        case .compilation: try context.fetch(FetchDescriptor<Compilation>()).map(StudyRecord.compilation)
        case .question: try context.fetch(FetchDescriptor<ExamQuestion>()).map(StudyRecord.question)
        case .note: try context.fetch(FetchDescriptor<ResearchNote>()).map(StudyRecord.note)
        case .canvas: try context.fetch(FetchDescriptor<StudyCanvas>()).map(StudyRecord.canvas)
        }
    }

    static func find(kind: StudyRecordKind, id: UUID, in context: ModelContext) throws -> StudyRecord? {
        switch kind {
        case .conversation:
            try context.fetch(FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == id })).first.map(StudyRecord.conversation)
        case .mistake:
            try context.fetch(FetchDescriptor<Mistake>(predicate: #Predicate { $0.id == id })).first.map(StudyRecord.mistake)
        case .card:
            try context.fetch(FetchDescriptor<ConceptCard>(predicate: #Predicate { $0.id == id })).first.map(StudyRecord.card)
        case .compilation:
            try context.fetch(FetchDescriptor<Compilation>(predicate: #Predicate { $0.id == id })).first.map(StudyRecord.compilation)
        case .question:
            try context.fetch(FetchDescriptor<ExamQuestion>(predicate: #Predicate { $0.id == id })).first.map(StudyRecord.question)
        case .note:
            try context.fetch(FetchDescriptor<ResearchNote>(predicate: #Predicate { $0.id == id })).first.map(StudyRecord.note)
        case .canvas:
            try context.fetch(FetchDescriptor<StudyCanvas>(predicate: #Predicate { $0.id == id })).first.map(StudyRecord.canvas)
        }
    }
}
