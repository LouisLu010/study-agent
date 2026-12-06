import Foundation
import PencilKit
import StudyKit
import SwiftData
import Testing
import UIKit
@testable import StudyAgent

@MainActor @Suite struct StudyCanvasTests {
    private func container() throws -> ModelContainer {
        try ModelContainer(for: Schema(StudyAgentSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    @Test func copiesQuestionAndAssetsBeforeDeletingSource() throws {
        let container = try container(), context = ModelContext(container)
        let canvas = StudyCanvas(title: "专题"), compilation = Compilation(request: "原题")
        context.insert(canvas); context.insert(compilation)
        let question = ExamQuestion(paperTitle: "数学卷", year: "2026", number: "1", index: 0)
        context.insert(question); question.compilation = compilation
        let image = StoredImage(data: Data([1, 2, 3]), contentType: "image/png")
        context.insert(image); image.question = question
        question.content = "题干 ![](sa-asset:\(image.id))"; question.answer = "答案"
        let material = StudyMaterialStore.record(.question(question), context: context)
        let item = try StudyCanvasStore.add(material, to: canvas, at: MapPoint(x: 10, y: 20), context: context)
        let imageID = image.id
        #expect(!item.content.contains(imageID.uuidString))
        #expect(item.images?.count == 1 && item.sourceRecordID == question.id)
        context.delete(compilation); try context.save()
        let saved = try #require(ModelContext(container).fetch(FetchDescriptor<CanvasItem>()).first)
        #expect(saved.content.contains("题干") && saved.content.contains("答案"))
        #expect(saved.images?.first?.data == Data([1, 2, 3]))
    }

    @Test func questionReadsOnlySelectionAndRejectsInvalidImages() throws {
        let container = try container(), context = ModelContext(container)
        let canvas = StudyCanvas(title: "专题"); context.insert(canvas)
        let a = try StudyCanvasStore.add(.init(title: "选中", content: "可发送"), to: canvas, at: MapPoint(x: 0, y: 0), context: context)
        _ = try StudyCanvasStore.add(.init(title: "未选中", content: "不可发送"), to: canvas, at: MapPoint(x: 1, y: 1), context: context)
        let result = try StudyCanvasStore.question("为什么", selected: [a.id], canvas: canvas)
        #expect(result.text.contains("可发送") && !result.text.contains("不可发送"))
        #expect(throws: CanvasSelection.InputError.emptySelection) { try StudyCanvasStore.question("问", selected: [UUID()], canvas: canvas) }
        let broken = try StudyCanvasStore.add(.init(title: "坏图", content: "", images: [.init(data: Data([0]))]), to: canvas, at: MapPoint(x: 0, y: 0), context: context)
        #expect(throws: StudyMaterialStore.MaterialError.self) { try StudyCanvasStore.question("问", selected: [broken.id], canvas: canvas) }
    }

    @Test func snapshotsMistakeCardAndMessageAssetsWithoutDuplicateReferences() throws {
        let container = try container(), context = ModelContext(container)
        let asset = StoredImage(data: Data([1, 2]), contentType: "image/png"); context.insert(asset)
        let ref = "![](sa-asset:\(asset.id))"
        let mistake = Mistake(kind: .manual); context.insert(mistake)
        mistake.questionText = "题干"; mistake.solution = "解答 " + ref; mistake.solutionStateJSON = "state"
        asset.mistake = mistake
        let attached = MistakeImage(data: Data([3, 4]), index: 0); context.insert(attached); attached.mistake = mistake
        let material = StudyMaterialStore.record(.mistake(mistake), context: context)
        #expect(material.content.contains("解答") && material.componentStateJSON == "state" && material.images.count == 2)
        mistake.kindRaw = MistakeKind.quiz.rawValue; mistake.questionJSON = "quiz"
        #expect(StudyMaterialStore.record(.mistake(mistake), context: context).content == mistake.quizMarkdown)
        let card = ConceptCard(title: "卡", content: ref + " " + ref); context.insert(card)
        #expect(StudyMaterialStore.record(.card(card), context: context).images.count == 1)
        let message = Message(role: .assistant, content: ref, index: 0); context.insert(message)
        #expect(StudyMaterialStore.message(message).images.count == 1)
        #expect(StudyMaterialStore.referencedImages(in: "![](sa-asset:\(UUID()))", context: context).isEmpty)
        let conversation = Conversation(title: "会话"); context.insert(conversation)
        #expect(StudyMaterialStore.record(.conversation(conversation), context: context).reference?.recordID == conversation.id)
        let emptyAsset = StoredImage(data: Data(), contentType: "image/png"); emptyAsset.data = nil
        #expect(StudyMaterialStore.image(emptyAsset) == nil)
    }

    @Test func failedQuestionLeavesNoEmptyConversationAndTooManyImagesAreRejected() throws {
        let container = try container(), context = ModelContext(container)
        let canvas = StudyCanvas(title: "专题"); context.insert(canvas)
        let item = try StudyCanvasStore.add(.init(title: "题", content: "内容"), to: canvas, at: MapPoint(x: 0, y: 0), context: context)
        let model = ChatModel(modelID: "未配置服务商"); context.insert(model)
        #expect(throws: GenerationError.self) {
            try StudyCanvasStore.ask("问题", selected: [item.id], canvas: canvas, model: model, context: context, generation: GenerationCenter())
        }
        #expect(try context.fetchCount(FetchDescriptor<Conversation>()) == 0)
        for _ in 0..<13 {
            let image = StoredImage(data: Data([1]), contentType: "image/png"); context.insert(image); image.canvasItem = item
        }
        #expect(throws: StudyMaterialStore.MaterialError.self) { try StudyCanvasStore.question("问", selected: [item.id], canvas: canvas) }
    }

    @Test func placedCardsDoNotOverlapAndRespectTheLimit() throws {
        let container = try container(), context = ModelContext(container)
        let canvas = StudyCanvas(title: "专题"); context.insert(canvas)
        let materials = (0..<6).map { StudyMaterial(title: "卡 \($0)", content: "内容") }
        _ = try StudyCanvasStore.addPlaced(Array(materials.prefix(3)), to: canvas, context: context)
        _ = try StudyCanvasStore.addPlaced(Array(materials.suffix(3)), to: canvas, context: context)
        let frames = canvas.sortedItems.map(\.frame)
        #expect(frames.count == 6)
        for (index, frame) in frames.enumerated() {
            for other in frames[(index + 1)...] { #expect(!frame.intersects(other)) }
        }
        let many = (0..<(CanvasLayout.maxItems - 5)).map { StudyMaterial(title: "\($0)", content: "") }
        #expect(throws: StudyCanvasStore.CanvasError.self) { try StudyCanvasStore.addPlaced(many, to: canvas, context: context) }
        #expect(canvas.sortedItems.count == 6)
    }

    @Test func conversationSplitsIntoOneMaterialPerFinishedMessage() throws {
        let container = try container(), context = ModelContext(container)
        let conversation = Conversation(title: "会话"); context.insert(conversation)
        for (index, role) in [ChatRole.user, .assistant, .assistant].enumerated() {
            let message = Message(role: role, content: "第\(index)条", index: index)
            context.insert(message); message.conversation = conversation
            if index == 2 { message.status = .failed }
        }
        let materials = StudyMaterialStore.messages(of: conversation)
        #expect(materials.map(\.title) == ["会话 · 第 1 条", "会话 · 第 2 条"])
        #expect(materials.allSatisfy { $0.reference?.recordID == conversation.id })
    }

    private func stroke(from start: CGPoint, to end: CGPoint) -> PKStroke {
        let points = [start, end].enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index) * 0.1, size: CGSize(width: 4, height: 4),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: .now))
    }

    @Test func inkInsideAMovedCardFollowsItAndOtherInkStays() throws {
        let inside = stroke(from: CGPoint(x: -50, y: -20), to: CGPoint(x: 40, y: 30))
        let outside = stroke(from: CGPoint(x: 400, y: 400), to: CGPoint(x: 450, y: 420))
        let data = PKDrawing(strokes: [inside, outside]).dataRepresentation()
        let frame = CanvasRect(center: MapPoint(x: 0, y: 0), width: 300, height: 260)
        let moved = try #require(CanvasInk.moving(data, inside: frame, by: MapPoint(x: 100, y: 50)))
        let strokes = CanvasInk.drawing(from: moved).strokes
        #expect(abs(strokes[0].renderBounds.midX - inside.renderBounds.midX - 100) < 0.5)
        #expect(abs(strokes[0].renderBounds.midY - inside.renderBounds.midY - 50) < 0.5)
        #expect(abs(strokes[1].renderBounds.midX - outside.renderBounds.midX) < 0.5)
        #expect(CanvasInk.moving(data, inside: frame, by: MapPoint(x: 0, y: 0)) == nil)
        let empty = CanvasRect(center: MapPoint(x: -1_000, y: -1_000), width: 10, height: 10)
        #expect(CanvasInk.moving(data, inside: empty, by: MapPoint(x: 5, y: 5)) == nil)
    }

    @Test func questionCanAttachHandwritingOnSelectedCards() throws {
        let container = try container(), context = ModelContext(container)
        let canvas = StudyCanvas(title: "专题"); context.insert(canvas)
        let item = try StudyCanvasStore.add(.init(title: "题", content: "原题"), to: canvas, at: MapPoint(x: 0, y: 0), context: context)
        let far = try StudyCanvasStore.add(.init(title: "远处", content: "别的"), to: canvas, at: MapPoint(x: 2_000, y: 0), context: context)
        canvas.inkData = PKDrawing(strokes: [stroke(from: CGPoint(x: -20, y: 0), to: CGPoint(x: 60, y: 40))]).dataRepresentation()
        #expect(StudyCanvasStore.hasInk(selected: [item.id], canvas: canvas))
        #expect(!StudyCanvasStore.hasInk(selected: [far.id], canvas: canvas))
        let plain = try StudyCanvasStore.question("哪里错了", selected: [item.id], canvas: canvas)
        #expect(plain.images.isEmpty && !plain.text.contains(StudyCanvasStore.inkNote))
        let withInk = try StudyCanvasStore.question("哪里错了", selected: [item.id], canvas: canvas, includeInk: true)
        #expect(withInk.images.count == 1 && withInk.images[0].starts(with: [0xff, 0xd8]))
        #expect(withInk.text.contains(StudyCanvasStore.inkNote) && withInk.text.hasSuffix("哪里错了"))
        let elsewhere = try StudyCanvasStore.question("问", selected: [far.id], canvas: canvas, includeInk: true)
        #expect(elsewhere.images.isEmpty)
    }

    @Test func linksArePrunedWhenCardsAreDeleted() throws {
        let container = try container(), context = ModelContext(container)
        let canvas = StudyCanvas(title: "专题"); context.insert(canvas)
        let a = try StudyCanvasStore.add(.init(title: "甲", content: "a"), to: canvas, at: MapPoint(x: 0, y: 0), context: context)
        let b = try StudyCanvasStore.add(.init(title: "乙", content: "b"), to: canvas, at: MapPoint(x: 500, y: 0), context: context)
        canvas.links = CanvasLinks.adding(CanvasLink(fromID: a.id, toID: b.id, label: "推出"), to: [])
        try context.save()
        #expect(StudyRecord.canvas(canvas).text.contains("「甲」→「乙」（推出）"))
        context.delete(b); try context.save()
        StudyCanvasStore.pruneLinks(in: canvas)
        #expect(canvas.links.isEmpty && canvas.linksJSON.isEmpty)
    }

    @Test func convertsRealImageAndPreservesMessageLocation() throws {
        let container = try container(), context = ModelContext(container)
        let conversation = Conversation(title: "会话"); context.insert(conversation)
        let message = Message(role: .assistant, content: "解答", index: 2)
        context.insert(message); message.conversation = conversation
        let material = StudyMaterialStore.message(message)
        #expect(material.location.contains("第 3 条") && material.reference?.recordID == conversation.id)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10)).image { $0.cgContext.fill(CGRect(x: 0, y: 0, width: 10, height: 10)) }
        let png = try #require(image.pngData())
        let jpg = try #require(StudyMaterialStore.jpegImages([.init(data: png, contentType: "image/png")]).first)
        #expect(jpg.starts(with: [0xff, 0xd8]))
    }
}
