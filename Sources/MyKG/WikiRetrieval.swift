import Foundation

struct WikiExcerpt: Encodable, Sendable {
    let name: String
    let claims: [WikiClaim]
    var passages: [WikiPassage] = []
    var concept: KnowledgeConcept? = nil
    var id: String { concept?.id ?? name }

    var sourceNoteIDs: [String] {
        let references = claims.flatMap(\.sources).flatMap { [$0.noteID] + $0.supportingNoteIDs }
        var seen = Set<String>()
        return (references + passages.flatMap { $0.noteIDs + $0.supportingNoteIDs }).filter { seen.insert($0).inserted }
    }
}

enum WikiRetrieval {
    /// Resolve a shared name only when a selected ID or explicit context identifies a single meaning.
    static func scope(query: String, preferredIDs: Set<String>, pages: [WikiPage]) -> (excluded: Set<String>, ambiguous: [WikiPage], resolved: Set<String>) {
        let terms = Words(query)
        var groups: [String: [WikiPage]] = [:]
        for page in pages {
            for name in Set(page.searchNames.map { $0.lowercased() }) {
                groups[name, default: []].append(page)
            }
        }
        var excluded = Set<String>()
        var ambiguous: [String: WikiPage] = [:]
        var resolved = Set<String>()
        for (name, group) in groups where group.count > 1 {
            let selected = group.filter { preferredIDs.contains($0.id) }
            let named = terms.match(name, title: true) == 90
            let otherName = group.contains { page in page.searchNames.contains { terms.match($0, title: true) == 90 } }
            guard named || otherName || selected.count == 1 else { continue }
            let context = terms.tokens.subtracting(Words(name).tokens)
            let qualified = group.filter { page in
                let labels = page.searchNames + [page.concept?.sense ?? ""]
                return labels.contains { !context.isDisjoint(with: Words($0).tokens) }
            }
            // A question may name the relationship ("공전 대상") in place of the concept's sense.
            let contextual = group.filter { page in
                page.claims.contains { claim in
                    guard claim.sources.contains(where: { $0.supportingNoteIDs.isEmpty }) else { return false }
                    let neighbor = claim.subjectKey == page.id ? claim.object : claim.subject
                    return [claim.relation, neighbor].contains { label in
                        let words = Words(label).tokens
                        return !words.isEmpty && words.isSubset(of: context)
                    }
                }
            }
            let winner: WikiPage?
            if qualified.count == 1 { winner = qualified.first }
            else if qualified.isEmpty && named && contextual.count == 1 { winner = contextual.first }
            else { winner = selected.count == 1 ? selected.first : nil }
            if let winner {
                resolved.insert(winner.id)
                excluded.formUnion(group.lazy.filter { $0.id != winner.id }.map(\.id))
            } else {
                for page in group { ambiguous[page.id] = page }
            }
        }
        return (excluded, ambiguous.values.filter { !excluded.contains($0.id) }.sorted { ($0.displayName, $0.id) < ($1.displayName, $1.id) }, resolved.subtracting(excluded))
    }

    static func select(query: String, preferredNames: [String], pages: [WikiPage], excludingNoteIDs: Set<String> = []) -> [WikiExcerpt] {
        let terms = Words(query)
        let preferred = Set(preferredNames)
        guard !terms.tokens.isEmpty || !preferred.isEmpty else { return [] }
        let candidates = excludingNoteIDs.isEmpty ? pages : filteredPages(pages, excluding: [], excludingNoteIDs: excludingNoteIDs)
        let resolved = scope(query: query, preferredIDs: preferred, pages: candidates)
        guard resolved.ambiguous.isEmpty else { return [] }
        let grounded = filteredPages(candidates, excluding: resolved.excluded)
        var titleScores: [String: Int] = [:]
        var neighbors = Set<String>()
        for page in grounded {
            let favored = preferred.contains(page.id) || preferred.contains(page.name)
            let score = favored ? 110 : page.searchNames.map { terms.match($0, title: true) }.max() ?? 0
            titleScores[page.id] = score
            guard score >= 90 else { continue }
            for claim in page.claims {
                if claim.subjectKey == page.id { neighbors.insert(claim.objectKey) }
                if claim.objectKey == page.id { neighbors.insert(claim.subjectKey) }
            }
        }

        var hits: [Hit] = []
        for page in grounded {
            let pageScore = max(titleScores[page.id, default: 0], neighbors.contains(page.id) ? 20 : 0)
            for claim in page.claims {
                let match = max(terms.match(claim.subject), terms.match(claim.object), terms.match(claim.relation),
                                terms.match(claim.statement))
                if pageScore + match > 0 {
                    hits.append(Hit(page: page, score: pageScore + match, content: .claim(claim)))
                }
            }
            for passage in page.passages {
                let score = pageScore + terms.match(passage.text)
                if score > 0 { hits.append(Hit(page: page, score: score, content: .passage(passage))) }
            }
        }
        hits.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.page.id != $1.page.id { return $0.page.id < $1.page.id }
            return $0.content.key.lexicographicallyPrecedes($1.content.key)
        }
        return excerpts(from: hits)
    }

    static func filteredPages(_ pages: [WikiPage], excluding excluded: Set<String>, excludingNoteIDs: Set<String> = []) -> [WikiPage] {
        let blockedNotes = excludingNoteIDs.union(pages.filter { excluded.contains($0.id) }.flatMap { page in
            page.claims.flatMap(\.sources).map(\.noteID) + page.passages.flatMap(\.noteIDs)
        })

        return pages.filter { !excluded.contains($0.id) }.map { page in
            let claims = page.claims.compactMap { claim -> WikiClaim? in
                guard !excluded.contains(claim.subjectKey), !excluded.contains(claim.objectKey) else { return nil }
                let sources = claim.sources.filter { source in
                    !source.noteID.isEmpty && !source.factID.isEmpty && source.version > 0 &&
                    !blockedNotes.contains(source.noteID) && blockedNotes.isDisjoint(with: source.supportingNoteIDs)
                }
                guard !sources.isEmpty else { return nil }
                return WikiClaim(subject: claim.subject, relation: claim.relation, object: claim.object,
                                 statement: claim.statement, sources: sources, subjectID: claim.subjectID, objectID: claim.objectID)
            }
            let passages = page.passages.compactMap { passage -> WikiPassage? in
                let citations = zip(passage.noteIDs, passage.versions).filter { id, version in
                    !id.isEmpty && version > 0 && !blockedNotes.contains(id) &&
                        blockedNotes.isDisjoint(with: passage.supportingNotesByContributor?[id] ?? [])
                }
                guard !citations.isEmpty, !passage.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                let ids = Set(citations.map(\.0))
                let support = passage.supportingNotesByContributor?.filter { ids.contains($0.key) }
                return WikiPassage(text: passage.text, noteIDs: citations.map(\.0), versions: citations.map(\.1),
                                   supportingNotesByContributor: support, alias: passage.alias)
            }
            let removedAliases = Set(page.passages.compactMap(\.alias)).subtracting(passages.compactMap(\.alias))
            var concept = page.concept
            concept?.aliases.removeAll { removedAliases.contains($0) }
            return WikiPage(name: page.name, claims: claims, passages: passages, concept: concept)
        }.filter { !$0.name.isEmpty && (!$0.claims.isEmpty || !$0.passages.isEmpty) }
    }

    private struct Hit {
        let page: WikiPage
        let score: Int
        let content: Content
    }

    private enum Content {
        case claim(WikiClaim)
        case passage(WikiPassage)

        var key: [String] {
            switch self {
            case .claim(let claim): return [claim.subjectKey, claim.relation, claim.objectKey, claim.statement]
            case .passage(let passage): return [passage.text]
            }
        }
    }

    private static func excerpts(from hits: [Hit]) -> [WikiExcerpt] {
        let encoder = JSONEncoder()
        var order: [String] = []
        var selected: [String: WikiExcerpt] = [:]
        var sizes: [String: Int] = [:]
        var total = 2 // JSON array delimiters.
        var count = 0
        for hit in hits {
            let id = hit.page.id
            let existing = selected[id]
            guard existing != nil || order.count < 6 else { continue }
            var claims = existing?.claims ?? []
            var passages = existing?.passages ?? []
            guard claims.count + passages.count < 5 else { continue }
            switch hit.content {
            case .claim(let claim): claims.append(claim)
            case .passage(let passage): passages.append(passage)
            }
            let excerpt = WikiExcerpt(name: hit.page.name, claims: claims, passages: passages, concept: hit.page.concept)
            guard let bytes = try? encoder.encode(excerpt).count else { continue }
            let updated = total - sizes[id, default: 0] + bytes + (existing == nil ? 1 : 0)
            guard updated <= 16_384 else { continue }
            if existing == nil { order.append(id) }
            selected[id] = excerpt
            sizes[id] = bytes
            total = updated
            count += 1
            if count == 16 { break }
        }
        return order.compactMap { selected[$0] }
    }

    private struct Words {
        private static let pattern = try! NSRegularExpression(pattern: #"[A-Za-z][A-Za-z0-9_-]*|[가-힣]+|[\p{L}\p{N}]+"#)
        private static let endings = ["에서는", "으로는", "에게", "에서", "으로", "에는", "은", "는", "을", "를", "이", "가", "의", "와", "과", "에"]
        private static let common: Set<String> = ["the", "and", "of", "is", "in", "to", "for", "what", "how", "관련", "대한", "대해", "설명", "알려줘", "어떻게"]
        let tokens: Set<String>
        let families: Set<String>

        init(_ value: String) {
            let lower = value.lowercased()
            let matches = Self.pattern.matches(in: lower, range: NSRange(lower.startIndex..., in: lower))
            tokens = Set(matches.compactMap { match -> String? in
                guard let range = Range(match.range, in: lower) else { return nil }
                var word = String(lower[range])
                if let ending = Self.endings.first(where: { word.hasSuffix($0) && word.count >= $0.count + 2 }) {
                    word.removeLast(ending.count)
                }
                return Self.common.contains(word) ? nil : word
            })
            families = Set(tokens.compactMap { token in
                guard token.first?.isASCII == true, token.last?.isNumber == true else { return nil }
                let prefix = token.reversed().drop(while: \.isNumber).reversed()
                return prefix.count >= 3 && prefix.contains(where: \.isLetter) ? String(prefix) : nil
            })
        }

        func match(_ text: String, title: Bool = false) -> Int {
            let other = Words(text)
            let overlap = tokens.intersection(other.tokens).count
            if overlap > 0 {
                if title && overlap == other.tokens.count { return 90 }
                return (title ? 55 : 32) + min(overlap, 5) * 4
            }
            if !families.isDisjoint(with: other.tokens) || !tokens.isDisjoint(with: other.families) { return title ? 45 : 16 }
            return families.isDisjoint(with: other.families) ? 0 : (title ? 16 : 6)
        }
    }
}
