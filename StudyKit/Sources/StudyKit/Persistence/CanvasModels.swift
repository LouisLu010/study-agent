import Foundation
import SwiftData

/// 专题画布。内容保存副本，来源只用于回到原记录。
@Model
public final class StudyCanvas {
    public var id: UUID = UUID()
    public var title: String = "学习画布"
    public var createdAt: Date = Date()
    public var updatedAt: Date = Date()
    public var zoom: Double = 1
    public var offsetX: Double = 0
    public var offsetY: Double = 0
    /// 卡片之间的连线（第十七版），见 `CanvasLinks`。
    public var linksJSON: String = ""
    /// 整张画布上的手写层（PencilKit 笔迹，画布坐标）。
    @Attribute(.externalStorage) public var inkData: Data?

    @Relationship(deleteRule: .cascade, inverse: \CanvasItem.canvas)
    public var items: [CanvasItem]? = []

    public init(title: String) { self.title = title }

    public var links: [CanvasLink] {
        get { CanvasLinks.decode(linksJSON) }
        set { linksJSON = CanvasLinks.encode(newValue) }
    }

    public var sortedItems: [CanvasItem] {
        (items ?? []).filter { !$0.isDeleted }.sorted {
            $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt < $1.createdAt
        }
    }
}

@Model
public final class CanvasItem {
    public var id: UUID = UUID()
    public var title: String = ""
    public var content: String = ""
    public var createdAt: Date = Date()
    public var x: Double = 0
    public var y: Double = 0
    public var componentStateJSON: String = ""
    public var sourceKindRaw: String = ""
    public var sourceRecordID: UUID?
    public var sourceLocation: String = ""
    @Attribute(.externalStorage) public var drawingData: Data?
    /// 用户拖出来的宽度，0 表示默认宽度（第十七版）。
    public var width: Double = 0
    /// 用户拖出来的高度，0 表示跟着正文自动变高。
    public var manualHeight: Double = 0
    /// 最近一次量到的正文高度。卡片不显示正文时（缩小、在屏幕外）也按它算大小。
    public var measuredHeight: Double = 0
    /// 卡片种类：空字符串是普通内容，`answer` 是回答卡（第十七版）。
    public var kindRaw: String = ""
    /// 回答卡对应的会话。卡上显示这个会话里最新的回答，生成完把正文存一份在 `content` 里。
    public var answerConversationID: UUID?
    public var canvas: StudyCanvas?

    @Relationship(deleteRule: .cascade, inverse: \StoredImage.canvasItem)
    public var images: [StoredImage]? = []

    public init(title: String, content: String, x: Double = 0, y: Double = 0) {
        self.title = title
        self.content = content
        self.x = x
        self.y = y
    }

    public var isAnswer: Bool { kindRaw == Self.answerKind }

    /// 卡片在画布上的宽高。
    public var size: (width: Double, height: Double) {
        CanvasLayout.size(width: width, manualHeight: manualHeight, measuredHeight: measuredHeight)
    }

    /// 卡片在画布上占的范围，(x, y) 是中心。
    public var frame: CanvasRect {
        let size = size
        return CanvasRect(center: MapPoint(x: x, y: y), width: size.width, height: size.height)
    }

    public var sourceReference: StudyReference? {
        guard let kind = StudyRecordKind(rawValue: sourceKindRaw), let id = sourceRecordID else { return nil }
        return StudyReference(number: 1, kind: kind, recordID: id, title: title)
    }
}

extension CanvasItem {
    public static let answerKind = "answer"
}
