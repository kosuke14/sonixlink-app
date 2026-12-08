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
    private var remoteControlEventsActive = false
    private var silentAudioPlayer: AVAudioPlayer?
    private var optimisticPlaybackState: Bool?
    private var optimisticPlaybackDeadline: Date?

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

    func setOptimisticPlayback(isPlaying: Bool) {
        optimisticPlaybackState = isPlaying
        optimisticPlaybackDeadline = Date().addingTimeInterval(10)

        let center = MPNowPlayingInfoCenter.default()
        if var info = center.nowPlayingInfo {
            info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
            center.nowPlayingInfo = info
        }
        if #available(iOS 13.0, *) {
            center.playbackState = isPlaying ? .playing : .paused
        }
        setSilentPlayback(isPlaying: isPlaying)
    }

    func clearOptimisticPlayback() {
        optimisticPlaybackState = nil
        optimisticPlaybackDeadline = nil
    }

    func effectivePlaybackState(remoteState: Bool) -> Bool {
        playbackStateForDisplay(remoteState: remoteState)
    }

    private func playbackStateForDisplay(remoteState: Bool) -> Bool {
        guard let optimisticPlaybackState else { return remoteState }
        guard let deadline = optimisticPlaybackDeadline, Date() < deadline else {
            clearOptimisticPlayback()
            return remoteState
        }
        guard remoteState != optimisticPlaybackState else {
            clearOptimisticPlayback()
            return remoteState
        }
        return optimisticPlaybackState
    }

    func update(state: PlayerState, artwork: UIImage?) {
        guard state.hasTrack else {
            clear()
            return
        }

        let isPlaying = playbackStateForDisplay(remoteState: state.isPlaying)
        activateAudioSession()
        setSilentPlayback(isPlaying: isPlaying)
        let title = state.title.isEmpty
            ? URL(fileURLWithPath: state.path).lastPathComponent
            : state.title
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(max(0, state.position)),
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0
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
            center.playbackState = isPlaying ? .playing : .paused
        }
        setCommandsEnabled(true, canSeek: state.duration > 0)
    }

    func clear() {
        silentAudioPlayer?.stop()
        silentAudioPlayer = nil
        clearOptimisticPlayback()
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        if #available(iOS 13.0, *) { center.playbackState = .stopped }
        setCommandsEnabled(false, canSeek: false)
        if remoteControlEventsActive {
            UIApplication.shared.endReceivingRemoteControlEvents()
            remoteControlEventsActive = false
        }
        deactivateAudioSession()
    }

    private var audioSessionCategorySet = false

    private func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            if !audioSessionCategorySet {
                // Claim the primary playback session so iOS associates the remote track
                // with SonixLink instead of treating this as metadata-only control software.
                try session.setCategory(.playback, mode: .default, options: [])
                audioSessionCategorySet = true
            }
            if !audioSessionActive {
                try session.setActive(true)
                audioSessionActive = true
            }
            if !remoteControlEventsActive {
                UIApplication.shared.beginReceivingRemoteControlEvents()
                remoteControlEventsActive = true
            }
        } catch {
            NSLog("SonixLink: AVAudioSession setup failed: %@", String(describing: error))
        }
    }

    /// iOS only promotes an app to the system Now Playing source while its audio
    /// pipeline is running. SonixLink controls a separate player and has no local
    /// audio stream, so keep a loop of PCM silence running while that player plays.
    private func setSilentPlayback(isPlaying: Bool) {
        guard isPlaying else {
            silentAudioPlayer?.pause()
            return
        }

        if let silentAudioPlayer {
            if !silentAudioPlayer.isPlaying && !silentAudioPlayer.play() {
                NSLog("SonixLink: silent audio anchor could not resume")
            }
            return
        }

        do {
            let player = try AVAudioPlayer(data: Self.silentAudioData)
            player.numberOfLoops = -1
            player.volume = 0
            guard player.prepareToPlay(), player.play() else {
                NSLog("SonixLink: silent audio anchor could not start")
                return
            }
            silentAudioPlayer = player
        } catch {
            NSLog("SonixLink: silent audio anchor setup failed: %@", String(describing: error))
        }
    }

    private static let silentAudioData: Data = {
        // One second of mono 44.1 kHz, 16-bit PCM silence. The AVAudioPlayer
        // provides a real playback pipeline without producing audible output.
        let sampleRate: UInt32 = 44_100
        let dataSize = Int(sampleRate) * 2
        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        appendLittleEndian(UInt32(dataSize + 36), to: &data)
        data.append(contentsOf: "WAVEfmt ".utf8)
        appendLittleEndian(UInt32(16), to: &data)
        appendLittleEndian(UInt16(1), to: &data) // PCM
        appendLittleEndian(UInt16(1), to: &data) // mono
        appendLittleEndian(sampleRate, to: &data)
        appendLittleEndian(sampleRate * 2, to: &data) // byte rate
        appendLittleEndian(UInt16(2), to: &data) // block alignment
        appendLittleEndian(UInt16(16), to: &data) // bits per sample
        data.append(contentsOf: "data".utf8)
        appendLittleEndian(UInt32(dataSize), to: &data)
        data.append(Data(repeating: 0, count: dataSize))
        return data
    }()

    private static func appendLittleEndian<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var littleEndianValue = value.littleEndian
        withUnsafeBytes(of: &littleEndianValue) { data.append(contentsOf: $0) }
    }

    private func deactivateAudioSession() {
        guard audioSessionActive else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            audioSessionActive = false
        } catch {
            NSLog("SonixLink: AVAudioSession deactivation failed: %@", String(describing: error))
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
