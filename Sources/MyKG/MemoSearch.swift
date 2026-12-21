import Foundation

struct MemoHit: Identifiable {
    let note: Note
    var excerpt: String?
    var filename: String?
    var id: String { note.id }
}

struct MemoSearch {
    let choices: [WikiPage]
    let topics: [WikiPage]
    let memos: [MemoHit]

    init(query: String, notes: [Note], pages: [WikiPage], selectedTopic: String? = nil) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            choices = []
            topics = []
            memos = notes.map { MemoHit(note: $0) }
            return
        }
        let scope = WikiRetrieval.scope(query: term, preferredIDs: selectedTopic.map { [$0] } ?? [], pages: pages)
        choices = scope.ambiguous
        let candidates = scope.excluded.isEmpty ? pages : WikiRetrieval.filteredPages(pages, excluding: scope.excluded)
        let notesByID = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })
        var previews: [String: (text: String, rank: Int)] = [:]
        var matches: [(page: WikiPage, rank: Int)] = []
        for page in candidates where choices.isEmpty {
            if Task.isCancelled { break }
            let names = page.searchNames + [page.displayName]
            let exact = scope.resolved.contains(page.id) || names.contains { $0.localizedCaseInsensitiveCompare(term) == .orderedSame }
            let named = exact || names.contains { $0.localizedStandardContains(term) }
            let rank = exact ? 2 : (named ? 1 : 0)
            var found = false
            func include(_ text: String, noteID: String, version: Int, priority: Int) {
                guard notesByID[noteID]?.version == version else { return }
                found = true
                if priority > (previews[noteID]?.rank ?? -1) { previews[noteID] = (text, priority) }
            }
            for passage in page.passages {
                let literal = passage.text.localizedStandardContains(term)
                guard named || literal else { continue }
                // Prefer a description of the work over a sentence that only explains an alias.
                let priority = passage.alias == nil ? 2 + rank + (literal ? 1 : 0) : 0
                for (id, version) in zip(passage.noteIDs, passage.versions) {
                    include(passage.text, noteID: id, version: version, priority: priority)
                }
            }
            for claim in page.claims {
                let path = [claim.subject, claim.relation, claim.object]
                let literal = (path + [claim.statement]).contains { $0.localizedStandardContains(term) }
                guard named || literal else { continue }
                for source in claim.sources {
                    let fact = notesByID[source.noteID]?.facts.first { $0.id == source.factID }
                    let excerpt = fact?.evidence ?? (claim.statement.isEmpty ? path.joined(separator: " → ") : claim.statement)
                    include(excerpt, noteID: source.noteID, version: source.version, priority: 2 + rank + (literal ? 1 : 0))
                }
            }
            if found { matches.append((page, rank)) }
        }
        let exactTopics = matches.filter { $0.rank == 2 }
        let displayed = exactTopics.isEmpty ? matches : exactTopics
        topics = displayed.sorted {
            if $0.rank != $1.rank { return $0.rank > $1.rank }
            return ($0.page.displayName, $0.page.id) < ($1.page.displayName, $1.page.id)
        }.map(\.page)
        // A topic chosen by the user requires a source for that meaning. An ordinary text
        // search still finds unfinished notes and attachments, including those named with an alias.
        let excludedNotes = Set(pages.filter { scope.excluded.contains($0.id) }.flatMap { page in
            page.passages.flatMap(\.noteIDs) + page.claims.flatMap(\.sources).map(\.noteID)
        })
        memos = notes.compactMap { note in
            guard !Task.isCancelled else { return nil }
            let searchesOriginal = selectedTopic == nil && !excludedNotes.contains(note.id)
            let body = searchesOriginal ? Self.snippet(in: note.text, matching: term) : nil
            let file = searchesOriginal ? note.attachments.first { $0.name.localizedStandardContains(term) } : nil
            let excerpt = previews[note.id]?.text ?? body
            guard excerpt != nil || file != nil else { return nil }
            return MemoHit(note: note, excerpt: excerpt, filename: file?.name)
        }
    }

    private static func snippet(in text: String, matching term: String) -> String? {
        guard let match = text.localizedStandardRange(of: term) else { return nil }
        let before = text[..<match.lowerBound].suffix(45)
        let start = before.lastIndex(where: \.isNewline).map { text.index(after: $0) } ?? before.startIndex
        let after = text[match.upperBound...].prefix(100)
        let end = after.firstIndex(where: \.isNewline) ?? after.endIndex
        return String(text[start..<end])
    }
}
