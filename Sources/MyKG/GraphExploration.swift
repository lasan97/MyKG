import Foundation

struct GraphConnection: Hashable, Sendable {
    let subjectID, relation, objectID: String

    init(_ edge: GraphEdge) {
        (subjectID, relation, objectID) = (edge.sourceKey, edge.relation, edge.targetKey)
    }
}

/// Distance counts connections in either direction; predicates retain their original direction.
struct GraphExploration {
    let focus: String
    let distances: [String: Int]
    let nodes: [String]
    let connections: [GraphConnection]
    let records: [GraphConnection: Set<String>]

    init(edges: [GraphEdge], focus: String, depth: Int, labels: [String: String]) {
        self.focus = focus
        var adjacency: [String: Set<String>] = [:]
        for edge in edges {
            adjacency[edge.sourceKey, default: []].insert(edge.targetKey)
            adjacency[edge.targetKey, default: []].insert(edge.sourceKey)
        }
        var found = [focus: 0]
        var queue = [focus]
        var cursor = 0
        while cursor < queue.count {
            let node = queue[cursor]
            cursor += 1
            let distance = found[node]!
            guard distance < max(0, depth) else { continue }
            for neighbor in adjacency[node] ?? [] where found[neighbor] == nil {
                found[neighbor] = distance + 1
                queue.append(neighbor)
            }
        }
        distances = found
        nodes = found.keys.sorted {
            (found[$0]!, labels[$0] ?? $0, $0) < (found[$1]!, labels[$1] ?? $1, $1)
        }
        var sources: [GraphConnection: Set<String>] = [:]
        for edge in edges where found[edge.sourceKey] != nil && found[edge.targetKey] != nil {
            sources[GraphConnection(edge), default: []].insert(edge.noteID)
        }
        records = sources
        connections = sources.keys.sorted {
            let left = max(found[$0.subjectID]!, found[$0.objectID]!)
            let right = max(found[$1.subjectID]!, found[$1.objectID]!)
            if left != right { return left < right }
            return ($0.subjectID, $0.relation, $0.objectID) < ($1.subjectID, $1.relation, $1.objectID)
        }
    }

    /// Limit only the drawing, never the traversed result or the paged connection list.
    func drawing(nodeLimit: Int = 60, connectionLimit: Int = 100) -> Drawing {
        let visible = Array(nodes.prefix(max(1, nodeLimit)))
        let ids = Set(visible)
        let eligible = connections.filter {
            ids.contains($0.subjectID) && ids.contains($0.objectID)
        }
        // Preserve a route to each visible node before spending the drawing budget on cross-links.
        var routes: Set<GraphConnection> = []
        for node in visible where node != focus {
            if let route = eligible.first(where: {
                $0.subjectID == node && distances[$0.objectID]! < distances[node]! ||
                $0.objectID == node && distances[$0.subjectID]! < distances[node]!
            }) { routes.insert(route) }
        }
        let ordered = eligible.filter { routes.contains($0) } + eligible.filter { !routes.contains($0) }
        return Drawing(nodes: visible, connections: Array(ordered.prefix(max(0, connectionLimit))))
    }

    struct Drawing {
        let nodes: [String]
        let connections: [GraphConnection]
    }
}

struct GraphTopicOption: Equatable {
    let id, label: String
    let terms: [String]

    static func catalog(labels: [String: String], edges: [GraphEdge], notes: [Note]) -> [Self] {
        var terms = labels.mapValues { Set([$0]) }
        func add(_ id: String, _ names: [String]) {
            guard terms[id] != nil else { return }
            terms[id, default: []].formUnion(names)
        }
        for edge in edges {
            add(edge.sourceKey, [edge.subject])
            add(edge.targetKey, [edge.object])
        }
        for note in notes {
            for fact in note.facts where !fact.needsReview {
                for concept in [fact.subjectConcept, fact.objectConcept].compactMap({ $0 }) {
                    add(concept.id, [concept.name] + concept.aliases)
                }
            }
            for alias in note.aliases { add(alias.concept.id, [alias.name]) }
            for entry in note.wikiEntries {
                if let concept = entry.concept { add(concept.id, [concept.name] + concept.aliases) }
            }
        }
        return labels.map { Self(id: $0.key, label: $0.value, terms: terms[$0.key]!.sorted()) }
            .sorted { ($0.label, $0.id) < ($1.label, $1.id) }
    }

    static func matching(_ query: String, in options: [Self]) -> [Self] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return options }
        return options.filter { option in
            words.allSatisfy { word in option.terms.contains { $0.localizedStandardContains(String(word)) } }
        }
    }
}
