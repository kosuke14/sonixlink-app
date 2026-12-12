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
    private var audioSessionCategorySet = false
    private var remoteControlEventsActive = false
    private var silentAudioPlayer: AVAudioPlayer?
    private var optimisticPlaybackState: Bool?
    private var optimisticPlaybackDeadline: Date?
    private var outputVolumeObservation: NSKeyValueObservation?
    private var routeChangeObserver: NSObjectProtocol?
    private var lastOutputVolume: Float?
    private var lastOutputRouteIdentifier: String?
    private var pendingPlayerVolume: Int?
    private var requestedPlayerVolume: (value: Int, expiresAt: Date)?
    private var volumeChangeTask: Task<Void, Never>?
    private var remotePlaybackIsPlaying = false
    private var hasNowPlayingItem = false
    private var bluetoothRouteBlocked = false
    private var audioRouteObserver: NSObjectProtocol?
    private var audioInterruptionObserver: NSObjectProtocol?

    private static let volumeChangeDebounceNanoseconds: UInt64 = 100_000_000
    private static let requestedVolumeLifetime: TimeInterval = 2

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

        audioRouteObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.audioRouteDidChange()
            }
        }
        audioInterruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor [weak self] in
                self?.audioSessionWasInterrupted(notification)
            }
        }
    }

    func attach(_ model: SonixLinkModel) {
        self.model = model
    }

    func setOptimisticPlayback(isPlaying: Bool) {
        optimisticPlaybackState = isPlaying
        optimisticPlaybackDeadline = Date().addingTimeInterval(10)
        remotePlaybackIsPlaying = isPlaying

        let center = MPNowPlayingInfoCenter.default()
        if var info = center.nowPlayingInfo {
            info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
            center.nowPlayingInfo = info
        }
        if #available(iOS 13.0, *) {
            center.playbackState = isPlaying ? .playing : .paused
        }
        refreshAudioPipeline()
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
        if let requestedPlayerVolume,
           requestedPlayerVolume.value == state.volume || requestedPlayerVolume.expiresAt <= Date() {
            self.requestedPlayerVolume = nil
        }

        let isPlaying = playbackStateForDisplay(remoteState: state.isPlaying)
        hasNowPlayingItem = true
        remotePlaybackIsPlaying = isPlaying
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
        beginReceivingRemoteControlEvents()
        refreshAudioPipeline()
    }

    func clear() {
        hasNowPlayingItem = false
        remotePlaybackIsPlaying = false
        bluetoothRouteBlocked = false
        stopObservingOutputVolume()
        stopSilentPlayback()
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

    /// iOS does not expose raw hardware-volume key events. Observe the public
    /// output-volume property and mirror each change to the remote player while
    /// SonixLink owns the playback session (including Bluetooth output routes).
    private func startObservingOutputVolume(on session: AVAudioSession) {
        guard outputVolumeObservation == nil else { return }
        lastOutputVolume = session.outputVolume
        lastOutputRouteIdentifier = outputRouteIdentifier(for: session)
        outputVolumeObservation = session.observe(\.outputVolume, options: [.new]) { [weak self] session, change in
            let volume = change.newValue ?? session.outputVolume
            Task { @MainActor [weak self] in
                self?.handleOutputVolumeChange(volume)
            }
        }
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resetOutputVolumeBaseline()
            }
        }
    }

    private func stopObservingOutputVolume() {
        outputVolumeObservation?.invalidate()
        outputVolumeObservation = nil
        if let routeChangeObserver {
            NotificationCenter.default.removeObserver(routeChangeObserver)
            self.routeChangeObserver = nil
        }
        lastOutputVolume = nil
        lastOutputRouteIdentifier = nil
        pendingPlayerVolume = nil
        requestedPlayerVolume = nil
        volumeChangeTask?.cancel()
        volumeChangeTask = nil
    }

    private func resetOutputVolumeBaseline() {
        let session = AVAudioSession.sharedInstance()
        lastOutputVolume = session.outputVolume
        lastOutputRouteIdentifier = outputRouteIdentifier(for: session)
    }

    private func handleOutputVolumeChange(_ volume: Float) {
        let session = AVAudioSession.sharedInstance()
        let route = outputRouteIdentifier(for: session)
        guard route == lastOutputRouteIdentifier else {
            lastOutputRouteIdentifier = route
            lastOutputVolume = volume
            return
        }

        let previousVolume = lastOutputVolume
        lastOutputVolume = volume
        guard let previousVolume, abs(volume - previousVolume) > 0.001 else { return }
        queuePlayerVolumeChange(by: volume > previousVolume ? 1 : -1)
    }

    private func outputRouteIdentifier(for session: AVAudioSession) -> String {
        session.currentRoute.outputs
            .map { "\($0.portType.rawValue):\($0.uid)" }
            .sorted()
            .joined(separator: "|")
    }

    private func queuePlayerVolumeChange(by step: Int) {
        guard let model else { return }
        let now = Date()
        if let requestedPlayerVolume, requestedPlayerVolume.expiresAt <= now {
            self.requestedPlayerVolume = nil
        }
        let baseVolume = pendingPlayerVolume
            ?? requestedPlayerVolume?.value
            ?? model.state.volume
        let targetVolume = min(100, max(0, baseVolume + step))
        guard targetVolume != baseVolume else { return }

        pendingPlayerVolume = targetVolume
        volumeChangeTask?.cancel()
        volumeChangeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.volumeChangeDebounceNanoseconds)
            guard let self, !Task.isCancelled, let target = self.pendingPlayerVolume else { return }
            self.pendingPlayerVolume = nil
            self.requestedPlayerVolume = (
                value: target,
                expiresAt: Date().addingTimeInterval(Self.requestedVolumeLifetime)
            )
            self.model?.setVolume(target)
        }
    }

    /// Keep the metadata carrier on the iPhone's built-in speaker. The player
    /// owns the Bluetooth headphone connection; sending even silent A2DP audio
    /// from the iPhone can make multipoint headphones switch sources and pause it.
    private func activateAudioSession() -> Bool {
        let session = AVAudioSession.sharedInstance()
        if bluetoothRouteBlocked && Self.hasBluetoothOutput(session.currentRoute) {
            stopSilentPlayback()
            return false
        }
        do {
            if !audioSessionCategorySet {
                // The app carries no audible local audio. Use a mixable
                // play-and-record session only to keep Now Playing alive, and
                // force its output to the iPhone speaker instead of Bluetooth.
                try session.setCategory(
                    .playAndRecord,
                    mode: .default,
                    options: [.defaultToSpeaker, .mixWithOthers]
                )
                audioSessionCategorySet = true
            }
            if !audioSessionActive {
                try session.setActive(true)
                audioSessionActive = true
            }
            startObservingOutputVolume(on: session)
            try session.overrideOutputAudioPort(.speaker)

            guard !Self.hasBluetoothOutput(session.currentRoute) else {
                bluetoothRouteBlocked = true
                NSLog("SonixLink: Bluetooth output remained active; not starting the local Now Playing carrier")
                stopSilentPlayback()
                return false
            }
            bluetoothRouteBlocked = false
            return true
        } catch {
            NSLog("SonixLink: AVAudioSession setup failed: %@", String(describing: error))
            stopSilentPlayback()
            if Self.hasBluetoothOutput(session.currentRoute) {
                bluetoothRouteBlocked = true
            } else {
                deactivateAudioSession()
            }
            return false
        }
    }

    /// iOS only promotes an app to the system Now Playing source while its audio
    /// pipeline is running. SonixLink controls a separate player, so keep a loop
    /// of PCM silence on the built-in speaker while the remote player is playing.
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

    private func refreshAudioPipeline() {
        guard hasNowPlayingItem else { return }
        // Attempt to force the carrier onto the built-in speaker even when the
        // previous route was Bluetooth. If iOS refuses the override and keeps a
        // Bluetooth route, activateAudioSession() declines to start the carrier.
        guard activateAudioSession() else {
            stopSilentPlayback()
            return
        }
        setSilentPlayback(isPlaying: remotePlaybackIsPlaying)
    }

    private func audioRouteDidChange() {
        guard hasNowPlayingItem else { return }
        refreshAudioPipeline()
    }

    private func audioSessionWasInterrupted(_ notification: Notification) {
        guard hasNowPlayingItem else { return }
        guard
            let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue: rawType)
        else { return }

        switch type {
        case .began:
            audioSessionActive = false
            stopSilentPlayback()
        case .ended:
            refreshAudioPipeline()
        @unknown default:
            break
        }
    }

    private func beginReceivingRemoteControlEvents() {
        guard !remoteControlEventsActive else { return }
        UIApplication.shared.beginReceivingRemoteControlEvents()
        remoteControlEventsActive = true
    }

    private static func hasBluetoothOutput(_ route: AVAudioSessionRouteDescription) -> Bool {
        route.outputs.contains { output in
            output.portType == .bluetoothA2DP ||
                output.portType == .bluetoothHFP ||
                output.portType == .bluetoothLE
        }
    }

    private func stopSilentPlayback() {
        silentAudioPlayer?.stop()
        silentAudioPlayer = nil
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
