import SwiftUI

@MainActor
final class MeetingRecorderAppDelegate: NSObject, NSApplicationDelegate {
    private static var allowsFullTermination = false
    private var diagnosticCapture: AudioCaptureService?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard ProcessInfo.processInfo.arguments.contains("--audio-self-test") else { return }
        let directory = URL(fileURLWithPath: "/tmp/MeetingRecorderSelfTest", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        let capture = AudioCaptureService()
        diagnosticCapture = capture
        Task {
            do {
                try await capture.start(in: directory)
                try await Task.sleep(for: .seconds(8))
                await capture.stop()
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
