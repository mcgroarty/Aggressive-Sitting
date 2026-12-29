// CredentialStore.swift
// Aggressive Sitting
//
// Optional feed usernames and passwords live in the iOS Keychain as
// iCloud Keychain items (`kSecAttrSynchronizable`). That transfer path is
// independent of device backup and works only when iCloud Keychain is on.

import Foundation
import Security

/// Looks up and stores credentials by feed ID.
protocol CredentialStoring: AnyObject {
    func credentials(for feedID: UUID) throws -> FeedCredentials?
    func setCredentials(_ credentials: FeedCredentials?, for feedID: UUID) throws
    func deleteCredentials(for feedID: UUID) throws
}

enum CredentialStoreError: Error {
    case unexpectedStatus(OSStatus)
    case invalidData
}

/// In-memory store used by unit tests. Never talks to the real Keychain.
final class MemoryCredentialStore: CredentialStoring {
    private var items: [UUID: FeedCredentials] = [:]
    var setError: Error?
    var deleteError: Error?

    func credentials(for feedID: UUID) throws -> FeedCredentials? {
        items[feedID]
    }

    func setCredentials(_ credentials: FeedCredentials?, for feedID: UUID) throws {
        if let setError {
            throw setError
        }
        if let credentials, !credentials.isEmpty {
            items[feedID] = credentials
        } else {
            items.removeValue(forKey: feedID)
        }
    }

    func deleteCredentials(for feedID: UUID) throws {
        if let deleteError {
            throw deleteError
        }
        items.removeValue(forKey: feedID)
    }
}

/// Keychain-backed store. Items are synchronizable so iCloud Keychain can
/// copy them to a new iPhone.
final class KeychainCredentialStore: CredentialStoring {
    /// Service name groups this app's items. It matches the bundle ID
    /// prefix so the items stay associated with this app.
    private let service: String

    init(service: String = "me.mcgroarty.aggressive-sitting.feed-credentials") {
        self.service = service
    }

    func credentials(for feedID: UUID) throws -> FeedCredentials? {
        var query = baseQuery(feedID: feedID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw CredentialStoreError.unexpectedStatus(status)
        }
        guard let data = item as? Data else {
            throw CredentialStoreError.invalidData
        }
        return try JSONDecoder().decode(StoredCredentials.self, from: data).asCredentials
    }

    func setCredentials(_ credentials: FeedCredentials?, for feedID: UUID) throws {
        guard let credentials, !credentials.isEmpty else {
            try deleteCredentials(for: feedID)
            return
        }
        let data = try JSONEncoder().encode(StoredCredentials(credentials))
        var query = baseQuery(feedID: feedID)

        let existing = SecItemCopyMatching(query as CFDictionary, nil)
        if existing == errSecSuccess {
            let update: [String: Any] = [
                kSecValueData as String: data
            ]
            let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
            guard status == errSecSuccess else {
                throw CredentialStoreError.unexpectedStatus(status)
            }
            return
        }

        query[kSecValueData as String] = data
        // AfterFirstUnlock is required for synchronizable items; the
        // stricter WhenUnlocked class cannot sync through iCloud Keychain.
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw CredentialStoreError.unexpectedStatus(status)
        }
    }

    func deleteCredentials(for feedID: UUID) throws {
        let status = SecItemDelete(baseQuery(feedID: feedID) as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound {
            return
        }
        throw CredentialStoreError.unexpectedStatus(status)
    }

    /// Shared Keychain query for one feed.
    ///
    /// `kSecAttrSynchronizable` true marks the item for iCloud Keychain.
    /// The Security framework is a C API; Swift imports its constants as
    /// `CFString` values that we bridge into a dictionary.
    private func baseQuery(feedID: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: feedID.uuidString,
            kSecAttrSynchronizable as String: kCFBooleanTrue as Any
        ]
    }
}

/// Codable wrapper so the Keychain blob is JSON rather than a custom format.
private struct StoredCredentials: Codable {
    var username: String
    var password: String

    init(_ credentials: FeedCredentials) {
        username = credentials.username
        password = credentials.password
    }

    var asCredentials: FeedCredentials {
        FeedCredentials(username: username, password: password)
    }
}
