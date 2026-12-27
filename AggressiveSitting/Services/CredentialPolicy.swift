// CredentialPolicy.swift
// Aggressive Sitting
//
// Optional feed credentials may be sent only over HTTPS and only to the
// exact host of the feed URL. Artwork or audio on a CDN is a different
// host, so those requests go out without the feed password.

import Foundation

/// Rules for attaching optional feed credentials to a network request.
enum CredentialPolicy {
    /// True when `url` is an HTTPS URL with a host and no embedded userinfo.
    ///
    /// Userinfo such as `https://listener:secret@feeds.example.com/show.xml`
    /// is rejected so a password cannot be saved in Application Support.
    /// Credentials belong only in the separate username and password fields.
    static func isAllowedFeedURL(_ url: URL) -> Bool {
        isHTTPSURL(url) && url.user == nil && url.password == nil
    }

    /// True when `url` is HTTPS with a nonempty host.
    ///
    /// Feed documents, artwork, and episode audio all use this rule. The
    /// app does not add App Transport Security exceptions for HTTP media.
    static func isHTTPSURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" else {
            return false
        }
        guard let host = url.host, !host.isEmpty else {
            return false
        }
        // Embedded userinfo would otherwise be saved in the feed snapshot.
        return url.user == nil && url.password == nil
    }

    /// True when credentials for `feedURL` may be sent with a request to
    /// `assetURL`.
    ///
    /// Host comparison is case-insensitive, matching DNS. Subdomains do
    /// not match: `cdn.example.com` is not `example.com`. Ports are
    /// ignored because the design talks about the host, not the origin.
    static func shouldSendCredentials(feedURL: URL, assetURL: URL) -> Bool {
        guard isAllowedFeedURL(feedURL), isHTTPSURL(assetURL) else {
            return false
        }
        guard
            let feedHost = feedURL.host?.lowercased(),
            let assetHost = assetURL.host?.lowercased()
        else {
            return false
        }
        return feedHost == assetHost
    }

    /// Builds an HTTP Basic `Authorization` header value.
    ///
    /// Returns `nil` when both username and password are empty, which
    /// means "this feed has no credentials."
    static func basicAuthorizationHeader(username: String, password: String) -> String? {
        if username.isEmpty && password.isEmpty {
            return nil
        }
        let raw = "\(username):\(password)"
        // `Data` is Foundation's byte buffer, similar to a byte vector.
        // Base64 is the encoding HTTP Basic authentication requires.
        let encoded = Data(raw.utf8).base64EncodedString()
        return "Basic \(encoded)"
    }
}

/// Username and password for one feed. Never written to Application Support.
struct FeedCredentials: Equatable {
    var username: String
    var password: String

    var isEmpty: Bool {
        username.isEmpty && password.isEmpty
    }
}
