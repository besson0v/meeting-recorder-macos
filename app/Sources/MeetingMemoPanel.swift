import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MeetingMemoPanel: View {
    @EnvironmentObject private var recorder: RecorderModel
    let meeting: Meeting
    let hit: NSRange?
    @Binding var expanded: Bool
    let availableHeight: CGFloat
    @State private var content = NSAttributedString(string: "")
    @State private var original = NSAttributedString(string: "")
    @State private var editing = false
    @State private var pending: [URL] = []
    @State private var stored: [URL] = []
    @State private var error: String?
    @State private var feedback: String?
    @StateObject private var controls = MemoEditorControls()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Мемо").font(.title2.weight(.bold))
                Spacer()
                Button(expanded ? "Свернуть мемо" : "Развернуть мемо",
                       systemImage: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
                    expanded.toggle()
                }
                if editing {
                    Button("Прикрепить файл", systemImage: "paperclip") { attach() }
                    Button("Отмена") { _ = recorder.confirmMemoExit() }
                    Button("Сохранить") { _ = finish(true) }.buttonStyle(.borderedProminent)
                } else {
                    Menu("Перевести мемо", systemImage: "character.bubble") {
                        ForEach(MemoPrompt.languages, id: \.self) { language in
                            Button(language) { copyTranslationRequest(language: language) }
                        }
                    }.disabled(content.length == 0)
                    Button("Редактировать", systemImage: "pencil") { begin() }
                    Button("Сохранить PDF", systemImage: "doc.richtext") { export() }.disabled(content.length == 0)
                }
            }
            if editing {
                HStack {
                    Button("Полужирный", systemImage: "bold") { controls.bold() }
                    Button("Заголовок", systemImage: "textformat.size.larger") { controls.heading() }
                    Button("Список", systemImage: "list.bullet") { controls.bullet() }
                    Button("Таблица", systemImage: "tablecells") { controls.table() }
                    Button("Вставить схему", systemImage: "photo") {
                        controls.pasteVisual {
                            error = "Не удалось вставить схему. Скопируйте только нужный блок или его снимок."
                        }
                    }
                }
            }
            if editing || content.length > 0 {
                MemoSurface(content: content, editing: editing, highlight: visibleHit, update: { content = $0 }, controls: controls)
                    .frame(minHeight: expanded ? max(340, availableHeight - 160) : (editing ? 340 : 160), idealHeight: 430)
                    .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
            } else {
                Text("Мемо ещё не добавлено.").foregroundStyle(.secondary)
            }
            ForEach(stored, id: \.self) { file in
                Button(file.lastPathComponent, systemImage: "paperclip") { saveAttachment(file) }
                    .help("Сохранить вложение")
                    .contextMenu {
                        Button("Открыть") { NSWorkspace.shared.open(file) }
                        Button("Сохранить как…") { saveAttachment(file) }
                    }
            }
            ForEach(pending, id: \.self) { file in
                Label(file.lastPathComponent, systemImage: "paperclip").foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(.red) }
            if let feedback { Text(feedback).font(.caption).foregroundStyle(.secondary) }
        }
        .onAppear { load() }
    }

    private func copyTranslationRequest(language: String) {
        let request = """
        Переведи мемо. Язык перевода — \(language). Сохрани структуру, имена, числа, даты, таймкоды и статусы решений. Используй текст ниже как источник для перевода.

        \(content.string)
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(request, forType: .string)
        feedback = "Запрос на перевод скопирован. Готовый перевод можно вставить в редактор."
    }

    private var visibleHit: NSRange? {
        guard let hit else { return nil }
        if content.string == meeting.memo { return hit }
        let source = meeting.memo as NSString
        guard NSMaxRange(hit) <= source.length else { return nil }
        let token = source.substring(with: hit)
        let visible = content.string as NSString
        var ordinal = 0
        var cursor = 0
        while cursor < hit.location {
            let found = source.range(of: token, options: [.caseInsensitive, .diacriticInsensitive],
                                     range: NSRange(location: cursor, length: hit.location - cursor))
            if found.location == NSNotFound { break }
            ordinal += 1
            cursor = NSMaxRange(found)
        }
        cursor = 0
        for _ in 0...ordinal {
            let found = visible.range(of: token, options: [.caseInsensitive, .diacriticInsensitive],
                                      range: NSRange(location: cursor, length: visible.length - cursor))
            if found.location == NSNotFound { return nil }
            if ordinal == 0 { return found }
            ordinal -= 1
            cursor = NSMaxRange(found)
        }
        return nil
    }

    private func load() {
        guard let directory = meeting.recordingDirectory else { return }
        original = MemoDocument.load(in: directory, legacy: meeting.memo)
        content = original
        stored = (try? FileManager.default.contentsOfDirectory(at: MemoDocument.attachments(in: directory),
            includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
    }

    private func begin() {
        editing = true
        error = nil
        recorder.editGuard = meeting.id
        recorder.finishMemoEdit = { save in finish(save) }
        recorder.memoHasChanges = { content != original || !pending.isEmpty }
    }

    private func finish(_ save: Bool) -> Bool {
        if save {
            guard let directory = meeting.recordingDirectory else { return false }
            do {
                let attachments = MemoDocument.attachments(in: directory)
                var added: [URL] = []
                do {
                    if !pending.isEmpty { try FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true) }
                    for source in pending {
                        let original = source.lastPathComponent
                        var target = attachments.appendingPathComponent(original)
                        if FileManager.default.fileExists(atPath: target.path) {
                            target = attachments.appendingPathComponent("\(UUID().uuidString.prefix(8))-\(original)")
                        }
                        try FileManager.default.copyItem(at: source, to: target)
                        added.append(target)
                    }
                    try MemoDocument.save(content, in: directory)
                    try recorder.saveMemo(content.string, id: meeting.id)
                } catch {
                    for file in added { try? FileManager.default.removeItem(at: file) }
                    try? MemoDocument.save(original, in: directory)
                    throw error
                }
                stored += added
                original = content
            } catch {
                self.error = error.localizedDescription
                return false
            }
        } else {
            content = original
        }
        for file in pending { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        pending = []
        editing = false
        recorder.editGuard = nil
        recorder.finishMemoEdit = nil
        recorder.memoHasChanges = nil
        return true
    }

    private func attach() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for source in panel.urls {
            do {
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
                let copy = temp.appendingPathComponent(source.lastPathComponent)
                do { try FileManager.default.copyItem(at: source, to: copy) }
                catch { try? FileManager.default.removeItem(at: temp); throw error }
                pending.append(copy)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "Мемо.pdf"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do { try MemoDocument.exportPDF(content, to: destination) }
        catch { self.error = error.localizedDescription }
    }

    private func saveAttachment(_ file: URL) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.lastPathComponent
        guard panel.runModal() == .OK, let target = panel.url else { return }
        do {
            let temporary = target.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: temporary) }
            try FileManager.default.copyItem(at: file, to: temporary)
            if rename(temporary.path, target.path) != 0 { throw CocoaError(.fileWriteUnknown) }
        } catch { self.error = error.localizedDescription }
    }
}
