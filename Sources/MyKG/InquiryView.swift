import SwiftUI

struct InquiryView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var settings: ModelSettings

    let openSource: (String, [SourceReference]) -> Void
    var configureAI: (() -> Void)? = nil
    @State private var cancelled = false
    @State private var chosenConcept: String?

    private var isImpact: Bool { workspace.mode == .impact }
    private var ready: Bool {
        settings.isConfigured(.answer) && (!settings.usesReviewer || settings.isConfigured(.review))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            MemoHeading(title: "메모에 질문", subtitle: "답변의 근거를 원문 버전과 함께 확인하세요.")
            if !workspace.notes.contains(where: { !$0.text.isEmpty }) {
                ContentUnavailableView {
                    Label("질문에 사용할 메모가 필요합니다", systemImage: "text.bubble")
                } description: {
                    Text("AI는 메모 본문에서 답을 찾습니다. 회의 내용이나 궁금한 업무의 단서를 메모로 남겨 보세요.")
                } actions: {
                    Button("새 메모 쓰기") { workspace.select(nil) }.buttonStyle(.borderedProminent)
                    if !workspace.notes.isEmpty {
                        Button("보관함에서 본문 추가하기") { workspace.showArchive() }
                    }
                }
                .frame(maxWidth: .infinity).padding(.vertical, 26).notebookCard()
            } else {
                questionCard
                if !ready {
                    HStack(spacing: 12) {
                        Image(systemName: "sparkles").foregroundStyle(leaf).accessibilityHidden(true)
                        Text(settings.isConfigured(.answer)
                             ? "답변 근거 검토가 켜져 있습니다. 검토에 사용할 AI를 연결하거나 검토를 꺼 주세요."
                             : "질문에 답할 AI를 연결해 주세요.")
                            .font(.callout).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        settingsButton
                    }
                } else {
                    DisclosureGroup("질문에 사용할 AI · 저장된 업무 설정") {
                        VStack(alignment: .leading, spacing: 10) {
                            AIRouteSummary(settings: settings, role: .answer)
                            if settings.usesReviewer { AIRouteSummary(settings: settings, role: .review) }
                            else { Text("근거 검토 꺼짐").font(MemoStyle.metadata).foregroundStyle(.secondary) }
                            settingsButton
                        }.padding(.top, 6)
                    }.font(.callout)
                }
                results
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: workspace.question) { _, question in
            if question.trimmingCharacters(in: .whitespacesAndNewlines) != workspace.answeredQuestion { chosenConcept = nil }
        }
    }

    private var questionCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("질문 방식", selection: Binding(get: { workspace.mode }, set: { workspace.startMode($0) })) {
                Text("질문하기").tag(EntryMode.question)
                Text("변경 영향 살펴보기").tag(EntryMode.impact)
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
            HStack {
                Label(workspace.selected.map { "이 메모와 관련된 내용 · " + $0.sourcePreview } ?? "전체 메모에서 찾기",
                      systemImage: workspace.selection == nil ? "tray.full" : "doc.text")
                    .lineLimit(1)
                Spacer(minLength: 4)
                if workspace.selection != nil {
                    Button("전체 메모에서 찾기") { workspace.clearScope() }.buttonStyle(.link).fixedSize()
                }
            }.font(.callout).foregroundStyle(.secondary)
            Text(workspace.selection == nil ? "검색 범위 · 전체 메모 \(workspace.notes.count)건" : "검색 범위 · 선택 메모를 중심으로 관련 메모까지")
                .font(MemoStyle.metadata).foregroundStyle(.secondary).accessibilityIdentifier("inquiry.scope")
            ZStack(alignment: .topLeading) {
                TextEditor(text: $workspace.question)
                    .font(MemoStyle.body).scrollContentBackground(.hidden).padding(7)
                    .accessibilityLabel(isImpact ? "바꾸려는 내용" : "질문 내용")
                if workspace.question.isEmpty {
                    Text(isImpact ? "예: 납품일을 하루 늦추면 어떤 일정을 다시 확인해야 할까?" : "예: 지난 회의에서 견적서는 언제까지 보내기로 했지?")
                        .foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 8)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .frame(height: 102)
            .background(Color.secondary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.23)).allowsHitTesting(false) }
            HStack {
                if workspace.answering {
                    ProgressView().controlSize(.small)
                    Text("관련 메모에서 답을 찾고 있습니다…").font(.callout).foregroundStyle(.secondary)
                    Button("취소") { workspace.startMode(workspace.mode); cancelled = true }
                        .accessibilityIdentifier("inquiry.cancel")
                }
                Spacer()
                Button(isImpact ? "변경 영향 확인" : "답변 찾기") { ask() }
                    .buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("inquiry.ask")
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!ready || workspace.answering || workspace.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(18).notebookCard()
    }

    @ViewBuilder private var results: some View {
        if workspace.queryNeedsRefresh {
            MemoStatus(title: "자료가 바뀌었습니다 · 이전 답변 보존", icon: "arrow.clockwise", tone: .warning,
                       detail: "근거가 변경되었을 수 있습니다. 출처 열기는 당시 기록만 확인하며, 최신 답변은 직접 다시 조회해 주세요.")
            Button("현재 자료로 다시 질문") { ask(about: chosenConcept) }
                .disabled(!ready || workspace.answering || workspace.snapshotGeneration != workspace.dataGeneration)
                .accessibilityIdentifier("inquiry.refresh")
        } else if cancelled {
            MemoStatus(title: "답변 찾기를 취소했습니다", icon: "pause.circle", detail: "질문과 범위를 유지했습니다. 원할 때 다시 시도하세요.")
            Button("다시 시도") { ask(about: chosenConcept) }.disabled(!ready)
                .accessibilityIdentifier("inquiry.retry")
        } else if !workspace.answering, let error = workspace.errorMessage {
            MemoStatus(title: "답변을 찾지 못했습니다", icon: "exclamationmark.circle", tone: .failure, detail: error)
            HStack {
                Button("답변 다시 시도") { ask(about: chosenConcept) }.disabled(!ready)
                    .accessibilityIdentifier("inquiry.retry")
                settingsButton
            }
        }
        if !workspace.conceptChoices.isEmpty && workspace.question.trimmingCharacters(in: .whitespacesAndNewlines) == workspace.answeredQuestion {
            VStack(alignment: .leading, spacing: 10) {
                Text("어느 주제에 대해 물으셨나요?").font(.headline)
                ForEach(workspace.conceptChoices) { page in
                    Button { chosenConcept = page.id; ask(about: page.id) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(page.displayName).font(.headline)
                            Text("주제 ID · \(page.id)").font(MemoStyle.metadata).foregroundStyle(.secondary)
                        }
                    }.disabled(!ready).accessibilityIdentifier("inquiry.concept.\(page.id)")
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(18).notebookCard()
        }
        if let answer = workspace.answer {
            VStack(alignment: .leading, spacing: 14) {
                Text(workspace.answeredQuestion).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                if let session = workspace.querySession {
                    Text(session.selectedID.map { "이 답변의 범위 · 메모 \($0) 중심과 관련 메모" } ?? "이 답변의 범위 · 전체 메모")
                        .font(MemoStyle.metadata).foregroundStyle(.secondary)
                    if !session.conceptIDs.isEmpty {
                        Text("선택 주제 · " + session.conceptIDs.sorted().map { id in
                            let name = workspace.wikiPages.first { $0.id == id }?.displayName ?? "이전 주제"
                            return name + " [" + id.prefix(8) + "]"
                        }.joined(separator: ", "))
                            .font(MemoStyle.metadata).foregroundStyle(.secondary).textSelection(.enabled)
                            .help("주제 ID · " + session.conceptIDs.sorted().joined(separator: ", "))
                    }
                }
                if let summary = workspace.layaReviewSummary {
                    Label(summary, systemImage: "checkmark.circle").font(.callout).foregroundStyle(.secondary)
                }
                if answer.isEmpty {
                    Text("저장한 메모에서 답을 찾지 못했습니다. 업무명이나 날짜를 포함해 다시 물어보세요.")
                        .foregroundStyle(.secondary)
                }
                ForEach(Array((workspace.resolvedAnswer ?? []).enumerated()), id: \.offset) { index, resolved in
                    Divider()
                    Text(resolved.point.statement).font(MemoStyle.body).textSelection(.enabled)
                    Button { openSource("답변의 근거", resolved.sources) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Label(resolved.point.quote, systemImage: "text.quote").lineLimit(3)
                            Text("원문 위치 \(resolved.sources.count)개 · 버전 \(resolved.sources.first?.version ?? 0)")
                                .font(MemoStyle.metadata).foregroundStyle(.secondary)
                        }.multilineTextAlignment(.leading)
                    }.buttonStyle(.plain).foregroundStyle(leaf).accessibilityIdentifier("inquiry.source.\(index)")
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(18).notebookCard()
        }
    }

    private func ask(about conceptID: String? = nil) {
        cancelled = false
        workspace.errorMessage = nil
        workspace.ask(about: conceptID)
    }

    @ViewBuilder private var settingsButton: some View {
        if let configureAI { Button("AI 설정", action: configureAI) }
        else { SettingsLink { Text("AI 설정") } }
    }
}
