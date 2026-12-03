import SwiftUI

@MainActor
final class MeetingRecorderAppDelegate: NSObject, NSApplicationDelegate {
    private static var allowsFullTermination = false
    private var diagnosticCapture: AudioCaptureService?
    private var diagnosticMicrophoneMaximum: Float = 0
    private var diagnosticSystemMaximum: Float = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard ProcessInfo.processInfo.arguments.contains("--audio-self-test") else { return }
        let directory = URL(fileURLWithPath: "/tmp/MeetingRecorderSelfTest", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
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
                try await Task.sleep(for: .seconds(8))
                await capture.stop()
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

    static func requestFullTermination() {
        allowsFullTermination = true
        NSApplication.shared.terminate(nil)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard Self.allowsFullTermination else {
            sender.windows.forEach { $0.close() }
            sender.hide(nil)
            return .terminateCancel
        }
        return .terminateNow
    }
}

@main
struct MeetingRecorderApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: MeetingRecorderAppDelegate
    @StateObject private var recorder = RecorderModel()

    var body: some Scene {
        MenuBarExtra {
            RecorderPopover()
                .environmentObject(recorder)
        } label: {
            Label("Meeting Recorder", systemImage: recorder.isRecording ? "record.circle.fill" : "waveform")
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
                    MeetingRecorderAppDelegate.requestFullTermination()
                }
                .keyboardShortcut("q")
            }
        }
    }
}
