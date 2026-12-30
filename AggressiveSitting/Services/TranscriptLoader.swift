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
    /// Parsed transcripts keyed by feed URL and transcript URL.
    private var cache: [String: ParsedTranscript] = [:]
    /// Cache keys from least recently used to most recently used.
    private var recentKeys: [String] = []
    /// Callers waiting for a download that is already running for a cache
    /// key. The first caller performs the fetch; later callers suspend here
    /// and receive the same result. This is the actor equivalent of a
    /// condition variable: the waiter sleeps until the fetch finishes.
    private var waiters: [String: [CheckedContinuation<ParsedTranscript?, Never>]] = [:]

    init(fetcher: TranscriptFetching) {
        self.fetcher = fetcher
    }

    func load(
        transcripts: [EpisodeTranscript],
        feedURL: URL,
        credentials: FeedCredentials?
    ) async -> ParsedTranscript? {
        // `ranked` already places VTT, then SRT, then plain text. Trying
        // every entry means a failed first plain-text link does not hide a
        // later one, and a failed first VTT does not hide a second VTT.
        for candidate in TranscriptSelector.ranked(transcripts) {
            if let parsed = await loadOne(candidate, feedURL: feedURL, credentials: credentials) {
                return parsed
            }
        }
        return nil
    }

    private func loadOne(
        _ transcript: EpisodeTranscript,
        feedURL: URL,
        credentials: FeedCredentials?
    ) async -> ParsedTranscript? {
        // Include the feed URL so two feeds that reuse a path cannot share
        // a cache entry that was fetched with the other feed's credentials.
        let key = feedURL.absoluteString + "\n" + transcript.url.absoluteString
        if let cached = cache[key] {
            remember(key)
            return cached
        }
        if waiters[key] != nil {
            return await withCheckedContinuation { continuation in
                waiters[key, default: []].append(continuation)
            }
        }
        // An empty waiter list marks this key as in flight before the
        // download suspends. A second caller then waits instead of fetching.
        waiters[key] = []

        let parsed: ParsedTranscript?
        do {
            let data = try await fetcher.fetchTranscriptData(
                url: transcript.url,
                feedURL: feedURL,
                credentials: credentials
            )
            parsed = TranscriptParser.parse(data: data, type: transcript.type)
        } catch {
            parsed = nil
        }
        if let parsed {
            store(parsed, for: key)
        }
        let pending = waiters.removeValue(forKey: key) ?? []
        for continuation in pending {
            continuation.resume(returning: parsed)
        }
        return parsed
    }

    private func store(_ parsed: ParsedTranscript, for key: String) {
        cache[key] = parsed
        remember(key)
        while recentKeys.count > Self.cacheLimit {
            let oldest = recentKeys.removeFirst()
            cache.removeValue(forKey: oldest)
        }
    }

    /// Moves `key` to the most-recently-used end of the list.
    private func remember(_ key: String) {
        recentKeys.removeAll { $0 == key }
        recentKeys.append(key)
    }
}

/// URLSession download that re-checks credentials on every redirect and
/// stops if the file is larger than the transcript size cap.
final class TranscriptClient: TranscriptFetching {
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
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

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
