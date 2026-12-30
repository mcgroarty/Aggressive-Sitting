// EpisodeAudioResourceLoaderTests.swift
// Aggressive Sitting
//
// Fictional hosts and response metadata keep these tests independent of
// network access while exercising the policy used by the resource-loader
// delegate.

import Foundation
import XCTest
import UniformTypeIdentifiers
@testable import AggressiveSitting

final class EpisodeAudioResourceLoaderTests: XCTestCase {
    func testRangeHeadersCoverBoundedToEndAndResumedRequests() {
        let bounded = EpisodeAudioResourceLoaderPolicy.requestRange(
            requestedOffset: 12,
            currentOffset: 12,
            requestedLength: 8,
            requestsAllDataToEnd: false
        )
        XCTAssertEqual(bounded.offset, 12)
        XCTAssertEqual(bounded.header, "bytes=12-19")

        let toEnd = EpisodeAudioResourceLoaderPolicy.requestRange(
            requestedOffset: 12,
            currentOffset: 12,
            requestedLength: 8,
            requestsAllDataToEnd: true
        )
        XCTAssertEqual(toEnd.offset, 12)
        XCTAssertEqual(toEnd.header, "bytes=12-")

        // AVFoundation's currentOffset can advance after a partial response.
        // The next request starts there and covers only the still-pending
        // portion of the original [50, 60) request.
        let resumed = EpisodeAudioResourceLoaderPolicy.requestRange(
            requestedOffset: 50,
            currentOffset: 53,
            requestedLength: 10,
            requestsAllDataToEnd: false
        )
        XCTAssertEqual(resumed.offset, 53)
        XCTAssertEqual(resumed.header, "bytes=53-59")
    }

    func testRangeWithoutDataRequestUsesSmallProbe() {
        XCTAssertEqual(
            EpisodeAudioResourceLoaderPolicy.rangeHeader(
                offset: 0,
                length: nil,
                requestsAllDataToEnd: false
            ),
            "bytes=0-1"
        )
    }

    func testContentRangeParserValidatesBoundsAndTotal() {
        XCTAssertEqual(
            EpisodeAudioResourceLoaderPolicy.parseContentRange("bytes 20-29/1000"),
            .init(start: 20, end: 29, total: 1000)
        )
        XCTAssertEqual(
            EpisodeAudioResourceLoaderPolicy.parseContentRange("bytes 20-29/*"),
            .init(start: 20, end: 29, total: nil)
        )
        XCTAssertNil(EpisodeAudioResourceLoaderPolicy.parseContentRange("bytes */1000"))
        XCTAssertNil(EpisodeAudioResourceLoaderPolicy.parseContentRange("bytes 20-29/29"))
        XCTAssertNil(EpisodeAudioResourceLoaderPolicy.parseContentRange("items 20-29/1000"))
    }

    func testPartialResponseReportsWholeResourceLengthAndValidContentType() throws {
        let response = try makeResponse(
            status: 206,
            headers: [
                "Content-Range": "bytes 20-29/1000",
                "Content-Length": "10",
                "Content-Type": "audio/mpeg"
            ]
        )

        guard case let .success(info) = EpisodeAudioResourceLoaderPolicy.evaluate(
            response: response,
            requestedOffset: 20
        ) else {
            return XCTFail("A matching partial response should be accepted.")
        }

        XCTAssertEqual(info.bytesToSkip, 0)
        XCTAssertEqual(info.contentLength, 1000, "Content-Range gives the complete resource size.")
        XCTAssertEqual(info.contentType, UTType(mimeType: "audio/mpeg")?.identifier)
        XCTAssertTrue(info.supportsByteRanges)
    }

    func testPartialResponseMustStartAtRequestedOffset() throws {
        let response = try makeResponse(
            status: 206,
            headers: ["Content-Range": "bytes 10-19/100"]
        )

        XCTAssertEqual(
            EpisodeAudioResourceLoaderPolicy.evaluate(response: response, requestedOffset: 20),
            .failure
        )
    }

    func testContentTypeUsesExtensionWhenResponseHasNoMIMEType() {
        XCTAssertEqual(
            EpisodeAudioResourceLoaderPolicy.contentType(
                mimeType: nil,
                url: URL(string: "https://media.example.net/episode.mp3")
            ),
            UTType(filenameExtension: "mp3")?.identifier
        )
    }

    func testSuccessfulFullResponseSkipsPrefixForSeekAndUsesExtensionFallback() throws {
        let response = try makeResponse(
            status: 200,
            url: URL(string: "https://media.example.net/episode.mp3")!,
            headers: [
                "Content-Length": "100",
                "Content-Type": "application/x-unmapped-audio"
            ]
        )

        guard case let .success(info) = EpisodeAudioResourceLoaderPolicy.evaluate(
            response: response,
            requestedOffset: 40
        ) else {
            return XCTFail("A successful full response should be accepted.")
        }

        XCTAssertEqual(info.bytesToSkip, 40)
        XCTAssertEqual(info.contentLength, 100)
        XCTAssertNotEqual(info.contentType, "application/x-unmapped-audio")
        XCTAssertEqual(
            info.contentType,
            UTType(filenameExtension: "mp3")?.identifier
        )
        XCTAssertTrue(info.supportsByteRanges, "The loader emulates seeking by discarding the prefix.")
    }

    func testContentTypeRejectsGenericDynamicAndNonMediaTypes() {
        for mimeType in ["application/octet-stream", "application/x-unmapped-audio", "text/plain"] {
            for fileExtension in ["mp3", "m4a"] {
                XCTAssertEqual(
                    EpisodeAudioResourceLoaderPolicy.contentType(
                        mimeType: mimeType,
                        url: URL(string: "https://media.example.net/episode.\(fileExtension)")
                    ),
                    UTType(filenameExtension: fileExtension)?.identifier
                )
            }
        }
        for fileExtension in ["txt", "unmappedextension"] {
            XCTAssertNil(
                EpisodeAudioResourceLoaderPolicy.contentType(
                    mimeType: "application/octet-stream",
                    url: URL(string: "https://media.example.net/episode.\(fileExtension)")
                )
            )
        }
        XCTAssertNil(EpisodeAudioResourceLoaderPolicy.contentType(mimeType: nil, url: nil))
    }

    func testMetadataRequiresKnownWholeResourceLength() throws {
        for response in [
            try makeResponse(status: 206, headers: ["Content-Range": "bytes 0-1/*", "Content-Length": "2"]),
            try makeResponse(status: 200, headers: ["Transfer-Encoding": "chunked"])
        ] {
            XCTAssertEqual(
                EpisodeAudioResourceLoaderPolicy.evaluate(
                    response: response,
                    requestedOffset: 0,
                    requiresContentInformation: true
                ),
                .failure
            )
        }
        for response in [
            try makeResponse(status: 206, headers: ["Content-Range": "bytes 0-1/100"]),
            try makeResponse(status: 200, headers: ["Content-Length": "100"])
        ] {
            guard case let .success(info) = EpisodeAudioResourceLoaderPolicy.evaluate(
                response: response,
                requestedOffset: 0,
                requiresContentInformation: true
            ) else {
                return XCTFail("Known resource lengths must remain accepted.")
            }
            XCTAssertEqual(info.contentLength, 100)
        }
    }

    func testOpenEndedStreamMustReachKnownResourceEnd() {
        for currentOffset in [Int64(20), 30, 999, 1000] {
            XCTAssertEqual(
                EpisodeAudioResourceLoaderPolicy.isCompleteAtEndOfStream(
                    requestedOffset: 20,
                    requestedLength: 10,
                    currentOffset: currentOffset,
                    requestsAllDataToEnd: true,
                    contentLength: 1000
                ),
                currentOffset == 1000
            )
        }
        XCTAssertTrue(
            EpisodeAudioResourceLoaderPolicy.isCompleteAtEndOfStream(
                requestedOffset: 20,
                requestedLength: 10,
                currentOffset: 30,
                requestsAllDataToEnd: true,
                contentLength: nil
            ),
            "For data-only requests with no total, network EOF determines the end."
        )
    }

    func testBoundedStreamCompletesAtRequestedEndOrResourceEnd() {
        for (currentOffset, contentLength, expected) in [
            (Int64(25), Optional<Int64>.some(1000), false),
            (30, .some(1000), true),
            (25, .some(25), true),
            (25, nil, false),
            (30, nil, true)
        ] {
            XCTAssertEqual(
                EpisodeAudioResourceLoaderPolicy.isCompleteAtEndOfStream(
                    requestedOffset: 20,
                    requestedLength: 10,
                    currentOffset: currentOffset,
                    requestsAllDataToEnd: false,
                    contentLength: contentLength
                ),
                expected
            )
        }
    }

    func testOnlyFullAndPartialResponsesAreAccepted() throws {
        for status in [201, 203, 204] {
            XCTAssertEqual(
                EpisodeAudioResourceLoaderPolicy.evaluate(
                    response: try makeResponse(status: status, headers: ["Content-Length": "100"]),
                    requestedOffset: 40
                ),
                .failure
            )
        }
    }

    func testContentTypeFallsBackToOriginalRequestURLAfterRedirect() throws {
        let response = try makeResponse(
            status: 206,
            url: URL(string: "https://cdn.example.net/blob/abc123")!,
            headers: ["Content-Range": "bytes 0-9/100", "Content-Type": "application/octet-stream"]
        )
        guard case let .success(info) = EpisodeAudioResourceLoaderPolicy.evaluate(
            response: response,
            requestedOffset: 0,
            fallbackURL: URL(string: "aggressivesitting-audio://media.example.net/episode.mp3")
        ) else {
            return XCTFail("The response should be accepted.")
        }
        XCTAssertEqual(info.contentType, UTType(filenameExtension: "mp3")?.identifier)
    }

    func testProbedLengthSurvivesLaterUnknownTotalResponse() throws {
        // Request 1 (metadata probe) learns 1000; request 2 reports `/*`.
        let later = try makeResponse(status: 206, headers: ["Content-Range": "bytes 20-29/*"])
        guard case let .success(info) = EpisodeAudioResourceLoaderPolicy.evaluate(
            response: later,
            requestedOffset: 20
        ) else {
            return XCTFail("The response should be accepted.")
        }
        XCTAssertNil(info.contentLength)
        guard case let .success(resolvedInfo) = EpisodeAudioResourceLoaderPolicy.evaluate(
            response: later,
            requestedOffset: 20,
            requiresContentInformation: true,
            knownContentLength: 1000
        ) else {
            return XCTFail("A known length must satisfy a later metadata request.")
        }
        let resolved = resolvedInfo.contentLength
        XCTAssertEqual(resolved, 1000)
        XCTAssertFalse(
            EpisodeAudioResourceLoaderPolicy.isCompleteAtEndOfStream(
                requestedOffset: 20,
                requestedLength: 10,
                currentOffset: 30,
                requestsAllDataToEnd: true,
                contentLength: resolved
            ),
            "EOF at 30 must not count as the end when the probe reported 1000 bytes."
        )
    }

    func testUnauthorizedAndForbiddenResponsesFail() throws {
        for status in [401, 403] {
            let response = try makeResponse(status: status)
            XCTAssertEqual(
                EpisodeAudioResourceLoaderPolicy.evaluate(response: response, requestedOffset: 0),
                .failure,
                "HTTP \(status) must not be treated as an audio stream."
            )
        }
    }

    func testRedirectReappliesCredentialsOnlyToSameHTTPSHost() throws {
        let feed = URL(string: "https://feeds.example.com/show.xml")!
        let credentials = FeedCredentials(username: "listener", password: "secret")
        let leakedHeader = "Basic bGVha2VkOmNyZWRlbnRpYWw="

        var sameHost = URLRequest(url: URL(string: "https://feeds.example.com/audio.mp3")!)
        sameHost.setValue(leakedHeader, forHTTPHeaderField: "Authorization")
        let sameHostResult = try XCTUnwrap(
            EpisodeAudioResourceLoaderPolicy.redirectedRequest(
                sameHost,
                feedURL: feed,
                credentials: credentials
            )
        )
        XCTAssertEqual(
            sameHostResult.value(forHTTPHeaderField: "Authorization"),
            CredentialPolicy.basicAuthorizationHeader(username: "listener", password: "secret")
        )

        var crossHost = URLRequest(url: URL(string: "https://cdn.example.net/audio.mp3")!)
        crossHost.setValue(leakedHeader, forHTTPHeaderField: "Authorization")
        let crossHostResult = try XCTUnwrap(
            EpisodeAudioResourceLoaderPolicy.redirectedRequest(
                crossHost,
                feedURL: feed,
                credentials: credentials
            )
        )
        XCTAssertNil(crossHostResult.value(forHTTPHeaderField: "Authorization"))
    }

    func testHTTPRedirectIsRejected() {
        let request = URLRequest(url: URL(string: "http://feeds.example.com/audio.mp3")!)
        XCTAssertNil(
            EpisodeAudioResourceLoaderPolicy.redirectedRequest(
                request,
                feedURL: URL(string: "https://feeds.example.com/show.xml")!,
                credentials: FeedCredentials(username: "listener", password: "secret")
            )
        )
    }

    func testRequestRegistryRemovesCancelledRequestAndClearsRemainingRequests() throws {
        final class RequestToken {}
        let first = RequestToken()
        let second = RequestToken()
        var registry = EpisodeAudioRequestRegistry<RequestToken>()
        registry.insert(first, for: 1)
        registry.insert(second, for: 2)

        let cancelled = try XCTUnwrap(registry.removeFirst { $0 === first })
        XCTAssertTrue(cancelled === first)
        XCTAssertEqual(registry.count, 1)
        XCTAssertNil(registry[1], "A cancelled task must not be found by a late callback.")
        XCTAssertNil(registry.removeFirst { $0 === first }, "Cancellation bookkeeping is exactly-once.")
        XCTAssertTrue(registry[2] === second)

        let remaining = registry.removeAll()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertTrue(remaining.first === second)
        XCTAssertEqual(registry.count, 0)
    }

    private func makeResponse(
        status: Int,
        url: URL = URL(string: "https://media.example.net/episode.mp3")!,
        headers: [String: String] = [:]
    ) throws -> HTTPURLResponse {
        try XCTUnwrap(
            HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            )
        )
    }
}
