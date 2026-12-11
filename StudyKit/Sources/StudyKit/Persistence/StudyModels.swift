import CryptoKit
import Foundation
import SwiftData

// 错题、收藏和学习记录。和其他模型一样遵守 CloudKit 的约束（见 docs/adr/0004）。
// 错题和收藏都保存独立副本（见 docs/adr/0009）。

public enum MistakeKind: String, Sendable {
    /// 测验里答错的题，可以在本地判分。
    case quiz
    /// 用户手动加入的题：自己的提问加上 AI 的解答，由用户自己判断会没会。
    case manual
}

/// 错题本里的一道题。
@Model
public final class Mistake {
    public var id: UUID = UUID()
    public var createdAt: Date = Date()
    public var kindRaw: String = MistakeKind.quiz.rawValue

    /// 科目，`Subject` 的原始值。空字符串表示还没分类（等模型补）。
    public var subjectRaw: String = ""
    public var topic: String = ""

    /// 测验题：单道题的 JSON（core.js 的 quizQuestionToJSON）。
    public var questionJSON: String = ""
    /// 测验题：答错时的作答，测验组件的状态格式，例如 {"choice":[0]}。
    public var wrongAnswerJSON: String = ""
    /// 同题再次生成时标准答案不一致：保存候选，暂停自动复习，等用户核对。
    public var quizAnswerConflictJSON: String = ""
    /// 手动加入的题：用户提问的文字。
    public var questionText: String = ""
    /// 手动加入的题：AI 的解答（Markdown，可以含组件）和组件状态。
    public var solution: String = ""
    public var solutionStateJSON: String = ""
    public var note: String = ""

    /// 用来避免同一道测验题重复加入。
    public var dedupeKey: String = ""

    /// 来源，用来跳回原会话。原会话可能已经删除。
    public var sourceConversationID: UUID?
    public var sourceMessageID: UUID?

    /// 复习进度（见 ReviewSchedule）。
    public var box: Int = 0
    public var dueAt: Date = Date()
    public var masteredAt: Date?
    public var lastReviewedAt: Date?
    public var reviewCount: Int = 0

    @Relationship(deleteRule: .cascade, inverse: \MistakeImage.mistake)
    public var images: [MistakeImage]? = []

    /// 从汇编加入的原题：题目和解答 Markdown 里 `sa-asset:` 引用的图片（独立副本）。
    @Relationship(deleteRule: .cascade, inverse: \StoredImage.mistake)
    public var storedImages: [StoredImage]? = []

    public init(kind: MistakeKind) {
        self.kindRaw = kind.rawValue
    }

    public var kind: MistakeKind {
        MistakeKind(rawValue: kindRaw) ?? .quiz
    }

    public var subject: Subject? {
        get { Subject(rawValue: subjectRaw) }
        set { subjectRaw = newValue?.rawValue ?? "" }
    }

    public var isMastered: Bool { masteredAt != nil }

    public var hasQuizAnswerConflict: Bool { kind == .quiz && !quizAnswerConflictJSON.isEmpty }

    public static func quizAnswersAgree(_ first: String, _ second: String) -> Bool {
        guard let a = JSONValue.parse(first)?["answer"], let b = JSONValue.parse(second)?["answer"] else { return false }
        if a == b { return true }
        // 数字、单选和多选的答案按规范化后的内容比较；不比较模型解析文字。
        if case .number(let x) = a, case .number(let y) = b {
            return abs(x - y) <= 1e-9 * max(abs(x), abs(y))
        }
        let choices: (JSONValue) -> [String]? = { value in
            if case .string(let text) = value { return [text.uppercased()] }
            if case .array(let items) = value {
                let strings = items.compactMap(\.stringValue)
                return strings.count == items.count ? strings.map { $0.uppercased() }.sorted() : nil
            }
            return nil
        }
        guard let left = choices(a), let right = choices(b) else { return false }
        return left == right
    }

    public static func quizAnswerText(_ json: String) -> String {
        guard let value = JSONValue.parse(json)?["answer"] else { return "" }
        return value.arrayValue?.compactMap(\.stringValue).joined(separator: "、") ?? value.stringValue ?? ""
    }

    /// 用户手动核对后更新答案。旧解析和作答不再可靠，清除并从第一档重新复习。
    @discardableResult
    public func correctQuizAnswer(_ text: String) -> Bool {
        guard kind == .quiz, var question = JSONValue.parse(questionJSON)?.objectValue else { return false }
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let value: JSONValue
        if question["type"]?.stringValue == "choice" || question["options"] != nil {
            guard let options = question["options"]?.arrayValue, !options.isEmpty else { return false }
            let letters = Array("ABCDEFGH".prefix(options.count))
            let selected = input.uppercased().filter { !$0.isWhitespace && !",，、".contains($0) }
            guard !selected.isEmpty, selected.allSatisfy({ letters.contains($0) }) else { return false }
            let choices = Array(Set(selected)).sorted().map { JSONValue.string(String($0)) }
            value = choices.count == 1 ? choices[0] : .array(choices)
            if choices.count > 1 { question["multiple"] = .bool(true) }
            question.removeValue(forKey: "optionExplanations")
        } else {
            let parts = input.split(separator: "/", omittingEmptySubsequences: false)
            let number: Double?
            if parts.count == 2, let numerator = Double(parts[0]), let denominator = Double(parts[1]), denominator != 0 {
                number = numerator / denominator
            } else { number = Double(input) }
            guard let number, number.isFinite else { return false }
            value = .number(number)
            // 原误差可能是按旧答案设定的；恢复默认误差。
            question.removeValue(forKey: "tolerance")
        }
        question["answer"] = value
        question["explanation"] = .string("标准答案已手动订正，原解析已清除。")
        questionJSON = JSONValue.object(question).jsonString
        quizAnswerConflictJSON = ""
        wrongAnswerJSON = ""
        ReviewSchedule.reset(self)
        return true
    }

    public var imageData: [Data] {
        (images ?? []).sorted { $0.index < $1.index }.compactMap(\.data)
    }

    /// 测验题的 Markdown：一个只有这一道题的测验组件，复习和查看时用。
    public var quizMarkdown: String {
        "```quiz\n{\"questions\":[\(questionJSON)]}\n```"
    }

    /// 测验题的题目文字，用于列表预览和搜索。
    public var previewText: String {
        if kind == .manual { return questionText }
        guard let object = try? JSONSerialization.jsonObject(with: Data(questionJSON.utf8)) as? [String: Any] else {
            return ""
        }
        return object["question"] as? String ?? ""
    }

    /// 测验题的去重键：题目和选项相同就算同一道题。
    public static func dedupeKey(forQuestionJSON json: String) -> String {
        var source = json
        if let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] {
            let question = (object["question"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let options = (object["options"] as? [String] ?? []).joined(separator: "\u{1F}")
            source = question + "\u{1E}" + options
        }
        let digest = SHA256.hash(data: Data(source.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

@Model
public final class MistakeImage {
    public var id: UUID = UUID()
    @Attribute(.externalStorage) public var data: Data?
    public var index: Int = 0
    public var mistake: Mistake?

    public init(data: Data, index: Int) {
        self.data = data
        self.index = index
    }
}

/// 收藏的一整条回答或单个组件。
@Model
public final class Bookmark {
    public var id: UUID = UUID()
    public var createdAt: Date = Date()
    public var title: String = ""
    public var subjectRaw: String = ""
    public var topic: String = ""
    public var content: String = ""
    public var componentStateJSON: String = ""
    public var modelName: String = ""
    public var sourceConversationID: UUID?
    public var sourceMessageID: UUID?
    public var componentType: String = ""
    public var sourceComponentKey: String = ""

    public init(title: String, content: String) {
        self.title = title
        self.content = content
    }

    public var subject: Subject? {
        get { Subject(rawValue: subjectRaw) }
        set { subjectRaw = newValue?.rawValue ?? "" }
    }

    public var isComponent: Bool { !componentType.isEmpty }
    public var componentTypeLabel: String { Self.componentTypeLabel(for: componentType) }

    public static func componentTypeLabel(for type: String) -> String {
        switch type {
        case "graph": "坐标图"
        case "geometry": "几何图"
        case "chart": "图表"
        case "simulation": "模拟"
        case "quiz": "测验"
        case "steps": "分步讲解"
        default: "组件"
        }
    }

    public static func componentKey(for markdown: String) -> String {
        let source = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        let digest = SHA256.hash(data: Data(source.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func componentTitle(type: String, specTitle: String, conversationTitle: String) -> String {
        let title = specTitle.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if !title.isEmpty { return title.count > 40 ? String(title.prefix(40)) + "…" : title }
        let label = componentTypeLabel(for: type)
        let conversation = conversationTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !conversation.isEmpty && conversation != Conversation.defaultTitle { return "\(conversation) · \(label)" }
        return label
    }
}

public enum StudyEventKind: String, Sendable {
    /// 在会话里做测验。
    case quiz
    /// 复习错题。
    case review
}

/// 一次作答记录，用于学习记录的统计。
@Model
public final class StudyEvent {
    public var id: UUID = UUID()
    public var date: Date = Date()
    public var kindRaw: String = StudyEventKind.quiz.rawValue
    public var correct: Bool = false
    public var subjectRaw: String = ""
    public var topic: String = ""

    public init(kind: StudyEventKind, correct: Bool, subject: String, topic: String, date: Date = .now) {
        self.kindRaw = kind.rawValue
        self.correct = correct
        self.subjectRaw = subject
        self.topic = topic
        self.date = date
    }
}

/// 所有需要放进 ModelContainer 的模型。
public enum StudyAgentSchema {
    public static let models: [any PersistentModel.Type] = [
        Provider.self, ChatModel.self, Conversation.self, Message.self, Attachment.self,
        Mistake.self, MistakeImage.self, Bookmark.self, StudyEvent.self,
        ResearchNote.self, Compilation.self, ExamQuestion.self, StoredImage.self,
        ConceptCard.self, ConceptLink.self,
        StudyCanvas.self, CanvasItem.self,
        StudyInvestigation.self,
    ]
}
