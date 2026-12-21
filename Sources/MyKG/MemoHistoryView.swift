import SwiftUI

struct MemoHistoryTarget: Identifiable {
    let noteID: String
    var reference: SourceReference? = nil
    var id: String { noteID }
}

struct MemoHistoryView: View {
    @ObservedObject var workspace: Workspace
    let target: MemoHistoryTarget
    let versionsForNote: (String) throws -> [Int]
    @Environment(\.dismiss) private var dismiss
    @State private var versions: [Int] = []
    @State private var loadError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("원문 버전 이력", systemImage: "clock.arrow.circlepath").font(.title2.bold())
                Spacer()
                Label("읽기 전용", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
            }
            Text("예전 원문은 당시 기록입니다. 현재 유효한 내용인지는 최신 원문과 정정 이력을 함께 확인하세요.")
                .font(.callout).foregroundStyle(.secondary)
            if let loadError {
                MemoStatus(title: "버전 목록을 불러오지 못했습니다", icon: "exclamationmark.circle", tone: .failure, detail: loadError)
                Button("버전 목록 다시 불러오기", action: load)
            } else if versions.isEmpty {
                MemoStatus(title: "보관된 버전이 없습니다", icon: "tray", detail: "이 메모 ID의 이력을 찾을 수 없습니다.")
            } else {
                HStack {
                    Text("원문 버전").font(.headline)
                    Picker("원문 버전", selection: Binding(get: { workspace.sourceVisit?.reference.version ?? versions[0] }, set: open)) {
                        ForEach(versions, id: \.self) { version in Text("버전 \(version)").tag(version) }
                        if let requested = workspace.sourceVisit?.reference.version, !versions.contains(requested) {
                            Text("요청한 버전 \(requested) · 없음").tag(requested)
                        }
                    }.labelsHidden().frame(width: 150)
                    Spacer()
                }
            }
            ScrollView {
                if let visit = workspace.sourceVisit {
                    MemoRevisionContent(visit: visit)
                    if case .unavailable = visit.status {
                        Button("이 버전 다시 불러오기") { workspace.openSource(visit.reference) }
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Spacer()
                Button("닫기") { workspace.closeSource(); dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22).frame(width: 600, height: 450).background(MemoStyle.canvas)
        .onAppear(perform: load)
        .onDisappear { workspace.closeSource() }
    }

    private func load() {
        workspace.closeSource()
        do {
            versions = try versionsForNote(target.noteID)
            loadError = nil
            if let reference = target.reference { workspace.openSource(reference) }
            else if let version = versions.first { open(version) }
        } catch { loadError = error.localizedDescription }
    }

    private func open(_ version: Int) {
        workspace.openSource(SourceReference(noteID: target.noteID, version: version, location: .text))
    }
}

struct MemoRevisionContent: View {
    let visit: SourceVisit
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch visit.status {
            case .available:
                MemoStatus(title: "버전 \(visit.reference.version) · 읽기 전용 원문", icon: "doc.text.magnifyingglass",
                           detail: "이 역사 주소의 원문을 확인했습니다. 현재 주장의 유효성을 뜻하지 않습니다.")
            case .missingVersion:
                MemoStatus(title: "요청한 버전이 없습니다", icon: "doc.questionmark", tone: .warning,
                           detail: "버전 \(visit.reference.version)을 찾을 수 없어 다른 버전으로 대체하지 않았습니다.")
            case .sourceMismatch:
                MemoStatus(title: "인용 위치가 원문과 일치하지 않습니다", icon: "exclamationmark.triangle", tone: .warning,
                           detail: "해당 버전의 전체 원문을 아래에서 확인하세요.")
            case .unavailable(let message):
                MemoStatus(title: "원문을 불러오지 못했습니다", icon: "exclamationmark.circle", tone: .failure, detail: message)
            }
            if let revision = visit.revision, let text = revision.text {
                sourceText(text, at: .text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(revision.clarifications) { item in
                    if let answer = item.answer {
                        Divider()
                        Text("당시 확인 답변 · " + item.question).font(.headline)
                        sourceText(answer, at: .clarification(item.id))
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func sourceText(_ text: String, at location: SourceLocation) -> some View {
        if text.utf16.count > 4000 {
            Text("긴 원문 · 아래 영역에서 끝까지 스크롤할 수 있습니다.").font(MemoStyle.metadata).foregroundStyle(.secondary)
            SourceReadOnlyText(text: text, highlight: visit.status == .available && visit.reference.location == location ? visit.reference.range : nil)
                .frame(height: 240)
        } else {
            Text(highlighted(text, at: location)).font(MemoStyle.body).lineSpacing(6).textSelection(.enabled)
        }
    }

    private func highlighted(_ text: String, at location: SourceLocation) -> AttributedString {
        var result = AttributedString(text)
        guard visit.status == .available, visit.reference.location == location,
              let range = visit.reference.range, range.offset >= 0, range.length >= 0,
              let stringRange = Range(NSRange(location: range.offset, length: range.length), in: text),
              let start = AttributedString.Index(stringRange.lowerBound, within: result),
              let end = AttributedString.Index(stringRange.upperBound, within: result) else { return result }
        result[start..<end].backgroundColor = leaf.opacity(0.18)
        result[start..<end].font = MemoStyle.body.bold()
        return result
    }
}
