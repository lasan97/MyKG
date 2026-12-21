import AppKit
import SwiftUI
import UniformTypeIdentifiers

final class DraftEditorSession {
    var selection = NSRange(location: 0, length: 0)
    var scroll = NSPoint.zero
}

final class DraftTextView: NSTextView {
    var attach: (([DraftAttachment]) -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 36, event.modifierFlags.contains(.command), hasMarkedText() {
            unmarkText()
            didChangeText()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
    var focusRequest: Int? {
        didSet {
            if focusRequest != oldValue { focusAfterLayout() }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if focusRequest != nil, window != nil { focusAfterLayout() }
    }

    private func focusAfterLayout() {
        // Sidebar selection finishes moving focus after SwiftUI updates this editor.
        DispatchQueue.main.async { [weak self] in
            guard let self, isEditable, let window, window.attachedSheet == nil,
                  window.firstResponder !== self else { return }
            window.makeFirstResponder(self)
        }
    }

    private static let imageTypes: [UTType] = [.png, .jpeg, .gif, .heic, .heif, .webP, .tiff, .bmp]
    private static let attachmentTypes: [NSPasteboard.PasteboardType] = [.fileURL] + imageTypes.map {
        NSPasteboard.PasteboardType($0.identifier)
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        Self.attachmentTypes + super.readablePasteboardTypes
    }

    override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard isEditable, let attach, Self.attachmentTypes.contains(type) else {
            return super.readSelection(from: board, type: type)
        }
        var attachments: [DraftAttachment] = []
        var text: [String] = []
        for item in board.pasteboardItems ?? [] {
            if let file = Self.attachment(from: item) {
                attachments.append(file)
            } else if let string = item.string(forType: .string) {
                text.append(string)
            }
        }
        guard !attachments.isEmpty else { return super.readSelection(from: board, type: type) }
        attach(attachments)
        if !text.isEmpty {
            insertText(text.joined(separator: "\n"), replacementRange: selectedRange())
        }
        return true
    }

    private static func attachment(from item: NSPasteboardItem) -> DraftAttachment? {
        // Finder can offer a filename and an image preview for the same file.
        if let value = item.string(forType: .fileURL), let url = URL(string: value), url.isFileURL {
            return .file(url)
        }
        for format in imageTypes {
            let type = NSPasteboard.PasteboardType(format.identifier)
            if item.types.contains(type), let data = item.data(forType: type), !data.isEmpty,
               let ext = format.preferredFilenameExtension {
                return .image(id: UUID(), data: data, fileExtension: ext)
            }
        }
        return nil
    }
}

struct DraftEditor: NSViewRepresentable {
    @Binding var text: String
    let hint: String
    let focusRequest: Int
    let attach: ([DraftAttachment]) -> Void
    var session: DraftEditorSession? = nil

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = DraftTextView.scrollableTextView()
        let editor = scroll.documentView as! DraftTextView
        scroll.drawsBackground = false
        editor.drawsBackground = false
        editor.isRichText = false
        editor.allowsUndo = true
        editor.font = .systemFont(ofSize: 15)
        editor.textContainerInset = NSSize(width: 2, height: 4)
        editor.textColor = .labelColor
        editor.insertionPointColor = .controlAccentColor
        editor.setAccessibilityLabel(hint)
        editor.delegate = context.coordinator
        editor.string = text
        if let session {
            editor.setSelectedRange(NSRange(location: min(session.selection.location, (text as NSString).length), length: 0))
            if NSMaxRange(session.selection) <= (text as NSString).length { editor.setSelectedRange(session.selection) }
            scroll.contentView.scroll(to: session.scroll)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let editor = scroll.documentView as! DraftTextView
        context.coordinator.text = $text
        context.coordinator.session = session
        editor.attach = attach
        editor.isEditable = context.environment.isEnabled
        if editor.string != text && !editor.hasMarkedText() { editor.string = text }
        editor.focusRequest = focusRequest
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, session: session) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var session: DraftEditorSession?
        init(text: Binding<String>, session: DraftEditorSession?) { self.text = text; self.session = session }

        func textDidChange(_ notification: Notification) {
            if let editor = notification.object as? NSTextView { text.wrappedValue = editor.string }
        }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            session?.selection = editor.selectedRange()
            session?.scroll = editor.enclosingScrollView?.contentView.bounds.origin ?? .zero
        }
    }
}
