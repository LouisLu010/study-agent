import Foundation
import SwiftData
import Testing
@testable import StudyKit

@Suite struct CanvasSelectionTests {
    @Test func selectsIntersectionsInBothDirectionsAndAtDifferentZooms() {
        let a = UUID(), b = UUID()
        let items = [CanvasSelection.Item(id: a, center: MapPoint(x: 0, y: 0)), .init(id: b, center: MapPoint(x: 600, y: 500))]
        #expect(CanvasSelection.selected(items: items, from: MapPoint(x: 150, y: 130), to: MapPoint(x: 200, y: 200)) == [a])
        #expect(CanvasSelection.selected(items: items, from: MapPoint(x: 200, y: 200), to: MapPoint(x: -200, y: -200)) == [a])
        #expect(CanvasSelection.selected(items: items, from: MapPoint(x: .nan, y: 0), to: MapPoint(x: 0, y: 0)).isEmpty)
        #expect(CanvasSelection.world(MapPoint(x: 400, y: 300), offset: MapPoint(x: 100, y: 100), zoom: 2) == MapPoint(x: 150, y: 100))
        #expect(CanvasSelection.clampedZoom(.infinity) == 1)
        #expect(CanvasSelection.clampedZoom(0) == 0.3)
        #expect(CanvasSelection.clampedZoom(5) == 2)
    }

    @Test func promptIncludesOnlySuppliedMaterialsAndRejectsEmptyOrOversizedInputs() throws {
        let prompt = try CanvasSelection.prompt(question: "  为什么？ ", materials: [.init(title: "导数", content: "原文", location: "第 2 页")])
        #expect(prompt.contains("[画布材料1] 导数") && prompt.contains("第 2 页") && prompt.hasSuffix("为什么？"))
        #expect(throws: CanvasSelection.InputError.emptySelection) { try CanvasSelection.prompt(question: "问", materials: []) }
        #expect(throws: CanvasSelection.InputError.emptyQuestion) { try CanvasSelection.prompt(question: "\n ", materials: [.init(title: "题", content: "题")]) }
        #expect(throws: CanvasSelection.InputError.tooLarge) {
            try CanvasSelection.prompt(question: "问", materials: [.init(title: "题", content: String(repeating: "字", count: 40_001))])
        }
    }

    @Test func materialRoundTripsAttachmentsAndProvenance() throws {
        let original = StudyMaterial(title: "教材", content: "内容", location: "第 6 页",
                                     reference: .init(number: 1, kind: .card, recordID: UUID(), title: "导数"),
                                     images: [.init(data: Data([1, 2, 3]))])
        #expect(try JSONDecoder().decode(StudyMaterial.self, from: JSONEncoder().encode(original)) == original)
    }
}

@Suite struct CanvasLayoutTests {
    @Test func sizeFollowsContentWithinLimitsAndHonoursManualSize() {
        let initial = CanvasLayout.size(width: 0, manualHeight: 0, measuredHeight: 0)
        #expect(initial.width == 300 && initial.height == 260)
        #expect(CanvasLayout.size(width: 0, manualHeight: 0, measuredHeight: 30).height == CanvasLayout.minHeight)
        #expect(CanvasLayout.size(width: 0, manualHeight: 0, measuredHeight: 200).height == 200 + CanvasLayout.headerHeight)
        #expect(CanvasLayout.size(width: 0, manualHeight: 0, measuredHeight: 5_000).height == CanvasLayout.maxAutoHeight)
        let manual = CanvasLayout.size(width: 10, manualHeight: 2_000, measuredHeight: 100)
        #expect(manual.width == CanvasLayout.minWidth && manual.height == CanvasLayout.maxManualHeight)
        let broken = CanvasLayout.size(width: .nan, manualHeight: 0, measuredHeight: .infinity)
        #expect(broken.width == 300 && broken.height == 260)
    }

    @Test func pinchKeepsThePointUnderTheFingersStill() {
        let anchor = MapPoint(x: 100, y: 80), view = MapPoint(x: 400, y: 300), offset = MapPoint(x: 30, y: -20)
        let world = (anchor - offset - view * 0.5) * (1 / 1.0)
        let result = CanvasLayout.anchoredZoom(anchor: anchor, viewSize: view, zoom: 1, offset: offset, newZoom: 1.5)
        let after = world * result.zoom + result.offset + view * 0.5
        #expect(result.zoom == 1.5)
        #expect(abs(after.x - anchor.x) < 0.0001 && abs(after.y - anchor.y) < 0.0001)
        #expect(CanvasLayout.anchoredZoom(anchor: anchor, viewSize: view, zoom: 1, offset: offset, newZoom: 9).zoom == 2)
    }

    @Test func negativeZeroBecomesZeroSoRevisionsSurviveSaving() {
        let spot = CanvasLayout.freeSpot(near: MapPoint(x: -0.0, y: -0.0), width: 300, height: 200, occupied: [])
        #expect(spot.x.bitPattern == 0.0.bitPattern && spot.y.bitPattern == 0.0.bitPattern)
        #expect(CanvasLayout.normalized(MapPoint(x: -3, y: -0.0)) == MapPoint(x: -3, y: 0))
    }

    @Test func freeSpotAvoidsExistingCardsAndPrefersNearbyPlaces() {
        #expect(CanvasLayout.freeSpot(near: MapPoint(x: 0, y: 0), width: 300, height: 200, occupied: []) == MapPoint(x: 0, y: 0))
        let taken = [CanvasRect(center: MapPoint(x: 0, y: 0), width: 300, height: 200)]
        let spot = CanvasLayout.freeSpot(near: MapPoint(x: 0, y: 0), width: 300, height: 200, occupied: taken)
        let frame = CanvasRect(center: spot, width: 300, height: 200)
        #expect(!taken[0].insetBy(-CanvasLayout.gap + 0.001).intersects(frame))
        #expect(spot.length < 400)
        let beside = CanvasLayout.spotBeside(taken, width: 300, height: 200, occupied: taken)
        #expect(beside.x - 150 > taken[0].maxX && beside.y == 0)
    }

    @Test func lockedBlocksHideComponentsAndRestoreThemInOrder() {
        let content = "题目说明\n```quiz\n{\"questions\":[]}\n```\n中间\n```graph\n{}\n```"
        let locked = CanvasLockedBlocks.lock(content)
        #expect(locked.blocks.map(\.language) == ["quiz", "graph"])
        #expect(!locked.text.contains("questions") && locked.text.contains("〔组件 1：quiz〕"))
        let edited = locked.text.replacingOccurrences(of: "题目说明", with: "新的说明")
        let restored = CanvasLockedBlocks.unlock(edited, blocks: locked.blocks)
        #expect(restored.unchanged && restored.content == content.replacingOccurrences(of: "题目说明", with: "新的说明"))
        let removed = CanvasLockedBlocks.unlock(locked.text.replacingOccurrences(of: "〔组件 1：quiz〕", with: ""), blocks: locked.blocks)
        #expect(!removed.unchanged && !removed.content.contains("questions") && removed.content.contains("```graph"))
        let unclosed = CanvasLockedBlocks.lock("说明\n```quiz\n{")
        #expect(unclosed.blocks.count == 1 && unclosed.text == "说明\n〔组件 1：quiz〕")
    }

    @Test func selectionUsesEachCardsOwnSize() {
        let wide = UUID()
        let items = [CanvasSelection.Item(id: wide, center: MapPoint(x: 0, y: 0), width: 700, height: 100)]
        #expect(CanvasSelection.selected(items: items, from: MapPoint(x: 320, y: 0), to: MapPoint(x: 340, y: 10)) == [wide])
        #expect(CanvasSelection.selected(items: items, from: MapPoint(x: 0, y: 60), to: MapPoint(x: 10, y: 70)).isEmpty)
    }
}

@Suite struct CanvasLinkTests {
    @Test func addingSkipsSelfLinksUpdatesDuplicatesAndRoundTrips() {
        let a = UUID(), b = UUID(), c = UUID()
        var links = CanvasLinks.adding(CanvasLink(fromID: a, toID: b, label: "  推出 "), to: [])
        links = CanvasLinks.adding(CanvasLink(fromID: a, toID: a), to: links)
        links = CanvasLinks.adding(CanvasLink(fromID: a, toID: b, label: "对比"), to: links)
        links = CanvasLinks.adding(CanvasLink(fromID: b, toID: c, label: String(repeating: "长", count: 40)), to: links)
        #expect(links.count == 2 && links[0].label == "对比" && links[1].label.count == CanvasLinks.maxLabelLength)
        #expect(CanvasLinks.decode(CanvasLinks.encode(links)) == links)
        #expect(CanvasLinks.decode("").isEmpty && CanvasLinks.decode("不是 JSON").isEmpty && CanvasLinks.encode([]).isEmpty)
        #expect(CanvasLinks.pruned(links, keeping: [a, b]) == [links[0]])
        let text = CanvasLinks.describe(links, titles: [a: "导数", b: "单调性"])
        #expect(text == "「导数」→「单调性」（对比）")
    }

    @Test func endpointsSitOnCardEdges() throws {
        let left = CanvasRect(center: MapPoint(x: 0, y: 0), width: 200, height: 100)
        let right = CanvasRect(center: MapPoint(x: 400, y: 0), width: 200, height: 100)
        let ends = try #require(CanvasLinks.endpoints(from: left, to: right))
        #expect(ends.start == MapPoint(x: 100, y: 0) && ends.end == MapPoint(x: 300, y: 0))
        let below = CanvasRect(center: MapPoint(x: 0, y: 300), width: 200, height: 100)
        let down = try #require(CanvasLinks.endpoints(from: left, to: below))
        #expect(down.start == MapPoint(x: 0, y: 50) && down.end == MapPoint(x: 0, y: 250))
        let overlapping = CanvasLinks.endpoints(from: left, to: left) != nil
        #expect(!overlapping)
    }
}

@MainActor @Suite struct CanvasModelTests {
    @Test func persistsPositionDrawingStateAndCascadesOnlyOwnedContent() throws {
        let container = try ModelContainer(for: Schema(StudyAgentSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let canvas = StudyCanvas(title: "导数专题")
        context.insert(canvas)
        let item = CanvasItem(title: "曲线", content: "graph", x: -120, y: 400)
        context.insert(item); item.canvas = canvas
        item.componentStateJSON = #"{"c0":{"a":2}}"#
        item.drawingData = Data([1, 2])
        item.sourceKindRaw = "card"; item.sourceRecordID = UUID()
        let image = StoredImage(data: Data([4, 5]), contentType: "image/png")
        context.insert(image); image.canvasItem = item
        let conversation = Conversation(title: "提问")
        conversation.sourceCanvasID = canvas.id
        context.insert(conversation)
        try context.save()
        let reopened = ModelContext(container)
        let saved = try #require(reopened.fetch(FetchDescriptor<StudyCanvas>()).first)
        let savedItem = try #require(saved.sortedItems.first)
        #expect(savedItem.x == -120 && savedItem.y == 400)
        #expect(savedItem.drawingData == Data([1, 2]))
        #expect(savedItem.componentStateJSON == item.componentStateJSON)
        #expect(savedItem.sourceReference?.recordID == item.sourceRecordID)
        #expect(savedItem.images?.first?.data == Data([4, 5]))
        context.delete(canvas); try context.save()
        #expect(try context.fetchCount(FetchDescriptor<CanvasItem>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<StoredImage>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<Conversation>()) == 1)
    }
}
