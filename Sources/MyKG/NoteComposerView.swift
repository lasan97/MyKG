import SwiftUI

struct NoteComposerView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var settings: ModelSettings
    let focusRequest: Int
    let chooseFiles: () -> Void
    let showExample: () -> Void
    let configureAI: () -> Void
    @State private var fileDropTargeted = false
    var editorSession: DraftEditorSession? = nil

    private let example = "예: 금요일 회의는 오후 2시로 옮겼다. 지수님이 목요일까지 수정한 일정표를 보낸다."

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MemoHeading(title: "새 메모", subtitle: "생각을 먼저 기록하세요. 원문과 첨부는 AI 없이도 보관됩니다.")
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Label("메모 원문", systemImage: "doc.text").font(MemoStyle.section)
                    Spacer()
                    Text(workspace.isSavingDraft ? "저장 중…" : "저장 전")
                        .font(MemoStyle.metadata).foregroundStyle(.secondary)
                }.padding(.horizontal, 18).padding(.top, 16)
                ZStack(alignment: .topLeading) {
                    if workspace.draft.isEmpty {
                        Text(example).font(MemoStyle.body).foregroundStyle(.secondary).lineSpacing(5)
                            .allowsHitTesting(false).accessibilityHidden(true).padding(.horizontal, 7).padding(.top, 4)
                    }
                    DraftEditor(text: $workspace.draft, hint: "메모 내용", focusRequest: focusRequest,
                                attach: workspace.addDraftAttachments, session: editorSession)
                }
                .frame(minHeight: 80, maxHeight: .infinity, alignment: .topLeading)
                .padding(14)
                ScrollView { attachmentArea }.frame(maxHeight: workspace.draftAttachments.isEmpty ? 44 : 90)
                Divider()
                HStack(spacing: 12) {
                    Button(action: chooseFiles) { Label("파일 첨부…", systemImage: "paperclip") }
                        .help("Finder에서 파일을 선택해 메모에 첨부")
                    Spacer()
                    if workspace.isSavingDraft { ProgressView().controlSize(.small).accessibilityLabel("메모 저장 중") }
                    Button(workspace.lastSaveResult?.recovery == .retrySave ? "다시 저장" : "메모 저장") {
                        MemoInput.finishComposition()
                        Task { _ = await workspace.saveDraftResult() }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!workspace.canSaveDraft)
                    .accessibilityIdentifier("memo.save")
                    .help("메모 저장 (⌘↩)")
                }.controlSize(.large).padding(14)
            }
            .notebookCard()
            .disabled(workspace.isSavingDraft)
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "sparkles").foregroundStyle(leaf)
                Text(AISetupPresentation.composerGuidance(in: settings))
                    .font(MemoStyle.metadata).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if !settings.isConfigured(.extraction) {
                    Button(settings.connectedRoutes(for: .extraction).isEmpty ? "AI 설정" : "정리 모델 선택", action: configureAI)
                        .buttonStyle(.link)
                }
                if workspace.notes.isEmpty { Button("사용 예시", action: showExample).buttonStyle(.link) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var attachmentArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !workspace.draftAttachments.isEmpty {
                ForEach(workspace.draftAttachments) { item in
                    HStack {
                        Label(item.name, systemImage: "doc").lineLimit(1).truncationMode(.middle)
                            .help(item.sourceDescription)
                        Spacer()
                        Button { workspace.removeDraftAttachment(item) } label: {
                            Image(systemName: "xmark.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("\(item.name) 첨부 취소")
                        .help("첨부 취소")
                    }
                }
            }
            Label(workspace.draftAttachments.isEmpty
                  ? "여기에 파일을 놓거나 본문에 붙여넣으세요."
                  : "첨부파일은 보관되며, AI는 메모에 적은 글을 정리합니다.",
                  systemImage: workspace.draftAttachments.isEmpty ? "tray.and.arrow.down" : "info.circle")
                .font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(fileDropTargeted ? leaf.opacity(0.14) : Color.secondary.opacity(0.045))
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !workspace.isSavingDraft, !files.isEmpty else { return false }
            workspace.addDraftFiles(files)
            return true
        } isTargeted: { fileDropTargeted = $0 }
    }
}
