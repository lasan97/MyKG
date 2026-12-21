import SwiftUI

struct ClarificationView: View {
    let note: Note
    let showQuestions: Bool
    let busy: Bool
    let submit: (Clarification, String) -> Void

    var body: some View {
        let pending = note.clarifications.filter { showQuestions && $0.answer == nil }
        let answered = note.clarifications.filter { $0.answer != nil }
        if !pending.isEmpty || !answered.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Label("확인 질문", systemImage: "bubble.left.and.bubble.right")
                    .font(.title3.bold()).accessibilityAddTraits(.isHeader)
                if !pending.isEmpty {
                    Text("메모를 정확하게 정리할 수 있도록 아래 내용을 확인해 주세요.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(pending) { item in
                    ClarificationAnswerRow(item: item, busy: busy, submit: submit)
                }
                if !answered.isEmpty {
                    DisclosureGroup("저장한 답변 \(answered.count)개") {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(answered) { item in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.question).font(.callout).foregroundStyle(.secondary)
                                    Text(item.answer ?? "")
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                        .textSelection(.enabled)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(16).notebookCard()
        }
    }
}

private struct ClarificationAnswerRow: View {
    let item: Clarification
    let busy: Bool
    let submit: (Clarification, String) -> Void
    @State private var draft = ""

    var body: some View {
        let answer = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 7) {
            Text(item.question).fontWeight(.medium).textSelection(.enabled)
            TextField("답변 입력", text: $draft, axis: .vertical)
                .lineLimit(1...5).textFieldStyle(.roundedBorder)
                .accessibilityLabel("\(item.question) 답변")
            Button("답변 저장") { submit(item, answer) }
                .disabled(busy || answer.isEmpty)
                .accessibilityHint("답변을 저장하고 AI를 연결했으면 이 메모를 다시 정리합니다.")
        }
        .padding(.vertical, 3)
    }
}
