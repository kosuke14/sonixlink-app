import CoreGraphics
import Foundation
import SQLite3
import UIKit

actor ThumbnailStore {
    private var handle: OpaquePointer?
    private let cache = NSCache<NSString, UIImage>()
    private var misses = Set<String>()
    private var albumKeys: [String: String] = [:]

    init() {
        cache.countLimit = 96
        cache.totalCostLimit = 16 * 1024 * 1024
    }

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
        cache.removeAllObjects()
        misses.removeAll()
        albumKeys.removeAll()
    }

    func indexAlbums(using tracks: [LibraryRow]) {
        let present = allKeys()
        guard !present.isEmpty else {
            albumKeys = [:]
            return
        }
        var indexed: [String: String] = [:]
        for row in tracks {
            guard !row.album.isEmpty, indexed[row.album] == nil,
                  !row.artPath.isEmpty, row.artMtime > 0, row.artSize > 0 else { continue }
            let key = Self.key(path: row.artPath, mtime: row.artMtime, size: row.artSize)
            if present.contains(key) { indexed[row.album] = key }
        }
        albumKeys = indexed
    }

    func thumbnail(for row: LibraryRow) -> UIImage? {
        if !row.artPath.isEmpty, row.artMtime > 0, row.artSize > 0 {
            return image(forKey: Self.key(path: row.artPath, mtime: row.artMtime, size: row.artSize))
        }
        if !row.album.isEmpty, let key = albumKeys[row.album] {
            return image(forKey: key)
        }
        return nil
    }

    private func allKeys() -> Set<String> {
        guard let handle else { return [] }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT key FROM thumbs WHERE w > 0 AND h > 0", -1, &statement, nil) == SQLITE_OK,
              let statement else { return [] }
        defer { sqlite3_finalize(statement) }
        var keys = Set<String>()
        while sqlite3_step(statement) == SQLITE_ROW {
            if let raw = sqlite3_column_text(statement, 0) {
                keys.insert(String(cString: raw))
            }
        }
        return keys
    }

    private func image(forKey key: String) -> UIImage? {
        if let cached = cache.object(forKey: key as NSString) { return cached }
        guard !misses.contains(key), let handle else { return nil }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT w, h, pixels FROM thumbs WHERE key = ? LIMIT 1", -1, &statement, nil) == SQLITE_OK,
              let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        key.withCString { pointer in
            sqlite3_bind_text(statement, 1, pointer, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            rememberMiss(key)
            return nil
        }

        let width = Int(sqlite3_column_int(statement, 0))
        let height = Int(sqlite3_column_int(statement, 1))
        let byteCount = Int(sqlite3_column_bytes(statement, 2))
        guard width > 0, height > 0, width <= 512, height <= 512,
              byteCount >= width * height * 2,
              let pixels = sqlite3_column_blob(statement, 2) else {
            rememberMiss(key)
            return nil
        }

        let source = pixels.assumingMemoryBound(to: UInt8.self)
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for pixel in 0..<(width * height) {
            let value = UInt16(source[pixel * 2]) | (UInt16(source[pixel * 2 + 1]) << 8)
            let red = UInt8((value >> 11) & 0x1f)
            let green = UInt8((value >> 5) & 0x3f)
            let blue = UInt8(value & 0x1f)
            let offset = pixel * 4
            rgba[offset] = (red << 3) | (red >> 2)
            rgba[offset + 1] = (green << 2) | (green >> 4)
            rgba[offset + 2] = (blue << 3) | (blue >> 2)
            rgba[offset + 3] = 255
        }

        let data = Data(rgba) as CFData
        guard let provider = CGDataProvider(data: data),
              let cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue).union(.byteOrder32Big),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            rememberMiss(key)
            return nil
        }
        let image = UIImage(cgImage: cgImage)
        cache.setObject(image, forKey: key as NSString, cost: width * height * 4)
        return image
    }

    private func rememberMiss(_ key: String) {
        if misses.count >= 4_000 { misses.removeAll(keepingCapacity: true) }
        misses.insert(key)
    }

    private static func key(path: String, mtime: Int64, size: Int64) -> String {
        let material = "\(path)|72|f|\(mtime)|\(size)"
        var hash: UInt64 = 1_469_598_103_934_665_603
        for byte in material.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: max(0, 16 - hex.count)) + hex
    }
}
