// PersistenceStore.swift
// Aggressive Sitting
//
// Persistent app state other than credentials lives in Application Support
// so iCloud device backup includes it. Artwork caches go in Caches and are
// excluded from backup because they can be downloaded again.

import Foundation

/// Reads and writes `AppSnapshot` as JSON on disk.
///
/// `JSONEncoder` / `JSONDecoder` are Foundation's serialization tools,
/// similar in role to writing a small custom format, but using JSON.
final class PersistenceStore {
    private let fileURL: URL
    private let fileManager: FileManager

    /// - Parameter directory: Folder that will hold `state.json`. Tests
    ///   pass a temporary directory; the app passes Application Support.
    init(directory: URL, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.fileURL = directory.appendingPathComponent("state.json")
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Default on-device location: Application Support/AggressiveSitting.
    static func applicationSupport(fileManager: FileManager = .default) throws -> PersistenceStore {
        let root = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = root.appendingPathComponent("AggressiveSitting", isDirectory: true)
        return PersistenceStore(directory: directory, fileManager: fileManager)
    }

    func load() throws -> AppSnapshot {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return AppSnapshot()
        }
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode(AppSnapshot.self, from: data)
    }

    func save(_ snapshot: AppSnapshot) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        // Atomic write: Foundation writes a temp file and then replaces
        // the destination, so a crash mid-save is less likely to corrupt
        // the previous snapshot. This is similar to write-then-rename.
        try data.write(to: fileURL, options: [.atomic])
    }
}

/// Recreatable artwork cache. Marked excluded from backup.
final class ArtworkCache {
    private let directory: URL
    private let fileManager: FileManager

    init(directory: URL, fileManager: FileManager = .default) {
        self.directory = directory
        self.fileManager = fileManager
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableDirectory = directory
        try? mutableDirectory.setResourceValues(values)
    }

    static func caches(fileManager: FileManager = .default) throws -> ArtworkCache {
        let root = try fileManager.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = root.appendingPathComponent("AggressiveSittingArtwork", isDirectory: true)
        return ArtworkCache(directory: directory, fileManager: fileManager)
    }

    func fileURL(for remoteURL: URL) -> URL {
        // A stable filename derived from the URL. `hashValue` is not
        // stable across launches, so use a simple sanitized absolute string.
        let name = remoteURL.absoluteString
            .addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? UUID().uuidString
        let clipped = String(name.suffix(180))
        return directory.appendingPathComponent(clipped)
    }

    func data(for remoteURL: URL) -> Data? {
        try? Data(contentsOf: fileURL(for: remoteURL))
    }

    func store(_ data: Data, for remoteURL: URL) {
        try? data.write(to: fileURL(for: remoteURL), options: [.atomic])
        var file = fileURL(for: remoteURL)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }

    func removeAll() {
        try? fileManager.removeItem(at: directory)
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    }
}
