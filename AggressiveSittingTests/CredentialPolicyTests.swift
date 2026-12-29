// CredentialPolicyTests.swift
// Aggressive Sitting
//
// Fictional hosts only. These tests check that credentials stay on HTTPS
// and on the exact feed host.

import XCTest
@testable import AggressiveSitting

final class CredentialPolicyTests: XCTestCase {
    func testHTTPSFeedURLIsAllowed() {
        let url = URL(string: "https://feeds.example.com/show.xml")!
        XCTAssertTrue(CredentialPolicy.isAllowedFeedURL(url))
    }

    func testHTTPFeedURLIsRejected() {
        let url = URL(string: "http://feeds.example.com/show.xml")!
        XCTAssertFalse(CredentialPolicy.isAllowedFeedURL(url))
    }

    func testCredentialsAreSentToExactFeedHost() {
        let feed = URL(string: "https://feeds.example.com/show.xml")!
        let audio = URL(string: "https://feeds.example.com/audio/one.mp3")!
        XCTAssertTrue(CredentialPolicy.shouldSendCredentials(feedURL: feed, assetURL: audio))
    }

    func testCredentialsAreNotSentToAnotherHost() {
        let feed = URL(string: "https://feeds.example.com/show.xml")!
        let cdn = URL(string: "https://cdn.example.net/audio/one.mp3")!
        XCTAssertFalse(CredentialPolicy.shouldSendCredentials(feedURL: feed, assetURL: cdn))
    }

    func testCredentialsAreNotSentOverHTTP() {
        let feed = URL(string: "https://feeds.example.com/show.xml")!
        let audio = URL(string: "http://feeds.example.com/audio/one.mp3")!
        XCTAssertFalse(CredentialPolicy.shouldSendCredentials(feedURL: feed, assetURL: audio))
    }

    func testSubdomainIsNotTheExactHost() {
        let feed = URL(string: "https://example.com/show.xml")!
        let asset = URL(string: "https://cdn.example.com/art.png")!
        XCTAssertFalse(CredentialPolicy.shouldSendCredentials(feedURL: feed, assetURL: asset))
    }

    func testEmptyCredentialsProduceNoHeader() {
        XCTAssertNil(CredentialPolicy.basicAuthorizationHeader(username: "", password: ""))
    }

    func testBasicHeaderEncodesUsernameAndPassword() {
        let header = CredentialPolicy.basicAuthorizationHeader(username: "listener", password: "secret")
        XCTAssertEqual(header, "Basic bGlzdGVuZXI6c2VjcmV0")
    }

    func testFeedURLWithUserinfoIsRejected() {
        let url = URL(string: "https://listener:secret@feeds.example.com/show.xml")!
        XCTAssertFalse(CredentialPolicy.isAllowedFeedURL(url))
    }

    func testNonHTTPSAssetURLsAreRejected() {
        XCTAssertFalse(CredentialPolicy.isHTTPSURL(URL(string: "http://feeds.example.com/art.png")!))
        XCTAssertFalse(CredentialPolicy.isHTTPSURL(URL(string: "ftp://feeds.example.com/art.png")!))
        XCTAssertFalse(CredentialPolicy.isHTTPSURL(URL(string: "file:///tmp/art.png")!))
        XCTAssertTrue(CredentialPolicy.isHTTPSURL(URL(string: "https://feeds.example.com/art.png")!))
    }
}
