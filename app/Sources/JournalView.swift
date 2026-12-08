import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct JournalView: View {
    @EnvironmentObject private var recorder: RecorderModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var query = ""
    @State private var selection: UUID?
    @State private var selectedMeetings: Set<UUID> = []
    @State private var removal: Set<UUID> = []
    @State private var contextEditor: Meeting?
    @State private var contextAction: JournalContextAction?
    @State private var sidebar: Sidebar? = .all
    @State private var status: StateFilter = .all
    @State private var date: JournalDateFilter = .all
    @State private var from = Date.now
    @State private var through = Date.now
    @State private var visibility = NavigationSplitViewVisibility.all
    @State private var editingCategory: CategoryChoice?
    @State private var removingCategory: JournalCategory?
    @State private var showsImport = false
    @State private var filters = false
    @State private var error: String?
    @State private var acceptedSelection: UUID?
    @State private var notificationMode: TranscriptionMode?
    @State private var notificationMeeting: UUID?
    @State private var showsCleanup = false
    @State private var fallbackPrompt = false
    @State private var lastOffered: [UUID] = []

    private enum Sidebar: Hashable { case all, uncategorized, category(UUID) }
    private enum StateFilter: String, CaseIterable, Identifiable {
        case all = "Все", ready = "Готово", processing = "В обработке", attention = "Требует внимания"
        var id: Self { self }
    }
    private struct CategoryChoice: Identifiable {
        let id = UUID()
        let parent: UUID?
        let category: JournalCategory?
    }

    private func hits(_ meeting: Meeting) -> [JournalHit] {
        JournalSearch.hits(query, in: meeting, category: recorder.categories.path(of: meeting.categoryID))
    }

    private var visibleMeetings: [Meeting] {
        recorder.meetings.filter { meeting in
            let path = recorder.categories.ancestry(of: meeting.categoryID)
            switch sidebar ?? .all {
            case .all: break
            case .uncategorized: if !path.isEmpty { return false }
            case .category(let id): if !path.contains(where: { $0.id == id }) { return false }
            }
            guard date.includes(meeting.date, from: from, through: through) else { return false }
            let working = meeting.status == .processing || recorder.active?.meetingID == meeting.id || recorder.queue.contains { $0.meetingID == meeting.id }
            let ready = meeting.fastVersions.preferred != nil || meeting.detailedVersions.preferred != nil
            let hasIssue = recorder.fastErrors[meeting.id] != nil || recorder.detailedErrors[meeting.id] != nil
            switch status {
            case .all: break
            case .ready: if !ready { return false }
            case .processing: if !working { return false }
            case .attention: if working || (ready && !hasIssue && meeting.status != .interrupted) { return false }
            }
            return query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !hits(meeting).isEmpty
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            sidebarView
        } content: {
            results
        } detail: {
            if let meeting = recorder.meetings.first(where: { $0.id == acceptedSelection }) {
                MeetingDetail(meeting: meeting, hits: hits(meeting), query: query,
                              initialMode: notificationMeeting == meeting.id ? notificationMode : nil,
                              contextAction: contextAction?.meetingID == meeting.id ? contextAction : nil,
                              clearContextAction: { id in if contextAction?.id == id { contextAction = nil } })
                    .id(meeting.id)
            } else {
                ContentUnavailableView("Выберите встречу", systemImage: "text.bubble")
            }
        }
        .sheet(item: $contextEditor) { MeetingEditor(meeting: $0) }
        .confirmationDialog("Удалить выбранные встречи?", isPresented: Binding(
            get: { !removal.isEmpty }, set: { if !$0 { removal = [] } }
        ), presenting: removal) { ids in
            Button("Удалить только аудио", role: .destructive) { removeSelected(ids, audioOnly: true) }
            Button("Удалить встречи целиком", role: .destructive) { removeSelected(ids, audioOnly: false) }
        } message: { ids in
            Text("Выбрано встреч: \(ids.count). Удалённое будет перемещено в Корзину.")
        }
        .background(JournalWindowGuard { recorder.confirmMemoExit() })
        .onAppear {
            query = ""
            sidebar = .all
            status = .all
            date = .all
            notificationMode = recorder.requestedMode
            notificationMeeting = notificationMode == nil ? nil : recorder.selectedMeetingID
            recorder.requestedMode = nil
            let first = notificationMeeting ?? recorder.meetings.first?.id
            acceptedSelection = first
            selection = first
            selectedMeetings = Set([first].compactMap { $0 })
            offerFallback(recorder.pendingFallback)
        }
        .onChange(of: visibleMeetings.map(\.id)) { _, visible in
            selectedMeetings.formIntersection(visible)
            if let selection, visible.contains(selection) { return }
            if recorder.editGuard == nil { selection = visible.first }
        }
        .onChange(of: selection) { _, next in
            guard next != acceptedSelection else { return }
            if recorder.confirmMemoExit() {
                acceptedSelection = next
                if let next, !selectedMeetings.contains(next) { selectedMeetings = [next] }
            } else {
                selection = acceptedSelection
                selectedMeetings = Set([acceptedSelection].compactMap { $0 })
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .journalWidth)) {
            visibility = ($0.object as? Bool == true) ? .detailOnly : .all
        }
        .onChange(of: recorder.selectedMeetingID) { _, id in navigate(to: id) }
        .onChange(of: recorder.journalRequest) { _, _ in
            notificationMode = recorder.requestedMode
            notificationMeeting = recorder.selectedMeetingID
            recorder.requestedMode = nil
            navigate(to: recorder.selectedMeetingID)
        }
        .onChange(of: recorder.pendingFallback) { _, pending in offerFallback(pending) }
        .confirmationDialog("Перенести записи из стандартной папки?", isPresented: $fallbackPrompt, titleVisibility: .visible) {
            Button("Перенести") {
                Task { do { try await recorder.transferFallback() } catch { self.error = error.localizedDescription } }
            }
            Button("Позже", role: .cancel) { }
        } message: { Text("Встречи: \(recorder.pendingFallback.count).") }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { recorder.refreshStorage() }
        }
        .sheet(item: $editingCategory) {
            CategoryManager(suggestedParent: $0.parent, category: $0.category)
        }
        .sheet(isPresented: $showsCleanup) { JournalCleanup() }
        .fileImporter(isPresented: $showsImport, allowedContentTypes: [.audio, .zip]) { result in
            Task { do { try await recorder.importAudio(from: result.get()) } catch { self.error = error.localizedDescription } }
        }
        .alert("Не удалось выполнить действие", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) { Button("ОК") { error = nil } } message: { Text(error ?? "") }
        .confirmationDialog("Удалить категорию?", isPresented: Binding(
            get: { removingCategory != nil }, set: { if !$0 { removingCategory = nil } }
        ), titleVisibility: .visible, presenting: removingCategory) { category in
            Button("Удалить", role: .destructive) {
                do {
                    try recorder.removeCategory(id: category.id)
                    if sidebar == .category(category.id) { sidebar = .all }
                } catch { self.error = error.localizedDescription }
            }
        } message: { category in
            Text("\(recorder.meetings.filter { $0.categoryID == category.id }.count) встреч перейдут в «Без категории».")
        }
    }

    private func offerFallback(_ pending: [UUID]) {
        guard !pending.isEmpty, Set(lastOffered) != Set(pending) else { return }
        lastOffered = pending
        fallbackPrompt = true
    }

    private func navigate(to id: UUID?) {
        guard let id, recorder.confirmMemoExit() else { return }
        query = ""
        sidebar = .all
        date = .all
        status = .all
        acceptedSelection = id
        selection = id
    }

    private var sidebarView: some View {
        List(selection: $sidebar) {
            Section("Журнал") {
                Label("Все встречи", systemImage: "tray.full").tag(Sidebar.all)
                Label("Без категории", systemImage: "folder").tag(Sidebar.uncategorized)
            }
            Section("Категории") {
                OutlineGroup(recorder.categories.branches(), children: \.children) { node in
                    Label(node.category.name, systemImage: "folder")
                        .tag(Sidebar.category(node.id))
                        .contextMenu {
                            Button("Переименовать") { editingCategory = CategoryChoice(parent: nil, category: node.category) }
                            Button("Переместить") { editingCategory = CategoryChoice(parent: nil, category: node.category) }
                            Button("Добавить подкатегорию") { editingCategory = CategoryChoice(parent: node.id, category: nil) }
                            Button("Удалить", role: .destructive) { removingCategory = node.category }
                        }
                }
                Button("Управлять категориями", systemImage: "folder.badge.plus") {
                    editingCategory = CategoryChoice(parent: nil, category: nil)
                }.buttonStyle(.borderless)
            }
        }.navigationSplitViewColumnWidth(min: 170, ideal: 200)
    }

    private func removeSelected(_ ids: Set<UUID>, audioOnly: Bool) {
        let meetings = visibleMeetings.filter { ids.contains($0.id) }
        var failures: [String] = []
        for meeting in meetings where !audioOnly || meeting.hasAudio {
            do { try recorder.remove(meeting.id, audioOnly: audioOnly, permanently: false) }
            catch { failures.append("\(meeting.title) — \(error.localizedDescription)") }
        }
        if !failures.isEmpty { error = failures.joined(separator: "\n") }
    }

    private var results: some View {
        VStack(spacing: 0) {
            if date != .all || status != .all {
                HStack {
                    if date != .all { Button(date.rawValue + "  ×") { date = .all } }
                    if status != .all { Button(status.rawValue + "  ×") { status = .all } }
                    Spacer()
                }.padding(8).buttonStyle(.bordered)
            }
            List(visibleMeetings, selection: $selectedMeetings) { meeting in
                row(meeting).tag(meeting.id)
            }
            .onChange(of: selectedMeetings) { _, ids in
                if !ids.contains(where: { $0 == selection }) {
                    selection = visibleMeetings.first(where: { ids.contains($0.id) })?.id
                }
            }
            .contextMenu(forSelectionType: UUID.self) { ids in
                if ids.count == 1, let meeting = recorder.meetings.first(where: { ids.contains($0.id) }) {
                    Button("Редактировать встречу") { if recorder.confirmMemoExit() { contextEditor = meeting } }
                    meetingActions(meeting, hasTranscript: meeting.fastVersions.preferred != nil || meeting.detailedVersions.preferred != nil) { action in
                        if acceptedSelection != meeting.id {
                            guard recorder.confirmMemoExit() else { return }
                            acceptedSelection = meeting.id
                            selection = meeting.id
                            selectedMeetings = [meeting.id]
                        }
                        contextAction = JournalContextAction(meetingID: meeting.id, action: action)
                    }
                }
                if !ids.isEmpty {
                    Button("Удалить…", role: .destructive) {
                        if recorder.confirmMemoExit() { removal = ids }
                    }
                }
            }
            .overlay {
                if visibleMeetings.isEmpty { ContentUnavailableView("Встречи не найдены", systemImage: "tray") }
            }
        }
        .searchable(text: $query, prompt: "Мемо, расшифровка, название или #метка")
        .navigationTitle("Журнал")
        .navigationSplitViewColumnWidth(min: 280, ideal: 340)
        .toolbar {
            Button("Импорт аудио", systemImage: "square.and.arrow.down") { showsImport = true }
                .disabled(recorder.isImporting || recorder.isMigrating)
            Button("Фильтры", systemImage: "line.3.horizontal.decrease.circle") { filters.toggle() }
                .popover(isPresented: $filters) {
                    Form {
                        Picker("Дата", selection: $date) {
                            ForEach(JournalDateFilter.allCases) { Text($0.rawValue).tag($0) }
                        }
                        if date == .custom {
                            DatePicker("С", selection: $from, displayedComponents: .date)
                            DatePicker("По", selection: $through, displayedComponents: .date)
                        }
                        Picker("Состояние", selection: $status) {
                            ForEach(StateFilter.allCases) { Text($0.rawValue).tag($0) }
                        }
                    }.padding(16).frame(width: 290)
                }
            Button("Очистить аудио", systemImage: "trash") { showsCleanup = true }
        }
    }

    private func row(_ meeting: Meeting) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(meeting.title).font(.headline).lineLimit(1)
            HStack {
                Text(meeting.date, format: .dateTime.day().month(.abbreviated).hour().minute())
                    .layoutPriority(2)
                Text(meeting.duration.clockText).monospacedDigit().layoutPriority(2)
                ForEach(meeting.tags.prefix(2), id: \.self) { Text("#" + $0).lineLimit(1) }
                if meeting.tags.count > 2 { Text("+\(meeting.tags.count - 2)") }
                if let hit = hits(meeting).first { Text(hit.source.label).lineLimit(1) }
                Spacer(minLength: 0)
                if recorder.active?.meetingID == meeting.id || recorder.queue.contains(where: { $0.meetingID == meeting.id }) {
                    Image(systemName: "waveform").accessibilityLabel("В обработке")
                } else if meeting.status == .ready {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                } else if meeting.status == .failed || meeting.status == .interrupted {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                }
            }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }.padding(.vertical, 5)
    }
}

private enum MeetingAction {
    case memoPrompt, transcribe(TranscriptionMode), language(TranscriptionLanguage)
    case version(TranscriptionMode, TranscriptEdition), edit, export(Bool), audio(Bool), protect
}

private struct JournalContextAction {
    let id = UUID()
    let meetingID: UUID
    let action: MeetingAction
}

@MainActor @ViewBuilder
private func meetingActions(_ meeting: Meeting, hasTranscript: Bool,
                            perform: @escaping @MainActor (MeetingAction) -> Void) -> some View {
    Button("Промпт и язык мемо…") { perform(.memoPrompt) }
    if meeting.hasAudio {
        Button("Запустить быструю") { perform(.transcribe(.fast)) }
        Button("Запустить подробную") { perform(.transcribe(.detailed)) }
        Menu("Опции расшифровки · Язык") {
            ForEach(TranscriptionLanguage.allCases) { option in
                Button(option.title) { perform(.language(option)) }
            }
        }
    }
    if hasTranscript {
        Menu("Версия текста") {
            ForEach(TranscriptionMode.allCases) { mode in
                ForEach(TranscriptEdition.allCases) { edition in
                    if meeting.revisions(mode)[edition] != nil {
                        Button("\(mode.label) · \(edition.label)") { perform(.version(mode, edition)) }
                    }
                }
            }
        }
        Button("Редактировать текст") { perform(.edit) }
        Button("Экспорт Markdown") { perform(.export(false)) }
        Button("Экспорт Markdown для мемо") { perform(.export(true)) }
    }
    if meeting.hasAudio {
        Divider()
        Button("Смешанный WAV") { perform(.audio(false)) }
        Button("Исходные дорожки для тестов (.zip)") { perform(.audio(true)) }
        Button(meeting.protectedAudio ? "Снять отметку «Хранить аудио»" : "Хранить аудио") { perform(.protect) }
    }
}

private struct MeetingDetail: View {
    let meeting: Meeting
    let hits: [JournalHit]
    let query: String
    let initialMode: TranscriptionMode?
    let contextAction: JournalContextAction?
    let clearContextAction: (UUID) -> Void
    @EnvironmentObject private var recorder: RecorderModel
    @StateObject private var playback = MeetingPlaybackModel()
    @State private var mode: TranscriptionMode = .fast
    @State private var edition: TranscriptEdition = .current
    @State private var expanded = false
    @State private var fullWidth = false
    @State private var memoExpanded = false
    @State private var memoViewport: CGFloat = 0
    @State private var showsMemoPrompt = false
    @State private var index = 0
    @State private var showsInfo = false
    @State private var showsTranscriptEditor = false
    @State private var showsDetailedModelSetup = false
    @State private var editText = ""
    @State private var document: TranscriptMarkdownDocument?
    @State private var filename = ""
    @State private var showsExport = false
    @State private var error: String?
    @State private var feedback: String?
    @State private var exportingAudio = false
    @State private var deletion: Deletion?

    private enum Deletion: String, Identifiable {
        case audio = "Удалить аудио", meeting = "Удалить встречу целиком"
        var id: Self { self }
    }

    private var text: String { meeting.revisions(mode)[edition] ?? "" }
    private var hit: JournalHit? { hits.indices.contains(index) ? hits[index] : nil }
    private var export: TranscriptExport? {
        guard !text.isEmpty else { return nil }
        return TranscriptExport(title: meeting.title, date: meeting.date,
                                version: "\(mode.label) · \(edition.label.lowercased())", transcript: text,
                                memoPrompt: MemoPrompt.effective(in: meeting.recordingDirectory))
    }

    var body: some View {
        VStack(spacing: 0) {
            if let directory = meeting.recordingDirectory, meeting.hasAudio {
                MeetingPlayer(playback: playback, directory: directory, duration: meeting.duration)
                    .padding(.horizontal, 16).padding(.vertical, 8)
            } else {
                Label(meeting.audioRemoved ? "Аудио удалено" : "Аудио недоступно", systemImage: "speaker.slash").foregroundStyle(.secondary).padding(8)
            }
            if !hits.isEmpty {
                HStack {
                    Button("Предыдущее совпадение", systemImage: "chevron.up") { index = (index + hits.count - 1) % hits.count }
                    Text("\(index + 1) из \(hits.count)").monospacedDigit()
                    Button("Следующее совпадение", systemImage: "chevron.down") { index = (index + 1) % hits.count }
                }.labelStyle(.iconOnly)
            }
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if !memoExpanded { header.id("header") }
                        MeetingMemoPanel(meeting: meeting, hit: memoHit, expanded: $memoExpanded, availableHeight: memoViewport).id("memo")
                        if !memoExpanded { transcriptBlock.id("transcript") }
                    }
                    .padding(24).frame(maxWidth: .infinity, alignment: .leading)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { memoViewport = $0 }
                .onChange(of: memoExpanded) { _, next in
                    NotificationCenter.default.post(name: .journalWidth, object: next || fullWidth)
                    reader.scrollTo("memo", anchor: .top)
                }
                .onAppear { selectPreferred(initialMode); expanded = meeting.memo.isEmpty; jump(reader) }
                .onChange(of: hits) { _, _ in index = 0; jump(reader) }
                .onChange(of: index) { _, _ in jump(reader) }
                .onChange(of: meeting.fastVersions) { _, _ in keepSelection() }
                .onChange(of: meeting.detailedVersions) { _, _ in keepSelection() }
                .onChange(of: initialMode) { _, next in if let next { selectPreferred(next); expanded = true } }
            }
        }
        .onDisappear { playback.stop() }
        .onChange(of: contextAction?.id, initial: true) { _, _ in
            guard let contextAction else { return }
            if export == nil { selectPreferred(initialMode) }
            perform(contextAction.action)
            clearContextAction(contextAction.id)
        }
        .toolbar {
            Button("Редактировать встречу", systemImage: "pencil") { showsInfo = true }
            Button(fullWidth ? "Показать журнал" : "Развернуть карточку",
                   systemImage: fullWidth ? "sidebar.left" : "arrow.up.left.and.arrow.down.right") {
                fullWidth.toggle()
                NotificationCenter.default.post(name: .journalWidth, object: fullWidth)
            }
        }
        .sheet(isPresented: $showsMemoPrompt) { MemoPromptEditor(directory: meeting.recordingDirectory) }
        .sheet(isPresented: $showsInfo) { MeetingEditor(meeting: meeting) }
        .sheet(isPresented: $showsDetailedModelSetup) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Модель для подробной расшифровки").font(.headline)
                DetailedModelSetup()
                HStack {
                    Spacer()
                    Button("Закрыть", role: .cancel) { showsDetailedModelSetup = false }
                    if recorder.detailedModelAvailable {
                        Button("Запустить подробную") {
                            showsDetailedModelSetup = false
                            recorder.runTranscription(id: meeting.id, mode: .detailed)
                        }.keyboardShortcut(.defaultAction)
                    }
                }
            }.padding(20).frame(width: 430)
        }
        .sheet(isPresented: $showsTranscriptEditor) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Редактировать расшифровку").font(.headline)
                TextEditor(text: $editText).frame(minHeight: 240).font(.body)
                HStack {
                    Spacer()
                    Button("Отмена", role: .cancel) { showsTranscriptEditor = false }
                    Button("Сохранить") {
                        do {
                            try recorder.saveTranscript(editText, mode: mode, id: meeting.id)
                            edition = .edited
                            showsTranscriptEditor = false
                        } catch { self.error = error.localizedDescription }
                    }.keyboardShortcut(.defaultAction)
                }
            }.padding(18).frame(minWidth: 570)
        }
        .fileExporter(isPresented: $showsExport, document: document,
                      contentType: TranscriptMarkdownDocument.readableContentTypes[0], defaultFilename: filename) { result in
            if case .failure(let error) = result { self.error = error.localizedDescription }
        }
        .confirmationDialog("Удаление", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
                            titleVisibility: .visible, presenting: deletion) { choice in
            Button("В Корзину", role: .destructive) { remove(choice, permanently: false) }
            Button("Удалить окончательно", role: .destructive) { confirmPermanently(choice) }
        } message: { choice in
            Text(choice == .audio ? "Аудио будет удалено. Тексты и мемо останутся." : "Будут удалены карточка, аудио, тексты, мемо и вложения.")
        }
        .alert("Не удалось выполнить действие", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) { Button("ОК") { error = nil } } message: { Text(error ?? "") }
    }

    private var memoHit: NSRange? {
        if let hit, hit.source == .memo { return hit.range }
        return nil
    }

    private func highlighted(_ value: String, range: NSRange?) -> Text {
        var styled = AttributedString(value)
        if let range, let r = Range(range, in: value), let a = AttributedString.Index(r.lowerBound, within: styled),
           let b = AttributedString.Index(r.upperBound, within: styled) {
            styled[a..<b].backgroundColor = .yellow.opacity(0.55)
        }
        return Text(styled)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            highlighted(meeting.title, range: hit?.source == .title ? hit?.range : nil).font(.largeTitle.weight(.semibold))
            Text("\(meeting.date.formatted(date: .long, time: .shortened)) · \(meeting.duration.clockText)").foregroundStyle(.secondary)
            highlighted(recorder.categories.path(of: meeting.categoryID), range: hit?.source == .category ? hit?.range : nil)
            if !meeting.tags.isEmpty {
                highlighted(meeting.tags.joined(separator: " "), range: hit?.source == .tag ? hit?.range : nil)
                    .foregroundStyle(.indigo)
            }
            if recorder.active?.meetingID == meeting.id {
                HStack {
                    ProgressView(value: recorder.progress) { Text(recorder.stopping ? "Останавливается…" : "Расшифровка · \(recorder.progress.formatted(.percent.precision(.fractionLength(0))))") }
                    Button("Остановить") { recorder.cancelTranscription(id: meeting.id) }.disabled(recorder.stopping)
                }
            } else if let position = recorder.queue.firstIndex(where: { $0.meetingID == meeting.id }) {
                HStack {
                    Text("В очереди · \(position + 1)")
                    Button("Снять с очереди") { recorder.cancelTranscription(id: meeting.id) }
                }
            } else if meeting.status != .ready {
                Text(meeting.status.rawValue).foregroundStyle(.secondary)
            }
            if let message = recorder.fastErrors[meeting.id] ?? recorder.detailedErrors[meeting.id] {
                Text(message).foregroundStyle(.red)
            }
            if let feedback { Text(feedback).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private var transcriptBlock: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                if text.isEmpty { Text("Расшифровка ещё не готова.").foregroundStyle(.secondary) }
                ForEach(Array(text.components(separatedBy: "\n\n").enumerated()), id: \.offset) { line in
                    paragraph(line.element, at: line.offset).id(line.offset)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack {
                Text("Расшифровка").font(.title2.weight(.semibold))
                if export != nil { Text("\(mode.label) · \(edition.label.lowercased())").font(.caption) }
            }
        }
        .padding(.top, 6)
        .safeTranscriptActions { actions }
    }

    private var actions: some View {
        HStack {
            if let export {
                Button("Копировать текст", systemImage: "doc.on.doc") { copy(export.transcript) }
                Button("Копировать для мемо", systemImage: "text.document") { copy(export.markdown(forMemo: true)) }
            }
            Menu("Действия", systemImage: "ellipsis.circle") {
                meetingActions(meeting, hasTranscript: export != nil, perform: perform)
                if meeting.hasAudio { Button("Удалить аудио", role: .destructive) { deletion = .audio } }
                Button("Удалить встречу целиком", role: .destructive) { deletion = .meeting }
            }
        }
    }

    private func perform(_ action: MeetingAction) {
        switch action {
        case .memoPrompt: showsMemoPrompt = true
        case .transcribe(let choice):
            if choice == .detailed && !recorder.detailedModelAvailable { showsDetailedModelSetup = true }
            else { recorder.runTranscription(id: meeting.id, mode: choice) }
        case .language(let language):
            do { try recorder.setLanguage(language, id: meeting.id) }
            catch { self.error = error.localizedDescription }
        case .version(let mode, let edition):
            self.mode = mode
            self.edition = edition
        case .edit:
            guard export != nil else { return }
            editText = text
            showsTranscriptEditor = true
        case .export(let forMemo):
            if let export { saveMarkdown(export, forMemo: forMemo) }
        case .audio(let archive):
            if let directory = meeting.recordingDirectory, !exportingAudio { saveAudio(directory, archive: archive) }
        case .protect:
            do { try recorder.protectAudio(!meeting.protectedAudio, id: meeting.id) }
            catch { self.error = error.localizedDescription }
        }
    }

    private func paragraph(_ line: String, at number: Int) -> some View {
        let time = line.firstMatch(of: #/^\[(\d+):(\d{2}):(\d{2})\]/#)
        let range: NSRange? = hit?.source == .transcript(mode, edition, number) ? hit?.range : nil
        let fullLength = (line as NSString).length
        let prefix = time.map { String($0.0) } ?? ""
        let prefixLength = (prefix as NSString).length
        let body = (line as NSString).substring(from: min(prefixLength, fullLength))
        let highlightRange = range.flatMap { position -> NSRange? in
            let clipped = NSIntersectionRange(position, NSRange(location: prefixLength, length: fullLength - prefixLength))
            return clipped.length > 0 ? NSRange(location: clipped.location - prefixLength, length: clipped.length) : nil
        }
        return HStack(alignment: .firstTextBaseline, spacing: 5) {
            if let time, let directory = meeting.recordingDirectory, meeting.hasAudio {
                Button(prefix) {
                    let h = Double(time.1) ?? 0
                    let m = Double(time.2) ?? 0
                    let s = Double(time.3) ?? 0
                    playback.play(at: h * 3600 + m * 60 + s, directory: directory)
                }.buttonStyle(.link).monospacedDigit()
            } else if !prefix.isEmpty { Text(prefix).monospacedDigit() }
            highlighted(body, range: highlightRange).textSelection(.enabled)
        }
    }

    private func jump(_ reader: ScrollViewProxy) {
        guard let hit else { return }
        switch hit.source {
        case .memo: reader.scrollTo("memo", anchor: .top)
        case .transcript(let choice, let version, let paragraph):
            mode = choice
            edition = version
            expanded = true
            Task { @MainActor in
                await Task.yield()
                reader.scrollTo(paragraph, anchor: .center)
            }
        default: reader.scrollTo("header", anchor: .top)
        }
    }

    private func selectPreferred(_ requested: TranscriptionMode?) {
        mode = requested ?? (meeting.fastVersions.preferred != nil ? .fast : .detailed)
        if meeting.revisions(mode).preferred == nil, meeting.revisions(mode == .fast ? .detailed : .fast).preferred != nil {
            mode = mode == .fast ? .detailed : .fast
        }
        edition = meeting.revisions(mode).preferred ?? .current
    }

    private func keepSelection() {
        if text.isEmpty { selectPreferred(nil) }
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        feedback = NSPasteboard.general.setString(value, forType: .string) ? "Скопировано" : "Не удалось скопировать"
    }

    private func saveMarkdown(_ item: TranscriptExport, forMemo: Bool) {
        document = TranscriptMarkdownDocument(text: item.markdown(forMemo: forMemo))
        filename = item.filename(forMemo: forMemo)
        showsExport = true
    }

    private func saveAudio(_ directory: URL, archive: Bool) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [archive ? .zip : .wav]
        panel.nameFieldStringValue = meeting.title.replacingOccurrences(of: "/", with: "-") + (archive ? "-дорожки.zip" : ".wav")
        guard panel.runModal() == .OK, let target = panel.url else { return }
        let title = meeting.title, date = meeting.date, systemLevel = playback.systemLevel
        exportingAudio = true
        Task {
            defer { exportingAudio = false }
            do {
                try await Task.detached(priority: .utility) {
                    if archive { try MeetingAudioTransfer.exportArchive(from: directory, to: target, title: title, date: date) }
                    else { try MeetingAudioTransfer.exportWAV(from: directory, to: target, systemLevel: systemLevel) }
                }.value
                feedback = "Файл сохранён"
            } catch { self.error = error.localizedDescription }
        }
    }

    private func confirmPermanently(_ choice: Deletion) {
        let alert = NSAlert()
        alert.messageText = "Удалить окончательно?"
        alert.informativeText = choice == .audio ? "Будет удалено аудио этой встречи." : "Будут удалены карточка, аудио, расшифровки, мемо и вложения."
        alert.addButton(withTitle: "Отмена")
        alert.addButton(withTitle: "Удалить окончательно").hasDestructiveAction = true
        if alert.runModal() == .alertSecondButtonReturn { remove(choice, permanently: true) }
    }

    private func remove(_ choice: Deletion, permanently: Bool) {
        guard recorder.confirmMemoExit() else { return }
        playback.stop()
        do { try recorder.remove(meeting.id, audioOnly: choice == .audio, permanently: permanently) }
        catch { self.error = error.localizedDescription }
    }
}

private extension View {
    func safeTranscriptActions<Actions: View>(@ViewBuilder _ actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: 8) { actions(); self }
    }
}

extension Notification.Name {
    static let journalWidth = Self("MeetingRecorder.journalWidth")
}
private struct MeetingPlayer: View {
    @ObservedObject var playback: MeetingPlaybackModel
    let directory: URL
    let duration: TimeInterval

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Button {
                    playback.toggle(directory: directory)
                } label: {
                    Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.circle)
                .help(playback.isPlaying ? "Пауза" : "Воспроизвести встречу")

                Slider(value: Binding(
                    get: { playback.position },
                    set: { playback.seek(to: $0) }
                ), in: 0...max(duration, 1))

                Text("\(playback.position.shortClock) / \(duration.shortClock)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 92, alignment: .trailing)
            }
            if MeetingAudioFiles.rawTracks(in: directory).count > 1 {
                Slider(value: $playback.systemLevel, in: 0...1) { Text("Системный звук") }
                    .help("Громкость системного звука относительно микрофона в плеере и смешанном WAV.")
            }
            HStack {
                Label("Единая запись", systemImage: "waveform")
                Spacer()
                Text(MeetingAudioFiles.rawTracks(in: directory).count > 1 ? "Микрофон + системный звук" : "Одна дорожка")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
        .onDisappear { playback.stop() }

    }
}

private extension TimeInterval {
    var shortClock: String {
        let value = max(0, Int(self))
        return value >= 3600
            ? String(format: "%d:%02d:%02d", value / 3600, (value % 3600) / 60, value % 60)
            : String(format: "%d:%02d", value / 60, value % 60)
    }
}
