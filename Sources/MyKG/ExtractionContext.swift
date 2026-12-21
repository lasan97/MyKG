import Foundation

extension PriorFactEvidence {
    var endpoints: [KnowledgeConcept] {
        let from = subjectConcept ?? KnowledgeConcept(id: subject, name: subject)
        if factID.hasPrefix("wiki-") { return [from] }
        return [from, objectConcept ?? KnowledgeConcept(id: object, name: object)]
    }
}

struct ExtractionContext: Encodable {
    struct ExistingNode: Encodable {
        let id, name: String
        var inGraph: Bool? = nil
        var concept: KnowledgeConcept? = nil
        var key: String { concept?.id ?? name }
    }

    struct PriorFact: Encodable {
        let id: String
        let source: PriorFactEvidence
    }

    let existingNodes: [ExistingNode]
    let priorFacts: [PriorFact]

    private struct Candidate {
        let source: PriorFactEvidence
        let score: Int
    }

    // A semantic search can consider every admissible source, including those the lexical search misses.
    static func availablePriorFacts(for note: Note, from notes: [Note]) -> [PriorFactEvidence] {
        inventory(for: note, from: notes).sources.sorted(by: sourceOrder)
    }

    private static func inventory(for note: Note, from notes: [Note], query: Terms? = nil)
        -> (concepts: [String: KnowledgeConcept], sources: Set<PriorFactEvidence>) {
        var concepts: [String: KnowledgeConcept] = [:]
        func consider(_ concept: KnowledgeConcept, own: Bool) {
            guard let query, concept.name.count <= 120 else { return }
            if own || ([concept.name] + concept.aliases).contains(where: { query.mentions(Terms($0)) }) {
                concepts[concept.id] = concept
            }
        }
        var sources: Set<PriorFactEvidence> = []
        for record in [note] + notes.filter({ $0.id != note.id }) {
            let originals = record.evidenceTexts
            for alias in record.aliases { consider(alias.concept, own: record.id == note.id) }
            for entry in record.wikiEntries {
                if let concept = entry.concept { consider(concept, own: record.id == note.id) }
                guard record.id != note.id else { continue }
                guard let id = entry.sourceID, entry.grounded(in: originals), entry.supportingNoteIDs?.contains(note.id) != true,
                      ![entry.title, entry.summary, entry.evidence].contains(where: isTentative) else { continue }
                sources.insert(PriorFactEvidence(noteID: record.id, version: record.version, factID: id,
                                                 subject: entry.title, relation: WikiEntry.predicate,
                                                 object: entry.summary, quote: entry.evidence, subjectConcept: entry.concept))
            }
            for fact in record.facts {
                guard !fact.needsReview, (fact.evidenceVersion ?? record.version) == record.version,
                      !fact.subject.isEmpty, !fact.relation.isEmpty, !fact.object.isEmpty,
                      !fact.evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      originals.contains(where: { $0.range(of: fact.evidence, options: .literal) != nil }) else { continue }
                consider(fact.subjectConcept ?? KnowledgeConcept(id: fact.subject, name: fact.subject), own: record.id == note.id)
                consider(fact.objectConcept ?? KnowledgeConcept(id: fact.object, name: fact.object), own: record.id == note.id)
                guard record.id != note.id, fact.priorEvidence.isEmpty,
                      ![fact.subject, fact.relation, fact.object, fact.evidence, fact.statement ?? ""].contains(where: isTentative) else { continue }
                sources.insert(PriorFactEvidence(noteID: record.id, version: record.version, factID: fact.id,
                                                 subject: fact.subject, relation: fact.relation, object: fact.object, quote: fact.evidence,
                                                 subjectConcept: fact.subjectConcept, objectConcept: fact.objectConcept))
            }
        }
        return (concepts, sources)
    }

    private static func sourceOrder(_ left: PriorFactEvidence, _ right: PriorFactEvidence) -> Bool {
        let lhs = (left.noteID, left.version, left.factID), rhs = (right.noteID, right.version, right.factID)
        if lhs != rhs { return lhs < rhs }
        return (left.subject, left.relation, left.object, left.quote) < (right.subject, right.relation, right.object, right.quote)
    }

    static func build(for note: Note, from notes: [Note], searchTerms: [String] = []) -> Self {
        let query = Terms((note.evidenceTexts + searchTerms).joined(separator: "\n"))
        let available = inventory(for: note, from: notes, query: query)
        var concepts = available.concepts
        var nodeScores = Dictionary(uniqueKeysWithValues: concepts.keys.map { ($0, 180) })
        var degree: [String: Int] = [:]
        var candidates: [Candidate] = []
        for source in available.sources {
            guard source.conceptNames.allSatisfy({ $0.count <= 120 }), source.relation.count <= 80, source.quote.count <= 420 else { continue }
            let endpoints = source.endpoints.flatMap { [$0.name] + $0.aliases }
            for concept in source.endpoints { degree[concept.id, default: 0] += 1 }
            let score = max(endpoints.map { query.relevance(to: Terms($0)) }.max() ?? 0,
                            query.relevance(to: Terms(source.relation)) - 8,
                            query.relevance(to: Terms(source.quote), quoted: true))
            candidates.append(Candidate(source: source, score: score))
        }
        let ranked = candidates.sorted {
            $0.score == $1.score ? sourceOrder($0.source, $1.source) : $0.score > $1.score
        }
        // Similar numbered identifiers alone do not seed another hop.
        var selected = Array(ranked.prefix { $0.score > 25 }.prefix(12))
        var anchors: [String: Set<String>] = [:]
        var sharedNames: Set<String> = []
        for match in selected {
            anchors[match.source.noteID, default: []].formUnion(match.source.endpoints.map(\.id))
            for concept in match.source.endpoints where degree[concept.id, default: 0] <= 8 && Terms(concept.name).isDistinctive {
                sharedNames.insert(concept.id)
            }
        }
        var localNeighbors: [Candidate] = [], otherNeighbors: [Candidate] = []
        for candidate in ranked where candidate.score == 0 {
            let names = candidate.source.endpoints.map(\.id)
            if let local = anchors[candidate.source.noteID], !local.isDisjoint(with: names),
               Terms(candidate.source.conceptNames.joined(separator: "\n")).identifiers.isSubset(of: query.identifiers) {
                localNeighbors.append(candidate)
            } else if !sharedNames.isDisjoint(with: names) {
                otherNeighbors.append(candidate)
            }
        }
        let numberedSiblings = ranked.filter { (1...25).contains($0.score) }.prefix(2)
        selected += (localNeighbors + otherNeighbors.prefix(3) + numberedSiblings).prefix(12 - selected.count)
        let facts = selected.enumerated().map { index, entry in
            for concept in entry.source.endpoints {
                concepts[concept.id] = concept
                nodeScores[concept.id, default: 0] = max(nodeScores[concept.id, default: 0], 300 - index)
            }
            return PriorFact(id: "p\(index + 1)", source: entry.source)
        }
        let orderedNames = nodeScores.keys.sorted {
            let left = nodeScores[$0, default: 0], right = nodeScores[$1, default: 0]
            return left == right ? $0 < $1 : left > right
        }
        let nodes = orderedNames.prefix(24).compactMap { concepts[$0] }.enumerated().map { index, concept in
            ExistingNode(id: "k\(index + 1)", name: concept.name, concept: concept)
        }
        return Self(existingNodes: nodes, priorFacts: facts)
    }

    private static func isTentative(_ text: String) -> Bool {
        let lower = text.lowercased()
        let compact = lower.filter { !$0.isWhitespace }
        return ["것같", "인듯", "일수도", "추정된다", "추측", "미확인", "불확실"].contains(where: compact.contains)
            || ["probably ", "might ", "possibly ", "seems "].contains(where: lower.contains)
    }
}

private struct Terms {
    private static let tokens = try! NSRegularExpression(pattern: #"[A-Za-z][A-Za-z0-9_-]*|[가-힣]+|\p{L}+"#)
    private static let particles = ["에서는", "으로는", "으로", "에서", "에게", "이다", "이고", "에는", "에도", "은", "는", "을", "를", "이", "가", "의", "에", "도", "와", "과"]
    private static let common: Set<String> = ["같은", "기본", "형식", "사용", "시스템", "역할", "정보", "한다", "확인", "확인한다", "있는", "있다", "the", "and", "for", "with", "table"]
    private let sequence: [String]
    private let tokenSet: Set<String>
    private let words: Set<String>
    let identifiers: Set<String>
    private let numberedStems: Set<String>
    var isDistinctive: Bool {
        !identifiers.isEmpty || !words.subtracting(["테이블", "데이터", "데이터베이스", "구조", "제품", "사용자", "업무", "항목", "개념", "유형", "분류", "기록", "사람", "개체", "절차", "문서", "코드", "type", "entity", "record", "item"]).isEmpty
    }

    init(_ text: String) {
        let lower = text.lowercased()
        sequence = Self.tokens.matches(in: lower, range: NSRange(lower.startIndex..., in: lower)).compactMap { match in
            guard let range = Range(match.range, in: lower) else { return nil }
            let word = String(lower[range])
            if let ending = Self.particles.first(where: { word.hasSuffix($0) && word.count >= $0.count + 2 }) {
                return String(word.dropLast(ending.count))
            }
            return word
        }
        tokenSet = Set(sequence)
        identifiers = tokenSet.filter { $0.count >= 5 && ($0.contains("_") || $0.contains("-") || ($0.first?.isASCII == true && $0.contains(where: \.isNumber))) }
        words = tokenSet.subtracting(identifiers).subtracting(Self.common).filter {
            !$0.contains("_") && !$0.contains("-") && $0.count >= ($0.first?.isASCII == true ? 3 : 2)
        }
        numberedStems = Set(identifiers.compactMap { token in
            guard token.last?.isNumber == true else { return nil }
            let stem = String(token.reversed().drop(while: \.isNumber).reversed())
            return stem.count >= 3 ? stem : nil
        })
    }

    func mentions(_ name: Self) -> Bool {
        guard !name.words.isEmpty || !name.identifiers.isEmpty, let first = name.sequence.first,
              tokenSet.contains(first), name.sequence.count <= sequence.count else { return false }
        if name.sequence.count == 1 { return true }
        return sequence.indices.contains { sequence[$0...].starts(with: name.sequence) }
    }

    func relevance(to other: Self, quoted: Bool = false) -> Int {
        let penalty = quoted ? 8 : 0
        if !identifiers.isDisjoint(with: other.identifiers) { return 100 - penalty }
        if !numberedStems.isDisjoint(with: other.tokenSet) || !tokenSet.isDisjoint(with: other.numberedStems) {
            return 85 - penalty
        }
        let overlap = words.intersection(other.words).count
        if overlap >= (quoted ? 2 : 1) { return 40 + min(overlap, 4) * 4 - penalty }
        return numberedStems.isDisjoint(with: other.numberedStems) ? 0 : 25 - penalty
    }
}
