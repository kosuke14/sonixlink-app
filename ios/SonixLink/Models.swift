import Foundation

struct DiscoveredPlayer: Hashable, Identifiable, Sendable {
    let name: String
    let host: String
    let port: Int

    var id: String { "\(host):\(port)" }
    var address: String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }
}

enum PlayMode: String, CaseIterable, Identifiable, Sendable {
    case normal
    case repeatAll = "repeat_all"
    case repeatOne = "repeat_one"
    case shuffle
    case shuffleRepeat = "shuffle_repeat"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .normal: return L10n.string("In order")
        case .repeatAll: return L10n.string("Repeat all")
        case .repeatOne: return L10n.string("Repeat one")
        case .shuffle: return L10n.string("Shuffle")
        case .shuffleRepeat: return L10n.string("Shuffle and repeat")
        }
    }
    var symbol: String {
        switch self {
        case .normal: return "repeat"
        case .repeatAll: return "repeat"
        case .repeatOne: return "repeat.1"
        case .shuffle: return "shuffle"
        case .shuffleRepeat: return "shuffle"
        }
    }
    var next: PlayMode {
        let modes = Self.allCases
        return modes[(modes.firstIndex(of: self)! + 1) % modes.count]
    }
}

struct PlayerInfo: Decodable, Sendable {
    let name: String
    let model: String
    let firmware: String
    let tracks: Int
    let scanning: Bool
    let dbAvailable: Bool
    let dbSize: Int64
    let dbMtime: Int64
    let coversAvailable: Bool
    let coversSize: Int64
    let coversMtime: Int64
    let accent: String

    private enum CodingKeys: String, CodingKey {
        case name, model, firmware, tracks, scanning, accent
        case dbAvailable = "db_available"
        case dbSize = "db_size"
        case dbMtime = "db_mtime"
        case coversAvailable = "covers_available"
        case coversSize = "covers_size"
        case coversMtime = "covers_mtime"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
        model = try values.decodeIfPresent(String.self, forKey: .model) ?? ""
        firmware = try values.decodeIfPresent(String.self, forKey: .firmware) ?? ""
        tracks = try values.decodeIfPresent(Int.self, forKey: .tracks) ?? 0
        scanning = try values.decodeIfPresent(Bool.self, forKey: .scanning) ?? false
        dbAvailable = try values.decodeIfPresent(Bool.self, forKey: .dbAvailable) ?? false
        dbSize = try values.decodeIfPresent(Int64.self, forKey: .dbSize) ?? 0
        dbMtime = try values.decodeIfPresent(Int64.self, forKey: .dbMtime) ?? 0
        coversAvailable = try values.decodeIfPresent(Bool.self, forKey: .coversAvailable) ?? false
        coversSize = try values.decodeIfPresent(Int64.self, forKey: .coversSize) ?? 0
        coversMtime = try values.decodeIfPresent(Int64.self, forKey: .coversMtime) ?? 0
        accent = try values.decodeIfPresent(String.self, forKey: .accent) ?? ""
    }
}

struct PlayerState: Decodable, Sendable {
    let playState: Int
    let mode: PlayMode
    let volume: Int
    let position: Int
    let duration: Int
    let title: String
    let artist: String
    let album: String
    let path: String
    let sampleRate: Int
    let bits: Int
    let bitrate: Int
    let lossless: Bool
    let battery: Int
    let charging: Bool
    let favourite: Bool
    let accent: String
    let queuePosition: Int
    let queueCount: Int
    let scanning: Bool
    let scanCount: Int
    let tracks: Int

    var isPlaying: Bool { playState == 1 }
    var hasTrack: Bool { !title.isEmpty || !path.isEmpty }
    static let empty = PlayerState()

    private enum CodingKeys: String, CodingKey {
        case mode, volume, position, duration, title, artist, album, path, lossless, charging
        case playState = "state"
        case sampleRate = "sample_rate"
        case bits, bitrate, battery, favourite, accent, scanning, tracks
        case queuePosition = "queue_position"
        case queueCount = "queue_count"
        case scanCount = "scan_count"
    }

    private init() {
        playState = 0
        mode = .normal
        volume = 0
        position = 0
        duration = 0
        title = ""
        artist = ""
        album = ""
        path = ""
        sampleRate = 0
        bits = 0
        bitrate = 0
        lossless = false
        battery = -1
        charging = false
        favourite = false
        accent = ""
        queuePosition = -1
        queueCount = 0
        scanning = false
        scanCount = 0
        tracks = 0
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        playState = try values.decodeIfPresent(Int.self, forKey: .playState) ?? 0
        let wireMode = try values.decodeIfPresent(String.self, forKey: .mode) ?? "normal"
        mode = PlayMode(rawValue: wireMode) ?? .normal
        volume = try values.decodeIfPresent(Int.self, forKey: .volume) ?? 0
        position = try values.decodeIfPresent(Int.self, forKey: .position) ?? 0
        duration = try values.decodeIfPresent(Int.self, forKey: .duration) ?? 0
        title = try values.decodeIfPresent(String.self, forKey: .title) ?? ""
        artist = try values.decodeIfPresent(String.self, forKey: .artist) ?? ""
        album = try values.decodeIfPresent(String.self, forKey: .album) ?? ""
        path = try values.decodeIfPresent(String.self, forKey: .path) ?? ""
        sampleRate = try values.decodeIfPresent(Int.self, forKey: .sampleRate) ?? 0
        bits = try values.decodeIfPresent(Int.self, forKey: .bits) ?? 0
        bitrate = try values.decodeIfPresent(Int.self, forKey: .bitrate) ?? 0
        lossless = try values.decodeIfPresent(Bool.self, forKey: .lossless) ?? false
        battery = try values.decodeIfPresent(Int.self, forKey: .battery) ?? -1
        charging = try values.decodeIfPresent(Bool.self, forKey: .charging) ?? false
        favourite = try values.decodeIfPresent(Bool.self, forKey: .favourite) ?? false
        accent = try values.decodeIfPresent(String.self, forKey: .accent) ?? ""
        queuePosition = try values.decodeIfPresent(Int.self, forKey: .queuePosition) ?? -1
        queueCount = try values.decodeIfPresent(Int.self, forKey: .queueCount) ?? 0
        scanning = try values.decodeIfPresent(Bool.self, forKey: .scanning) ?? false
        scanCount = try values.decodeIfPresent(Int.self, forKey: .scanCount) ?? 0
        tracks = try values.decodeIfPresent(Int.self, forKey: .tracks) ?? 0
    }
}

struct LibraryRow: Hashable, Identifiable, Sendable {
    let title: String
    var subtitle: String = ""
    var path: String = ""
    var filter: String = ""
    var count: Int = 0
    var album: String = ""
    var artPath: String = ""
    var artMtime: Int64 = 0
    var artSize: Int64 = 0
    var sortKey: String = ""

    var id: String {
        path.isEmpty ? "category:\(filter):\(title)" : "track:\(path)"
    }
    var isTrack: Bool { !path.isEmpty }
}

enum LibrarySection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case tracks, albums, artists, albumArtists, playlists, favourites

    var id: String { rawValue }
    var title: String {
        switch self {
        case .tracks: return L10n.string("Tracks")
        case .albums: return L10n.string("Albums")
        case .artists: return L10n.string("Artists")
        case .albumArtists: return L10n.string("Album artists")
        case .playlists: return L10n.string("Playlists")
        case .favourites: return L10n.string("Favourites")
        }
    }
    var symbol: String {
        switch self {
        case .tracks: return "music.note.list"
        case .albums: return "square.stack"
        case .artists: return "person.2"
        case .albumArtists: return "person.crop.rectangle.stack"
        case .playlists: return "music.note.list"
        case .favourites: return "star"
        }
    }

    func destination(for row: LibraryRow) -> BrowseDestination? {
        guard !row.isTrack else { return nil }
        let kind: BrowseDestination.Kind
        switch self {
        case .albums: kind = .album
        case .artists: kind = .artist
        case .albumArtists: kind = .albumArtist
        case .playlists: kind = .playlist
        case .tracks, .favourites: return nil
        }
        return BrowseDestination(kind: kind, title: row.title, filter: row.filter)
    }
}

struct BrowseDestination: Hashable, Identifiable, Sendable {
    enum Kind: String, Hashable, Sendable { case album, artist, albumArtist, playlist, genre }
    let kind: Kind
    let title: String
    let filter: String
    var id: String { "\(kind.rawValue):\(filter)" }

    var playContext: PlayContext {
        switch kind {
        case .album: return PlayContext(list: "album", value: filter)
        case .artist: return PlayContext(list: "artist", value: filter)
        case .albumArtist: return PlayContext(list: "album_artist", value: filter)
        case .playlist: return PlayContext(list: "playlist", value: filter)
        case .genre: return PlayContext(list: "genre", value: filter)
        }
    }
}

struct PlayContext: Hashable, Sendable {
    let list: String
    let value: String
    static let all = PlayContext(list: "all", value: "")
    static let favourites = PlayContext(list: "favourites", value: "")
}

struct QueueWindow: Decodable, Sendable {
    let count: Int
    let position: Int
    let first: Int
    let paths: [String]

    private enum CodingKeys: String, CodingKey { case count, position, first, paths }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        count = try values.decodeIfPresent(Int.self, forKey: .count) ?? 0
        position = try values.decodeIfPresent(Int.self, forKey: .position) ?? -1
        first = try values.decodeIfPresent(Int.self, forKey: .first) ?? 0
        paths = try values.decodeIfPresent([String].self, forKey: .paths) ?? []
    }
}

struct QueueEntry: Identifiable, Sendable {
    let index: Int
    let path: String
    let row: LibraryRow?
    var id: String { "\(index):\(path)" }
}

struct SearchResults: Sendable {
    var tracks: [LibraryRow] = []
    var albums: [LibraryRow] = []
    var artists: [LibraryRow] = []
}
