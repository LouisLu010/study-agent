import Foundation

/// 统一助手的本地操作；只暴露学习内容，具体写入与撤销由 App 执行。
public enum StudyAssistantMutationTools {
    public enum Name: String, CaseIterable, Sendable {
        case rename = "rename_study_record"
        case updateMistake = "update_study_mistake"
        case createCanvas = "create_study_canvas"
        case addToCanvas = "add_record_to_canvas"
        case createCard = "create_study_card"
    }

    public enum Action: Sendable, Equatable {
        case rename(kind: StudyRecordKind, id: UUID, revision: String, title: String)
        case updateMistake(id: UUID, revision: String, subject: Subject?, topic: String, note: String)
        case createCanvas(title: String)
        case addToCanvas(canvasID: UUID, canvasRevision: String, kind: StudyRecordKind, id: UUID, revision: String)
        case createCard(title: String, content: String, example: String, subject: Subject?, topic: String)
    }

    private static func object(_ properties: [String: JSONValue]) -> JSONValue {
        ["type": "object", "properties": .object(properties),
         "required": .array(properties.keys.sorted().map(JSONValue.string)), "additionalProperties": false]
    }

    private static let uuid: JSONValue = ["type": "string", "format": "uuid"]
    private static let revision: JSONValue = ["type": "string", "minLength": 1, "description": "最近读取或操作结果中的 revision，不可猜测"]
    private static let title: JSONValue = ["type": "string", "minLength": 1, "maxLength": 160]
    private static let text: JSONValue = ["type": "string", "maxLength": 16_000]
    private static let subject: JSONValue = ["type": "string", "enum": .array(([""] + Subject.allCases.map(\.rawValue)).map(JSONValue.string))]
    public static let tools: [ToolDefinition] = [
        .init(name: Name.rename.rawValue, description: "重命名已读取的会话、画布或汇编，不改写原文。可撤销。", parameters: object([
            "kind": ["type": "string", "enum": ["conversation", "canvas", "compilation"]],
            "id": uuid, "revision": revision, "title": title,
        ])),
        .init(name: Name.updateMistake.rawValue, description: "更新已读取错题的科目、知识点和备注。保留题目、作答、解答和复习进度；可撤销。", parameters: object([
            "id": uuid, "revision": revision, "subject": subject, "topic": text, "note": text,
        ])),
        .init(name: Name.createCanvas.rawValue, description: "按用户要求创建专题画布，返回真实 UUID 和 revision；可继续加入已有材料。", parameters: object(["title": title])),
        .init(name: Name.addToCanvas.rawValue, description: "把已读取的知识卡、错题、原题、原资料或会话复制到已读取的画布，保留图片与原记录入口；已有同一来源时不重复添加。", parameters: object([
            "canvas_id": uuid, "canvas_revision": revision,
            "kind": ["type": "string", "enum": ["card", "mistake", "question", "note", "conversation"]],
            "id": uuid, "revision": revision,
        ])),
        .init(name: Name.createCard.rawValue, description: "把本次会话里用户要求保存的知识整理成一张新知识卡，保留来源会话入口；已有卡用 update_cards，不能伪造网页出处或图片。可撤销。", parameters: object([
            "title": title, "content": text, "example": text, "subject": subject, "topic": text,
        ])),
    ]

    public static func parse(_ call: ToolCall) throws -> Action {
        guard let name = Name(rawValue: call.name), let input = JSONValue.parse(call.arguments), let fields = input.objectValue,
              let schema = tools.first(where: { $0.name == call.name })?.parameters["properties"]?.objectValue,
              Set(fields.keys) == Set(schema.keys)
        else { throw StudyAssistantTools.ArgumentError("操作参数缺失或包含不支持的字段。") }
        switch name {
        case .rename:
            let kind = try kind(input, allowed: [.conversation, .canvas, .compilation])
            return try .rename(kind: kind, id: id(input), revision: string(input, "revision", required: true), title: string(input, "title", required: true, limit: 160))
        case .updateMistake:
            return try .updateMistake(id: id(input), revision: string(input, "revision", required: true), subject: parseSubject(input), topic: string(input, "topic"), note: string(input, "note"))
        case .createCanvas:
            return try .createCanvas(title: string(input, "title", required: true, limit: 160))
        case .addToCanvas:
            return try .addToCanvas(canvasID: id(input, "canvas_id"), canvasRevision: string(input, "canvas_revision", required: true),
                                    kind: kind(input, allowed: [.card, .mistake, .question, .note, .conversation]),
                                    id: id(input), revision: string(input, "revision", required: true))
        case .createCard:
            return try .createCard(title: string(input, "title", required: true, limit: 160), content: string(input, "content", required: true),
                                   example: string(input, "example"), subject: parseSubject(input), topic: string(input, "topic"))
        }
    }

    private static func string(_ input: JSONValue, _ key: String, required: Bool = false, limit: Int = 16_000) throws -> String {
        guard case let .string(value)? = input[key], value.count <= limit,
              !required || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw StudyAssistantTools.ArgumentError("\(key) 必须是\(required ? "非空" : "")字符串，最多 \(limit) 个字符。") }
        return value
    }

    private static func id(_ input: JSONValue, _ key: String = "id") throws -> UUID {
        guard let value = UUID(uuidString: try string(input, key)) else { throw StudyAssistantTools.ArgumentError("\(key) 必须是真实 UUID。") }
        return value
    }

    private static func kind(_ input: JSONValue, allowed: Set<StudyRecordKind>) throws -> StudyRecordKind {
        guard let value = StudyRecordKind(rawValue: try string(input, "kind")), allowed.contains(value) else {
            throw StudyAssistantTools.ArgumentError("此操作不支持该内容类型。")
        }
        return value
    }

    private static func parseSubject(_ input: JSONValue) throws -> Subject? {
        let raw = try string(input, "subject")
        guard !raw.isEmpty else { return nil }
        guard let value = Subject(rawValue: raw) else { throw StudyAssistantTools.ArgumentError("科目无效。") }
        return value
    }
}
