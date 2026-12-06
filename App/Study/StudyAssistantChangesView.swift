import StudyKit
import SwiftData
import SwiftUI

/// 独立观察日志；流式消息更新不会反复解码全部撤销快照。
struct StudyAssistantChangesView: View {
    let conversation: Conversation
    let isGenerating: Bool
    @Environment(\.modelContext) private var context
    @Environment(ToastCenter.self) private var toasts
    @State private var changes: [StudyAssistantChange] = []
    @State private var expanded = false
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if conversation.assistantChangesData != nil {
                DisclosureGroup(isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(changes.reversed()) { change in
                            Label(change.summary, systemImage: change.undone ? "arrow.uturn.backward.circle" : "checkmark.circle")
                                .foregroundStyle(change.undone ? .secondary : .primary)
                                .accessibilityValue(change.undone ? "已撤销" : "已保存")
                        }
                        Button("撤销最近一次操作", systemImage: "arrow.uturn.backward") {
                            do {
                                try StudyAssistantChange.undoLatest(in: conversation, context: context, hiddenIDs: toasts.hiddenIDs)
                                reload()
                            } catch { errorMessage = error.localizedDescription }
                        }
                        .disabled(isGenerating || changes.allSatisfy(\.undone))
                        .accessibilityIdentifier("study-assistant-undo")
                    }
                    .font(.subheadline)
                    .padding(.top, 8)
                } label: {
                    Label("操作记录 · \(changes.filter { !$0.undone }.count) 项已保存", systemImage: "clock.arrow.circlepath")
                        .font(.subheadline.weight(.medium))
                }
                .padding()
                .groupedCardBackground()
                .accessibilityIdentifier("study-assistant-changes")
            }
        }
        .onChange(of: conversation.assistantChangesData, initial: true) { reload() }
        .alert("操作记录", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(errorMessage ?? "") }
    }

    private func reload() {
        do { changes = try StudyAssistantChange.history(in: conversation) }
        catch { errorMessage = error.localizedDescription }
    }
}
