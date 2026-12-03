@preconcurrency import AVFoundation
import Foundation

@MainActor
final class MeetingPlaybackModel: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var isPlaying = false
    @Published var position: TimeInterval = 0

    private var players: [AVAudioPlayer] = []
    private var timer: Timer?
    private var currentDirectory: URL?

    func toggle(directory: URL) {
        if currentDirectory != directory || players.isEmpty {
            prepare(directory: directory)
        }
        isPlaying ? pause() : play()
    }

    func seek(to time: TimeInterval) {
        position = time
        players.forEach { $0.currentTime = min(time, $0.duration) }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        players.forEach { $0.stop() }
        players = []
        isPlaying = false
        position = 0
        currentDirectory = nil
    }

    private func prepare(directory: URL) {
        stop()
        currentDirectory = directory
        let microphoneName = FileManager.default.fileExists(atPath: directory.appendingPathComponent("microphone.caf").path)
            ? "microphone.caf" : "microphone.m4a"
        players = [microphoneName, "system-audio.m4a"].compactMap { name in
            guard let player = try? AVAudioPlayer(contentsOf: directory.appendingPathComponent(name)) else { return nil }
            // The system track is usually much hotter than a laptop microphone.
            // Keep the source files untouched and balance only combined playback.
            player.volume = name.hasPrefix("microphone") ? 1.0 : 0.48
            player.prepareToPlay()
            player.delegate = self
            return player
        }
    }

    private func play() {
        guard !players.isEmpty else { return }
        let start = players.map(\.deviceCurrentTime).max()! + 0.08
        players.forEach { $0.play(atTime: start) }
        isPlaying = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.position = self.players.map(\.currentTime).max() ?? 0
                if !self.players.contains(where: \.isPlaying) { self.pause() }
            }
        }
    }

    private func pause() {
        players.forEach { $0.pause() }
        timer?.invalidate()
        timer = nil
        isPlaying = false
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            if !players.contains(where: \.isPlaying) { pause() }
        }
    }
}
