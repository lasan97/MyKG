import SwiftUI

struct InitialLoadRecoveryView: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        Group {
            switch workspace.initialLoadState {
            case .loading:
                ProgressView("저장된 메모를 불러오고 있습니다")
            case .readFailed(let reason):
                failure(title: "저장된 메모를 불러오지 못했습니다", reason: reason)
            case .openFailed(let reason):
                failure(title: "저장소를 열지 못했습니다", reason: reason)
            case .loaded:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func failure(title: String, reason: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.triangle")
        } description: {
            VStack(spacing: 8) {
                Text("메모 목록을 확인하지 못했습니다. 다시 불러온 뒤 저장된 내용을 확인하세요.")
                Text(reason).textSelection(.enabled)
            }
        } actions: {
            Button("다시 불러오기") { workspace.retryInitialLoad() }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("storage.retryInitialLoad")
        }
        .frame(maxWidth: .infinity).padding(.vertical, 26).notebookCard()
    }
}

struct MemoArchiveView: View {
    @ObservedObject var workspace: Workspace
    @Binding var search: String
    let focusRequest: Int
    var active = true
    var openSource: (String, [SourceReference]) -> Void = { _, _ in }
    @State private var anchor: String?
    @State private var selectedID: String?
    @State private var searchFocus = 0
    @State private var restoresRowFocus = false
    @FocusState private var focusedID: String?

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                MemoHeading(title: "메모함", subtitle: "주제, 메모 내용과 첨부파일을 다시 찾아보세요.")
                Button { MemoInput.finishComposition(); workspace.select(nil) } label: {
                    Label("새 메모", systemImage: "square.and.pencil")
                }.controlSize(.large)
            }
            if !workspace.ready {
                InitialLoadRecoveryView(workspace: workspace)
            } else if workspace.notes.isEmpty {
                ContentUnavailableView {
                    Label("저장한 메모가 없습니다", systemImage: "tray")
                } description: {
                    Text("회의 내용이나 파일을 저장하면 여기에서 다시 찾을 수 있습니다.")
                } actions: {
                    Button("첫 메모 쓰기") { workspace.select(nil) }.buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 26).notebookCard()
            } else {
                ArchiveSearchField(text: $search, focusRequest: searchFocus, active: active)
                    .frame(height: 34)
                let ready = workspace.archiveSearch.query == query && !workspace.archiveSearch.isSearching
                let result = workspace.archiveSearch
                let matches = result.query == query ? result.memos : []
                let hasContent = !matches.isEmpty || !result.choices.isEmpty || !result.topics.isEmpty
                HStack {
                    Text(!ready ? "검색 중…" : query.isEmpty ? "전체 \(matches.count)개" : "검색 결과 \(matches.count)개")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text("최근 저장순").font(MemoStyle.metadata).foregroundStyle(.secondary)
                }
                ZStack {
                    // Keep this native scroll view alive across query and snapshot changes.
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            MemoTopicChoices(workspace: workspace)
                            ForEach(matches) { hit in row(hit).id(hit.id) }
                            MemoSearchTopics(workspace: workspace, openTopic: { workspace.showWiki(focusing: $0) }, openSource: openSource)
                        }.scrollTargetLayout().padding(2)
                    }
                    .scrollPosition(id: Binding(get: { anchor }, set: { if let id = $0 { anchor = id } }), anchor: .top)
                    .opacity(!hasContent ? 0 : ready ? 1 : 0.55)
                    .disabled(!ready).accessibilityHidden(!ready)
                    if !ready {
                        ProgressView("메모를 찾고 있습니다")
                            .padding(18).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    } else if !hasContent {
                        ContentUnavailableView {
                            Label("일치하는 메모가 없습니다", systemImage: "magnifyingglass")
                        } description: {
                            Text("다른 주제나 메모 내용, 첨부파일 이름으로 찾아보세요.")
                        } actions: {
                            Button("전체 메모 보기") { search = ""; searchFocus += 1 }
                                .accessibilityIdentifier("archive.showAll")
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 26).notebookCard()
                    }
                }
            }
            if workspace.notes.isEmpty { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { workspace.searchArchive(search) }
        .onChange(of: search) { _, value in
            restoresRowFocus = false
            workspace.searchArchive(value)
        }
        .onChange(of: workspace.archiveSearch.isSearching) { _, pending in
            if !pending { restoreRowFocus() }
        }
        .onChange(of: focusRequest) { searchFocus += 1; focusedID = nil }
        .onChange(of: active) { _, visible in
            restoresRowFocus = visible && selectedID != nil
            if visible { restoreRowFocus() }
            else { focusedID = nil }
        }
    }

    private func restoreRowFocus() {
        guard active, restoresRowFocus, !workspace.archiveSearch.isSearching,
              workspace.archiveSearch.query == query else { return }
        restoresRowFocus = false
        if let selectedID, workspace.archiveSearch.matches.contains(where: { $0.id == selectedID }) {
            DispatchQueue.main.async { focusedID = selectedID }
        }
    }

    private func row(_ hit: MemoHit) -> some View {
        let note = hit.note
        return Button {
            MemoInput.finishComposition()
            selectedID = note.id
            workspace.select(note.id)
        } label: {
            MemoResultLabel(hit: hit, query: query, selected: selectedID == note.id)
        }
        .buttonStyle(.plain)
        .focusable()
        .focused($focusedID, equals: note.id)
        .onKeyPress(.return) {
            selectedID = note.id
            workspace.select(note.id)
            return .handled
        }
        .accessibilityIdentifier("archive.note.\(note.id)")
        .accessibilityAddTraits(selectedID == note.id ? .isSelected : [])
    }
}

enum MemoSearchContext {
    static func excerpt(_ text: String, query: String) -> String {
        guard !query.isEmpty, let match = text.localizedStandardRange(of: query) else {
            return String(text.split(maxSplits: 1, whereSeparator: \.isNewline).dropFirst().first ?? Substring(text)).replacingOccurrences(of: "\n", with: " ")
        }
        let start = text.index(match.lowerBound, offsetBy: -42, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(match.upperBound, offsetBy: 90, limitedBy: text.endIndex) ?? text.endIndex
        return (start == text.startIndex ? "" : "…") + text[start..<end].replacingOccurrences(of: "\n", with: " ") + (end == text.endIndex ? "" : "…")
    }
}

struct ArchiveSearchField: NSViewRepresentable {
    @Binding var text: String
    let focusRequest: Int
    let active: Bool

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.controlSize = .large
        field.placeholderString = "주제, 메모 내용, 첨부파일 이름 검색"
        field.setAccessibilityLabel("메모함 검색")
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        let editor = field.currentEditor() as? NSTextView
        field.isEnabled = active
        if !active, editor != nil { field.window?.makeFirstResponder(nil) }
        if field.stringValue != text && editor?.hasMarkedText() != true { field.stringValue = text }
        guard active, context.coordinator.lastFocusRequest != focusRequest else { return }
        context.coordinator.lastFocusRequest = focusRequest
        DispatchQueue.main.async { [weak field] in
            guard let field, let window = field.window, window.attachedSheet == nil else { return }
            window.makeFirstResponder(field)
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        let text: Binding<String>
        var lastFocusRequest: Int?

        init(text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { text.wrappedValue = field.stringValue }
        }
    }
}
