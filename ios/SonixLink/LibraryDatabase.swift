import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Read-only access to the player's own SQLite index, downloaded verbatim.
actor LibraryDatabase {
    private var handle: OpaquePointer?

    func open(at url: URL) -> Bool {
        close()
        var database: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        guard result == SQLITE_OK, let database else {
            if let database { sqlite3_close_v2(database) }
            return false
        }
        sqlite3_busy_timeout(database, 2_000)
        handle = database
        return true
    }

    func close() {
        if let handle {
            sqlite3_close_v2(handle)
            self.handle = nil
        }
    }

    var isOpen: Bool { handle != nil }

    func trackCount() -> Int {
        scalarInt("SELECT COUNT(*) FROM MEDIA_TABLE")
    }

    func tracks() -> [LibraryRow] {
        rows("""
            SELECT name AS row_title, artist AS row_subtitle, path AS row_path, album AS row_album,
                   path AS row_art_path, mtime AS row_art_mtime, size AS row_art_size,
                   SUBSTR(sortkey, 1, 2) AS row_sortkey
            FROM MEDIA_TABLE WHERE path <> '' ORDER BY sortkey, name
            """)
    }

    func albums() -> [LibraryRow] {
        rows("""
            SELECT album AS row_title, '' AS row_subtitle, album AS row_filter,
                   (SELECT COUNT(*) FROM MEDIA_TABLE m WHERE m.album = t.album AND m.path <> '') AS row_count,
                   album AS row_album, SUBSTR(sortkey, 1, 2) AS row_sortkey
            FROM ALBUM_TABLE t WHERE album <> '' ORDER BY sortkey, album
            """)
    }

    func artists() -> [LibraryRow] {
        rows("""
            SELECT artist AS row_title, '' AS row_subtitle, artist AS row_filter,
                   (SELECT COUNT(*) FROM MEDIA_TABLE m WHERE m.artist = t.artist AND m.path <> '') AS row_count,
                   SUBSTR(sortkey, 1, 2) AS row_sortkey
            FROM ARTIST_TABLE t WHERE artist <> '' ORDER BY sortkey, artist
            """)
    }

    func albumArtists() -> [LibraryRow] {
        rows("""
            SELECT album_artist AS row_title, '' AS row_subtitle, album_artist AS row_filter,
                   (SELECT COUNT(*) FROM MEDIA_TABLE m WHERE m.album_artist = t.album_artist AND m.path <> '') AS row_count,
                   SUBSTR(sortkey, 1, 2) AS row_sortkey
            FROM ALBUM_ARTIST_TABLE t WHERE album_artist <> '' ORDER BY sortkey, album_artist
            """)
    }

    func genres() -> [LibraryRow] {
        rows("""
            SELECT genre AS row_title, '' AS row_subtitle, genre AS row_filter,
                   (SELECT COUNT(*) FROM MEDIA_TABLE m WHERE m.genre = t.genre AND m.path <> '') AS row_count
            FROM GENRE_TABLE t WHERE genre <> '' ORDER BY sortkey, genre
            """)
    }

    func favourites() -> [LibraryRow] {
        rows("""
            SELECT f.name AS row_title, f.artist AS row_subtitle, f.path AS row_path,
                   f.path AS row_art_path,
                   (SELECT m.mtime FROM MEDIA_TABLE m WHERE m.path = f.path) AS row_art_mtime,
                   (SELECT m.size FROM MEDIA_TABLE m WHERE m.path = f.path) AS row_art_size
            FROM FAVOURITES f ORDER BY f.added_at DESC
            """)
    }

    func playlists() -> [LibraryRow] {
        let names = textColumn("""
            SELECT name FROM sqlite_master
            WHERE type = 'table' AND name LIKE 'M3U\\_%' ESCAPE '\\'
            ORDER BY name
            """)
        return names.compactMap { table in
            guard table.hasPrefix("M3U_") else { return nil }
            let count = scalarInt("SELECT COUNT(*) FROM \(quoted(table))")
            return LibraryRow(title: String(table.dropFirst(4)), filter: table, count: count)
        }
    }

    func tracksOfAlbum(_ album: String) -> [LibraryRow] {
        rows("""
            SELECT name AS row_title, artist AS row_subtitle, path AS row_path, album AS row_album,
                   path AS row_art_path, mtime AS row_art_mtime, size AS row_art_size
            FROM MEDIA_TABLE WHERE album = ? AND path <> '' ORDER BY dis_id, sortkey, name
            """, [album])
    }

    func tracksOfArtist(_ artist: String) -> [LibraryRow] {
        rows("""
            SELECT name AS row_title, album AS row_subtitle, path AS row_path, album AS row_album,
                   path AS row_art_path, mtime AS row_art_mtime, size AS row_art_size
            FROM MEDIA_TABLE WHERE artist = ? AND path <> '' ORDER BY album, dis_id, sortkey, name
            """, [artist])
    }

    func tracksOfAlbumArtist(_ artist: String) -> [LibraryRow] {
        rows("""
            SELECT name AS row_title, album AS row_subtitle, path AS row_path, album AS row_album,
                   path AS row_art_path, mtime AS row_art_mtime, size AS row_art_size
            FROM MEDIA_TABLE WHERE album_artist = ? AND path <> '' ORDER BY album, dis_id, sortkey, name
            """, [artist])
    }

    func tracksOfGenre(_ genre: String) -> [LibraryRow] {
        rows("""
            SELECT name AS row_title, artist AS row_subtitle, path AS row_path, album AS row_album,
                   path AS row_art_path, mtime AS row_art_mtime, size AS row_art_size
            FROM MEDIA_TABLE WHERE genre = ? AND path <> '' ORDER BY sortkey, name
            """, [genre])
    }

    func tracksOfPlaylist(_ table: String) -> [LibraryRow] {
        guard table.hasPrefix("M3U_") else { return [] }
        return rows("""
            SELECT p.title AS row_title, p.artist AS row_subtitle, p.path AS row_path,
                   p.path AS row_art_path,
                   (SELECT m.mtime FROM MEDIA_TABLE m WHERE m.path = p.path) AS row_art_mtime,
                   (SELECT m.size FROM MEDIA_TABLE m WHERE m.path = p.path) AS row_art_size
            FROM \(quoted(table)) p WHERE p.path <> '' ORDER BY p.idx
            """)
    }

    func tracksByPaths(_ paths: [String]) -> [String: LibraryRow] {
        let wanted = Array(Set(paths.filter { !$0.isEmpty }))
        guard !wanted.isEmpty else { return [:] }
        var result: [String: LibraryRow] = [:]
        for chunk in stride(from: 0, to: wanted.count, by: 400).map({ Array(wanted[$0..<min($0 + 400, wanted.count)]) }) {
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let found = rows("""
                SELECT name AS row_title, artist AS row_subtitle, path AS row_path, album AS row_album,
                       path AS row_art_path, mtime AS row_art_mtime, size AS row_art_size
                FROM MEDIA_TABLE WHERE path IN (\(placeholders))
                """, chunk)
            for row in found { result[row.path] = row }
        }
        return result
    }

    func albumsMatching(_ text: String, limit: Int = 30) -> [LibraryRow] {
        guard let pattern = likePattern(text) else { return [] }
        let safeLimit = min(200, max(1, limit))
        return rows("""
            SELECT album AS row_title, '' AS row_subtitle, album AS row_filter,
                   (SELECT COUNT(*) FROM MEDIA_TABLE m WHERE m.album = t.album AND m.path <> '') AS row_count,
                   album AS row_album
            FROM ALBUM_TABLE t WHERE album LIKE ? ESCAPE '\\'
            ORDER BY sortkey, album LIMIT \(safeLimit)
            """, [pattern])
    }

    func artistsMatching(_ text: String, limit: Int = 30) -> [LibraryRow] {
        guard let pattern = likePattern(text) else { return [] }
        let safeLimit = min(200, max(1, limit))
        return rows("""
            SELECT artist AS row_title, '' AS row_subtitle, artist AS row_filter,
                   (SELECT COUNT(*) FROM MEDIA_TABLE m WHERE m.artist = t.artist AND m.path <> '') AS row_count
            FROM ARTIST_TABLE t WHERE artist LIKE ? ESCAPE '\\'
            ORDER BY sortkey, artist LIMIT \(safeLimit)
            """, [pattern])
    }

    func search(_ text: String, limit: Int = 300) -> [LibraryRow] {
        guard let pattern = likePattern(text) else { return [] }
        let safeLimit = min(2_000, max(1, limit))
        return rows("""
            SELECT name AS row_title, artist AS row_subtitle, path AS row_path, album AS row_album,
                   path AS row_art_path, mtime AS row_art_mtime, size AS row_art_size
            FROM MEDIA_TABLE
            WHERE path <> '' AND (name LIKE ? ESCAPE '\\' OR artist LIKE ? ESCAPE '\\' OR album LIKE ? ESCAPE '\\')
            ORDER BY sortkey, name LIMIT \(safeLimit)
            """, [pattern, pattern, pattern])
    }

    private func likePattern(_ text: String) -> String? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let escaped = clean.replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        return "%\(escaped)%"
    }

    private func quoted(_ identifier: String) -> String {
        "\"" + identifier.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private func textColumn(_ sql: String) -> [String] {
        guard let handle else { return [] }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return [] }
        defer { sqlite3_finalize(statement) }
        var values: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            values.append(columnText(statement, 0))
        }
        return values
    }

    private func scalarInt(_ sql: String) -> Int {
        guard let handle else { return 0 }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return 0 }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(statement, 0))
    }

    private func rows(_ sql: String, _ arguments: [String] = []) -> [LibraryRow] {
        guard let handle else { return [] }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return [] }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in arguments.enumerated() {
            value.withCString { pointer in
                sqlite3_bind_text(statement, Int32(offset + 1), pointer, -1, sqliteTransient)
            }
        }

        func index(_ name: String) -> Int32 {
            for column in 0..<sqlite3_column_count(statement) {
                if let raw = sqlite3_column_name(statement, column), String(cString: raw) == name {
                    return column
                }
            }
            return -1
        }
        let title = index("row_title")
        let subtitle = index("row_subtitle")
        let path = index("row_path")
        let filter = index("row_filter")
        let count = index("row_count")
        let album = index("row_album")
        let artPath = index("row_art_path")
        let artMtime = index("row_art_mtime")
        let artSize = index("row_art_size")
        let sortKey = index("row_sortkey")

        var output: [LibraryRow] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            output.append(LibraryRow(
                title: columnText(statement, title),
                subtitle: columnText(statement, subtitle),
                path: columnText(statement, path),
                filter: columnText(statement, filter),
                count: count >= 0 ? Int(sqlite3_column_int64(statement, count)) : 0,
                album: columnText(statement, album),
                artPath: columnText(statement, artPath),
                artMtime: artMtime >= 0 ? sqlite3_column_int64(statement, artMtime) : 0,
                artSize: artSize >= 0 ? sqlite3_column_int64(statement, artSize) : 0,
                sortKey: columnText(statement, sortKey)
            ))
        }
        return output
    }

    private func columnText(_ statement: OpaquePointer, _ index: Int32) -> String {
        guard index >= 0, let value = sqlite3_column_text(statement, index) else { return "" }
        let pointer = UnsafeRawPointer(value).assumingMemoryBound(to: CChar.self)
        return String(cString: pointer)
    }
}
