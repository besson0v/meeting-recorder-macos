import SwiftUI
import UserNotifications

@MainActor
final class MeetingRecorderAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let recorder: RecorderModel = {
        let args = ProcessInfo.processInfo.arguments
        if args.count == 3, args[1] == "--journal-smoke" {
            return RecorderModel(recordingsRoot: URL(fileURLWithPath: args[2], isDirectory: true))
        }
        if args.count == 3 && ["--audio-self-test", "--offline-aec-test"].contains(args[1]) {
            return RecorderModel(recordingsRoot: FileManager.default.temporaryDirectory.appendingPathComponent("MeetingRecorderDryJournal"))
        }
        return RecorderModel()
    }()
    var openJournal: (() -> Void)?
    private static var allowsFullTermination = false
    private var diagnosticCapture: AudioCaptureService?
    private var diagnosticMicrophoneMaximum: Float = 0
    private var diagnosticSystemMaximum: Float = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        let args = ProcessInfo.processInfo.arguments
        if args.count == 3, args[1] == "--offline-aec-test", let resources = Bundle.main.resourceURL {
            let directory = URL(fileURLWithPath: args[2], isDirectory: true)
            Task {
                do {
                    let result = try await Task.detached(priority: .utility) {
                        try OfflineEchoCancellation.prepare(in: directory, resources: resources)
                    }.value
                    print(result?.path ?? "No consistent echo delay")
                } catch {
                    print("Offline AEC failed: \(error)")
                }
                Self.requestFullTermination()
            }
            return
        }
        guard args.count == 3, args[1] == "--audio-self-test" else {
            if args.count == 3, args[1] == "--journal-smoke" {
                NSApp.activate(ignoringOtherApps: true)
            } else {
                recorder.installShortcut()
                Task { await recorder.bootstrapStorage() }
            }
            return
        }
        let directory = URL(fileURLWithPath: args[2], isDirectory: true)
        guard !FileManager.default.fileExists(atPath: directory.path) else {
            Self.requestFullTermination()
            return
        }
        let capture = AudioCaptureService()
        diagnosticCapture = capture
        capture.onLevels = { [weak self] microphone, system in
            Task { @MainActor in
                self?.diagnosticMicrophoneMaximum = max(self?.diagnosticMicrophoneMaximum ?? 0, microphone)
                self?.diagnosticSystemMaximum = max(self?.diagnosticSystemMaximum ?? 0, system)
            }
        }
        Task {
            do {
                try await capture.start(in: directory)
                try await Task.sleep(for: .seconds(3))
                capture.setPaused(true)
                try await Task.sleep(for: .seconds(2))
                capture.setPaused(false)
                try await Task.sleep(for: .seconds(3))
                if let error = await capture.stop() { throw error }
                let report = "microphone_max=\(diagnosticMicrophoneMaximum)\nsystem_max=\(diagnosticSystemMaximum)\n"
                try report.write(
                    to: directory.appendingPathComponent("levels.txt"),
                    atomically: true,
                    encoding: .utf8
                )
            } catch {
                try? error.localizedDescription.write(
                    to: directory.appendingPathComponent("error.txt"),
                    atomically: true,
                    encoding: .utf8
                )
            }
            Self.requestFullTermination()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                           willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let id = info["meeting"] as? String, let mode = info["mode"] as? String else { return }
        await MainActor.run {
            if let uuid = UUID(uuidString: id), let languageMode = TranscriptionMode(rawValue: mode) {
                self.recorder.showNotification(uuid, mode: languageMode)
                NSApp.activate(ignoringOtherApps: true)
                self.openJournal?()
            }
        }
    }

    static func requestFullTermination() {
        allowsFullTermination = true
        NSApplication.shared.terminate(nil)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard recorder.confirmMemoExit() else { return .terminateCancel }
        guard Self.allowsFullTermination else {
            let windows = sender.windows.filter { $0.canBecomeMain && $0.isVisible }
            Task { @MainActor in
                for window in windows { window.orderOut(nil) }
                sender.setActivationPolicy(.accessory)
            }
            return .terminateCancel
        }
        return .terminateNow
    }
}

@main
struct MeetingRecorderApp: App {
    @Environment(\.openWindow) private var openWindow
    @NSApplicationDelegateAdaptor private var appDelegate: MeetingRecorderAppDelegate
    private var recorder: RecorderModel { appDelegate.recorder }

    var body: some Scene {
        MenuBarExtra {
            RecorderPopover()
                .environmentObject(recorder)
        } label: {
            RecorderMenuIcon(recorder: recorder)
                .task {
                    appDelegate.openJournal = {
                        NSApp.setActivationPolicy(.regular)
                        openWindow(id: "journal")
                        NSApp.activate()
                    }
                    if ProcessInfo.processInfo.arguments.contains("--journal-smoke") { openWindow(id: "journal") }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    recorder.refreshStorage()
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
                    recorder.refreshStorage()
                }
        }
        .menuBarExtraStyle(.window)

        Window("Журнал встреч", id: "journal") {
            JournalView()
                .environmentObject(recorder)
                .frame(minWidth: 900, minHeight: 580)
        }
        .defaultSize(width: 1080, height: 700)

        Settings {
            SettingsView()
                .environmentObject(recorder)
        }

        .commands {
            CommandGroup(replacing: .appTermination) {
                Button("Завершить Meeting Recorder") {
                    if recorder.confirmMemoExit() { MeetingRecorderAppDelegate.requestFullTermination() }
                }
                .keyboardShortcut("q")
            }
        }
    }
}

private struct RecorderMenuIcon: View {
    @ObservedObject var recorder: RecorderModel
    var body: some View {
        Label("Meeting Recorder", systemImage: recorder.isRecording ? "record.circle.fill" : "waveform")
            .foregroundStyle(recorder.isRecording ? .red : .primary)
    }
}
