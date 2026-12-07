import AppKit
import Carbon
import UserNotifications
import SwiftUI

@MainActor
enum RecorderNotifications {
    static let opened = Notification.Name("MeetingRecorder.notificationOpened")

    static func post(_ title: String, body: String, job: RecorderModel.Job? = nil) {
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            if let job { content.userInfo = ["meeting": job.meetingID.uuidString, "mode": job.mode.rawValue] }
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}

struct RecorderShortcut: Codable, Equatable, Sendable {
    var key: UInt32
    var modifiers: UInt32
    var label: String
    static let standard = Self(key: 15, modifiers: UInt32(controlKey | optionKey | cmdKey), label: "⌃⌥⌘R")
    static let preference = "recordingHotKey"
    static func load() -> Self {
        UserDefaults.standard.data(forKey: preference).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? .standard
    }

    init(key: UInt32, modifiers: UInt32, label: String) {
        self.key = key
        self.modifiers = modifiers
        self.label = label
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags
        guard flags.contains(.command) || flags.contains(.control) || flags.contains(.option),
              let character = event.charactersIgnoringModifiers?.uppercased(), !character.isEmpty else { return nil }
        let pairs: [(NSEvent.ModifierFlags, Int, String)] = [
            (.control, controlKey, "⌃"), (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")
        ]
        let active = pairs.filter { flags.contains($0.0) }
        self.init(key: UInt32(event.keyCode), modifiers: UInt32(active.reduce(0) { $0 | $1.1 }),
                  label: active.map(\.2).joined() + character)
    }
}

@MainActor
final class RecorderHotKey {
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var installed: RecorderShortcut?
    private let action: @MainActor () -> Void

    init(action: @escaping @MainActor () -> Void) { self.action = action }

    func register(_ shortcut: RecorderShortcut) -> Bool {
        if installed == shortcut, reference != nil { return true }
        if handler == nil {
            var specification = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
                guard let context else { return OSStatus(eventNotHandledErr) }
                MainActor.assumeIsolated {
                    Unmanaged<RecorderHotKey>.fromOpaque(context).takeUnretainedValue().action()
                }
                return noErr
            }, 1, &specification, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard status == noErr else { return false }
        }
        var next: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.key, shortcut.modifiers,
            EventHotKeyID(signature: 0x4D525343, id: 1), GetApplicationEventTarget(), 0, &next)
        guard status == noErr else { return false }
        if let reference { UnregisterEventHotKey(reference) }
        reference = next
        installed = shortcut
        return true
    }
}

struct ShortcutEntry: NSViewRepresentable {
    let captured: (RecorderShortcut) -> Void

    func makeNSView(context: Context) -> ShortcutField {
        let view = ShortcutField()
        view.captured = captured
        return view
    }

    func updateNSView(_ view: ShortcutField, context: Context) {
        view.captured = captured
        if let window = view.window, window.firstResponder !== view { window.makeFirstResponder(view) }
    }

    final class ShortcutField: NSView {
        var captured: ((RecorderShortcut) -> Void)?
        override var acceptsFirstResponder: Bool { true }
        override func viewDidMoveToWindow() { window?.makeFirstResponder(self) }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard let shortcut = RecorderShortcut(event: event) else { return false }
            captured?(shortcut)
            return true
        }
        override func keyDown(with event: NSEvent) {
            if let shortcut = RecorderShortcut(event: event) { captured?(shortcut) }
            else { super.keyDown(with: event) }
        }
    }
}
