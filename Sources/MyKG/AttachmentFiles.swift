import Foundation

enum DraftAttachment: Identifiable, Sendable {
    case file(URL)
    case image(id: UUID, data: Data, fileExtension: String)

    var id: String {
        switch self {
        case .file(let url): return url.absoluteString
        case .image(let id, _, _): return id.uuidString
        }
    }

    var name: String {
        switch self {
        case .file(let url): return url.lastPathComponent
        case .image(let id, _, let ext): return "붙여넣은 이미지-\(id.uuidString.prefix(8)).\(ext)"
        }
    }

    var sourceDescription: String {
        if case .file(let url) = self { return url.path }
        return name
    }

    fileprivate func write(to destination: URL) throws {
        switch self {
        case .file(let source):
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            let resolved = source.resolvingSymlinksInPath()
            guard source.isFileURL, try resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw WorkspaceIssue("‘\(name)’은 첨부할 수 있는 파일이 아닙니다.")
            }
            try FileManager.default.copyItem(at: resolved, to: destination)
        case .image(_, let data, _):
            try data.write(to: destination)
        }
    }
}

struct AttachmentFiles: Sendable {
    let directory: URL

    func url(for attachment: NoteAttachment, noteID: String) -> URL {
        directory.appendingPathComponent(noteID, isDirectory: true)
            .appendingPathComponent(attachment.id, isDirectory: true)
            .appendingPathComponent(attachment.name, isDirectory: false)
    }

    func copy(_ sources: [DraftAttachment], noteID: String) throws -> [NoteAttachment] {
        let manager = FileManager.default
        let folder = directory.appendingPathComponent(noteID, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            return try sources.map { source in
                let attachment = NoteAttachment(id: UUID().uuidString, name: source.name)
                let destination = url(for: attachment, noteID: noteID)
                try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: false)
                try source.write(to: destination)
                return attachment
            }
        } catch {
            try? manager.removeItem(at: folder)
            throw error
        }
    }

    func discard(noteID: String) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(noteID, isDirectory: true))
    }
}
