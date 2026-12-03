import SwiftUI

@main
struct MeetingRecorderApp: App {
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
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q")
            }
        }
    }
}
