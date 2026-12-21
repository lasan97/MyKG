import AppKit
import SwiftUI

struct WikiView: View {
    let pages: [WikiPage]
    let graphNodes: Set<String>?
    let isUpdating: Bool
    let warning: String?
    let directory: URL
    private let notesByID: [String: Note]
    let openSource: (String, [SourceReference]) -> Void
    let openArchive: () -> Void
    let compose: () -> Void
    let openGraph: (String) -> Void
    let initialPage: String?
    let onNavigate: () -> Void

    private let workspace: Workspace?
    private let sharedSearch: Binding<String>?
    @State private var localSearch = ""
    private var search: String {
        get { sharedSearch?.wrappedValue ?? localSearch }
        nonmutating set {
            if let sharedSearch { sharedSearch.wrappedValue = newValue }
            else { localSearch = newValue }
        }
    }
    private var searchBinding: Binding<String> { Binding(get: { search }, set: { search = $0 }) }
    @State private var history: [String] = []
    @State private var folderError = false
    @FocusState private var searchFocused: Bool

    init(pages: [WikiPage], graphNodes: Set<String>?, isUpdating: Bool, warning: String?, directory: URL,
         notes: [Note] = [], openSource: @escaping (String, [SourceReference]) -> Void, openGraph: @escaping (String) -> Void,
         openArchive: @escaping () -> Void, compose: @escaping () -> Void,
         initialPage: String? = nil, onNavigate: @escaping () -> Void = {},
         workspace: Workspace? = nil, search: Binding<String>? = nil) {
        self.workspace = workspace
        sharedSearch = search
        self.pages = pages
        self.graphNodes = graphNodes
        self.isUpdating = isUpdating
        self.warning = warning
        self.directory = directory
        notesByID = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })
        self.openSource = openSource
        self.openArchive = openArchive
        self.compose = compose
        self.openGraph = openGraph
        self.initialPage = initialPage
        self.onNavigate = onNavigate
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if isUpdating {
                ProgressView("주제별 정리를 업데이트하고 있습니다").controlSize(.small)
            }
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let id = history.last, let page = articlePages.first(where: { $0.id == id }) {
                article(page).id(page.id)
            } else {
                index
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: initialPage, initial: true) { _, id in history = id.map { [$0] } ?? [] }
        .onAppear { workspace?.searchArchive(search) }
        .onChange(of: search) { _, value in workspace?.searchArchive(value) }
        .alert("정리된 파일 폴더를 열 수 없습니다", isPresented: $folderError) {
            Button("확인", role: .cancel) {}
        }
    }

    @ViewBuilder private var index: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("주제별 정리").font(MemoStyle.title).accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    folderError = !NSWorkspace.shared.open(directory)
                } label: {
                    Label("폴더 열기", systemImage: "folder")
                }
                .help("정리된 문서를 Finder에서 보기")
            }
            Text("메모에 나온 사람, 업무, 장소를 주제별로 찾아보세요.").foregroundStyle(.secondary)
        }
        if let workspace, !workspace.notes.isEmpty {
            ArchiveSearchField(text: searchBinding, focusRequest: 0, active: true).frame(height: 34)
        }
        if let workspace, !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            MemoWikiResults(workspace: workspace, search: searchBinding, openTopic: visit, openSource: openSource)
        } else if pages.isEmpty {
            if !isUpdating && warning == nil {
                ContentUnavailableView("아직 정리된 주제가 없습니다", systemImage: "books.vertical",
                                       description: Text("AI가 메모 본문을 정리하면 주제와 출처가 여기에 모입니다."))
                    .frame(maxWidth: .infinity)
                HStack {
                    Button("메모 보관함에서 원문 보기", action: openArchive)
                    Button("새 메모 쓰기", action: compose)
                }
            }
        } else {
            let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
            if workspace == nil { HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("주제 이름이나 내용 검색", text: searchBinding)
                    .textFieldStyle(.plain).focused($searchFocused).accessibilityLabel("주제 이름이나 내용 검색")
                if !search.isEmpty {
                    Button { search = ""; searchFocused = true } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).foregroundStyle(.secondary).accessibilityLabel("검색어 지우기")
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10).notebookCard()
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(searchFocused ? leaf : .clear))
            }
            let matches = searchResults(query)
            if matches.isEmpty {
                ContentUnavailableView {
                    Label("검색 결과가 없습니다", systemImage: "magnifyingglass")
                } description: {
                    Text("‘\(query)’와 일치하는 주제가 없습니다.")
                } actions: {
                    Button("전체 주제 보기") { search = "" }
                }.frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text(query.isEmpty ? "전체 주제 \(matches.count)개" : "검색 결과 \(matches.count)개")
                        .font(.headline).accessibilityAddTraits(.isHeader)
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(matches) { page in
                            Button { visit(page.id) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "doc.text").font(.title3).foregroundStyle(leaf)
                                        .frame(width: 32, height: 36).accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(page.displayName).font(.headline).lineLimit(2)
                                        Text("주제 ID · \(page.id)").font(MemoStyle.metadata).foregroundStyle(.secondary).lineLimit(1)
                                        if let excerpt = preview(of: page, matching: query) {
                                            Text(excerpt).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.forward").font(.callout)
                                        .foregroundStyle(.secondary).accessibilityHidden(true)
                                }
                                .padding(.horizontal, 14).padding(.vertical, 11).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).accessibilityIdentifier("wiki.topic.\(page.id)")
                            if page.id != matches.last?.id { Divider().padding(.leading, 58) }
                        }
                    }
                    .notebookCard()
                }
            }
        }
    }

    private func preview(of page: WikiPage, matching query: String) -> String? {
        let summaries = page.passages.map(\.text) + page.claims.map(claimText)
        if !query.isEmpty, let match = summaries.first(where: { $0.localizedStandardContains(query) }) { return match }
        return summaries.first { !$0.isEmpty }
    }

    private func claimText(_ claim: WikiClaim) -> String {
        claim.statement.isEmpty ? [claim.subject, claim.relation, claim.object].joined(separator: " → ") : claim.statement
    }

    @ViewBuilder private func article(_ page: WikiPage) -> some View {
        HStack(spacing: 12) {
            Button {
                history.removeLast()
                onNavigate()
            } label: {
                Label(history.count > 1 ? "이전 주제" : "주제 목록", systemImage: "chevron.backward")
            }
            if history.count > 1 {
                Button("주제 목록") { history.removeAll(); onNavigate() }.buttonStyle(.link)
            }
            Spacer()
            if graphNodes?.contains(page.id) == true {
                Button { openGraph(page.id) } label: {
                    Label("연결 지도 보기", systemImage: "point.3.connected.trianglepath.dotted")
                }
            }
        }
        VStack(alignment: .leading, spacing: 6) {
            Text(page.displayName).font(MemoStyle.title).accessibilityAddTraits(.isHeader).textSelection(.enabled)
            Text("주제 ID · \(page.id)").font(MemoStyle.metadata).foregroundStyle(.secondary).textSelection(.enabled)
            if let aliases = page.concept?.aliases, !aliases.isEmpty {
                Text("다른 이름 · " + aliases.joined(separator: ", ")).foregroundStyle(.secondary)
            }
        }
        if !page.passages.isEmpty {
            articleSection("메모 요약", systemImage: "text.alignleft") {
                ForEach(Array(page.passages.enumerated()), id: \.offset) { index, passage in
                    if index > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 7) {
                        Text(passage.text).lineSpacing(4).textSelection(.enabled)
                        sources(passageSources(passage, pageID: page.id), supportingIDs: passage.supportingNoteIDs)
                    }
                }
            }
        }
        if !page.claims.isEmpty {
            articleSection("메모에서 찾은 관계", systemImage: "link") {
                ForEach(Array(page.claims.enumerated()), id: \.offset) { index, claim in
                    if index > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 7) {
                        Text(claimText(claim)).lineSpacing(4).textSelection(.enabled)
                        sources(claim.sources.flatMap(claimSources), supportingIDs: claim.sources.flatMap(\.supportingNoteIDs))
                    }
                }
            }
        }
        let ids = Set(page.claims.flatMap { [$0.subjectKey, $0.objectKey] }).subtracting([page.id])
        let related = articlePages.filter { ids.contains($0.id) }.sorted { ($0.displayName, $0.id) < ($1.displayName, $1.id) }
        if !related.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("관련 주제").font(.headline).accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 8) {
                    ForEach(related) { destination in
                        Button { visit(destination.id) } label: {
                            Label(destination.displayName, systemImage: "doc.text").multilineTextAlignment(.leading)
                        }
                        .buttonStyle(.link)
                    }
                }
            }
        }
        if page.passages.isEmpty && page.claims.isEmpty {
            MemoStatus(title: "이 주제에 정리된 내용이 아직 없습니다", icon: "doc.text", detail: "다른 주제로 돌아가거나 보관함에서 원문을 확인하세요.")
            Button("메모 보관함에서 원문 보기", action: openArchive)
        }
    }

    private func articleSection<Content: View>(_ title: String, systemImage: String,
                                               @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Label(title, systemImage: systemImage)
                .font(.headline).labelStyle(.titleAndIcon).foregroundStyle(.primary).accessibilityAddTraits(.isHeader)
            content()
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16).notebookCard()
    }

    private func claimSources(_ source: WikiSource) -> [SourceReference] {
        guard let note = notesByID[source.noteID], note.version == source.version,
              let fact = note.facts.first(where: { $0.id == source.factID }) else {
            return [SourceReference(noteID: source.noteID, version: source.version, itemID: source.factID)]
        }
        return SourceReferences.literal(note: note, version: source.version, quote: fact.evidence, itemID: fact.id) +
            fact.priorEvidence.flatMap { SourceReferences.prior($0, notes: notesByID) }
    }

    private func passageSources(_ passage: WikiPassage, pageID: String) -> [SourceReference] {
        zip(passage.noteIDs, passage.versions).flatMap { id, version -> [SourceReference] in
            guard let note = notesByID[id], note.version == version else {
                return [SourceReference(noteID: id, version: version)]
            }
            let entries = note.wikiEntries.filter {
                ($0.concept?.id ?? $0.title.trimmingCharacters(in: .whitespacesAndNewlines)) == pageID &&
                    ($0.summary == passage.text || "미확정 · " + $0.summary == passage.text)
            }
            let references = entries.flatMap { entry in
                SourceReferences.literal(note: note, version: version, quote: entry.evidence, itemID: entry.sourceID) +
                    entry.priorEvidence.flatMap { SourceReferences.prior($0, notes: notesByID) }
            } + note.aliases.filter { $0.concept.id == pageID && $0.name == passage.alias }.flatMap {
                SourceReferences.literal(note: note, version: version, quote: $0.evidence)
            }
            return references.isEmpty ? [SourceReference(noteID: id, version: version)] : references
        }
    }

    @ViewBuilder private func sources(_ records: [SourceReference], supportingIDs: [String]) -> some View {
        let references = SourceReferences.unique(records)
        let missing = Set(supportingIDs).subtracting(references.map(\.noteID)).sorted()
        if !references.isEmpty {
            Button { openSource("주제의 근거", references) } label: {
                Label("출처 메모 \(Set(references.map(\.noteID)).count)개 · 원문 위치 \(references.count)개", systemImage: "doc.on.doc")
                    .multilineTextAlignment(.leading)
            }.buttonStyle(.plain).foregroundStyle(leaf).font(.callout).accessibilityIdentifier("wiki.source")
        }
        if !missing.isEmpty {
            Label("근거 주소 누락 · " + missing.joined(separator: ", "), systemImage: "exclamationmark.triangle")
                .font(MemoStyle.metadata).foregroundStyle(.secondary).textSelection(.enabled)
            Text("지원 메모 ID만 남아 있어 당시 버전과 인용 위치를 열 수 없습니다.")
                .font(MemoStyle.metadata).foregroundStyle(.secondary)
        }
    }

    private var articlePages: [WikiPage] {
        let scope = WikiRetrieval.scope(query: search, preferredIDs: Set(history.prefix(1)), pages: pages)
        return scope.excluded.isEmpty ? pages : WikiRetrieval.filteredPages(pages, excluding: scope.excluded)
    }

    private func searchResults(_ query: String) -> [WikiPage] {
        let scope = WikiRetrieval.scope(query: query, preferredIDs: [], pages: pages)
        if !scope.ambiguous.isEmpty { return scope.ambiguous }
        if !scope.excluded.isEmpty {
            let matching = Set(WikiRetrieval.select(query: query, preferredNames: [], pages: pages).map(\.id))
            return WikiRetrieval.filteredPages(pages, excluding: scope.excluded).filter { matching.contains($0.id) }
        }
        return pages.filter { page in
            return query.isEmpty || page.searchNames.contains { $0.localizedStandardContains(query) } ||
                page.displayName.localizedStandardContains(query) ||
                page.passages.contains { $0.text.localizedStandardContains(query) } || page.claims.contains { claim in
                    [claim.statement, claim.subject, claim.relation, claim.object].contains { $0.localizedStandardContains(query) }
                }
        }.sorted { ($0.displayName, $0.id) < ($1.displayName, $1.id) }
    }

    private func visit(_ id: String) {
        let available = Set(pages.map(\.id))
        history.removeAll { !available.contains($0) }
        if let previous = history.firstIndex(of: id) {
            history = Array(history[...previous])
        } else {
            history.append(id)
        }
        onNavigate()
    }
}
