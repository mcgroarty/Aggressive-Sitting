// PersistenceStore.swift
// Aggressive Sitting
//
// Persistent app state other than credentials lives in Application Support
// so iCloud device backup includes it. Artwork caches go in Caches and are
// excluded from backup because they can be downloaded again.

import Foundation

enum PersistenceStoreError: Error, Equatable {
    /// Application Support could not be opened, so this store refuses to
    /// pretend that a temporary folder is durable storage.
    case unavailable
}

/// Reads and writes `AppSnapshot` as JSON on disk.
///
/// `JSONEncoder` / `JSONDecoder` are Foundation's serialization tools,
/// similar in role to writing a small custom format, but using JSON.
final class PersistenceStore {
    private let fileURL: URL
    private let fileManager: FileManager
    private let available: Bool
    /// Test hook: when set, `save` throws after this many successful writes.
    var successfulSaveLimit: Int?
    private var successfulSaves = 0

    /// Serial queue so snapshot writes do not run on the UI actor.
    /// A serial queue is the GCD equivalent of a mutex-protected worker.
    private let ioQueue = DispatchQueue(label: "me.mcgroarty.aggressive-sitting.persistence")

    /// Set when the state directory could not be created. Callers that
    /// need durable storage should treat this as a startup failure.
    private(set) var directoryCreationFailed = false

    /// - Parameter directory: Folder that will hold `state.json`. Tests
    ///   pass a temporary directory; the app passes Application Support.
    init(directory: URL, fileManager: FileManager = .default, available: Bool = true) {
        self.fileManager = fileManager
        self.fileURL = directory.appendingPathComponent("state.json")
        self.available = available
        if available {
            do {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                directoryCreationFailed = true
            }
        }
    }

    /// Store that refuses to load or save. Used when Application Support
    /// cannot be created, so state is never quietly written to a folder
    /// iOS may purge.
    static func unavailable() -> PersistenceStore {
        PersistenceStore(
            directory: URL(fileURLWithPath: "/dev/null/AggressiveSitting-unavailable"),
            available: false
        )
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
        let store = PersistenceStore(directory: directory, fileManager: fileManager)
        var isDirectory: ObjCBool = false
        let exists = fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory)
        if store.directoryCreationFailed || !exists || !isDirectory.boolValue {
            throw PersistenceStoreError.unavailable
        }
        return store
    }

    func load() throws -> AppSnapshot {
        guard available else { throw PersistenceStoreError.unavailable }
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return AppSnapshot()
        }
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode(AppSnapshot.self, from: data)
    }

    func save(_ snapshot: AppSnapshot) throws {
        guard available else { throw PersistenceStoreError.unavailable }
        if let successfulSaveLimit, successfulSaves >= successfulSaveLimit {
            throw PersistenceStoreError.unavailable
        }
        try ioQueue.sync {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(snapshot)
            // Atomic write: Foundation writes a temp file and then replaces
            // the destination, so a crash mid-save is less likely to corrupt
            // the previous snapshot. This is similar to write-then-rename.
            try data.write(to: fileURL, options: [.atomic])
        }
        successfulSaves += 1
    }

    /// Moves an unreadable `state.json` aside so a later save cannot
    /// destroy a file that might still be recoverable by hand.
    func quarantineUnreadableFile() throws {
        guard available else { throw PersistenceStoreError.unavailable }
        guard fileManager.fileExists(atPath: fileURL.path) else { return }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let quarantined = fileURL.deletingLastPathComponent()
            .appendingPathComponent("state.unreadable-\(stamp).json")
        try fileManager.moveItem(at: fileURL, to: quarantined)
    }

    var stateFileURL: URL { fileURL }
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
