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
/// Timed files are tried first. If a timed download or parse fails, the
/// loader falls back to plain text when the feed provided one.
final class TranscriptLoader {
    private let fetcher: TranscriptFetching
    /// In-memory cache keyed by transcript URL. It lasts for this process
    /// only, which is enough to reopen the player without fetching again.
    private var cache: [String: ParsedTranscript] = [:]

    init(fetcher: TranscriptFetching) {
        self.fetcher = fetcher
    }

    func load(
        transcripts: [EpisodeTranscript],
        feedURL: URL,
        credentials: FeedCredentials?
    ) async -> ParsedTranscript? {
        let candidates = TranscriptSelector.ranked(transcripts)
        guard !candidates.isEmpty else { return nil }

        var plainFallback: EpisodeTranscript?
        for candidate in candidates {
            let format = TranscriptFormat.normalized(candidate.type)
            if format == .plain {
                // Keep the first plain link and try it only after timed
                // files have failed.
                if plainFallback == nil {
                    plainFallback = candidate
                }
                continue
            }
            if let parsed = await loadOne(candidate, feedURL: feedURL, credentials: credentials) {
                return parsed
            }
        }
        if let plainFallback {
            return await loadOne(plainFallback, feedURL: feedURL, credentials: credentials)
        }
        return nil
    }

    private func loadOne(
        _ transcript: EpisodeTranscript,
        feedURL: URL,
        credentials: FeedCredentials?
    ) async -> ParsedTranscript? {
        let key = transcript.url.absoluteString
        if let cached = cache[key] {
            return cached
        }
        do {
            let data = try await fetcher.fetchTranscriptData(
                url: transcript.url,
                feedURL: feedURL,
                credentials: credentials
            )
            guard let parsed = TranscriptParser.parse(data: data, type: transcript.type) else {
                return nil
            }
            cache[key] = parsed
            return parsed
        } catch {
            return nil
        }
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
