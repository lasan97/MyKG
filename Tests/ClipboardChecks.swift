import AppKit

@main
enum ClipboardChecks {
    @MainActor
    static func main() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        func write(_ items: [NSPasteboardItem]) throws {
            board.clearContents()
            guard board.writeObjects(items) else { throw WorkspaceIssue("테스트용 클립보드에 접근할 수 없습니다.") }
        }
        let scroll = DraftTextView.scrollableTextView()
        let editor = scroll.documentView as! DraftTextView
        editor.isRichText = false
        editor.string = "가나다"
        editor.setSelectedRange(NSRange(location: 1, length: 1))
        var attached: [DraftAttachment] = []
        editor.attach = { attached.append(contentsOf: $0) }
        let plain = NSPasteboardItem()
        plain.setString("글", forType: .string)
        try write([plain])
        precondition(editor.readSelection(from: board))
        precondition(editor.string == "가글다" && attached.isEmpty)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let original = dir.appendingPathComponent("회의 자료.txt")
        try Data("자료".utf8).write(to: original)
        let file = NSPasteboardItem()
        file.setString(original.absoluteString, forType: .fileURL)
        file.setString(original.path, forType: .string)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0)!
        let png = bitmap.representation(using: .png, properties: [:])!
        let image = NSPasteboardItem()
        image.setData(png, forType: .png)
        image.setString("그림의 대체 텍스트", forType: .string)
        file.setData(png, forType: .png)
        try write([file, image])
        precondition(editor.readSelection(from: board))
        precondition(editor.string == "가글다" && attached.count == 2)
        precondition(attached[0].name == "회의 자료.txt" && attached[1].name.hasSuffix(".png"))
        board.clearContents()
        let files = AttachmentFiles(directory: dir.appendingPathComponent("attachments"))
        let noteID = UUID().uuidString
        let stored = try files.copy(attached, noteID: noteID)
        let bytes = try stored.map { try Data(contentsOf: files.url(for: $0, noteID: noteID)) }
        precondition(bytes == [Data("자료".utf8), png])
        let screenshot = NSPasteboardItem()
        screenshot.setData(bitmap.tiffRepresentation!, forType: .tiff)
        try write([screenshot])
        editor.setSelectedRange(NSRange(location: 0, length: 1))
        precondition(editor.readSelection(from: board))
        precondition(attached.count == 3 && editor.string == "가글다")
        precondition(editor.selectedRange() == NSRange(location: 0, length: 1))
        // This is a deterministic NSTextInputClient boundary check, not real IME evidence.
        editor.string = "앞뒤"
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        editor.setMarkedText("가", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(editor.hasMarkedText())
        let commandReturn = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                            timestamp: 0, windowNumber: 0, context: nil, characters: "\r",
                                            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        precondition(editor.performKeyEquivalent(with: commandReturn))
        precondition(!editor.hasMarkedText() && editor.string == "앞가뒤")
        precondition(attached.count == 3)
        print("본문 선택 영역 붙여넣기, Finder 파일·이미지 첨부와 클립보드 변경 후 저장 통과")
        print("합성 markedText의 Cmd-Return 조합 확정·본문 보존 통과 (실제 두벌식 검증과 구분)")
    }
}
