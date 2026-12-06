import Foundation

/// 画布上两张卡之间的一条连线（第十七版）。只属于这张画布，和知识卡关系图的 `ConceptLink` 无关。
public struct CanvasLink: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var fromID: UUID
    public var toID: UUID
    /// 线上的字，例如"推出""对比""易混"；可以为空。
    public var label: String

    public init(id: UUID = UUID(), fromID: UUID, toID: UUID, label: String = "") {
        self.id = id; self.fromID = fromID; self.toID = toID; self.label = label
    }
}

/// 连线的读写和几何。连线整体存成画布上的一段 JSON，卡片不多，不值得单独建表。
public enum CanvasLinks {
    /// 连线菜单里给的几个常用标签。
    public static let suggestedLabels = ["推出", "对比", "易混", "举例", "应用"]
    /// 回答卡和提问材料之间的线。
    public static let questionLabel = "提问"
    public static let maxLabelLength = 20

    public static func decode(_ json: String) -> [CanvasLink] {
        guard !json.isEmpty, let data = json.data(using: .utf8),
              let links = try? JSONDecoder().decode([CanvasLink].self, from: data) else { return [] }
        return links
    }

    public static func encode(_ links: [CanvasLink]) -> String {
        guard !links.isEmpty, let data = try? JSONEncoder().encode(links) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// 加一条线。不连自己；同一方向已经有线时只改标签。
    public static func adding(_ link: CanvasLink, to links: [CanvasLink]) -> [CanvasLink] {
        guard link.fromID != link.toID else { return links }
        var link = link
        link.label = cleanLabel(link.label)
        var result = links
        if let index = result.firstIndex(where: { $0.fromID == link.fromID && $0.toID == link.toID }) {
            result[index].label = link.label
        } else {
            result.append(link)
        }
        return result
    }

    /// 只留两头都还在的线。
    public static func pruned(_ links: [CanvasLink], keeping ids: Set<UUID>) -> [CanvasLink] {
        links.filter { ids.contains($0.fromID) && ids.contains($0.toID) }
    }

    public static func cleanLabel(_ label: String) -> String {
        String(label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxLabelLength))
    }

    /// 线的两个端点：从一张卡的边到另一张卡的边，沿两个中心的连线。两张卡重叠时没有线。
    public static func endpoints(from a: CanvasRect, to b: CanvasRect) -> (start: MapPoint, end: MapPoint)? {
        guard !a.intersects(b) else { return nil }
        let start = edgePoint(of: a, toward: b.center)
        let end = edgePoint(of: b, toward: a.center)
        return (start, end)
    }

    /// 从矩形中心朝 `target` 出发，和矩形边的交点。
    static func edgePoint(of rect: CanvasRect, toward target: MapPoint) -> MapPoint {
        let center = rect.center
        let dx = target.x - center.x, dy = target.y - center.y
        guard dx != 0 || dy != 0 else { return center }
        let halfWidth = rect.width / 2, halfHeight = rect.height / 2
        let scaleX = dx == 0 ? Double.infinity : halfWidth / abs(dx)
        let scaleY = dy == 0 ? Double.infinity : halfHeight / abs(dy)
        let scale = min(scaleX, scaleY)
        return MapPoint(x: center.x + dx * scale, y: center.y + dy * scale)
    }

    /// 线的描述，给学习助手读画布时用。`titles` 是卡片 ID 到标题。
    public static func describe(_ links: [CanvasLink], titles: [UUID: String]) -> String {
        links.compactMap { link in
            guard let from = titles[link.fromID], let to = titles[link.toID] else { return nil }
            return "「\(from)」→「\(to)」" + (link.label.isEmpty ? "" : "（\(link.label)）")
        }.joined(separator: "\n")
    }
}
