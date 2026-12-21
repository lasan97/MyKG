import SwiftUI
import UniformTypeIdentifiers

enum MemoWindowAction { case compose, find }

struct MemoWindowRequest: Equatable {
    let action: MemoWindowAction
    let id = UUID()
}

struct WorkspaceView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var settings: ModelSettings
    var menuRequest: MemoWindowRequest? = nil
    @Environment(\.openSettings) private var openSettings
    @State private var search = ""
    @State private var showsExample = false
    @State private var showsFilePicker = false
    @State private var editing: EditTarget?
    @State private var editorFocusRequest = 0
    @State private var archiveFocusRequest = 0
    @State private var draftSession = DraftEditorSession()
    @State private var historyTarget: MemoHistoryTarget?
    @State private var sourceTarget: SourceDetailTarget?
    var configureAI: (() -> Void)? = nil
    var openAttachment: ((URL) -> Bool)? = nil

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 290)
        } detail: {
            VStack(alignment: .leading, spacing: 14) {
                if let result = workspace.lastSaveResult {
                    MemoSaveStatus(result: result) {
                        if let receipt = result.receipt { _ = workspace.refreshAfterCommit(receipt) }
                    }
                }
                if let receipt = workspace.refreshReceipt,
                   receipt.operationID != workspace.lastSaveResult?.receipt?.operationID {
                    HStack {
                        MemoStatus(title: "이미 저장된 변경의 화면 갱신 필요", icon: "arrow.clockwise", tone: .warning,
                                   detail: "현재 입력의 저장 결과와 별개입니다. 저장을 반복하지 않고 화면을 다시 불러옵니다.")
                        Button("저장된 변경 조회") { _ = workspace.refreshAfterCommit(receipt) }
                    }
                }
                GeometryReader { area in
                  ZStack(alignment: .topLeading) {
                    if !workspace.ready {
                        InitialLoadRecoveryView(workspace: workspace)
                    } else {
                    MemoArchiveView(workspace: workspace, search: $search, focusRequest: archiveFocusRequest,
                                    active: workspace.page == .archive, openSource: showSource)
                        .opacity(workspace.page == .archive ? 1 : 0)
                        .allowsHitTesting(workspace.page == .archive)
                        .accessibilityHidden(workspace.page != .archive)
                        .disabled(workspace.page != .archive)
                    composer
                        .opacity(isComposer ? 1 : 0).allowsHitTesting(isComposer)
                        .accessibilityHidden(!isComposer).disabled(!isComposer)
                    if workspace.page != .archive && !isComposer {
                        ScrollViewReader { proxy in
                            ScrollView {
                                VStack(alignment: .leading, spacing: MemoStyle.gap) {
                                    pageContent(proxy)
                                    projectionWarnings
                                }
                                .frame(maxWidth: 1080, alignment: .leading)
                                .frame(maxWidth: .infinity, alignment: .top)
                                .id("pageTop")
                            }
                            .onChange(of: workspace.page) { proxy.scrollTo("pageTop", anchor: .top) }
                            .onChange(of: workspace.selection) { proxy.scrollTo("pageTop", anchor: .top) }
                            .onChange(of: workspace.mode) { proxy.scrollTo("pageTop", anchor: .top) }
                        }
                        .background(MemoStyle.canvas)
                    }
                    }
                  }.frame(width: area.size.width, height: area.size.height, alignment: .topLeading)
                }
            }
            .padding(MemoStyle.inset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(MemoStyle.canvas)
        }
        .tint(leaf)
        .onChange(of: menuRequest, initial: true) {
            guard NSApp.keyWindow?.attachedSheet == nil, NSApp.keyWindow?.sheetParent == nil else { return }
            MemoInput.finishComposition()
            switch menuRequest?.action {
            case .compose: openComposer()
            case .find:
                workspace.showArchive()
                archiveFocusRequest += 1
            case nil: break
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let removed = workspace.removedItem {
                HStack {
                    Text(removed.label)
                    Spacer()
                    Button("제외 취소") { workspace.undoExclusion() }
                }.padding(10).background(.bar)
            }
        }
        .onChange(of: settings.isConfigured(.extraction), initial: true) { _, connected in
            if connected { workspace.resumePendingExtractions() }
        }
        .navigationTitle("지식노트")
        .toolbar {
            ToolbarItem {
                Button(action: openComposer) { Label("새 메모", systemImage: "square.and.pencil") }
                    .help("새 메모 (⌘N)")
                    .disabled(!workspace.ready)
            }
        }
        .sheet(isPresented: $showsExample) { ExampleView() }
        .sheet(item: $historyTarget, onDismiss: { workspace.closeSource() }) { target in
            MemoHistoryView(workspace: workspace, target: target, versionsForNote: workspace.sourceVersions)
        }
        .sheet(item: $sourceTarget, onDismiss: { workspace.closeSource() }) { target in
            SourceDetailView(workspace: workspace, target: target)
        }
        .fileImporter(isPresented: $showsFilePicker, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            do { workspace.addDraftFiles(try result.get()) }
            catch let error as CocoaError where error.code == .userCancelled { }
            catch { workspace.errorMessage = error.localizedDescription }
        }
        .sheet(item: $editing) { edit in
            CorrectionView(target: edit, refresh: workspace.refreshAfterCommit) { title, relation, object, evidence in
                edit.save(in: workspace, title: title, relation: relation, object: object, evidence: evidence)
            }
        }
        .alert("작업을 마치지 못했습니다", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { workspace.errorMessage = nil } })) {
            Button("확인", role: .cancel) { workspace.errorMessage = nil }
        } message: { Text(alertMessage ?? "") }
    }

    private var isComposer: Bool { workspace.page == .notebook && workspace.mode == .record && workspace.selection == nil }

    private var alertMessage: String? {
        guard let message = workspace.errorMessage else { return nil }
        if workspace.page == .notebook && workspace.mode != .record { return nil }
        if message == workspace.extractionWarning { return nil }
        switch workspace.lastSaveResult {
        case .notCommitted(_, _, let reason), .refreshRequired(_, let reason):
            if message == reason { return nil }
        default: break
        }
        return message
    }

    @ViewBuilder private func pageContent(_ proxy: ScrollViewProxy) -> some View {
        switch workspace.page {
        case .archive: EmptyView()
        case .tasks: tasks
        case .graph: heading("연결 지도"); graph(noteID: nil)
        case .wiki:
          if !workspace.notes.isEmpty && workspace.wikiGeneration != workspace.snapshotGeneration || workspace.snapshotGeneration != workspace.dataGeneration {
            ProgressView("같은 세대의 주제와 원문을 준비하고 있습니다")
          } else {
            WikiView(pages: workspace.wikiPages, graphNodes: workspace.graphIDs,
                     isUpdating: workspace.isProjecting, warning: workspace.wikiWarning,
                     directory: workspace.wikiDirectory, notes: workspace.notes,
                     openSource: showSource, openGraph: { workspace.showGraph(focusing: $0) },
                     openArchive: { workspace.showArchive() }, compose: openComposer,
                     initialPage: workspace.wikiFocus, onNavigate: { proxy.scrollTo("pageTop", anchor: .top) },
                     workspace: workspace, search: $search)
          }
        case .notebook:
            if workspace.mode != .record { InquiryView(workspace: workspace, settings: settings, openSource: showSource, configureAI: showSettings) }
            else if let note = workspace.selected {
                Button { workspace.showArchive() } label: { Label("보관함으로 돌아가기", systemImage: "arrow.left") }
                    .buttonStyle(.link).accessibilityIdentifier("memo.backToArchive")
                detail(note)
            } else if workspace.selection != nil {
                MemoStatus(title: "저장한 메모의 화면을 불러와 주세요", icon: "tray.and.arrow.down", tone: .warning,
                           detail: "원문은 보관되어 있습니다. 위의 ‘화면 다시 불러오기’로 저장 결과를 확인할 수 있습니다.")
            }
        }
    }

    @ViewBuilder private var projectionWarnings: some View {
        if let warning = workspace.indexWarning { MemoStatus(title: "연결 지도 갱신 필요", icon: "exclamationmark.triangle", tone: .warning, detail: warning) }
        if workspace.page != .wiki, let warning = workspace.wikiWarning { MemoStatus(title: "정리 자료 갱신 필요", icon: "exclamationmark.triangle", tone: .warning, detail: warning) }
    }

    private func showSettings() {
        if let configureAI { configureAI() } else { openSettings() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "book.closed.fill").font(.title3).foregroundStyle(leaf)
                VStack(alignment: .leading, spacing: 2) {
                    Text("지식노트").font(.headline)
                    Text("내 업무의 원문 기록").font(.caption).foregroundStyle(MemoStyle.mutedInk)
                }
            }.padding(18)
            Divider().padding(.horizontal, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    sidebarHeading("기록과 탐색")
                    sidebarRow("새 메모", icon: "square.and.pencil", selected: isComposer, shortcut: "⌘N", action: openComposer)
                    sidebarRow("메모함", icon: "tray.full", selected: workspace.page == .archive || workspace.selected != nil && workspace.mode == .record && workspace.page == .notebook,
                               shortcut: workspace.ready ? String(workspace.notes.count) : nil) { workspace.showArchive() }
                    sidebarRow("메모에 질문", icon: "text.bubble", selected: workspace.page == .notebook && workspace.mode != .record) { workspace.showQuestions() }
                    sidebarRow("할 일", icon: "checklist", selected: workspace.page == .tasks) { workspace.showTasks() }
                    sidebarHeading("AI로 정리한 자료")
                    sidebarRow("주제별 정리", icon: "books.vertical", selected: workspace.page == .wiki) { workspace.showWiki() }
                    sidebarRow("연결 지도", icon: "point.3.connected.trianglepath.dotted", selected: workspace.page == .graph) { workspace.showGraph() }
                }.padding(.horizontal, 10).padding(.bottom, 12)
            }
            VStack(alignment: .leading, spacing: 10) {
                Label(!workspace.ready ? "저장소 확인 필요" : settings.isConfigured(.extraction) ? "정리 모델 지정됨" : "AI 없이도 메모 저장 가능", systemImage: "internaldrive")
                    .font(.caption).foregroundStyle(MemoStyle.mutedInk)
                HStack {
                    Button("AI 설정", action: showSettings)
                    Spacer()
                    Button("사용 예시") { showsExample = true }
                }.buttonStyle(.link).font(.callout)
            }.padding(14).background(MemoStyle.subtle)
        }
        .foregroundStyle(MemoStyle.ink)
        .background(MemoStyle.canvas)
    }

    private func sidebarHeading(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(MemoStyle.mutedInk)
            .padding(.horizontal, 10).padding(.top, 17).padding(.bottom, 6)
    }

    private func sidebarRow(_ title: String, icon: String, selected: Bool, shortcut: String? = nil, action: @escaping () -> Void) -> some View {
        Button {
            MemoInput.finishComposition(); action()
        } label: {
            HStack(spacing: 9) {
                Image(systemName: icon).frame(width: 18).foregroundStyle(selected ? leaf : MemoStyle.mutedInk)
                Text(title).font(.system(size: 13, weight: selected ? .semibold : .regular)).lineLimit(2)
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                if selected { Image(systemName: "checkmark").font(.caption2.bold()).foregroundStyle(leaf) }
                else if let shortcut { Text(shortcut).font(.caption).foregroundStyle(MemoStyle.mutedInk) }
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .background(selected ? leaf.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 9))
            .overlay(alignment: .leading) { if selected { Capsule().fill(leaf).frame(width: 3).padding(.vertical, 8) } }
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(MemoStyle.title).accessibilityAddTraits(.isHeader)
    }

    private func showSource(_ title: String, _ references: [SourceReference]) {
        guard !references.isEmpty else { return }
        sourceTarget = SourceDetailTarget(title: title, references: SourceReferences.unique(references))
    }

    private func openComposer() {
        MemoInput.finishComposition()
        workspace.select(nil)
        editorFocusRequest += 1
    }

    private var composer: some View {
        NoteComposerView(workspace: workspace, settings: settings,
                         focusRequest: editorFocusRequest, chooseFiles: { showsFilePicker = true },
                         showExample: { showsExample = true }, configureAI: showSettings, editorSession: draftSession)
    }

    @ViewBuilder private func detail(_ note: Note) -> some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("보관한 메모").font(MemoStyle.metadata).foregroundStyle(.secondary)
                Text(note.displayTitle).font(MemoStyle.title).lineLimit(2).accessibilityAddTraits(.isHeader)
                Text(note.created.formatted(date: .abbreviated, time: .shortened) + " · 버전 \(note.version)")
                    .font(MemoStyle.metadata).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button("버전 이력") { historyTarget = MemoHistoryTarget(noteID: note.id) }.accessibilityIdentifier("memo.history")
        }
        aiStatus(note)
        if !note.attachments.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label("첨부파일 \(note.attachments.count)개", systemImage: "paperclip").font(MemoStyle.section)
                ForEach(note.attachments) { file in
                    Button {
                        let url = workspace.fileURL(for: file, noteID: note.id)
                        if !(openAttachment?(url) ?? NSWorkspace.shared.open(url)) { workspace.errorMessage = "‘\(file.name)’ 파일을 열 수 없습니다." }
                    } label: {
                        Label(file.name, systemImage: "doc").lineLimit(2).truncationMode(.middle)
                            .multilineTextAlignment(.leading)
                    }.buttonStyle(.link).help(file.name)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16).notebookCard()
        }
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("원문", systemImage: "doc.text").font(MemoStyle.section).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(note.text.isEmpty ? "본문 추가" : "원문 수정") { editing = EditTarget(note: note) }
                    .disabled(workspace.extracting.contains(note.id) || workspace.refreshReceipt != nil)
                    .accessibilityIdentifier("memo.edit")
            }
            if !note.text.isEmpty {
                Text(note.text).font(MemoStyle.body).lineSpacing(6).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
                Button { workspace.startMode(.question) } label: { Label("이 메모로 질문하기", systemImage: "bubble.left") }.buttonStyle(.link)
            } else {
                Text("파일이 보관되었습니다. 본문을 추가하면 AI가 글의 내용을 정리할 수 있습니다.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(20).notebookCard()
        if !note.text.isEmpty { refinedContent(note) }
    }

    @ViewBuilder private func aiStatus(_ note: Note) -> some View {
        HStack(spacing: 12) {
            if workspace.extracting.contains(note.id) {
                ProgressView().controlSize(.small)
                MemoStatus(title: "원문 저장됨 · AI 정리 중", icon: "sparkles",
                           detail: workspace.activeExtraction == note.id ? "주요 내용과 할 일을 정리합니다." : "앞선 메모를 정리한 뒤 시작합니다.")
            } else {
                MemoStatus(title: note.extracted ? "AI 정리 완료" : "AI 정리 대기 · 원문 저장됨", icon: note.extracted ? "sparkles" : "doc.badge.clock",
                           detail: note.extracted ? "AI 정리는 아래에서 원문과 구분해 확인할 수 있습니다." : "원문과 첨부는 보관되어 있습니다.")
                if settings.isConfigured(.extraction) {
                    Button(note.extracted ? "다시 정리" : "AI 정리") { workspace.extract(note.id) }.fixedSize()
                } else { Button("AI 설정", action: showSettings).buttonStyle(.link).fixedSize() }
            }
        }
        if let warning = workspace.extractionWarning {
            MemoStatus(title: "최근 AI 정리 실패 · 원문은 보관됨", icon: "exclamationmark.triangle", tone: .warning, detail: warning)
            Button("정리 모델·연결 확인", action: showSettings).buttonStyle(.link)
        }
        if note.extracted && note.facts.isEmpty && note.todos.isEmpty && note.wikiEntries.isEmpty && note.aliases.isEmpty {
            MemoStatus(title: "AI가 추가로 정리한 항목이 없습니다", icon: "text.badge.checkmark", detail: "원문을 읽거나 내용을 보완한 뒤 다시 정리할 수 있습니다.")
        }
    }

    @ViewBuilder private func refinedContent(_ note: Note) -> some View {
        ClarificationView(note: note, showQuestions: !settings.autoInterpret,
                          busy: workspace.extracting.contains(note.id)) { item, answer in
            workspace.answerClarification(item, in: note, answer: answer)
        }
        if !note.todos.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Label("이 메모의 할 일", systemImage: "checklist").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                ForEach(note.todos) { todo in todoRow(todo, note: note, showsSource: false) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(18).notebookCard()
        }
        if note.extracted || !note.facts.isEmpty || !note.wikiEntries.isEmpty || !note.aliases.isEmpty {
            organizedContent(note)
        }
        correctionHistory(note)
        if note.extracted || !note.facts.isEmpty {
            DisclosureGroup("이 메모의 연결 지도") { graph(noteID: note.id).padding(.top, 10) }
                .id(note.id)
        }
    }

    private func organizedContent(_ note: Note) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("정리된 내용").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            let topics = Set(note.wikiEntries.map { $0.concept?.id ?? $0.title }).union(note.aliases.map { $0.concept.id })
            ForEach(workspace.wikiPages.filter { topics.contains($0.id) }) { article in
                VStack(alignment: .leading, spacing: 6) {
                    Button { workspace.showWiki(focusing: article.id) } label: {
                        Label(article.displayName, systemImage: "book.pages")
                    }.buttonStyle(.link)
                    ForEach(article.passages.filter { $0.noteIDs.contains(note.id) }, id: \.text) { passage in
                        Text(passage.text).textSelection(.enabled)
                    }
                }
            }
            if note.facts.isEmpty && workspace.wikiPages.allSatisfy({ !topics.contains($0.id) }) {
                Text("이 메모에서 정리된 주제나 관계가 없습니다.").foregroundStyle(.secondary)
            }
            ForEach(note.facts) { fact in
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 4) {
                                if fact.statement != nil { Text(fact.relationPath) }
                                let source = note.clarifications.contains { $0.answer?.contains(fact.evidence) == true } && !note.text.contains(fact.evidence) ? "확인 답변" : "메모 원문"
                                let sourceLabel = fact.evidenceVersion.map { "\(source) · 버전 \($0)" } ?? source
                                Label(sourceLabel, systemImage: "text.quote").font(.caption)
                                Text(fact.evidence)
                                ForEach(fact.priorEvidence, id: \.self) { source in
                                    Divider()
                                    Button {
                                        historyTarget = MemoHistoryTarget(noteID: source.noteID,
                                            reference: SourceReference(noteID: source.noteID, version: source.version, quote: source.quote))
                                    } label: {
                                        Label("이전 근거 메모 열기 · 버전 \(source.version)", systemImage: "link")
                                    }.buttonStyle(.link)
                                    Text([source.subject, source.relation, source.object].joined(separator: " → "))
                                        .fontWeight(.medium)
                                    Text(source.quote)
                                }
                            }
                            .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                        } label: {
                            Text(fact.statement ?? fact.relationPath)
                                .font(.system(size: 15, weight: .medium)).lineSpacing(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .help("관계와 근거 원문 보기")
                        Menu {
                            Button("관계 수정") { editing = EditTarget(note: note, fact: fact) }
                            Button("관계 제외") { workspace.excludeFact(noteID: note.id, id: fact.id) }
                        } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).fixedSize()
                        .disabled(workspace.refreshReceipt != nil)
                        .accessibilityLabel("\(fact.subject), \(fact.relation), \(fact.object) 관계 옵션")
                    }
                    if fact.needsReview && note.supersededClaims.contains(where: { $0.target.factID == fact.id && $0.target.quote == fact.evidence }) {
                        Label("다음 메모에서 정정됨", systemImage: "clock.arrow.circlepath").font(.caption).foregroundStyle(.secondary)
                    } else if fact.needsReview {
                        Label("근거가 변경되어 확인 필요", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
                    } else if !fact.priorEvidence.isEmpty {
                        Label("이전 메모를 바탕으로 정리", systemImage: "link").font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 5)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(18).notebookCard()
    }

    @ViewBuilder private func correctionHistory(_ note: Note) -> some View {
        let links = note.supersededClaims + workspace.notes.flatMap(\.supersededClaims).filter { $0.replacementNoteID == note.id }
        if !links.isEmpty {
            DisclosureGroup("정정 이력") {
                ForEach(links.indices, id: \.self) { i in
                    let change = links[i]
                    let fromOriginal = change.target.noteID == note.id
                    VStack(alignment: .leading, spacing: 4) {
                        Text([change.target.subject, change.target.relation, change.target.object].joined(separator: " → "))
                        Text(change.evidence).foregroundStyle(.secondary).textSelection(.enabled)
                        Button(fromOriginal ? "정정한 메모 열기 · 버전 \(change.replacementVersion)" : "이전 메모 열기 · 버전 \(change.target.version)") {
                            let reference = SourceReference(noteID: fromOriginal ? change.replacementNoteID : change.target.noteID,
                                                            version: fromOriginal ? change.replacementVersion : change.target.version)
                            historyTarget = MemoHistoryTarget(noteID: reference.noteID, reference: reference)
                        }.buttonStyle(.link)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
                }
            }
        }
    }

    @ViewBuilder private func graph(noteID: String?) -> some View {
        if workspace.snapshotGeneration != workspace.dataGeneration || workspace.isProjecting && workspace.graphGeneration != workspace.snapshotGeneration {
            ProgressView("같은 세대의 지도와 원문을 준비하고 있습니다")
        } else if let edges = workspace.graphEdges, workspace.graphGeneration == workspace.snapshotGeneration || workspace.notes.isEmpty {
            KnowledgeGraphView(edges: edges, properties: workspace.graphProperties, notes: workspace.notes, noteID: noteID,
                               initialFocus: noteID == nil ? workspace.graphFocus : nil, sourceGeneration: workspace.snapshotGeneration, openSource: showSource,
                               openArchive: { workspace.showArchive() }, compose: openComposer)
                .equatable()
                .id(noteID ?? workspace.graphFocus)
        } else if workspace.isProjecting {
            ProgressView("연결 지도를 여는 중").controlSize(.small)
        } else {
            Button("연결 지도 다시 불러오기") { workspace.project() }
        }
    }

    @ViewBuilder private var tasks: some View {
        heading("할 일")
        let all = workspace.notes.flatMap { note in note.todos.map { (note, $0) } }
        if all.isEmpty {
            ContentUnavailableView {
                Label("아직 할 일이 없습니다", systemImage: "checklist")
            } description: {
                Text("담당자나 기한을 메모에 적어 두면 AI가 정리한 할 일이 여기에 모입니다.")
            } actions: {
                if workspace.notes.isEmpty || settings.isConfigured(.extraction) {
                    Button("새 메모 쓰기", action: openComposer)
                } else {
                    SettingsLink { Text("메모 정리용 AI 연결") }
                }
            }
            .frame(maxWidth: .infinity).padding(.vertical, 26).notebookCard()
        } else {
            ForEach([false, true], id: \.self) { completed in
                let entries = all.filter { $0.1.done == completed }
                if !entries.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("\(completed ? "완료" : "진행 중") \(entries.count)개").font(.headline).accessibilityAddTraits(.isHeader)
                        ForEach(entries, id: \.1.id) { note, todo in
                            todoRow(todo, note: note, showsSource: true)
                        }
                    }.padding(18).notebookCard()
                }
            }
        }
    }

    private func todoRow(_ todo: TodoItem, note: Note, showsSource: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: Binding(get: { todo.done }, set: { _ in workspace.toggle(todo, noteID: note.id) })) {
                    Text(todo.title).strikethrough(todo.done).foregroundStyle(todo.done ? .secondary : .primary)
                }.toggleStyle(.checkbox).disabled(workspace.refreshReceipt != nil)
                if let due = todo.due { Label(due, systemImage: "calendar").font(.caption).foregroundStyle(.secondary) }
                if showsSource { Button("원본 메모 열기") { workspace.select(note.id) }.font(.caption).buttonStyle(.link) }
            }
            Spacer()
            Menu {
                Button("할 일 수정") { editing = EditTarget(note: note, todo: todo) }
                Button("할 일 제외") { workspace.excludeTodo(noteID: note.id, id: todo.id) }
            } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel("할 일 옵션")
                .disabled(workspace.refreshReceipt != nil)
        }.padding(.vertical, 4)
    }
}
