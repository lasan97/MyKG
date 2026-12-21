import SwiftUI

struct EditTarget: Identifiable {
    enum Kind { case note, fact, todo }
    let id = UUID()
    let kind: Kind
    let note: Note
    var noteID: String { note.id }
    var itemID = ""
    let title: String
    var relation = ""
    var object = ""
    var evidence = ""

    init(note: Note) {
        kind = .note; self.note = note; title = note.text
    }
    init(note: Note, fact: Fact) {
        kind = .fact; self.note = note; itemID = fact.id
        title = fact.subject; relation = fact.relation; object = fact.object; evidence = fact.evidence
    }
    init(note: Note, todo: TodoItem) {
        kind = .todo; self.note = note; itemID = todo.id; title = todo.title
    }

    func containsQuote(_ quote: String) -> Bool {
        !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            note.evidenceTexts.contains { $0.range(of: quote, options: .literal) != nil }
    }

    @MainActor func save(in workspace: Workspace, title: String, relation: String, object: String, evidence: String) -> SaveResult {
        switch kind {
        case .note:
            guard let current = workspace.notes.first(where: { $0.id == noteID }) else {
                return .notCommitted(operationID: UUID(), noteID: noteID, message: "메모를 찾을 수 없습니다. 입력은 이 창에 유지됩니다.")
            }
            return workspace.editResult(current, text: title)
        case .fact:
            return workspace.changeFactResult(noteID: noteID, id: itemID, subject: title, relation: relation, object: object, evidence: evidence)
        case .todo:
            return workspace.changeTodoResult(noteID: noteID, id: itemID, title: title)
        }
    }
}

struct CorrectionView: View {
    let target: EditTarget
    var save: (String, String, String, String) -> SaveResult
    var refresh: (CommitReceipt) -> SaveResult
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var relation: String
    @State private var object: String
    @State private var evidence: String
    @State private var result: SaveResult?
    @State private var editorSession = DraftEditorSession()

    init(target: EditTarget, refresh: @escaping (CommitReceipt) -> SaveResult,
         save: @escaping (String, String, String, String) -> SaveResult) {
        self.target = target; self.save = save; self.refresh = refresh
        _title = State(initialValue: target.title); _relation = State(initialValue: target.relation)
        _object = State(initialValue: target.object); _evidence = State(initialValue: target.evidence)
    }

    private var valid: Bool {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        guard target.kind == .fact else { return true }
        return [relation, object].allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } && target.containsQuote(evidence)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(target.kind == .note
                 ? (target.note.text.isEmpty ? "본문 추가" : "원문 수정")
                 : target.kind == .fact ? "관계 수정" : "할 일 수정")
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("원문은 버전으로 보관됩니다. 저장되지 않으면 이 창에서 이어서 수정할 수 있습니다.")
                .font(MemoStyle.metadata).foregroundStyle(.secondary)
            switch target.kind {
            case .note:
                DraftEditor(text: $title, hint: "메모 원문", focusRequest: 0, attach: { _ in }, session: editorSession)
                    .padding(12).frame(height: 220).notebookCard()
                    .disabled(result?.recovery == .reload)
                if !target.note.attachments.isEmpty {
                    Label("첨부 \(target.note.attachments.count)개는 그대로 유지됩니다.", systemImage: "paperclip")
                        .font(MemoStyle.metadata).foregroundStyle(.secondary)
                }
            case .todo:
                Text("근거 메모").font(.headline)
                ScrollView { Text(target.note.text).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                    .frame(maxHeight: 120).foregroundStyle(.secondary)
                LabeledContent("할 일") { TextField("할 일 내용", text: $title).disabled(result?.recovery == .reload) }
            case .fact:
                factEditor
            }
            if let result {
                MemoSaveStatus(result: result)
            }
            HStack {
                Spacer()
                Button(result?.recovery == .reload ? "닫기" : "취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(result?.recovery == .reload ? "화면 다시 불러오기" : result?.recovery == .retrySave ? "다시 저장" : "저장") {
                    MemoInput.finishComposition()
                    if case .refreshRequired(let receipt, _) = result {
                        finish(refresh(receipt))
                    } else {
                        finish(save(title, relation, object, evidence))
                    }
                }
                .keyboardShortcut(.defaultAction).disabled(!valid && result?.recovery != .reload)
                .buttonStyle(.borderedProminent).accessibilityIdentifier("memo.correction.save")
            }
        }.padding(22).frame(width: 530).background(MemoStyle.canvas).textFieldStyle(.roundedBorder)
            .interactiveDismissDisabled(result?.recovery == .retrySave)
    }

    private func finish(_ outcome: SaveResult) {
        result = outcome
        if case .committed = outcome { dismiss() }
    }

    @ViewBuilder private var factEditor: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 9) {
            factField("첫 번째 항목", text: $title)
            factField("연결 관계", text: $relation)
            factField("연결된 항목", text: $object)
        }.disabled(result?.recovery == .reload)
        VStack(alignment: .leading, spacing: 5) {
            Text("연결 미리보기").font(.caption).foregroundStyle(.secondary)
            Text(verbatim: "\(title.isEmpty ? "첫 번째 항목" : title) → \(relation.isEmpty ? "연결 관계" : relation) → \(object.isEmpty ? "연결된 항목" : object)")
                .font(.headline).lineLimit(4).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))

        VStack(alignment: .leading, spacing: 6) {
            Text("근거 문구").fontWeight(.medium)
            TextField("메모 원문이나 확인 답변에서 그대로 인용", text: $evidence, axis: .vertical)
                .lineLimit(2...4).accessibilityLabel("근거 문구")
                .disabled(result?.recovery == .reload)
            if !evidence.isEmpty && !target.containsQuote(evidence) {
                Text("아래 원문에서 해당 문구를 복사해 붙여넣으세요.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        DisclosureGroup("인용할 수 있는 원문 보기") {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("메모 원문").font(.caption).foregroundStyle(.secondary)
                    Text(target.note.text)
                    ForEach(target.note.clarifications) { item in
                        if let answer = item.answer {
                            Divider()
                            Text(item.question).font(.caption).foregroundStyle(.secondary)
                            Text(answer)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                .textSelection(.enabled)
            }
            .frame(maxHeight: 105)
        }
    }

    private func factField(_ label: String, text: Binding<String>) -> some View {
        GridRow {
            Text(label).fontWeight(.medium)
            TextField("", text: text).accessibilityLabel(label)
        }
    }
}

struct ExampleView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var mode = EntryMode.record
    @State private var done = false
    private let source = "월말 정산은 출고 확정일을 기준으로 한다. 금요일까지 정산표 양식을 회계팀에 보내기로 했다."

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text("예시 메모로 사용법 보기").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text("월말 정산 메모로 할 일을 체크하고 답변의 근거를 열어 보세요. 내 메모와 별도로 동작합니다.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Picker("예시", selection: $mode) {
                Text("메모와 할 일").tag(EntryMode.record)
                Text("메모에 질문").tag(EntryMode.question)
                Text("변경 영향 확인").tag(EntryMode.impact)
            }.pickerStyle(.segmented).labelsHidden()
            VStack(alignment: .leading, spacing: 10) {
                switch mode {
                case .record:
                    Label("월말 정산 메모", systemImage: "doc.text").font(.headline)
                    Text(source).textSelection(.enabled)
                    Divider()
                    Text("이 메모의 할 일").font(.subheadline.weight(.semibold))
                    Toggle("금요일까지 회계팀에 정산표 양식 보내기", isOn: $done).toggleStyle(.checkbox)
                case .question:
                    Text("월말 정산은 무슨 날짜로 잡지?").font(.headline)
                    Text("출고 확정일을 기준으로 합니다.")
                    sourceLink
                case .impact:
                    Text("출고 확정일을 바꾸면 어디를 확인해야 하지?").font(.headline)
                    Text("월말 정산이 이 날짜를 사용합니다. 수정 전후 날짜가 서로 다른 달에 속하는지 확인하세요.")
                    sourceLink
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(16).notebookCard()
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(24).frame(width: 490, height: 348, alignment: .topLeading)
    }

    private var sourceLink: some View {
        Button { mode = .record } label: { Label("근거 메모 열기", systemImage: "text.quote") }.buttonStyle(.link)
    }
}
