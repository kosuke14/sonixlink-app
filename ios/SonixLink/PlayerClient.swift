import Foundation

final class PlayerClient: @unchecked Sendable {
    static let defaultPort = 7800

    let host: String
    let port: Int
    private let session: URLSession

    init(host: String, port: Int = PlayerClient.defaultPort) {
        self.host = host.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        self.port = port
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 60
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
    }

    private func makeURL(path: String, query: [URLQueryItem] = []) throws -> URL {
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = port
        components.path = path
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw PlayerError.invalidURL }
        return url
    }

    private func request(
        path: String,
        method: String = "GET",
        query: [URLQueryItem] = [],
        timeout: TimeInterval = 4
    ) async throws -> Data {
        var request = URLRequest(
            url: try makeURL(path: path, query: query),
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: timeout
        )
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw PlayerError.badResponse }
        guard (200..<300).contains(response.statusCode) else {
            throw PlayerError.http(response.statusCode, String(data: data.prefix(160), encoding: .utf8) ?? "")
        }
        return data
    }

    func info() async throws -> PlayerInfo {
        try JSONDecoder().decode(PlayerInfo.self, from: await request(path: "/api/info"))
    }

    func state() async throws -> PlayerState {
        try JSONDecoder().decode(PlayerState.self, from: await request(path: "/api/state"))
    }

    private func command(_ values: [(String, String)]) async throws {
        let query = values.map { URLQueryItem(name: $0.0, value: $0.1) }
        _ = try await request(path: "/api/command", method: "POST", query: query)
    }

    func play() async throws { try await command([("do", "play")]) }
    func pause() async throws { try await command([("do", "pause")]) }
    func toggle() async throws { try await command([("do", "toggle")]) }
    func next() async throws { try await command([("do", "next")]) }
    func previous() async throws { try await command([("do", "prev")]) }
    func seek(_ seconds: Int) async throws {
        try await command([("do", "seek"), ("value", String(max(0, seconds)))])
    }
    func setVolume(_ percent: Int) async throws {
        try await command([("do", "volume"), ("value", String(min(100, max(0, percent))))])
    }
    func setMode(_ mode: PlayMode) async throws {
        try await command([("do", "mode"), ("value", mode.rawValue)])
    }
    func playPath(_ path: String, list: String = "all", value: String = "") async throws {
        try await command([("do", "play_path"), ("path", path), ("list", list), ("value", value)])
    }
    func startScan() async throws { try await command([("do", "scan")]) }
    func playQueueIndex(_ index: Int) async throws {
        try await command([("do", "queue_index"), ("value", String(index))])
    }
    func setFavourite(_ path: String, starred: Bool? = nil) async throws {
        let value: String
        switch starred {
        case .some(true): value = "1"
        case .some(false): value = "0"
        case .none: value = ""
        }
        try await command([("do", "favourite"), ("path", path), ("value", value)])
    }

    func favourites() async throws -> [LibraryRow] {
        let data = try await request(path: "/api/favourites")
        guard
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let values = object["favourites"] as? [[String: Any]]
        else { return [] }
        return values.compactMap { item in
            guard let path = item["path"] as? String, !path.isEmpty else { return nil }
            let name = (item["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? URL(fileURLWithPath: path).lastPathComponent
            return LibraryRow(title: name, subtitle: item["artist"] as? String ?? "", path: path)
        }
    }

    func queue() async throws -> QueueWindow {
        try JSONDecoder().decode(QueueWindow.self, from: await request(path: "/api/queue"))
    }

    func downloadDatabase(to destination: URL) async throws -> Int64 {
        try await download(path: "/api/db", to: destination)
    }

    func downloadCovers(to destination: URL) async throws -> Int64 {
        try await download(path: "/api/covers", to: destination)
    }

    private func download(path: String, to destination: URL) async throws -> Int64 {
        var request = URLRequest(url: try makeURL(path: path), timeoutInterval: 60)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (temporaryURL, response) = try await session.download(for: request)
        guard let response = response as? HTTPURLResponse else { throw PlayerError.badResponse }
        guard (200..<300).contains(response.statusCode) else {
            if response.statusCode == 503 { throw PlayerError.scanning }
            if response.statusCode == 404 { throw PlayerError.missing }
            throw PlayerError.http(response.statusCode, "")
        }

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: nil)
        let partial = destination.appendingPathExtension("partial")
        let backup = destination.appendingPathExtension("previous")
        try? fileManager.removeItem(at: partial)
        try? fileManager.removeItem(at: backup)
        do {
            try fileManager.copyItem(at: temporaryURL, to: partial)
            let attributes = try fileManager.attributesOfItem(atPath: partial.path)
            let written = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            let expected = response.expectedContentLength
            if expected > 0 && written != expected {
                throw PlayerError.incompleteDownload(expected: expected, actual: written)
            }
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.moveItem(at: destination, to: backup)
            }
            do {
                try fileManager.moveItem(at: partial, to: destination)
                try? fileManager.removeItem(at: backup)
            } catch {
                if fileManager.fileExists(atPath: backup.path) && !fileManager.fileExists(atPath: destination.path) {
                    try? fileManager.moveItem(at: backup, to: destination)
                }
                throw error
            }
            return written
        } catch {
            try? fileManager.removeItem(at: partial)
            throw error
        }
    }

    func artwork(path: String) async -> Data? {
        do {
            let data = try await request(
                path: "/api/art",
                query: [URLQueryItem(name: "path", value: path)],
                timeout: 60
            )
            // Large covers are downsampled before caching; reject oversized payloads
            // before decoding them into an image.
            return data.isEmpty || data.count > 24 * 1024 * 1024 ? nil : data
        } catch {
            return nil
        }
    }
}

enum PlayerError: LocalizedError {
    case invalidURL
    case badResponse
    case http(Int, String)
    case scanning
    case missing
    case incompleteDownload(expected: Int64, actual: Int64)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return L10n.string("Could not create a player address.")
        case .badResponse: return L10n.string("The player returned an invalid response.")
        case .http(let code, _): return L10n.format("Player HTTP error (%d).", code)
        case .scanning: return L10n.string("The player is scanning the library. Try again when it has finished.")
        case .missing: return L10n.string("The player does not have that file.")
        case .incompleteDownload(let expected, let actual):
            return L10n.format("The download was incomplete (%lld of %lld bytes).", actual, expected)
        }
    }
}
