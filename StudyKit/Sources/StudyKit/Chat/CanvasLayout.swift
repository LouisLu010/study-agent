import Foundation

/// 画布上的一个矩形，画布坐标，原点在左上角。不用 CGRect，免得 StudyKit 依赖 CoreGraphics 的细节。
public struct CanvasRect: Sendable, Equatable, Codable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public init(center: MapPoint, width: Double, height: Double) {
        self.init(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
    }

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var center: MapPoint { MapPoint(x: x + width / 2, y: y + height / 2) }

    public func insetBy(_ amount: Double) -> CanvasRect {
        CanvasRect(x: x + amount, y: y + amount, width: max(0, width - amount * 2), height: max(0, height - amount * 2))
    }

    public func intersects(_ other: CanvasRect) -> Bool {
        minX < other.maxX && other.minX < maxX && minY < other.maxY && other.minY < maxY
    }

    /// `other` 完全落在这个矩形里（边上留 `tolerance` 的余量）。
    public func contains(_ other: CanvasRect, tolerance: Double = 0) -> Bool {
        other.minX >= minX - tolerance && other.maxX <= maxX + tolerance &&
            other.minY >= minY - tolerance && other.maxY <= maxY + tolerance
    }

    public func union(_ other: CanvasRect) -> CanvasRect {
        let left = min(minX, other.minX), top = min(minY, other.minY)
        return CanvasRect(x: left, y: top, width: max(maxX, other.maxX) - left, height: max(maxY, other.maxY) - top)
    }
}

/// 画布卡片的尺寸、摆放和缩放规则（第十七版），和 SwiftUI 无关，方便测试。
public enum CanvasLayout {
    public static let defaultWidth: Double = 300
    public static let minWidth: Double = 220
    public static let maxWidth: Double = 720
    /// 标题栏加分隔线的高度。
    public static let headerHeight: Double = 45
    public static let minHeight: Double = 140
    /// 自动高度的上限，再长就在卡里滚动。
    public static let maxAutoHeight: Double = 460
    public static let maxManualHeight: Double = 900
    /// 还没量过正文高度时用的高度（和第十二版的固定高度一样）。
    public static let defaultHeight: Double = 260
    /// 缩小到这个倍数以下时卡片只显示标题和摘要。
    public static let summaryZoom: Double = 0.6
    public static let maxItems = 100
    /// 新卡和已有卡之间至少留的空。
    public static let gap: Double = 24

    /// 把 -0.0 换成 0。位置和偏移会按位写进读取版本（revision），-0.0 存进数据库再读出来会变成 0，版本就对不上了。
    public static func normalized(_ point: MapPoint) -> MapPoint {
        MapPoint(x: point.x == 0 ? 0 : point.x, y: point.y == 0 ? 0 : point.y)
    }

    /// 卡片的宽高。`width`、`manualHeight` 为 0 表示用默认宽度、自动高度；`measuredHeight` 是正文量到的高度，0 表示还没量过。
    public static func size(width: Double, manualHeight: Double, measuredHeight: Double) -> (width: Double, height: Double) {
        let w = width > 0 ? clampWidth(width) : defaultWidth
        if manualHeight > 0 { return (w, clampManualHeight(manualHeight)) }
        guard measuredHeight > 0, measuredHeight.isFinite else { return (w, defaultHeight) }
        return (w, min(maxAutoHeight, max(minHeight, measuredHeight + headerHeight)))
    }

    public static func clampWidth(_ value: Double) -> Double {
        value.isFinite ? min(maxWidth, max(minWidth, value)) : defaultWidth
    }

    public static func clampManualHeight(_ value: Double) -> Double {
        value.isFinite ? min(maxManualHeight, max(minHeight, value)) : defaultHeight
    }

    /// 双指缩放时让手指下的那一点不动。`anchor` 是手指在视图里的位置，`offset` 是画布中心相对视图中心的偏移。
    public static func anchoredZoom(anchor: MapPoint, viewSize: MapPoint, zoom: Double, offset: MapPoint,
                                    newZoom: Double) -> (zoom: Double, offset: MapPoint) {
        let from = CanvasSelection.clampedZoom(zoom), to = CanvasSelection.clampedZoom(newZoom)
        let half = viewSize * 0.5
        let world = (anchor - offset - half) * (1 / from)
        return (to, normalized(anchor - half - world * to))
    }

    /// 在 `near` 附近找一个放得下 `size` 的空位，返回卡片中心。按离 `near` 由近到远一圈圈找，找不到就放在 `near`。
    public static func freeSpot(near: MapPoint, width: Double, height: Double, occupied: [CanvasRect],
                                step: Double = 40, rings: Int = 40) -> MapPoint {
        guard near.x.isFinite, near.y.isFinite else { return MapPoint(x: 0, y: 0) }
        let near = normalized(near)
        let blocked = occupied.map { CanvasRect(x: $0.x - gap, y: $0.y - gap, width: $0.width + gap * 2, height: $0.height + gap * 2) }
        func fits(_ center: MapPoint) -> Bool {
            let frame = CanvasRect(center: center, width: width, height: height)
            return !blocked.contains { $0.intersects(frame) }
        }
        if fits(near) { return near }
        for ring in 1...max(1, rings) {
            var candidates: [MapPoint] = []
            for i in -ring...ring {
                for j in -ring...ring where abs(i) == ring || abs(j) == ring {
                    candidates.append(MapPoint(x: near.x + Double(i) * step, y: near.y + Double(j) * step))
                }
            }
            // 同一圈里先放离得近的；一样近时先右后下，排出来整齐些。
            candidates.sort {
                let a = ($0 - near).length, b = ($1 - near).length
                if abs(a - b) > 0.001 { return a < b }
                return $0.x != $1.x ? $0.x > $1.x : $0.y > $1.y
            }
            if let spot = candidates.first(where: fits) { return spot }
        }
        return near
    }

    /// 放在一组卡片右边的空位，和它们的顶边对齐。用于回答卡和学习助手加入的内容。
    public static func spotBeside(_ frames: [CanvasRect], width: Double, height: Double, occupied: [CanvasRect]) -> MapPoint {
        guard let first = frames.first else {
            return freeSpot(near: MapPoint(x: 0, y: 0), width: width, height: height, occupied: occupied)
        }
        let bounds = frames.dropFirst().reduce(first) { $0.union($1) }
        let near = MapPoint(x: bounds.maxX + gap * 2 + width / 2, y: bounds.minY + height / 2)
        return freeSpot(near: near, width: width, height: height, occupied: occupied)
    }
}

/// 编辑带组件的卡片副本（第十七版）：代码块换成占位行，不让用户直接改 JSON；保存时按占位行放回去。
public enum CanvasLockedBlocks {
    public struct Block: Sendable, Equatable {
        /// 代码块原文，包括上下两行 ```。
        public var source: String
        /// 代码块的语言名，例如 quiz、graph；没有写时为空。
        public var language: String
    }

    /// 把正文里的代码块换成"〔组件 1：quiz〕"这样的占位行。
    public static func lock(_ content: String) -> (text: String, blocks: [Block]) {
        var lines: [String] = []
        var blocks: [Block] = []
        var current: [String]?
        var language = ""
        for line in content.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if var open = current {
                open.append(line)
                if trimmed.hasPrefix("```") && trimmed.allSatisfy({ $0 == "`" }) {
                    blocks.append(Block(source: open.joined(separator: "\n"), language: language))
                    lines.append(placeholder(blocks.count, language: language))
                    current = nil
                } else {
                    current = open
                }
            } else if trimmed.hasPrefix("```") {
                current = [line]
                language = String(trimmed.drop { $0 == "`" }).trimmingCharacters(in: .whitespaces)
            } else {
                lines.append(line)
            }
        }
        // 没有闭合的代码块也整段锁住，不让它的内容混进可编辑的文字。
        if let open = current {
            blocks.append(Block(source: open.joined(separator: "\n"), language: language))
            lines.append(placeholder(blocks.count, language: language))
        }
        return (lines.joined(separator: "\n"), blocks)
    }

    /// 按占位行把代码块放回去。删掉的占位行对应的代码块去掉；`unchanged` 表示所有代码块都按原顺序保留，组件状态可以继续用。
    public static func unlock(_ text: String, blocks: [Block]) -> (content: String, unchanged: Bool) {
        var used: [Int] = []
        let lines = text.components(separatedBy: "\n").map { line -> String in
            guard let index = placeholderIndex(line), blocks.indices.contains(index), !used.contains(index) else { return line }
            used.append(index)
            return blocks[index].source
        }
        return (lines.joined(separator: "\n"), used == Array(blocks.indices))
    }

    public static func placeholder(_ number: Int, language: String) -> String {
        "〔组件 \(number)：\(language.isEmpty ? "代码" : language)〕"
    }

    static func placeholderIndex(_ line: String) -> Int? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("〔组件 "), trimmed.hasSuffix("〕"),
              let colon = trimmed.firstIndex(of: "：") else { return nil }
        let number = trimmed[trimmed.index(trimmed.startIndex, offsetBy: 4)..<colon]
        return Int(number).map { $0 - 1 }
    }
}
