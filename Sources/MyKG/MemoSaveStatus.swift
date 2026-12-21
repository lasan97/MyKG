import SwiftUI

// Presentation of one operation. A refresh callback returns that same receipt;
// it must not replace the latest user's result with an internal extraction result.
struct MemoSaveStatus: View {
    let result: SaveResult
    var retry: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            switch result {
            case .notCommitted(_, _, let message):
                MemoStatus(title: "저장되지 않았습니다", icon: "exclamationmark.circle.fill", tone: .failure,
                           detail: message)
            case .committed(let receipt):
                MemoStatus(title: "저장됨", icon: "checkmark.circle.fill", tone: .success,
                           detail: receipt.version.map { "원문 보관 완료 · 버전 \($0)" } ?? "원문 보관 완료 · 저장 당시 버전 미확정")
            case .refreshRequired(_, let message):
                MemoStatus(title: "저장됨 · 화면 갱신 필요", icon: "arrow.clockwise.circle", tone: .warning,
                           detail: message)
            }
            if let retry, result.recovery == .reload {
                Button("화면 다시 불러오기", action: retry).fixedSize()
                    .accessibilityIdentifier("memo.refresh")
            }
        }
    }
}

@MainActor
enum MemoInput {
    // Complete the current composing text before changing screens or saving.
    // No replacement string is assigned, so the editor's selection and undo stay intact.
    static func finishComposition() {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.hasMarkedText() else { return }
        editor.unmarkText()
        editor.didChangeText()
    }
}
