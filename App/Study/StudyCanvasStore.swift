import Foundation
import StudyKit
import SwiftData

@MainActor
enum StudyCanvasStore {
    @discardableResult
    static func add(_ material: StudyMaterial, to canvas: StudyCanvas, at point: MapPoint, context: ModelContext,
                    save: Bool = true) throws -> CanvasItem {
        let point = CanvasLayout.normalized(point)
        let item = CanvasItem(title: material.title, content: material.content, x: point.x, y: point.y)
        item.sourceKindRaw = material.reference?.kind.rawValue ?? ""
        item.sourceRecordID = material.reference?.recordID
        item.sourceLocation = material.location
        item.componentStateJSON = material.componentStateJSON
        context.insert(item)
        item.canvas = canvas
        for image in material.images {
            let copy = StoredImage(data: image.data, contentType: image.contentType)
            context.insert(copy)
            copy.canvasItem = item
            if let old = image.assetID {
                item.content = item.content.replacingOccurrences(of: "sa-asset:\(old.uuidString)", with: "sa-asset:\(copy.id.uuidString)", options: .caseInsensitive)
            } else {
                item.content += "\n\n![](sa-asset:\(copy.id.uuidString))"
            }
        }
        canvas.updatedAt = .now
        do { if save { try context.save() } }
        catch { context.delete(item); throw error }
        return item
    }

    enum CanvasError: LocalizedError {
        case full
        var errorDescription: String? { "每张画布最多保存 \(CanvasLayout.maxItems) 份内容，请新建另一个专题。" }
    }

    /// 当前视野中心在画布上的位置。
    static func viewCenter(of canvas: StudyCanvas) -> MapPoint {
        let zoom = CanvasSelection.clampedZoom(canvas.zoom)
        return CanvasLayout.normalized(MapPoint(x: -canvas.offsetX / zoom, y: -canvas.offsetY / zoom))
    }

    /// 加入一组内容，每份放在空位上，不和已有卡片重叠（第十七版）。
    /// 第一份放在 `near` 附近（默认是视野中心），后面的依次排在上一份下面。
    @discardableResult
    static func addPlaced(_ materials: [StudyMaterial], to canvas: StudyCanvas, near: MapPoint? = nil, beside: [CanvasRect]? = nil,
                          context: ModelContext, save: Bool = true) throws -> [CanvasItem] {
        guard canvas.sortedItems.count + materials.count <= CanvasLayout.maxItems else { throw CanvasError.full }
        var occupied = canvas.sortedItems.map(\.frame)
        let size = CanvasLayout.size(width: 0, manualHeight: 0, measuredHeight: 0)
        var items: [CanvasItem] = []
        var previous: CanvasRect?
        do {
            for material in materials {
                let spot: MapPoint
                if let previous {
                    spot = CanvasLayout.freeSpot(near: MapPoint(x: previous.center.x, y: previous.maxY + CanvasLayout.gap + size.height / 2),
                                                 width: size.width, height: size.height, occupied: occupied)
                } else if let beside {
                    spot = CanvasLayout.spotBeside(beside, width: size.width, height: size.height, occupied: occupied)
                } else {
                    spot = CanvasLayout.freeSpot(near: near ?? viewCenter(of: canvas), width: size.width, height: size.height, occupied: occupied)
                }
                let item = try add(material, to: canvas, at: spot, context: context, save: false)
                items.append(item)
                previous = item.frame
                occupied.append(item.frame)
            }
            if save { try context.save() }
        } catch {
            for item in items { context.delete(item) }
            throw error
        }
        return items
    }

    static let inkNote = "最后一张图片是我在这些材料上写的手写笔迹，只有笔迹，没有底下的材料。"

    /// `includeInk` 为 true 时，把选中卡片范围里的手写截成一张图放在最后（第十七版）。
    static func question(_ question: String, selected: Set<UUID>, canvas: StudyCanvas,
                         includeInk: Bool = false) throws -> (text: String, images: [Data]) {
        let items = canvas.sortedItems.filter { selected.contains($0.id) }
        let ink = includeInk ? CanvasInk.snapshot(canvas.inkData, frames: items.map(\.frame)) : nil
        let text = try CanvasSelection.prompt(question: question, materials: items.map {
            .init(title: $0.title, content: $0.content + ($0.componentStateJSON.isEmpty ? "" : "\n组件当前状态：\n" + $0.componentStateJSON), location: $0.sourceLocation)
        }, note: ink == nil ? "" : inkNote)
        let images = items.flatMap { ($0.images ?? []).compactMap(StudyMaterialStore.image) }
        guard images.count + (ink == nil ? 0 : 1) <= 12 else { throw StudyMaterialStore.MaterialError.tooManyImages }
        return (text, try StudyMaterialStore.jpegImages(images) + (ink.map { [$0] } ?? []))
    }

    /// 选中卡片范围里有没有手写。
    static func hasInk(selected: Set<UUID>, canvas: StudyCanvas) -> Bool {
        let frames = canvas.sortedItems.filter { selected.contains($0.id) }.map(\.frame)
        return CanvasInk.hasStrokes(canvas.inkData, in: frames)
    }

    @discardableResult
    static func ask(_ question: String, selected: Set<UUID>, canvas: StudyCanvas, model: ChatModel,
                    context: ModelContext, generation: GenerationCenter, includeInk: Bool = false) throws -> Conversation {
        let material = try self.question(question, selected: selected, canvas: canvas, includeInk: includeInk)
        guard canvas.sortedItems.count < CanvasLayout.maxItems else { throw CanvasError.full }
        let conversation = Conversation(title: canvas.title)
        conversation.titleIsAutomatic = false
        conversation.sourceCanvasID = canvas.id
        context.insert(conversation)
        conversation.model = model
        var answer: CanvasItem?
        do {
            try generation.send(material.text, images: material.images, in: conversation, context: context)
            answer = try addAnswer(question: question, conversation: conversation, selected: selected, canvas: canvas, context: context)
            try context.save()
            return conversation
        } catch {
            generation.stop(conversation)
            if let answer {
                let id = answer.id
                canvas.links = canvas.links.filter { $0.fromID != id && $0.toID != id }
                context.delete(answer)
            }
            context.delete(conversation)
            try? context.save()
            throw error
        }
    }

    /// 提问后在选中材料右边放一张回答卡，并从每份材料连一条"提问"线过去（第十七版）。
    @discardableResult
    static func addAnswer(question: String, conversation: Conversation, selected: Set<UUID>, canvas: StudyCanvas,
                          context: ModelContext) throws -> CanvasItem {
        let sources = canvas.sortedItems.filter { selected.contains($0.id) }
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = "问：" + (trimmed.count > 24 ? String(trimmed.prefix(24)) + "…" : trimmed)
        let size = CanvasLayout.size(width: 0, manualHeight: 0, measuredHeight: 0)
        let spot = CanvasLayout.spotBeside(sources.map(\.frame), width: size.width, height: size.height,
                                           occupied: canvas.sortedItems.map(\.frame))
        let item = try add(StudyMaterial(title: title, content: ""), to: canvas, at: spot, context: context, save: false)
        item.kindRaw = CanvasItem.answerKind
        item.answerConversationID = conversation.id
        var links = canvas.links
        for source in sources {
            links = CanvasLinks.adding(CanvasLink(fromID: source.id, toID: item.id, label: CanvasLinks.questionLabel), to: links)
        }
        canvas.links = links
        return item
    }

    /// 回答卡对应的会话里最新的那条回答。
    static func latestReply(in conversation: Conversation) -> Message? {
        conversation.sortedMessages.last { $0.role == .assistant }
    }

    /// 生成完把回答的正文和组件状态存一份在回答卡上，会话删了卡也还在。
    static func snapshot(_ reply: Message, into item: CanvasItem) -> Bool {
        guard reply.status != .streaming, !reply.content.isEmpty,
              item.content != reply.content || item.componentStateJSON != reply.componentStateJSON else { return false }
        item.content = reply.content
        item.componentStateJSON = reply.componentStateJSON
        return true
    }

    /// 删卡以后去掉连到它的线。
    static func pruneLinks(in canvas: StudyCanvas) {
        let ids = Set(canvas.sortedItems.map(\.id))
        let links = canvas.links
        let kept = CanvasLinks.pruned(links, keeping: ids)
        if kept.count != links.count { canvas.links = kept }
    }
}
