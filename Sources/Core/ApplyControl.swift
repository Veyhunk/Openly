import SwiftUI

struct ApplyControl: View {
    let hasChanges: Bool
    let apply: () -> Bool

    @NativeState private var feedback: Feedback?
    @NativeState private var didApply = false

    private struct Feedback: Equatable {
        let id = UUID()
        let message: String
    }

    var body: some View {
        HStack(spacing: 8) {
            if let feedback {
                Text(feedback.message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("应用", action: submit)
                .buttonStyle(.borderedProminent)
                .tint(hasChanges ? .accentColor : .gray)
                .keyboardShortcut(.defaultAction)
        }
        .onChange(of: hasChanges) {
            if hasChanges { feedback = nil }
        }
        .task(id: feedback?.id) {
            guard let feedback else { return }
            do { try await Task.sleep(for: .seconds(2.5)) }
            catch { return }
            if self.feedback?.id == feedback.id { self.feedback = nil }
        }
    }

    private func submit() {
        guard hasChanges else {
            showFeedback(didApply ? "已保存，无需重复点击" : "没有待应用的更改")
            return
        }
        guard apply() else { return }
        didApply = true
        showFeedback("已保存")
    }

    private func showFeedback(_ message: String) {
        feedback = Feedback(message: message)
        AccessibilityNotification.Announcement(message).post()
    }
}
