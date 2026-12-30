// TranscriptLoader.swift
// Aggressive Sitting
//
// Downloads a transcript on demand and keeps a short in-memory cache.
// Nothing is written to disk, because the app is streaming-only.

import Foundation

protocol TranscriptFetching: AnyObject {
    func fetchTranscriptData(
        url: URL,
        feedURL: URL,
        credentials: FeedCredentials?
    ) async throws -> Data
}

enum TranscriptLoadError: Error, Equatable {
    case unavailable
    case tooLarge
    case insecureURL
    case httpStatus(Int)
}

/// Cache identity for one transcript file.
///
/// The feed's local ID is used instead of the feed URL. Removing a feed and
/// adding the same URL again creates a new ID, so the new subscription cannot
/// read the previous subscription's cached script.
private struct TranscriptCacheKey: Hashable {
    var feedID: UUID
    var transcriptURL: String
}

/// Generation counters for feed removal.
///
/// `removeFeed` is synchronous, but the loader is an actor. A lock lets
/// removal bump the generation immediately, before any late download can
/// write the cache again. This is the same idea as a C mutex around a
/// counter that other threads read.
private final class TranscriptFeedGate: @unchecked Sendable {
    private let lock = NSLock()
    private var generations: [UUID: UInt64] = [:]

    func generation(for feedID: UUID) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return generations[feedID, default: 0]
    }

    func invalidate(_ feedID: UUID) {
        lock.lock()
        generations[feedID, default: 0] += 1
        lock.unlock()
    }
}

/// Loads the best transcript for one episode.
///
/// This is an actor, so cache reads and writes cannot overlap. A plain
/// class would let two downloads resume on different threads and mutate
/// the same Swift dictionary, which is not thread-safe.
///
/// Timed files are tried first, then plain text. Every candidate in that
/// order is attempted until one downloads and parses.
actor TranscriptLoader {
    /// Keep only a few recent transcripts. Each file is already capped at
    /// 1 MiB, and a small count limit is enough for the episode in the
    /// player plus a few recently opened ones. An unbounded dictionary
    /// would grow for the life of the process as the owner browses feeds.
    static let cacheLimit = 8

    private let fetcher: TranscriptFetching
    private let gate = TranscriptFeedGate()
    /// Parsed transcripts keyed by the feed's local ID and transcript URL.
    private var cache: [TranscriptCacheKey: ParsedTranscript] = [:]
    /// Cache keys from least recently used to most recently used.
    private var recentKeys: [TranscriptCacheKey] = []
    /// Downloads already running for a cache key. A second caller waits
    /// for the same task instead of starting a duplicate request.
    private var inFlight: [TranscriptCacheKey: Task<ParsedTranscript?, Never>] = [:]

    init(fetcher: TranscriptFetching) {
        self.fetcher = fetcher
    }

    /// Drops one feed's cached transcripts and ignores any download that
    /// finishes after the feed was removed.
    ///
    /// The generation bump is synchronous so a late completion cannot
    /// repopulate the cache even if the actor has not yet run `purge`.
    nonisolated func invalidate(feedID: UUID) {
        gate.invalidate(feedID)
        Task { await self.purge(feedID: feedID) }
    }

    func load(
        transcripts: [EpisodeTranscript],
        feedID: UUID,
        feedURL: URL,
        credentials: FeedCredentials?
    ) async -> ParsedTranscript? {
        // `ranked` already places VTT, then SRT, then plain text. Trying
        // every entry means a failed first plain-text link does not hide a
        // later one, and a failed first VTT does not hide a second VTT.
        //
        // Capture the feed generation once. If the feed is removed during
        // the first download, a later candidate must not start a new fetch
        // with the removed feed's credentials.
        let generation = gate.generation(for: feedID)
        for candidate in TranscriptSelector.ranked(transcripts) {
            guard gate.generation(for: feedID) == generation else { return nil }
            if let parsed = await loadOne(
                candidate,
                feedID: feedID,
                feedURL: feedURL,
                credentials: credentials,
                generation: generation
            ) {
                return parsed
            }
        }
        return nil
    }

    private func loadOne(
        _ transcript: EpisodeTranscript,
        feedID: UUID,
        feedURL: URL,
        credentials: FeedCredentials?,
        generation: UInt64
    ) async -> ParsedTranscript? {
        let key = TranscriptCacheKey(feedID: feedID, transcriptURL: transcript.url.absoluteString)
        guard gate.generation(for: feedID) == generation else { return nil }
        if let cached = cache[key] {
            remember(key)
            return cached
        }
        if let running = inFlight[key] {
            let parsed = await running.value
            // The feed may have been removed while this caller was waiting.
            guard gate.generation(for: feedID) == generation else { return nil }
            return parsed
        }

        let fetcher = self.fetcher
        let task = Task<ParsedTranscript?, Never> {
            do {
                let data = try await fetcher.fetchTranscriptData(
                    url: transcript.url,
                    feedURL: feedURL,
                    credentials: credentials
                )
                try Task.checkCancellation()
                return TranscriptParser.parse(data: data, type: transcript.type)
            } catch {
                return nil
            }
        }
        inFlight[key] = task
        let parsed = await task.value
        if inFlight[key] == task {
            inFlight[key] = nil
        }
        // A removal bumps the generation. Do not store a result that
        // arrived for a subscription that is already gone.
        guard gate.generation(for: feedID) == generation else { return nil }
        if let parsed {
            store(parsed, for: key)
        }
        return parsed
    }

    /// Removes cached and in-flight work for one feed.
    private func purge(feedID: UUID) {
        for key in cache.keys where key.feedID == feedID {
            cache.removeValue(forKey: key)
        }
        recentKeys.removeAll { $0.feedID == feedID }
        let running = inFlight.filter { $0.key.feedID == feedID }
        for (key, task) in running {
            task.cancel()
            inFlight[key] = nil
        }
    }

    private func store(_ parsed: ParsedTranscript, for key: TranscriptCacheKey) {
        cache[key] = parsed
        remember(key)
        while recentKeys.count > Self.cacheLimit {
            let oldest = recentKeys.removeFirst()
            cache.removeValue(forKey: oldest)
        }
    }

    /// Moves `key` to the most-recently-used end of the list.
    private func remember(_ key: TranscriptCacheKey) {
        recentKeys.removeAll { $0 == key }
        recentKeys.append(key)
    }
}

/// URLSession download that re-checks credentials on every redirect and
/// stops if the file is larger than the transcript size cap.
final class TranscriptClient: TranscriptFetching {
    /// Tests inject a configuration whose protocol classes stub the network.
    /// Production uses an ephemeral session with the default protocols.
    private let configuration: URLSessionConfiguration

    init(configuration: URLSessionConfiguration = .ephemeral) {
        self.configuration = configuration
    }

    func fetchTranscriptData(
        url: URL,
        feedURL: URL,
        credentials: FeedCredentials?
    ) async throws -> Data {
        guard CredentialPolicy.isHTTPSURL(url) else {
            throw TranscriptLoadError.insecureURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("AggressiveSitting/1.0", forHTTPHeaderField: "User-Agent")
        request.httpShouldHandleCookies = false
        guard CredentialPolicy.applyAuthorization(
            to: &request,
            feedURL: feedURL,
            credentials: credentials
        ) else {
            throw TranscriptLoadError.insecureURL
        }

        // A fresh session per download keeps the redirect delegate's feed
        // URL tied to this request. Transcript fetches are infrequent.
        let delegate = TranscriptRedirectDelegate(feedURL: feedURL, credentials: credentials)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        // `finishTasksAndInvalidate` lets a transfer continue. On the error
        // and cancellation paths the session must be cancelled so an
        // oversized or endless body actually stops arriving.
        var shouldCancel = true
        defer {
            if shouldCancel {
                session.invalidateAndCancel()
            } else {
                session.finishTasksAndInvalidate()
            }
        }

        do {
            let data = try await withTaskCancellationHandler {
                try await readTranscript(session: session, request: request)
            } onCancel: {
                session.invalidateAndCancel()
            }
            shouldCancel = false
            return data
        } catch {
            throw error
        }
    }

    /// Reads the response body and stops once the size cap is exceeded.
    private func readTranscript(session: URLSession, request: URLRequest) async throws -> Data {
        let (bytes, response) = try await session.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw TranscriptLoadError.httpStatus(http.statusCode)
        }
        if response.expectedContentLength > Int64(TranscriptParser.maximumByteCount) {
            throw TranscriptLoadError.tooLarge
        }

        var data = Data()
        data.reserveCapacity(min(Int(max(response.expectedContentLength, 0)), TranscriptParser.maximumByteCount))
        for try await byte in bytes {
            try Task.checkCancellation()
            data.append(byte)
            if data.count > TranscriptParser.maximumByteCount {
                throw TranscriptLoadError.tooLarge
            }
        }
        if data.isEmpty {
            throw TranscriptLoadError.unavailable
        }
        return data
    }
}

/// Re-applies the feed credential policy to each redirect destination.
///
/// URLSession may copy the previous request's Authorization header. The
/// shared helper removes that header and adds it again only when the new
/// host is still the feed host.
private final class TranscriptRedirectDelegate: NSObject, URLSessionTaskDelegate {
    private let feedURL: URL
    private let credentials: FeedCredentials?

    init(feedURL: URL, credentials: FeedCredentials?) {
        self.feedURL = feedURL
        self.credentials = credentials
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let redirected = EpisodeAudioResourceLoaderPolicy.redirectedRequest(
            request,
            feedURL: feedURL,
            credentials: credentials
        )
        completionHandler(redirected)
    }
}
