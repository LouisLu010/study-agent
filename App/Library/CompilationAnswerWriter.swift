import Foundation
import StudyKit
import SwiftData

@MainActor
final class CompilationAnswerWriter {
    enum WriteError: LocalizedError, Equatable {
        case changed
        case unavailable(String)
        var errorDescription: String? {
            switch self {
            case .changed: "补全答案期间题目发生变化，已保留最新内容，请重试。"
            case let .unavailable(reason): "答案尚未补齐：\(reason)。已完成的解析已保存，可重试或关闭附答案选项后导出。"
            }
        }
    }

    private let session: CompilationBatchSession
    private let context: ModelContext

    init(session: CompilationBatchSession, context: ModelContext) {
        self.session = session
        self.context = context
    }

    /// 已有答案不再请求；每批完成即保存，中断后只补剩余题目。
    func ensureAnswers() async throws {
        guard session.compilation.includeAnswers else { return }
        let missing = session.compilation.sortedQuestions.filter { $0.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var batches: [[ExamQuestion]] = []
        var current: [ExamQuestion] = []
        var size = 0
        for question in missing {
            let hasImages = !CompilationCenter.imageIDs(in: question.content).isEmpty
            if !current.isEmpty, hasImages || current.count == 4 || size + question.content.count > 18_000 {
                batches.append(current); current = []; size = 0
            }
            if hasImages { batches.append([question]) }
            else { current.append(question); size += question.content.count }
        }
        if !current.isEmpty { batches.append(current) }
        var unavailable: [String] = []
        for batch in batches {
            try Task.checkCancellation()
            guard session.compilation.includeAnswers else { return }
            guard batch.allSatisfy({ $0.modelContext === context && !$0.isDeleted && $0.compilation?.id == session.compilation.id && CompilationQuestionReviewer.isReviewed($0) })
            else { throw WriteError.changed }
            let imageCount = batch.reduce(0) { $0 + CompilationCenter.imageIDs(in: $1.content).count }
            let images = imageCount == 0 ? [] : CompilationCenter.jpegImages(of: batch[0])
            if imageCount > 0, !session.model.supportsImages || images.count != imageCount {
                unavailable.append("\(batch[0].label)需要完整原图和支持图片的模型")
                continue
            }
            try context.save()
            let originals = batch.map { ($0.content, $0.answer, $0.reviewFingerprint) }
            let candidates = batch.map { CompilationAnswers.Candidate(id: $0.id.uuidString, label: $0.label, content: $0.content) }
            session.log(.step, "补全缺失答案：\(batch.map(\.label).joined(separator: "、"))")
            let reply = try await session.reply(to: CompilationAnswers.request(
                model: session.model.modelID, candidates: candidates, images: images, reasoningEffort: session.model.reasoningEffort
            ))
            let results = try CompilationAnswers.parse(reply, candidates: candidates)
            try Task.checkCancellation()
            guard session.compilation.includeAnswers else { return }
            guard zip(batch, originals).allSatisfy({ question, original in
                question.modelContext === context && !question.isDeleted && question.compilation?.id == session.compilation.id
                    && question.content == original.0 && question.answer == original.1 && question.reviewFingerprint == original.2
            }) else { throw WriteError.changed }
            // 另一个窗口可能已经保存新答案，不能只比较当前上下文的缓存对象。
            let persisted = ModelContext(context.container)
            for (question, original) in zip(batch, originals) {
                let id = question.id
                guard let saved = try persisted.fetch(FetchDescriptor<ExamQuestion>(predicate: #Predicate { $0.id == id })).first,
                      saved.content == original.0, saved.answer == original.1, saved.reviewFingerprint == original.2,
                      saved.compilation?.id == session.compilation.id
                else { throw WriteError.changed }
            }
            for (question, result) in zip(batch, results) {
                if result.answer.isEmpty {
                    unavailable.append("\(question.label)：\(result.reason)")
                } else {
                    CompilationCenter.setAIExplanation(result.answer, for: question)
                    CompilationQuestionReviewer.markReviewed(question)
                }
            }
            session.compilation.updatedAt = .now
            do { try context.save() }
            catch { context.rollback(); throw error }
        }
        if !unavailable.isEmpty { throw WriteError.unavailable(unavailable.joined(separator: "；")) }
    }
}
