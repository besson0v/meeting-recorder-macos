@preconcurrency import AVFoundation
import Foundation

@MainActor
final class MeetingPlaybackModel: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var isPlaying = false
    @Published var position: TimeInterval = 0
    @Published var systemLevel = MeetingMix.defaultSystemLevel {
        didSet { applyGains() }
    }

    private var microphonePlayer: AVAudioPlayer?
    private var systemPlayer: AVAudioPlayer?
    private var players: [AVAudioPlayer] { [microphonePlayer, systemPlayer].compactMap { $0 } }
    private var timer: Timer?
    private var currentDirectory: URL?

    func toggle(directory: URL) {
        if currentDirectory != directory || players.isEmpty {
            prepare(directory: directory)
        }
        isPlaying ? pause() : play()
    }

    func play(at time: TimeInterval, directory: URL) {
        if currentDirectory != directory || players.isEmpty { prepare(directory: directory) }
        pause()
        seek(to: time)
        play()
    }

    func seek(to time: TimeInterval) {
        position = time
        players.forEach { $0.currentTime = min(time, $0.duration) }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        players.forEach { $0.stop() }
        microphonePlayer = nil
        systemPlayer = nil
        isPlaying = false
        position = 0
        currentDirectory = nil
    }

    private func prepare(directory: URL) {
        stop()
        currentDirectory = directory
        let sources = MeetingAudioFiles.playbackTracks(in: directory)
        microphonePlayer = sources.first.flatMap(makePlayer)
        systemPlayer = sources.dropFirst().first.flatMap(makePlayer)

        applyGains()
    }

    private func applyGains() {
        let active = players
        let gains = MeetingMix.gains(trackCount: active.count, systemLevel: systemLevel)
        for (player, gain) in zip(active, gains) { player.volume = gain }
    }

    private func play() {
        guard !players.isEmpty else { return }
        let start = players.map(\.deviceCurrentTime).max()! + 0.08
        players.forEach { $0.play(atTime: start) }
        isPlaying = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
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

    private func makePlayer(_ url: URL) -> AVAudioPlayer? {
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return nil }
        player.prepareToPlay()
        player.delegate = self
        return player
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            if !players.contains(where: \.isPlaying) { pause() }
        }
    }
}
