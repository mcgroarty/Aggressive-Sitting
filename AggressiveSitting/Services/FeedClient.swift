// FeedClient.swift
// Aggressive Sitting
//
// Downloads RSS documents and artwork. Credentials are attached only when
// `CredentialPolicy` says the request is HTTPS to the feed's exact host.

import Foundation

protocol FeedFetching: AnyObject {
    func fetchFeed(url: URL, credentials: FeedCredentials?) async throws -> ParsedFeed
    func fetchData(url: URL, feedURL: URL, credentials: FeedCredentials?) async throws -> Data
}

enum FeedClientError: Error, Equatable {
    case insecureFeedURL
    case httpStatus(Int)
    case emptyResponse
}

/// `URLSession` client. `URLSession` is Apple's HTTP stack, comparable to
/// using libcurl but integrated with the OS credential and ATS rules.
final class FeedClient: FeedFetching {
    private let session: URLSession
    private let parser: RSSParser

    init(session: URLSession = .shared, parser: RSSParser = RSSParser()) {
        self.session = session
        self.parser = parser
    }

    func fetchFeed(url: URL, credentials: FeedCredentials?) async throws -> ParsedFeed {
        guard CredentialPolicy.isAllowedFeedURL(url) else {
            throw FeedClientError.insecureFeedURL
        }
        let data = try await fetchData(url: url, feedURL: url, credentials: credentials)
        return try parser.parse(data: data)
    }

    func fetchData(url: URL, feedURL: URL, credentials: FeedCredentials?) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("AggressiveSitting/1.0", forHTTPHeaderField: "User-Agent")

        if
            let credentials,
            !credentials.isEmpty,
            CredentialPolicy.shouldSendCredentials(feedURL: feedURL, assetURL: url),
            let header = CredentialPolicy.basicAuthorizationHeader(
                username: credentials.username,
                password: credentials.password
            )
        {
            request.setValue(header, forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw FeedClientError.httpStatus(http.statusCode)
        }
        if data.isEmpty {
            throw FeedClientError.emptyResponse
        }
        return data
    }
}
