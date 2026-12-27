// PersistenceStoreTests.swift
// Aggressive Sitting
//
// Round-trips fictional feed state through a temporary directory.

import XCTest
@testable import AggressiveSitting

final class PersistenceStoreTests: XCTestCase {
    func testSaveAndLoadSnapshot() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AggressiveSittingTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = PersistenceStore(directory: directory)
        let feed = Feed(
            url: URL(string: "https://feeds.example.com/show.xml")!,
            title: "Example Meditation Podcast"
        )
        var snapshot = AppSnapshot(feeds: [feed])
        snapshot.progressByFeed[feed.id.uuidString] = [
            "episode-newer": EpisodeProgress(played: true, resumePosition: 0, healthSampleID: UUID())
        ]

        try store.save(snapshot)
        let loaded = try store.load()
        XCTAssertEqual(loaded.feeds.map(\.title), ["Example Meditation Podcast"])
        XCTAssertEqual(loaded.progressByFeed[feed.id.uuidString]?["episode-newer"]?.played, true)
    }

    func testMissingFileLoadsEmptySnapshot() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AggressiveSittingTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = PersistenceStore(directory: directory)
        let loaded = try store.load()
        XCTAssertTrue(loaded.feeds.isEmpty)
    }
}
