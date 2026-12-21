import Foundation

/// A presentation owns immutable addresses. Opening it never selects a current memo.
struct SourceDetailTarget: Identifiable {
    let id = UUID()
    let title: String
    let references: [SourceReference]
}

enum SourceReferences {
    static func literal(note: Note, version: Int, quote: String, itemID: String? = nil) -> [SourceReference] {
        let fallback = SourceReference(noteID: note.id, version: version, quote: quote, itemID: itemID)
        guard note.version == version else { return [fallback] }
        let source = SourceContext(id: note.id, text: note.text, relations: [], tasks: [], version: version,
                                  citationOrigins: [CitationPassage(location: .text, text: note.text)] + note.clarifications.compactMap { item in
            item.answer.map { CitationPassage(location: .clarification(item.id), text: $0) }
        })
        let point = AnswerPoint(statement: quote, sourceID: note.id, quote: quote)
        let resolved = EvidenceSearch.resolve([point], sources: [source]).flatMap(\.sources)
        return resolved.isEmpty ? [fallback] : resolved.map {
            var reference = $0; reference.itemID = itemID; return reference
        }
    }

    static func prior(_ source: PriorFactEvidence, notes: [String: Note]) -> [SourceReference] {
        if let note = notes[source.noteID] {
            return literal(note: note, version: source.version, quote: source.quote, itemID: source.factID)
        }
        return [SourceReference(noteID: source.noteID, version: source.version, quote: source.quote, itemID: source.factID)]
    }

    static func unique(_ references: [SourceReference]) -> [SourceReference] {
        var seen = Set<SourceReference>()
        return references.filter { seen.insert($0).inserted }
    }
}
