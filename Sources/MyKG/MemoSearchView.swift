import SwiftUI

struct MemoResultLabel: View {
    let hit: MemoHit
    let query: String
    var selected = false

    var body: some View {
        let note = hit.note
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: note.text.isEmpty ? "paperclip" : "doc.text")
                .font(.title3).foregroundStyle(leaf)
                .frame(width: 32, height: 36)
                .background(leaf.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(note.displayTitle).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                if let excerpt = hit.excerpt {
                    Text(excerpt).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                } else if hit.filename == nil {
                    Text(MemoSearchContext.excerpt(note.text, query: query))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                if let filename = hit.filename {
                    Label(filename, systemImage: "paperclip").font(.callout).foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.middle)
                }
                HStack(spacing: 9) {
                    Text(note.created, format: .dateTime.year().month().day())
                    Text("v\(note.version)")
                    if !note.attachments.isEmpty { Label("첨부 \(note.attachments.count)개", systemImage: "paperclip") }
                    if !note.extracted { Text("AI 미정제") }
                }.font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Image(systemName: selected ? "checkmark.circle.fill" : "chevron.right")
                .font(.caption.weight(.semibold)).foregroundStyle(selected ? leaf : .secondary)
                .accessibilityHidden(true)
        }
        .padding(14).background(selected ? leaf.opacity(0.06) : MemoStyle.surface)
        .notebookCard()
        .overlay(RoundedRectangle(cornerRadius: MemoStyle.radius).strokeBorder(selected ? leaf : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
    }
}

struct MemoTopicChoices: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        if !workspace.archiveSearch.choices.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("어떤 주제를 찾으세요?").font(.headline)
                ForEach(workspace.archiveSearch.choices) { page in
                    Button(page.displayName) { workspace.selectArchiveTopic(page.id) }
                        .buttonStyle(.link).accessibilityIdentifier("search.topicChoice.\(page.id)")
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(12).notebookCard()
        } else if workspace.archiveSearch.selectedTopic != nil {
            Button("다른 뜻 선택") { workspace.selectArchiveTopic(nil) }
                .buttonStyle(.link).accessibilityIdentifier("search.clearTopic")
        }
    }
}

struct MemoSearchTopics: View {
    @ObservedObject var workspace: Workspace
    let openTopic: (String) -> Void
    let openSource: (String, [SourceReference]) -> Void

    var body: some View {
        if !workspace.archiveSearch.topics.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("관련 주제").font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(workspace.archiveSearch.topics) { page in
                    VStack(alignment: .leading, spacing: 8) {
                        Button { MemoInput.finishComposition(); openTopic(page.id) } label: {
                            Label(page.displayName, systemImage: "book.pages")
                        }.buttonStyle(.link).accessibilityIdentifier("search.topic.\(page.id)")
                        TopicGraphDisclosure(workspace: workspace, topic: page, openSource: openSource)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(12).notebookCard()
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct TopicGraphDisclosure: View {
    @ObservedObject var workspace: Workspace
    let topic: WikiPage
    let openSource: (String, [SourceReference]) -> Void
    @State private var expanded = false

    var body: some View {
        if workspace.graphIDs?.contains(topic.id) == true {
            VStack(alignment: .leading, spacing: 8) {
                Button { expanded.toggle() } label: {
                    Label(expanded ? "연결 지도 접기" : "연결 지도 펼치기",
                          systemImage: expanded ? "chevron.down" : "chevron.right")
                }
                .buttonStyle(.borderless).accessibilityIdentifier("search.graph.\(topic.id)")
                .accessibilityLabel("\(topic.displayName) 연결 지도")
                .accessibilityValue(expanded ? "펼쳐짐" : "접힘")
                if expanded {
                    if workspace.snapshotGeneration == workspace.dataGeneration,
                       workspace.graphGeneration == workspace.snapshotGeneration, let edges = workspace.graphEdges {
                        KnowledgeGraphView(edges: edges, properties: workspace.graphProperties, notes: workspace.notes,
                                           noteID: nil, initialFocus: topic.id, sourceGeneration: workspace.snapshotGeneration,
                                           openSource: openSource, openArchive: { workspace.showArchive() }, compose: { workspace.select(nil) })
                            .equatable()
                    } else if workspace.isProjecting {
                        ProgressView("연결 지도를 불러오고 있습니다").controlSize(.small)
                    } else {
                        Button("연결 지도 다시 불러오기") { workspace.project() }
                    }
                }
            }
        }
    }
}

struct MemoWikiResults: View {
    @ObservedObject var workspace: Workspace
    @Binding var search: String
    let openTopic: (String) -> Void
    let openSource: (String, [SourceReference]) -> Void

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = workspace.archiveSearch
        if result.query != query || result.isSearching {
            ProgressView("메모를 찾고 있습니다").controlSize(.small)
        } else {
            MemoTopicChoices(workspace: workspace)
            if result.memos.isEmpty && result.choices.isEmpty {
                ContentUnavailableView("일치하는 메모가 없습니다", systemImage: "magnifyingglass",
                                       description: Text("다른 주제나 메모 내용, 첨부파일 이름으로 찾아보세요."))
                Button("검색 지우기") { search = "" }
            } else if !result.memos.isEmpty {
                Text("관련 메모 · \(result.memos.count)개").font(.headline).accessibilityAddTraits(.isHeader)
                LazyVStack(spacing: 8) {
                    ForEach(result.memos) { hit in
                        Button { MemoInput.finishComposition(); workspace.select(hit.id) } label: {
                            MemoResultLabel(hit: hit, query: query)
                        }.buttonStyle(.plain).accessibilityIdentifier("wiki.memo.\(hit.id)")
                    }
                }
            }
            MemoSearchTopics(workspace: workspace, openTopic: openTopic, openSource: openSource)
        }
    }

}
