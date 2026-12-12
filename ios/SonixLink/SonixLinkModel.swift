import Foundation
import ImageIO
import SwiftUI
import UIKit

@MainActor
final class SonixLinkModel: ObservableObject {
    enum Screen { case discovery, sync, library }

    private struct ArtworkRetryState {
        let attempt: Int
        let retryAfter: Date
    }

    private struct ArtworkRequest {
        let id: UUID
        let task: Task<UIImage?, Never>
    }

    @Published private(set) var screen: Screen = .discovery
    @Published private(set) var players: [DiscoveredPlayer] = []
    @Published private(set) var searching = true
    @Published private(set) var isProbingBluetooth = false
    @Published private(set) var bluetoothProbeStatus: String?
    @Published private(set) var isConnecting = false
    @Published private(set) var isSyncing = false
    @Published private(set) var syncMessage = L10n.string("Checking the player…")
    @Published private(set) var syncError: String?
    @Published private(set) var alertMessage: String?
    @Published private(set) var playerInfo: PlayerInfo?
    @Published private(set) var playerName = ""
    @Published private(set) var state = PlayerState.empty
    @Published private(set) var currentArtworkImage: UIImage?
    @Published private(set) var accentHex = "#3584E4"
    @Published private(set) var refreshToken = 0
    @Published var selectedSection: LibrarySection = .tracks

    private let discovery = DiscoveryService()
    private let bluetoothProbe = BluetoothProbeService()
    private let artworkCache = NSCache<NSString, UIImage>()
    private var client: PlayerClient?
    private var library: LibraryDatabase?
    private var thumbnails: ThumbnailStore?
    private var pollingTask: Task<Void, Never>?
    private var searchTimeoutTask: Task<Void, Never>?
    private var currentArtworkTask: Task<Void, Never>?
    private var requestedArtworkKey: String?
    private var currentArtworkGeneration: UInt64 = 0
    private var currentArtworkIsFallback = false
    private var artworkTasks: [String: ArtworkRequest] = [:]
    private var artworkRetryStates: [String: ArtworkRetryState] = [:]
    private var stateRefreshGeneration: UInt64 = 0

    init() {
        if let savedAccent = UserDefaults.standard.string(forKey: "sonixlink.accent"), savedAccent.count == 7 {
            accentHex = savedAccent
        }
        artworkCache.countLimit = 32
        artworkCache.totalCostLimit = 48 * 1024 * 1024
        NowPlayingController.shared.attach(self)
        startDiscovery()
        Task { [weak self] in
            await self?.reconnectToLastPlayer()
        }
    }

    var accentColor: Color {
        let value = UInt32(accentHex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x3584E4
        return Color(
            red: Double((value >> 16) & 0xff) / 255,
            green: Double((value >> 8) & 0xff) / 255,
            blue: Double(value & 0xff) / 255
        )
    }

    var canReturnToLibrary: Bool { library != nil }

    func startDiscovery() {
        bluetoothProbe.stop()
        isProbingBluetooth = false
        searching = true
        players = []
        discovery.start { [weak self] player in
            Task { @MainActor [weak self] in self?.add(player) }
        }
        searchTimeoutTask?.cancel()
        searchTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled else { return }
            self?.searching = false
        }
    }

    func attemptRFCOMM() {
        bluetoothProbe.stop()
        isProbingBluetooth = false
        bluetoothProbeStatus = nil
        alertMessage = L10n.string("iOS does not expose a public API for opening arbitrary Bluetooth Classic RFCOMM sockets. No RFCOMM connection was made. This SonixLink service needs a BLE GATT or MFi-compatible transport on iOS.")
    }

    func attemptGATT() {
        guard !isProbingBluetooth else { return }
        bluetoothProbeStatus = nil
        isProbingBluetooth = true
        bluetoothProbe.probe { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isProbingBluetooth = false
                self.bluetoothProbeStatus = result.message
            }
        }
    }

    private func add(_ player: DiscoveredPlayer) {
        guard !players.contains(where: { $0.id == player.id }) else { return }
        players.append(player)
        players.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        searching = false
    }

    private func reconnectToLastPlayer() async {
        let defaults = UserDefaults.standard
        guard let host = defaults.string(forKey: "sonixlink.lastHost"), !host.isEmpty else { return }
        let port = defaults.integer(forKey: "sonixlink.lastPort").nonzero ?? PlayerClient.defaultPort
        await connect(host: host, port: port, name: defaults.string(forKey: "sonixlink.lastName") ?? host, silentFailure: true)
    }

    func connect(to player: DiscoveredPlayer) async {
        await connect(host: player.host, port: player.port, name: player.name)
    }

    func connect(host: String, port: Int = PlayerClient.defaultPort, name: String? = nil, silentFailure: Bool = false) async {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !cleanHost.isEmpty, (1...65535).contains(port) else {
            alertMessage = L10n.string("Enter a valid player address and port.")
            return
        }

        discovery.stop()
        bluetoothProbe.stop()
        isProbingBluetooth = false
        searchTimeoutTask?.cancel()
        if client?.host != cleanHost || client?.port != port {
            pollingTask?.cancel()
            pollingTask = nil
            client = nil
            state = .empty
            resetCurrentArtwork()
            NowPlayingController.shared.clear()
            let oldLibrary = library
            let oldThumbnails = thumbnails
            library = nil
            thumbnails = nil
            await oldLibrary?.close()
            await oldThumbnails?.close()
        }
        isConnecting = true
        syncError = nil
        screen = .sync
        let newClient = PlayerClient(host: cleanHost, port: port)
        do {
            let info = try await newClient.info()
            client = newClient
            playerName = name.flatMap { $0.isEmpty ? nil : $0 } ?? info.name.ifEmpty(cleanHost)
            playerInfo = info
            UserDefaults.standard.set(cleanHost, forKey: "sonixlink.lastHost")
            UserDefaults.standard.set(port, forKey: "sonixlink.lastPort")
            UserDefaults.standard.set(playerName, forKey: "sonixlink.lastName")
            isConnecting = false
            applyAccent(info.accent)
            await synchronize(force: false, knownInfo: info)
        } catch {
            isConnecting = false
            client = nil
            screen = .discovery
            if !silentFailure {
                alertMessage = L10n.string("Could not connect to the player. Check the Wi‑Fi connection and try again.")
            }
            startDiscovery()
        }
    }

    func synchronize(force: Bool = false) async {
        await synchronize(force: force, knownInfo: nil)
    }

    private func synchronize(force: Bool, knownInfo: PlayerInfo?) async {
        guard let client else {
            screen = .discovery
            startDiscovery()
            return
        }
        screen = .sync
        isSyncing = true
        syncError = nil
        syncMessage = L10n.string("Checking the player…")
        defer { isSyncing = false }

        do {
            let info: PlayerInfo
            if let knownInfo {
                info = knownInfo
            } else {
                info = try await client.info()
            }
            playerInfo = info
            playerName = info.name.isEmpty ? playerName : info.name
            applyAccent(info.accent)
            guard !info.scanning else { throw PlayerError.scanning }

            let directory = try Self.storageDirectory()
            let libraryURL = directory.appendingPathComponent("library.db")
            let coversURL = directory.appendingPathComponent("thumbnails.db")
            let defaults = UserDefaults.standard
            let oldHost = defaults.string(forKey: "sonixlink.dbHost") ?? ""
            let oldMtime = defaults.object(forKey: "sonixlink.dbMtime") as? Int64 ?? -1
            let staleDatabase = oldHost != client.host || oldMtime != info.dbMtime || info.dbMtime == 0

            if info.dbAvailable && (force || staleDatabase || !FileManager.default.fileExists(atPath: libraryURL.path)) {
                syncMessage = L10n.string("Downloading the library index…")
                await library?.close()
                do {
                    _ = try await client.downloadDatabase(to: libraryURL)
                    defaults.set(client.host, forKey: "sonixlink.dbHost")
                    defaults.set(info.dbMtime, forKey: "sonixlink.dbMtime")
                } catch {
                    if let library { _ = await library.open(at: libraryURL) }
                    throw error
                }
            } else if !info.dbAvailable && oldHost != client.host {
                throw SyncFailure.libraryUnavailable
            }

            await library?.close()
            let newLibrary = LibraryDatabase()
            guard await newLibrary.open(at: libraryURL) else {
                throw SyncFailure.libraryUnavailable
            }
            library = newLibrary

            let oldCoversHost = defaults.string(forKey: "sonixlink.coversHost") ?? ""
            let oldCoversMtime = defaults.object(forKey: "sonixlink.coversMtime") as? Int64 ?? -1
            let staleCovers = oldCoversHost != client.host || oldCoversMtime != info.coversMtime || info.coversMtime == 0
            var coversAreCurrent = oldCoversHost == client.host && !staleCovers &&
                FileManager.default.fileExists(atPath: coversURL.path)
            if info.coversAvailable && (force || staleCovers || !FileManager.default.fileExists(atPath: coversURL.path)) {
                syncMessage = L10n.string("Downloading cover thumbnails…")
                await thumbnails?.close()
                do {
                    _ = try await client.downloadCovers(to: coversURL)
                    defaults.set(client.host, forKey: "sonixlink.coversHost")
                    defaults.set(info.coversMtime, forKey: "sonixlink.coversMtime")
                    coversAreCurrent = true
                } catch {
                    // Thumbnails are optional; the library and controls still work without them.
                }
            }

            syncMessage = L10n.string("Preparing artwork…")
            await thumbnails?.close()
            let newThumbnails = ThumbnailStore()
            var coversOpened = false
            if coversAreCurrent {
                coversOpened = await newThumbnails.open(at: coversURL)
            }
            if coversOpened {
                let tracks = await newLibrary.tracks()
                await newThumbnails.indexAlbums(using: tracks)
                thumbnails = newThumbnails
            } else {
                thumbnails = nil
            }

            syncMessage = L10n.string("Ready")
            screen = .library
            startPolling()
            await refreshState()
        } catch {
            syncError = error.localizedDescription
            syncMessage = L10n.string("Could not sync the player.")
            screen = .sync
        }
    }

    private static func storageDirectory() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let directory = base.appendingPathComponent("SonixLink", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
        return directory
    }

    private func applyAccent(_ text: String) {
        let value = text.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard value.count == 6, UInt32(value, radix: 16) != nil else { return }
        let next = "#" + value.uppercased()
        guard next != accentHex else { return }
        accentHex = next
        UserDefaults.standard.set(accentHex, forKey: "sonixlink.accent")
    }

    func refreshLibrary() {
        Task { await synchronize(force: true) }
    }

    func returnToLibrary() {
        guard library != nil else { return }
        screen = .library
        startPolling()
    }

    func disconnect() async {
        pollingTask?.cancel()
        pollingTask = nil
        searchTimeoutTask?.cancel()
        client = nil
        playerInfo = nil
        playerName = ""
        state = .empty
        resetCurrentArtwork()
        NowPlayingController.shared.clear()
        screen = .discovery
        UserDefaults.standard.removeObject(forKey: "sonixlink.lastHost")
        UserDefaults.standard.removeObject(forKey: "sonixlink.lastPort")
        UserDefaults.standard.removeObject(forKey: "sonixlink.lastName")
        let oldLibrary = library
        let oldThumbnails = thumbnails
        library = nil
        thumbnails = nil
        await oldLibrary?.close()
        await oldThumbnails?.close()
        startDiscovery()
    }

    private func startPolling() {
        pollingTask?.cancel()
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshState()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func refreshState() async {
        guard let client else { return }
        stateRefreshGeneration &+= 1
        let generation = stateRefreshGeneration
        do {
            let latest = try await client.state()
            guard let activeClient = self.client, activeClient === client,
                  generation == stateRefreshGeneration else { return }
            state = latest
            applyAccent(latest.accent)
            updateCurrentArtwork(for: latest, using: client)
            NowPlayingController.shared.update(state: latest, artwork: currentArtworkImage)
        } catch {
            // A single missed poll should not cover the controls with an alert.
        }
    }

    private func send(
        _ command: @escaping @Sendable (PlayerClient) async throws -> Void,
        afterSuccess: (@MainActor @Sendable () -> Void)? = nil,
        optimisticPlayback: Bool? = nil
    ) {
        guard let client else { return }
        stateRefreshGeneration &+= 1
        if let optimisticPlayback {
            NowPlayingController.shared.setOptimisticPlayback(isPlaying: optimisticPlayback)
        }
        Task { [weak self] in
            do {
                try await command(client)
                await self?.refreshState()
                afterSuccess?()
            } catch {
                if optimisticPlayback != nil {
                    NowPlayingController.shared.clearOptimisticPlayback()
                    await self?.refreshState()
                }
                self?.alertMessage = error.localizedDescription
            }
        }
    }

    func play(_ row: LibraryRow, in context: PlayContext) {
        guard row.isTrack else { return }
        play(path: row.path, in: context)
    }

    func play(path: String, in context: PlayContext = .all) {
        guard !path.isEmpty else { return }
        send({ try await $0.playPath(path, list: context.list, value: context.value) })
    }

    func play() { send({ try await $0.play() }, optimisticPlayback: true) }
    func pause() { send({ try await $0.pause() }, optimisticPlayback: false) }
    func togglePlayback() {
        let isPlaying = NowPlayingController.shared.effectivePlaybackState(remoteState: state.isPlaying)
        send({ try await $0.toggle() }, optimisticPlayback: !isPlaying)
    }
    func nextTrack() { send({ try await $0.next() }) }
    func previousTrack() { send({ try await $0.previous() }) }
    func seek(to seconds: Int) { send({ try await $0.seek(seconds) }) }
    func setVolume(_ value: Int) { send({ try await $0.setVolume(value) }) }
    func setMode(_ mode: PlayMode) { send({ try await $0.setMode(mode) }) }
    func nextMode() { setMode(state.mode.next) }
    func playQueueIndex(_ index: Int) { send({ try await $0.playQueueIndex(index) }) }

    func toggleFavourite() {
        guard state.hasTrack, !state.path.isEmpty else { return }
        let newValue = !state.favourite
        let path = state.path
        send(
            { try await $0.setFavourite(path, starred: newValue) },
            afterSuccess: { [weak self] in self?.refreshToken += 1 }
        )
    }

    func rows(in section: LibrarySection) async -> [LibraryRow] {
        if section == .favourites {
            guard let client else { return [] }
            do {
                let favourites = try await client.favourites()
                guard let library else { return favourites }
                let metadata = await library.tracksByPaths(favourites.map(\.path))
                return favourites.map { favourite in
                    guard let row = metadata[favourite.path] else { return favourite }
                    return LibraryRow(
                        title: favourite.title,
                        subtitle: favourite.subtitle,
                        path: favourite.path,
                        album: row.album,
                        artPath: row.artPath,
                        artMtime: row.artMtime,
                        artSize: row.artSize
                    )
                }
            } catch {
                alertMessage = error.localizedDescription
                return []
            }
        }
        guard let library else { return [] }
        switch section {
        case .tracks: return await library.tracks()
        case .albums: return await library.albums()
        case .artists: return await library.artists()
        case .albumArtists: return await library.albumArtists()
        case .playlists: return await library.playlists()
        case .favourites: return []
        }
    }

    func tracks(in destination: BrowseDestination) async -> [LibraryRow] {
        guard let library else { return [] }
        switch destination.kind {
        case .album: return await library.tracksOfAlbum(destination.filter)
        case .artist: return await library.tracksOfArtist(destination.filter)
        case .albumArtist: return await library.tracksOfAlbumArtist(destination.filter)
        case .playlist: return await library.tracksOfPlaylist(destination.filter)
        case .genre: return await library.tracksOfGenre(destination.filter)
        }
    }

    func search(_ text: String) async -> SearchResults {
        guard let library, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return SearchResults() }
        async let trackRows = library.search(text)
        async let albumRows = library.albumsMatching(text)
        async let artistRows = library.artistsMatching(text)
        let tracks = await trackRows
        let albums = await albumRows
        let artists = await artistRows
        return SearchResults(tracks: tracks, albums: albums, artists: artists)
    }

    func queueEntries() async -> (QueueWindow, [QueueEntry])? {
        guard let client else { return nil }
        do {
            let window = try await client.queue()
            let metadata = await library?.tracksByPaths(window.paths) ?? [:]
            let entries = window.paths.enumerated().map { offset, path in
                QueueEntry(index: window.first + offset, path: path, row: metadata[path])
            }
            return (window, entries)
        } catch {
            alertMessage = error.localizedDescription
            return nil
        }
    }

    func thumbnail(for row: LibraryRow) async -> UIImage? {
        if let thumbnails, let image = await thumbnails.thumbnail(for: row) { return image }
        guard let client else { return nil }

        if row.isTrack {
            return await loadArtwork(path: row.path, using: client)
        }
        guard !row.album.isEmpty, let library else { return nil }
        let albumTracks = await library.tracksOfAlbum(row.album)
        for track in albumTracks.prefix(4) {
            if let image = await loadArtwork(path: track.path, using: client) { return image }
        }
        return nil
    }

    private func updateCurrentArtwork(for latest: PlayerState, using client: PlayerClient) {
        guard !latest.path.isEmpty else {
            resetCurrentArtwork()
            return
        }

        let key = Self.artworkCacheKey(host: "\(client.host):\(client.port)", path: latest.path)
        if requestedArtworkKey != key {
            currentArtworkTask?.cancel()
            currentArtworkTask = nil
            currentArtworkGeneration &+= 1
            requestedArtworkKey = key
            currentArtworkImage = artworkCache.object(forKey: key as NSString)
            currentArtworkIsFallback = false
        }

        let needsFullArtwork = currentArtworkImage == nil || currentArtworkIsFallback
        guard needsFullArtwork, currentArtworkTask == nil, canRetryArtwork(for: key) else { return }

        currentArtworkGeneration &+= 1
        let generation = currentArtworkGeneration
        let path = latest.path
        currentArtworkTask = Task { [weak self] in
            guard let self else { return }

            if self.currentArtworkImage == nil,
               let fallback = await self.cachedThumbnailArtwork(path: path) {
                guard !Task.isCancelled,
                      self.currentArtworkGeneration == generation,
                      self.requestedArtworkKey == key,
                      self.state.path == path,
                      self.client?.host == client.host,
                      self.client?.port == client.port else { return }
                self.currentArtworkImage = fallback
                self.currentArtworkIsFallback = true
                NowPlayingController.shared.update(state: self.state, artwork: fallback)
            }

            let image = await self.loadArtwork(path: path, using: client)
            guard !Task.isCancelled,
                  self.currentArtworkGeneration == generation,
                  self.requestedArtworkKey == key,
                  self.state.path == path,
                  self.client?.host == client.host,
                  self.client?.port == client.port else { return }

            if let image {
                self.currentArtworkImage = image
                self.currentArtworkIsFallback = false
            }
            self.currentArtworkTask = nil
            NowPlayingController.shared.update(state: self.state, artwork: self.currentArtworkImage)
        }
    }

    private func cachedThumbnailArtwork(path: String) async -> UIImage? {
        guard let library, let thumbnails else { return nil }
        let rows = await library.tracksByPaths([path])
        guard let row = rows[path] else { return nil }
        return await thumbnails.thumbnail(for: row)
    }

    private func resetCurrentArtwork() {
        currentArtworkGeneration &+= 1
        currentArtworkTask?.cancel()
        currentArtworkTask = nil
        requestedArtworkKey = nil
        currentArtworkImage = nil
        currentArtworkIsFallback = false
    }

    private func loadArtwork(path: String, using client: PlayerClient) async -> UIImage? {
        guard !path.isEmpty else { return nil }
        let key = Self.artworkCacheKey(host: "\(client.host):\(client.port)", path: path)
        if let image = artworkCache.object(forKey: key as NSString) { return image }
        if let inFlight = artworkTasks[key] { return await inFlight.task.value }
        guard canRetryArtwork(for: key) else { return nil }

        let requestID = UUID()
        let task = Task<UIImage?, Never> { [weak self] in
            guard let self, let data = await client.artwork(path: path) else { return nil }
            return Self.downsampleArtwork(data)
        }
        artworkTasks[key] = ArtworkRequest(id: requestID, task: task)
        let image = await task.value
        guard artworkTasks[key]?.id == requestID else { return image }
        artworkTasks[key] = nil

        if let image {
            artworkRetryStates[key] = nil
            artworkCache.setObject(image, forKey: key as NSString, cost: Self.artworkCost(image))
        } else {
            recordArtworkFailure(for: key)
        }
        return image
    }

    private func canRetryArtwork(for key: String) -> Bool {
        guard let failure = artworkRetryStates[key] else { return true }
        return failure.retryAfter <= Date()
    }

    private func recordArtworkFailure(for key: String) {
        let attempt = min((artworkRetryStates[key]?.attempt ?? 0) + 1, 7)
        let delay = min(5 * pow(2, Double(attempt - 1)), 60)
        artworkRetryStates[key] = ArtworkRetryState(
            attempt: attempt,
            retryAfter: Date().addingTimeInterval(delay)
        )

        guard artworkRetryStates.count > 2_000 else { return }
        let now = Date()
        for staleKey in Array(artworkRetryStates.keys) {
            if (artworkRetryStates[staleKey]?.retryAfter ?? .distantFuture) <= now {
                artworkRetryStates[staleKey] = nil
            }
        }
        if artworkRetryStates.count > 2_000 {
            let overflow = artworkRetryStates.count - 2_000
            for key in Array(artworkRetryStates.keys.prefix(overflow)) {
                artworkRetryStates[key] = nil
            }
        }
    }

    private static func downsampleArtwork(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1_200,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return autoreleasepool {
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            return UIImage(cgImage: image)
        }
    }

    private static func artworkCost(_ image: UIImage) -> Int {
        if let cgImage = image.cgImage { return cgImage.bytesPerRow * cgImage.height }
        let width = Int(image.size.width * image.scale)
        let height = Int(image.size.height * image.scale)
        return max(1, width * height * 4)
    }

    private static func artworkCacheKey(host: String, path: String) -> String {
        "\(host)|\(path)"
    }

    func dismissAlert() { alertMessage = nil }
}

private enum SyncFailure: LocalizedError {
    case libraryUnavailable
    var errorDescription: String? { L10n.string("The downloaded library could not be opened.") }
}

private extension Int {
    var nonzero: Int? { self == 0 ? nil : self }
}

private extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
