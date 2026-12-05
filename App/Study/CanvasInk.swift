import PencilKit
import StudyKit
import SwiftUI
import UIKit

/// 画布手写层的笔迹处理（第十七版）。笔迹按画布坐标存，显示和书写时再换算到屏幕。
@MainActor
enum CanvasInk {
    static func drawing(from data: Data?) -> PKDrawing {
        guard let data, let drawing = try? PKDrawing(data: data) else { return PKDrawing() }
        return drawing
    }

    static func rect(_ rect: CanvasRect) -> CGRect {
        CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
    }

    static func canvasRect(_ rect: CGRect) -> CanvasRect {
        CanvasRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
    }

    /// 画布坐标到屏幕坐标。
    static func toScreen(zoom: Double, offset: MapPoint, size: CGSize) -> CGAffineTransform {
        CGAffineTransform(a: zoom, b: 0, c: 0, d: zoom, tx: offset.x + size.width / 2, ty: offset.y + size.height / 2)
    }

    /// 卡片移动后，完全落在卡片原来范围里的笔迹跟着移动。没有笔迹要动时返回 nil。
    static func moving(_ data: Data?, inside frame: CanvasRect, by delta: MapPoint) -> Data? {
        guard delta.x != 0 || delta.y != 0, data != nil else { return nil }
        let drawing = drawing(from: data)
        var moved = false
        let shift = CGAffineTransform(translationX: delta.x, y: delta.y)
        let strokes = drawing.strokes.map { stroke -> PKStroke in
            guard frame.contains(canvasRect(stroke.renderBounds), tolerance: 2) else { return stroke }
            var copy = stroke
            copy.transform = stroke.transform.concatenating(shift)
            moved = true
            return copy
        }
        return moved ? PKDrawing(strokes: strokes).dataRepresentation() : nil
    }

    /// 这些卡片范围里有没有笔迹。
    static func hasStrokes(_ data: Data?, in frames: [CanvasRect]) -> Bool {
        guard data != nil, !frames.isEmpty else { return false }
        let areas = frames.map(rect)
        return drawing(from: data).strokes.contains { stroke in areas.contains { $0.intersects(stroke.renderBounds) } }
    }

    /// 选中卡片范围里的笔迹截成一张白底图片，提问时一起发送。范围里没有笔迹时返回 nil。
    static func snapshot(_ data: Data?, frames: [CanvasRect]) -> Data? {
        guard let first = frames.first, data != nil else { return nil }
        let area = rect(frames.dropFirst().reduce(first) { $0.union($1) })
        let drawing = drawing(from: data)
        let strokes = drawing.strokes.filter { $0.renderBounds.intersects(area) }
        guard !strokes.isEmpty else { return nil }
        var image = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = PKDrawing(strokes: strokes).image(from: area.insetBy(dx: -20, dy: -20), scale: 2)
        }
        return ImageCompressor.jpegData(from: image)
    }
}

/// 整理模式下的手写层：按当前视野把笔迹渲染成一张图（第十七版）。
/// 平移缩放时先挪动上一张图，停下来再重新渲染，免得每一帧都重画笔迹。
struct CanvasInkImage: View {
    let inkData: Data?
    /// 笔迹每改一次加一。用它判断要不要重新渲染，不用每一帧去比较整段笔迹数据。
    let inkVersion: Int
    let zoom: Double
    let offset: MapPoint
    let size: CGSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @State private var rendered: (image: UIImage, area: CGRect)?

    private struct RenderKey: Equatable {
        var version: Int
        var zoom: Double
        var offset: MapPoint
        var width: Double
        var height: Double
        var dark: Bool
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let rendered {
                let transform = CanvasInk.toScreen(zoom: zoom, offset: offset, size: size)
                let frame = rendered.area.applying(transform)
                Image(uiImage: rendered.image)
                    .resizable()
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .allowsHitTesting(false)
        .task(id: RenderKey(version: inkVersion, zoom: zoom, offset: offset, width: size.width, height: size.height, dark: colorScheme == .dark)) {
            // 拖动和缩放时每一帧都会换 key，前一个任务被取消；停下来 120 ms 后才渲染。
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            render()
        }
    }

    private func render() {
        let drawing = CanvasInk.drawing(from: inkData)
        guard !drawing.strokes.isEmpty, size.width > 0, size.height > 0 else { rendered = nil; return }
        // 渲染比视野大一圈的范围，平移一点不会露出空白。
        let screen = CGRect(origin: .zero, size: size).insetBy(dx: -size.width / 2, dy: -size.height / 2)
        let visible = screen.applying(CanvasInk.toScreen(zoom: zoom, offset: offset, size: size).inverted())
        let area = visible.intersection(drawing.bounds.insetBy(dx: -4, dy: -4))
        guard !area.isNull, !area.isEmpty else { rendered = nil; return }
        let scale = min(4, max(0.25, zoom * displayScale))
        var image = UIImage()
        UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light).performAsCurrent {
            image = drawing.image(from: area, scale: scale)
        }
        rendered = (image, area)
    }
}

/// 书写模式：整张画布上盖一层 PencilKit。笔迹进出时在画布坐标和屏幕坐标之间换算（第十七版）。
struct CanvasInkEditor: UIViewRepresentable {
    let controller: CanvasInkController
    let inkData: Data?
    let zoom: Double
    let offset: MapPoint
    let size: CGSize
    /// 笔迹变了；写空了时为 nil。
    let onChange: (Data?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onChange: onChange) }

    func makeUIView(context: Context) -> PKCanvasView {
        let view = controller.canvasView
        view.delegate = context.coordinator
        apply(to: view, coordinator: context.coordinator)
        Task { @MainActor in controller.showToolPicker() }
        return view
    }

    func updateUIView(_ view: PKCanvasView, context: Context) {
        context.coordinator.onChange = onChange
        // 视图大小变了（转屏）：按新的换算重新放笔迹。
        if context.coordinator.transform != CanvasInk.toScreen(zoom: zoom, offset: offset, size: size) {
            apply(to: view, coordinator: context.coordinator)
        }
    }

    static func dismantleUIView(_ view: PKCanvasView, coordinator: Coordinator) {
        view.delegate = nil
    }

    private func apply(to view: PKCanvasView, coordinator: Coordinator) {
        let transform = CanvasInk.toScreen(zoom: zoom, offset: offset, size: size)
        coordinator.transform = transform
        coordinator.applying = true
        view.drawing = CanvasInk.drawing(from: inkData).transformed(using: transform)
        coordinator.applying = false
    }

    @MainActor
    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var onChange: (Data?) -> Void
        var transform = CGAffineTransform.identity
        var applying = false

        init(onChange: @escaping (Data?) -> Void) { self.onChange = onChange }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !applying else { return }
            let drawing = canvasView.drawing
            onChange(drawing.strokes.isEmpty ? nil : drawing.transformed(using: transform.inverted()).dataRepresentation())
        }
    }
}

/// 持有书写层的画布和工具栏。PKToolPicker 必须被强引用，否则会立即消失。
@MainActor
final class CanvasInkController {
    let canvasView = PKCanvasView()
    let toolPicker = PKToolPicker()

    init() {
        canvasView.backgroundColor = .clear
        canvasView.isOpaque = false
        canvasView.isScrollEnabled = false
        // iPad 上有 Apple Pencil 时只有笔能写；iPhone 上用手指写。书写模式下不能平移缩放。
        canvasView.drawingPolicy = UIDevice.current.userInterfaceIdiom == .pad ? .default : .anyInput
        canvasView.tool = PKInkingTool(.pen, color: .systemRed, width: 3)
    }

    func showToolPicker() {
        toolPicker.setVisible(true, forFirstResponder: canvasView)
        toolPicker.addObserver(canvasView)
        canvasView.becomeFirstResponder()
    }

    func hideToolPicker() {
        toolPicker.setVisible(false, forFirstResponder: canvasView)
        canvasView.resignFirstResponder()
    }

    func undo() { canvasView.undoManager?.undo() }

    func clear() { canvasView.drawing = PKDrawing() }
}
