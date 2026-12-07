import AppKit
import SwiftUI

struct JournalCleanup: View {
    @EnvironmentObject private var recorder: RecorderModel
    @Environment(\.dismiss) private var dismiss
    @State private var days = 90
    @State private var chosen: Set<UUID> = []
    @State private var error: String?

    private var eligible: [Meeting] {
        let boundary = Calendar.current.date(byAdding: .day, value: -days, to: Date.now) ?? .distantPast
        return recorder.meetings.filter { meeting in
            meeting.hasAudio && !meeting.protectedAudio && meeting.date < boundary &&
                recorder.active?.meetingID != meeting.id && !recorder.queue.contains { $0.meetingID == meeting.id }
        }
    }

    private func size(_ meeting: Meeting) -> Int64 {
        guard let directory = meeting.recordingDirectory else { return 0 }
        return RecorderModel.audioFiles(in: directory).reduce(0) { total, url in
            total + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Очистка аудио").font(.headline)
            Stepper("Аудио встреч старше \(days) дней", value: $days, in: 1...36_500)
            Text("Защищённые встречи исключены. Тексты и мемо сохраняются.").foregroundStyle(.secondary)
            List(eligible) { meeting in
                Toggle(isOn: Binding(get: { chosen.contains(meeting.id) }, set: {
                    if $0 { chosen.insert(meeting.id) } else { chosen.remove(meeting.id) }
                })) {
                    HStack {
                        Text(meeting.title)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: size(meeting), countStyle: .file))
                    }
                }
            }.frame(height: 240)
            let batch = eligible.filter { chosen.contains($0.id) }
            Text("Выбрано \(batch.count) · \(ByteCountFormatter.string(fromByteCount: batch.map(size).reduce(0, +), countStyle: .file))")
                .monospacedDigit()
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("В Корзину") { confirm(batch, permanently: false) }.disabled(batch.isEmpty)
                Button("Удалить окончательно", role: .destructive) { confirm(batch, permanently: true) }.disabled(batch.isEmpty)
            }
        }
        .padding(20).frame(width: 540)
        .onAppear { chosen = Set(eligible.map(\.id)) }
        .onChange(of: days) { _, _ in chosen = Set(eligible.map(\.id)) }
    }

    private func confirm(_ batch: [Meeting], permanently: Bool) {
        let alert = NSAlert()
        alert.messageText = permanently ? "Удалить аудио окончательно?" : "Переместить аудио в Корзину?"
        alert.informativeText = "Встреч: \(batch.count). Тексты и мемо сохранятся."
        alert.addButton(withTitle: "Отмена")
        alert.addButton(withTitle: permanently ? "Удалить окончательно" : "В Корзину").hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        var failures: [String] = []
        for meeting in batch {
            do { try recorder.remove(meeting.id, audioOnly: true, permanently: permanently) }
            catch { failures.append("\(meeting.title) — \(error.localizedDescription)") }
        }
        error = failures.isEmpty ? nil : failures.joined(separator: "\n")
    }
}

struct JournalWindowGuard: NSViewRepresentable {
    let allowed: () -> Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.allowed = allowed
        let coordinator = context.coordinator
        Task { @MainActor in
            guard let window = view.window, (window.delegate as AnyObject?) !== coordinator else { return }
            coordinator.original = window.delegate
            window.delegate = coordinator
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSWindowDelegate {
        nonisolated(unsafe) weak var original: NSWindowDelegate?
        var allowed: (() -> Bool)?
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard allowed?() ?? true else { return false }
            return original?.windowShouldClose?(sender) ?? true
        }

        nonisolated override func responds(to selector: Selector!) -> Bool {
            if super.responds(to: selector) { return true }
            return original?.responds(to: selector) ?? false
        }

        nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
            original
        }
    }
}
