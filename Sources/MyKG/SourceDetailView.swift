import SwiftUI

struct SourceDetailView: View {
    @ObservedObject var workspace: Workspace
    let target: SourceDetailTarget
    @Environment(\.dismiss) private var dismiss
    @State private var selected = 0
    @State private var candidates: [SourceReference] = []

    var body: some View {
        VStack(alignment: .leading, spacing: MemoStyle.gap) {
            HStack {
                MemoHeading(title: "근거 원문", subtitle: target.title)
                Label("읽기 전용", systemImage: "lock").font(MemoStyle.metadata).fixedSize()
            }
            if candidates.count > 1 {
                Text("출처 위치 \(candidates.count)개 · 같은 문구도 각각 확인할 수 있습니다")
                    .font(MemoStyle.metadata).foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(candidates.enumerated()), id: \.offset) { index, reference in
                            Button {
                                selected = index
                                workspace.openSource(reference)
                            } label: {
                                HStack {
                                    Image(systemName: selected == index ? "checkmark.circle.fill" : "circle")
                                    Text("\(index + 1). " + address(reference)).multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                }.padding(8).contentShape(Rectangle())
                                    .background(selected == index ? leaf.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(.plain).accessibilityIdentifier("source.candidate.\(index)")
                        }
                    }
                }.frame(maxHeight: 106)
            }
            ScrollView {
                if let visit = workspace.sourceVisit {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(address(visit.reference)).font(MemoStyle.metadata).foregroundStyle(.secondary).textSelection(.enabled)
                        if let current = visit.revision?.currentVersion, current != visit.reference.version {
                            Text("보관함의 현재 버전은 \(current)입니다. 이 화면은 요청한 버전 \(visit.reference.version)을 유지합니다.")
                                .font(MemoStyle.metadata).foregroundStyle(.secondary)
                        }
                        if let range = visit.reference.range {
                            Text("인용 위치 UTF-16 · \(range.offset)..<\(range.offset + range.length)")
                                .font(MemoStyle.metadata).foregroundStyle(.secondary)
                        }
                        if let quote = visit.reference.quote {
                            Label(quote, systemImage: "text.quote").font(MemoStyle.body).textSelection(.enabled)
                                .padding(12).frame(maxWidth: .infinity, alignment: .leading).notebookCard()
                        }
                        MemoRevisionContent(visit: visit)
                        if case .unavailable = visit.status {
                            Button("원문 다시 불러오기") { workspace.openSource(visit.reference) }
                                .accessibilityIdentifier("source.retry")
                        }
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Text("닫으면 질문과 탐색하던 위치로 돌아갑니다.").font(MemoStyle.metadata).foregroundStyle(.secondary)
                Spacer()
                Button("닫고 돌아가기") { workspace.closeSource(); dismiss() }
                    .keyboardShortcut(.cancelAction).accessibilityIdentifier("source.close")
            }
        }
        .padding(MemoStyle.inset).frame(width: 600, height: 470).background(MemoStyle.canvas)
        .onAppear(perform: load)
    }

    private func load() {
        candidates = SourceReferences.unique(target.references.flatMap { reference -> [SourceReference] in
            // C already supplies exact candidates for answers. Only expand historical
            // quotes lacking a range, using that requested revision, never current notes.
            guard reference.range == nil, let quote = reference.quote else { return [reference] }
            let visit = workspace.openSource(reference)
            guard visit.status == .available, let revision = visit.revision, let text = revision.text else { return [reference] }
            var origins = [CitationPassage(location: .text, text: text)] + revision.clarifications.compactMap { item in
                item.answer.map { CitationPassage(location: .clarification(item.id), text: $0) }
            }
            if let location = reference.location { origins = origins.filter { $0.location == location } }
            let source = SourceContext(id: reference.noteID, text: text, relations: [], tasks: [], version: reference.version, citationOrigins: origins)
            let matches = EvidenceSearch.resolve([AnswerPoint(statement: quote, sourceID: reference.noteID, quote: quote)], sources: [source])
                .flatMap(\.sources).map { item -> SourceReference in
                    var item = item; item.itemID = reference.itemID; return item
                }
            return matches.isEmpty ? [reference] : matches
        })
        if let reference = candidates.first { workspace.openSource(reference) }
    }

    private func address(_ reference: SourceReference) -> String {
        let location: String
        switch reference.location {
        case .text: location = reference.range.map { "본문 · 위치 \($0.offset)" } ?? "본문"
        case .clarification(let id): location = "확인 답변 · \(id)"
        case nil: location = "원문과 확인 답변"
        }
        return "메모 \(reference.noteID) · 버전 \(reference.version) · \(location)"
    }
}

/// Bound long historical text to a native scrolling viewport. A single enormous
/// SwiftUI Text redraws all lines when a sheet appears, even outside its viewport.
struct SourceReadOnlyText: NSViewRepresentable, Equatable {
    let text: String
    let highlight: CitationRange?

    // SwiftUI must also distinguish literal bodies when the range is unchanged.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.highlight == rhs.highlight && lhs.text.utf16.elementsEqual(rhs.text.utf16)
    }

    func makeNSView(context: Context) -> SourceTextScrollView {
        let scroll = SourceTextScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 540, height: 240))
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 4, height: 6)
        view.setAccessibilityLabel("읽기 전용 역사 원문")
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: SourceTextScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, let storage = view.textStorage else { return }
        // Historical ranges address literal UTF-16 units, not canonical equivalence.
        let changedText = !view.string.utf16.elementsEqual(text.utf16)
        var range: NSRange?
        if let highlight, highlight.offset >= 0, highlight.length >= 0,
           highlight.offset <= text.utf16.count, highlight.length <= text.utf16.count - highlight.offset {
            range = NSRange(location: highlight.offset, length: highlight.length)
        }
        guard changedText || range != scroll.highlight else { return }
        storage.beginEditing()
        if changedText {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 6
            storage.setAttributedString(NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph
            ]))
        } else if let old = scroll.highlight {
            storage.removeAttribute(.backgroundColor, range: old)
        }
        if let range { storage.addAttribute(.backgroundColor, value: NSColor(leaf).withAlphaComponent(0.2), range: range) }
        storage.endEditing()
        scroll.highlight = range
        scroll.pendingReveal = range
        scroll.needsLayout = true
    }
}

/// A candidate change requests one reveal after AppKit has assigned the viewport
/// and text-container width. Ordinary updates and manual scrolling do not request it.
final class SourceTextScrollView: NSScrollView {
    var highlight: NSRange?
    var pendingReveal: NSRange?

    override func layout() {
        super.layout()
        guard let range = pendingReveal, window != nil, contentSize.width > 0,
              let view = documentView as? NSTextView, let layout = view.layoutManager,
              let container = view.textContainer else { return }
        // scrollRangeToVisible before final layout can use an estimated document
        // height. Resolve the layout and document extent before constraining scroll.
        layout.ensureLayout(for: container)
        view.sizeToFit()
        var rect = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: container)
        rect.origin.x += view.textContainerOrigin.x
        rect.origin.y += view.textContainerOrigin.y
        pendingReveal = nil
        // The native reader is inside a shorter SwiftUI scroll viewport. Reveal
        // the glyph through each clip, rather than only scrolling the inner text.
        var parent = view.superview
        while let ancestor = parent {
            if let clip = ancestor as? NSClipView {
                let target = clip.convert(rect, from: view).insetBy(dx: -2, dy: -2)
                var bounds = clip.bounds
                if target.minY < bounds.minY { bounds.origin.y = target.minY }
                else if target.maxY > bounds.maxY { bounds.origin.y = target.maxY - bounds.height }
                if target.minX < bounds.minX { bounds.origin.x = target.minX }
                else if target.maxX > bounds.maxX { bounds.origin.x = target.maxX - bounds.width }
                clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
                (clip.superview as? NSScrollView)?.reflectScrolledClipView(clip)
            }
            parent = ancestor.superview
        }
    }
}
