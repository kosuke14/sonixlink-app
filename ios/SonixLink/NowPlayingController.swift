import AVFoundation
import MediaPlayer
import UIKit

/// Bridges the remote player to Control Center, the Lock Screen, and hardware media keys.
@MainActor
final class NowPlayingController {
    static let shared = NowPlayingController()

    private weak var model: SonixLinkModel?
    private let commands = MPRemoteCommandCenter.shared()
    private var audioSessionActive = false

    private init() {
        addCommandHandler(commands.playCommand) { $0.play() }
        addCommandHandler(commands.pauseCommand) { $0.pause() }
        addCommandHandler(commands.togglePlayPauseCommand) { $0.togglePlayback() }
        addCommandHandler(commands.nextTrackCommand) { $0.nextTrack() }
        addCommandHandler(commands.previousTrackCommand) { $0.previousTrack() }
        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let position = max(0, Int(event.positionTime))
            Task { @MainActor [weak self] in
                self?.model?.seek(to: position)
            }
            return .success
        }
        setCommandsEnabled(false, canSeek: false)
    }

    func attach(_ model: SonixLinkModel) {
        self.model = model
    }

    func update(state: PlayerState, artwork: UIImage?) {
        guard state.hasTrack else {
            clear()
            return
        }

        activateAudioSession()
        let title = state.title.isEmpty
            ? URL(fileURLWithPath: state.path).lastPathComponent
            : state.title
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyMediaType: MPMediaType.anyAudio.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(max(0, state.position)),
            MPNowPlayingInfoPropertyPlaybackRate: state.isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyExternalContentIdentifier: state.path,
            MPNowPlayingInfoPropertyIsLiveStream: false
        ]
        if !state.artist.isEmpty { info[MPMediaItemPropertyArtist] = state.artist }
        if !state.album.isEmpty { info[MPMediaItemPropertyAlbumTitle] = state.album }
        if state.duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = Double(state.duration) }
        if state.queuePosition >= 0 { info[MPMediaItemPropertyAlbumTrackNumber] = state.queuePosition + 1 }
        if state.queueCount > 0 { info[MPMediaItemPropertyAlbumTrackCount] = state.queueCount }
        if let artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artwork.size) { _ in artwork }
        }

        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        if #available(iOS 13.0, *) {
            center.playbackState = state.isPlaying ? .playing : .paused
        }
        setCommandsEnabled(true, canSeek: state.duration > 0)
    }

    func clear() {
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        if #available(iOS 13.0, *) { center.playbackState = .stopped }
        setCommandsEnabled(false, canSeek: false)
        deactivateAudioSession()
    }

    private var audioSessionCategorySet = false

    private func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            if !audioSessionCategorySet {
                // Claim the primary playback session so iOS exposes this app's Now Playing
                // metadata. A mixable, silent session may not become the system's Now Playing app.
                try session.setCategory(.playback, mode: .default, options: [])
                audioSessionCategorySet = true
            }
            if !audioSessionActive {
                try session.setActive(true)
                audioSessionActive = true
            }
        } catch {
            // Control Center metadata still works when the host refuses the session.
        }
    }

    private func deactivateAudioSession() {
        guard audioSessionActive else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            audioSessionActive = false
        } catch {
            // The next activation attempt will reconcile the session state.
        }
    }

    private func addCommandHandler(
        _ command: MPRemoteCommand,
        action: @escaping @MainActor (SonixLinkModel) -> Void
    ) {
        command.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let model = self?.model else { return }
                action(model)
            }
            return .success
        }
    }

    private func setCommandsEnabled(_ enabled: Bool, canSeek: Bool) {
        commands.playCommand.isEnabled = enabled
        commands.pauseCommand.isEnabled = enabled
        commands.togglePlayPauseCommand.isEnabled = enabled
        commands.nextTrackCommand.isEnabled = enabled
        commands.previousTrackCommand.isEnabled = enabled
        commands.changePlaybackPositionCommand.isEnabled = enabled && canSeek
    }
}
