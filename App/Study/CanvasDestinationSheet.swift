import StudyKit
import SwiftData
import SwiftUI

/// 要加入画布的一组内容（第十七版）。消息、错题、知识卡、原题、原资料的"加入画布…"都先做成它。
struct CanvasDraft: Identifiable {
    let id = UUID()
    let materials: [StudyMaterial]
}

extension View {
    /// 弹出"加入画布"面板。`draft` 不为 nil 时显示。
    func addToCanvasSheet(_ draft: Binding<CanvasDraft?>) -> some View {
        sheet(item: draft) { CanvasDestinationSheet(draft: $0) }
    }
}

/// 选一张画布（或新建一张）把内容加进去。加完留在面板上，可以直接打开那张画布。
struct CanvasDestinationSheet: View {
    let draft: CanvasDraft
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(ToastCenter.self) private var toasts
    @Environment(AppNavigation.self) private var navigation
    @Query(sort: \StudyCanvas.updatedAt, order: .reverse) private var canvases: [StudyCanvas]
    @State private var newTitle = ""
    @State private var added: (canvasID: UUID, title: String, itemID: UUID?)?
    @State private var errorText: String?

    private var visible: [StudyCanvas] { canvases.filter { !toasts.isHidden($0) } }

    var body: some View {
        NavigationStack {
            Group {
                if let added {
                    done(added)
                } else {
                    chooser
                }
            }
            .navigationTitle("加入画布")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(added == nil ? "取消" : "完成") { dismiss() } }
            }
            .studyError($errorText)
        }
        .presentationDetents([.medium, .large])
    }

    private var chooser: some View {
        List {
            Section {
                Text(summary).font(.callout).foregroundStyle(.secondary)
            }
            Section("新建画布") {
                HStack {
                    TextField("专题名称", text: $newTitle)
                        .submitLabel(.done)
                        .onSubmit(createAndAdd)
                    Button("新建并加入", action: createAndAdd)
                        .disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            if !visible.isEmpty {
                Section("最近的画布") {
                    ForEach(visible) { canvas in
                        Button { _ = add(to: canvas) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(canvas.title).font(.headline).foregroundStyle(.primary)
                                Text("\(canvas.sortedItems.count) 份内容 · \(canvas.updatedAt.formatted(.relative(presentation: .named)))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private func done(_ added: (canvasID: UUID, title: String, itemID: UUID?)) -> some View {
        ContentUnavailableView {
            Label("已加入「\(added.title)」", systemImage: "checkmark.circle")
        } description: {
            Text(draft.materials.count > 1 ? "\(draft.materials.count) 张卡放在画布的空位上。" : "卡片放在画布的空位上。")
        } actions: {
            Button("打开画布") {
                dismiss()
                navigation.openCanvas(added.canvasID, item: added.itemID)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var summary: String {
        let titles = draft.materials.prefix(3).map(\.title).joined(separator: "、")
        return draft.materials.count > 3 ? "\(titles) 等 \(draft.materials.count) 份内容" : titles
    }

    private func createAndAdd() {
        let name = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let canvas = StudyCanvas(title: name)
        context.insert(canvas)
        if !add(to: canvas) {
            context.delete(canvas)
            try? context.save()
        }
    }

    @discardableResult
    private func add(to canvas: StudyCanvas) -> Bool {
        do {
            let items = try StudyCanvasStore.addPlaced(draft.materials, to: canvas, context: context)
            added = (canvas.id, canvas.title, items.first?.id)
            return true
        } catch {
            errorText = ChatErrorDescription.describe(error)
            return false
        }
    }
}
