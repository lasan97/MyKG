import SwiftUI

struct GraphNeighborhood {
    typealias Link = GraphConnection

    let choices: [String]
    let focus: String?
    let neighbors: [String]
    let links: [String: [Link]]
    let records: [Link: Set<String>]

    init(edges: [GraphEdge], properties: [GraphProperty] = [], noteID: String?, selected: String?, labels: [String: String]) {
        var origins: [String: Set<String>] = [:]
        var candidates: Set<String> = []
        for edge in edges {
            origins[edge.sourceKey, default: []].insert(edge.noteID)
            origins[edge.targetKey, default: []].insert(edge.noteID)
            if noteID == nil || edge.noteID == noteID {
                candidates.insert(edge.sourceKey)
                candidates.insert(edge.targetKey)
            }
        }
        for property in properties where property.relation == nil {
            origins[property.subjectID, default: []].insert(property.noteID)
            if noteID == nil || property.noteID == noteID { candidates.insert(property.subjectID) }
        }
        if let selected, origins[selected] == nil { candidates.insert(selected) }
        // Start at a concept that connects as many different records as possible.
        choices = candidates.sorted {
            let lhs = origins[$0]?.count ?? 0, rhs = origins[$1]?.count ?? 0
            return lhs == rhs ? (labels[$0] ?? "", $0) < (labels[$1] ?? "", $1) : lhs > rhs
        }
        let chosen = selected ?? choices.first
        focus = chosen
        var sources: [Link: Set<String>] = [:]
        for edge in edges where edge.sourceKey == focus || edge.targetKey == focus {
            sources[Link(edge), default: []].insert(edge.noteID)
        }
        records = sources
        let sorted = sources.keys.sorted { ($0.subjectID, $0.relation, $0.objectID) < ($1.subjectID, $1.relation, $1.objectID) }
        links = Dictionary(grouping: sorted) { $0.subjectID == chosen ? $0.objectID : $0.subjectID }
        neighbors = links.keys.filter { $0 != chosen }.sorted { (labels[$0] ?? "", $0) < (labels[$1] ?? "", $1) }
    }

    static func overview(edges: [GraphEdge], noteID: String, labels: [String: String]) -> [Self] {
        let local = Set(edges.lazy.filter { $0.noteID == noteID }.map(Link.init))
        let groups = Dictionary(grouping: edges.filter { local.contains(Link($0)) }, by: \.sourceKey)
        // Follow each starting concept through its neighbors before moving to the next component.
        let roots = Set(groups.keys).subtracting(local.map(\.objectID))
        let byLabel: (String, String) -> Bool = { (labels[$0] ?? "", $0) < (labels[$1] ?? "", $1) }
        var pending = Array((roots.sorted(by: byLabel) + groups.keys.sorted(by: byLabel)).reversed())
        var visited: Set<String> = []
        var result: [Self] = []
        while let source = pending.popLast() {
            guard visited.insert(source).inserted, let outgoing = groups[source] else { continue }
            let branch = Self(edges: outgoing, noteID: noteID, selected: source, labels: labels)
            result.append(branch)
            pending.append(contentsOf: branch.neighbors.reversed())
        }
        return result
    }
}

private struct NodeAnchors: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, next in next }
    }
}

struct KnowledgeGraphView: View, Equatable {
    let edges: [GraphEdge]
    let properties: [GraphProperty]
    let notes: [Note]
    let noteID: String?
    let initialFocus: String?
    let sourceGeneration: Int
    let openSource: (String, [SourceReference]) -> Void
    let openArchive: () -> Void
    let compose: () -> Void

    private let labels: [String: String]
    private let topicOptions: [GraphTopicOption]
    @State private var selected: String?
    @State private var previousTopics: [String] = []
    @State private var neighborPages: [String: Int] = [:]
    @State private var depth = 2
    @State private var showingConnections = false
    @State private var connectionPages: [String: [Int: Int]] = [:]
    @State private var inspectedConnection: GraphConnection?

    init(edges: [GraphEdge], properties: [GraphProperty], notes: [Note], noteID: String?, initialFocus: String? = nil, sourceGeneration: Int,
         openSource: @escaping (String, [SourceReference]) -> Void, openArchive: @escaping () -> Void, compose: @escaping () -> Void) {
        var names: [String: String] = [:]
        for edge in edges {
            names[edge.sourceKey] = Self.label(edge.subject, sense: edge.subjectSense)
            names[edge.targetKey] = Self.label(edge.object, sense: edge.objectSense)
        }
        for property in properties {
            names[property.subjectID] = Self.label(property.subject, sense: property.subjectSense)
        }
        self.properties = properties
        // Preserve a distinct, readable choice when both the name and its description match.
        for group in Dictionary(grouping: names, by: \.value).values where group.count > 1 {
            for (index, entry) in group.sorted(by: { $0.key < $1.key }).enumerated() {
                names[entry.key] = "\(entry.value) · \(index + 1)"
            }
        }
        self.labels = names
        self.topicOptions = GraphTopicOption.catalog(labels: names, edges: edges, notes: notes)
        self.edges = edges
        self.notes = notes
        self.noteID = noteID
        self.initialFocus = initialFocus
        self.sourceGeneration = sourceGeneration
        self.openSource = openSource
        self.openArchive = openArchive
        self.compose = compose
        _selected = State(initialValue: initialFocus)
    }

    // Opening a source publishes Workspace.sourceVisit, but does not change this
    // graph snapshot. Keep its expensive view tree and local navigation mounted.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sourceGeneration == rhs.sourceGeneration && lhs.noteID == rhs.noteID && lhs.initialFocus == rhs.initialFocus &&
            lhs.edges == rhs.edges && lhs.properties == rhs.properties
    }

    private static func label(_ name: String, sense: String?) -> String {
        guard let sense, !sense.isEmpty else { return name }
        return "\(name) (\(sense))"
    }

    var body: some View {
        let notesByID = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })
        VStack(alignment: .leading, spacing: 14) {
            if let noteID, selected == nil {
                let overview = GraphNeighborhood.overview(edges: edges, noteID: noteID, labels: labels)
                let attributes = properties.filter { $0.noteID == noteID && $0.relation == nil }
                if overview.isEmpty && attributes.isEmpty {
                    emptyGraph
                } else {
                    ForEach(Set(attributes.map(\.subjectID)).sorted { (labels[$0] ?? "", $0) < (labels[$1] ?? "", $1) }, id: \.self) { id in
                        VStack(alignment: .leading, spacing: 8) {
                            Button(labels[id] ?? "주제") { selected = id }.buttonStyle(.link).font(.headline)
                            propertyRows(attributes.filter { $0.subjectID == id })
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(14).notebookCard()
                    }
                    ForEach(overview, id: \.focus) { branch in
                        if let source = branch.focus {
                            diagram(branch, focus: source, notesByID: notesByID, overview: true)
                        }
                    }
                }
            } else {
                let graph = GraphNeighborhood(edges: edges, properties: properties, noteID: noteID, selected: selected, labels: labels)
                if let focus = graph.focus {
                    if noteID == nil {
                        Text("주제를 검색하고 깊이를 선택하면 여러 단계의 연결과 출처를 함께 볼 수 있습니다.")
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 12) {
                        if !previousTopics.isEmpty {
                            Button {
                                selected = previousTopics.removeLast()
                            } label: {
                                Label("이전 주제", systemImage: "chevron.backward")
                            }
                        }
                        if noteID != nil {
                            Button("이 메모의 연결 보기") {
                                previousTopics.removeAll()
                                selected = nil
                            }
                        }
                        GraphTopicPicker(options: topicOptions, selection: focus) { visit($0, from: focus) }
                            .frame(minWidth: 180, maxWidth: 340).frame(height: 26)
                        if noteID == nil {
                            Picker("깊이", selection: $depth) {
                                ForEach(1...5, id: \.self) { Text("\($0)단계").tag($0) }
                            }
                            .frame(width: 130).accessibilityIdentifier("graph.depth")
                        }
                    }
                    if noteID == nil {
                        exploration(focus: focus, notesByID: notesByID)
                    } else if !graph.records.isEmpty {
                        diagram(graph, focus: focus, notesByID: notesByID)
                    }
                    let attributes = properties.filter { $0.relation == nil && $0.subjectID == focus }
                    if !attributes.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("주제 상세 정보").font(.headline).accessibilityAddTraits(.isHeader)
                            propertyRows(attributes)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(16).notebookCard()
                    } else if graph.records.isEmpty {
                        Text("이 주제에 연결된 다른 주제가 아직 없습니다.").foregroundStyle(.secondary)
                    }
                } else {
                    emptyGraph
                }
            }
        }
        .onChange(of: noteID) { resetFocus() }
        .onChange(of: initialFocus) { resetFocus() }
        .onChange(of: selected) { inspectedConnection = nil }
        .onChange(of: depth) { inspectedConnection = nil }
    }

    private func exploration(focus: String, notesByID: [String: Note]) -> some View {
        let graph = GraphExploration(edges: edges, focus: focus, depth: depth, labels: labels)
        let page = min(connectionPages[focus]?[depth] ?? 0, max(0, (graph.connections.count - 1) / 40))
        let visible = Array(graph.connections.dropFirst(page * 40).prefix(40))
        let inspected = inspectedConnection.flatMap { graph.records[$0] == nil ? nil : $0 } ?? graph.connections.first
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(labels[focus] ?? focus) · \(depth)단계 · 주제 \(graph.nodes.count)개 · 관계 \(graph.connections.count)개")
                    .font(MemoStyle.metadata).foregroundStyle(.secondary).textSelection(.enabled)
                    .accessibilityIdentifier("graph.summary")
                Spacer()
                Picker("보기", selection: $showingConnections) {
                    Text("지도").tag(false)
                    Text("연결 목록").tag(true)
                }
                .pickerStyle(.segmented).frame(width: 190).accessibilityIdentifier("graph.tabs")
            }
            if showingConnections {
                if graph.connections.isEmpty {
                    Text("선택한 범위에 연결된 관계가 없습니다.").foregroundStyle(.secondary)
                }
                if graph.connections.count > 40 {
                    HStack {
                        Text("관계 \(page * 40 + 1)–\(page * 40 + visible.count) / \(graph.connections.count)개")
                            .font(MemoStyle.metadata).foregroundStyle(.secondary)
                        Spacer()
                        Button("앞의 관계") { connectionPages[focus, default: [:]][depth] = page - 1 }.disabled(page == 0)
                        Button("다음 관계") { connectionPages[focus, default: [:]][depth] = page + 1 }.disabled((page + 1) * 40 >= graph.connections.count)
                    }
                }
                ForEach(visible, id: \.self) { link in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("\(max(graph.distances[link.subjectID] ?? 0, graph.distances[link.objectID] ?? 0))단계")
                                .font(.caption).foregroundStyle(.secondary)
                            Button(labels[link.subjectID] ?? link.subjectID) { visit(link.subjectID, from: focus) }.buttonStyle(.link)
                            Text("→ \(link.relation) →").font(.callout)
                            Button(labels[link.objectID] ?? link.objectID) { visit(link.objectID, from: focus) }.buttonStyle(.link)
                        }
                        relation(link, ids: graph.records[link] ?? [], notesByID: notesByID, pathIsVisible: true)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(14).notebookCard()
                }
            } else {
                GraphDepthMap(graph: graph, labels: labels, selected: inspected,
                              visit: { visit($0, from: focus) }, inspect: { inspectedConnection = $0 })
                if let inspected {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(labels[inspected.subjectID] ?? inspected.subjectID) → \(inspected.relation) → \(labels[inspected.objectID] ?? inspected.objectID)")
                            .font(.headline).textSelection(.enabled)
                        relation(inspected, ids: graph.records[inspected] ?? [], notesByID: notesByID, pathIsVisible: true)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(14).notebookCard()
                }
            }
        }
    }

    private func resetFocus() {
        selected = initialFocus
        previousTopics.removeAll()
    }

    private func visit(_ id: String, from focus: String) {
        guard id != focus else { return }
        if let index = previousTopics.firstIndex(of: id) {
            previousTopics.removeSubrange(index...)
        } else {
            previousTopics.append(focus)
        }
        selected = id
    }

    @ViewBuilder private var emptyGraph: some View {
        if noteID == nil {
            ContentUnavailableView("아직 연결된 주제가 없습니다", systemImage: "point.3.connected.trianglepath.dotted",
                                   description: Text("AI가 메모에서 주제 사이의 관계나 상세 정보를 찾으면 여기에 표시됩니다."))
                .frame(maxWidth: .infinity)
            HStack {
                Button("메모 보관함에서 원문 보기", action: openArchive)
                Button("새 메모 쓰기", action: compose)
            }
        } else {
            Label("이 메모에서 연결된 주제를 찾지 못했습니다.", systemImage: "point.3.connected.trianglepath.dotted")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func propertyRows(_ rows: [GraphProperty]) -> some View {
        ForEach(rows, id: \.self) { row in
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(row.key).foregroundStyle(.secondary)
                Text(row.value).fontWeight(.medium).textSelection(.enabled)
                Spacer(minLength: 4)
                Button {
                    if let note = notes.first(where: { $0.id == row.noteID }) {
                        openSource("주제 속성의 근거", SourceReferences.literal(note: note, version: note.version, quote: row.evidence))
                    }
                } label: {
                    Label("출처 메모", systemImage: "doc.text")
                }
                .buttonStyle(.plain).foregroundStyle(leaf).help(row.evidence).accessibilityLabel("\(row.key) 출처 메모 열기").accessibilityIdentifier("graph.property.source")
            }.font(.callout)
        }
    }

    private func diagram(_ graph: GraphNeighborhood, focus: String, notesByID: [String: Note], overview: Bool = false) -> some View {
        let page = min(neighborPages[focus] ?? 0, max(0, (graph.neighbors.count - 1) / 40))
        let visible = Array(graph.neighbors.dropFirst(page * 40).prefix(40))
        return VStack(alignment: .leading, spacing: 12) {
          if graph.neighbors.count > 40 {
            HStack {
                Text("이웃 \(page * 40 + 1)–\(page * 40 + visible.count) / 전체 \(graph.neighbors.count)개")
                    .font(MemoStyle.metadata).foregroundStyle(.secondary)
                Spacer()
                Button("앞의 연결") { neighborPages[focus] = page - 1 }.disabled(page == 0)
                Button("다음 연결") { neighborPages[focus] = page + 1 }.disabled((page + 1) * 40 >= graph.neighbors.count)
            }
          }
          HStack(alignment: .top, spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                let title = Text(labels[focus] ?? "선택한 주제").font(.headline)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    .background(leaf.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
                Group {
                    if overview {
                        Button { selected = focus } label: { title }.buttonStyle(.plain)
                            .help("\(labels[focus] ?? "이 주제")의 다른 연결 보기")
                    } else {
                        title
                    }
                }
                .anchorPreference(key: NodeAnchors.self, value: .bounds) { [focus: $0] }
                ForEach(graph.links[focus] ?? [], id: \.self) { link in
                    relation(link, ids: graph.records[link] ?? [], notesByID: notesByID)
                }
            }
            .frame(maxWidth: 136, alignment: .leading)
            if !graph.neighbors.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(visible, id: \.self) { neighbor in
                        VStack(alignment: .leading, spacing: 6) {
                            Button {
                                if overview { selected = neighbor } else { visit(neighbor, from: focus) }
                            } label: {
                                HStack(spacing: 8) {
                                    Text(labels[neighbor] ?? "연결된 주제").font(.headline).multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 4)
                                    Image(systemName: "chevron.forward").font(.caption).accessibilityHidden(true)
                                }.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).foregroundStyle(leaf)
                            .help("\(labels[neighbor] ?? "이 주제")의 다른 연결 보기").accessibilityIdentifier("graph.topic.\(neighbor)")
                            ForEach(graph.links[neighbor] ?? [], id: \.self) { link in
                                relation(link, ids: graph.records[link] ?? [], notesByID: notesByID)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 9)
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.25)))
                        .anchorPreference(key: NodeAnchors.self, value: .bounds) { [neighbor: $0] }
                    }
                }
            }
        }
        .backgroundPreferenceValue(NodeAnchors.self) { anchors in
            GeometryReader { proxy in
                Path { path in
                    guard let hub = anchors[focus] else { return }
                    let bounds = proxy[hub]
                    let start = CGPoint(x: bounds.maxX, y: bounds.midY)
                    for neighbor in visible {
                        guard let anchor = anchors[neighbor] else { continue }
                        let row = proxy[anchor]
                        let trunkX = (start.x + row.minX) / 2
                        path.move(to: start)
                        path.addLine(to: CGPoint(x: trunkX, y: start.y))
                        path.addLine(to: CGPoint(x: trunkX, y: row.midY))
                        path.addLine(to: CGPoint(x: row.minX, y: row.midY))
                    }
                }
                .stroke(.secondary.opacity(0.55), lineWidth: 1)
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
          }
        .frame(maxWidth: .infinity, alignment: .leading).padding(16).notebookCard()
    }

    private func relation(_ link: GraphNeighborhood.Link, ids: Set<String>, notesByID: [String: Note], pathIsVisible: Bool = false) -> some View {
        let facts = ids.sorted().compactMap { notesByID[$0] }.flatMap { note in
            note.facts.filter { fact in
                !fact.needsReview && fact.relation == link.relation &&
                    (fact.subjectConcept?.id ?? fact.subject) == link.subjectID &&
                    (fact.objectConcept?.id ?? fact.object) == link.objectID
            }
        }
        let prior = Set(facts.flatMap(\.priorEvidence)).sorted { ($0.noteID, $0.factID) < ($1.noteID, $1.factID) }
        let origin = labels[link.subjectID] ?? link.subjectID
        let target = labels[link.objectID] ?? link.objectID
        let path = [origin, link.relation, target].joined(separator: " → ")
        // A sentence from one memo can contain details the other sources never asserted.
        let statements = Set(facts.map { $0.statement ?? "" })
        let statement = ids.count == 1 && statements.count == 1 ? statements.first : nil
        let summary = statement.flatMap { $0.isEmpty ? nil : $0 } ?? path
        let sourceLabel: String
        if let noteID, ids.contains(noteID) {
            sourceLabel = ids.count == 1 ? "이 메모" : "이 메모 외 \(ids.count - 1)개"
        } else {
            sourceLabel = "출처 메모 \(ids.count)개"
        }
        return VStack(alignment: .leading, spacing: 5) {
            if !pathIsVisible || summary != path {
                Text(summary).font(.callout)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .help(path)
                    .accessibilityLabel(summary == path ? "\(origin), \(link.relation), \(target)" : summary)
            }
            propertyRows(properties.filter {
                $0.subjectID == link.subjectID && $0.relation == link.relation && $0.objectID == link.objectID && ids.contains($0.noteID)
            })
            let references = ids.sorted().flatMap { id -> [SourceReference] in
                guard let note = notesByID[id] else { return [] }
                let origins = note.facts.filter { fact in
                    !fact.needsReview && fact.relation == link.relation &&
                        (fact.subjectConcept?.id ?? fact.subject) == link.subjectID &&
                        (fact.objectConcept?.id ?? fact.object) == link.objectID
                }
                return origins.flatMap { SourceReferences.literal(note: note, version: $0.evidenceVersion ?? note.version,
                                                                   quote: $0.evidence, itemID: $0.id) }
            } + prior.flatMap { SourceReferences.prior($0, notes: notesByID) }
            Button { openSource("관계의 근거", references) } label: {
                Label(sourceLabel + " · 원문 위치 \(SourceReferences.unique(references).count)개", systemImage: "doc.on.doc")
            }.buttonStyle(.plain).foregroundStyle(leaf).font(.callout).disabled(references.isEmpty)
                .accessibilityIdentifier("graph.source")

        }
    }
}
