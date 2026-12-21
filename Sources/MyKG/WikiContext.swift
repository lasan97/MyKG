import Foundation

/// Serializes publication and keeps an older asynchronous lookup from publishing an older wiki.
actor WikiIndex {
    private let store: KnowledgeWiki
    private var generation = -1
    private var pages: [WikiPage] = []

    init(directory: URL) { store = KnowledgeWiki(directory: directory) }

    func synchronize(_ notes: [Note], generation requested: Int) throws -> [WikiPage] {
        guard requested >= generation else { throw WorkspaceIssue("이전 세대의 위키 조회입니다.") }
        if requested > generation {
            pages = try store.synchronize(notes)
            generation = requested
        }
        return pages
    }
}

extension ExtractionContext {
    // Inferred conclusions shown in the wiki can be corrected, but cannot support a new inference.
    static func correctionCandidates(in articles: [WikiExcerpt], earlierNotes: [String: Note]) -> [PriorFact] {
        var result: [PriorFact] = [], seen = Set<String>()
        for source in articles.flatMap(\.claims).flatMap(\.sources) {
            guard seen.insert(source.factID).inserted, let note = earlierNotes[source.noteID], source.version == note.version,
                  let fact = note.facts.first(where: { $0.id == source.factID }),
                  !fact.needsReview, !fact.priorEvidence.isEmpty, fact.evidence.utf8.count <= 1800 else { continue }
            let evidence = PriorFactEvidence(noteID: note.id, version: note.version, factID: fact.id,
                                             subject: fact.subject, relation: fact.relation, object: fact.object, quote: fact.evidence,
                                             subjectConcept: fact.subjectConcept, objectConcept: fact.objectConcept)
            result.append(PriorFact(id: "s\(result.count + 1)", source: evidence))
            if result.count == 16 { break }
        }
        return result
    }

    /// Give the model stable handles for article subjects and verified original evidence.
    func consulting(_ articles: [WikiExcerpt], available: [PriorFactEvidence], graphIDs: Set<String>?, choices: [KnowledgeConcept] = []) -> Self {
        var facts = priorFacts
        var seenFacts = Set(facts.map { $0.source.factID })
        var nextFact = 1
        let reservedFactIDs = Set(facts.map(\.id))
        let byID = Dictionary(grouping: available, by: \.factID)
        let byTopic = Dictionary(grouping: available.filter { $0.factID.hasPrefix("wiki-") }, by: { $0.subjectConcept?.id ?? $0.subject })
        for page in articles {
            let passages = page.passages.flatMap { passage in
                (byTopic[page.id] ?? []).filter { $0.object == passage.text && passage.noteIDs.contains($0.noteID) }
            }
            let claims = page.claims.flatMap(\.sources).flatMap { byID[$0.factID] ?? [] }
            for source in passages + claims where facts.count < 16 && source.quote.utf8.count <= 1800 && seenFacts.insert(source.factID).inserted {
                while reservedFactIDs.contains("p\(nextFact)") { nextFact += 1 }
                facts.append(.init(id: "p\(nextFact)", source: source))
                nextFact += 1
            }
        }

        var nodes = existingNodes
        var seenNames = Set(nodes.map(\.key))
        let reservedNodeIDs = Set(nodes.map(\.id))
        var nextNode = 1
        let concepts = choices + articles.map { $0.concept ?? KnowledgeConcept(id: $0.name, name: $0.name) } + facts.flatMap { $0.source.endpoints }
        for concept in concepts where nodes.count < 42 && seenNames.insert(concept.id).inserted {
            while reservedNodeIDs.contains("k\(nextNode)") { nextNode += 1 }
            nodes.append(.init(id: "k\(nextNode)", name: concept.name, concept: concept))
            nextNode += 1
        }
        for i in nodes.indices { nodes[i].inGraph = graphIDs?.contains(nodes[i].key) }
        return Self(existingNodes: nodes, priorFacts: facts)
    }
}
