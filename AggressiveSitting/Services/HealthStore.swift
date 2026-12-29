// HealthStore.swift
// Aggressive Sitting
//
// Writes and deletes mindful sessions in Apple Health. Each sample carries
// an app-generated UUID in metadata so the matching record can be removed
// later, including after the app's local state is restored onto a new phone.

import Foundation
import HealthKit

/// Abstraction so unit tests can credit and withdraw without HealthKit UI.
protocol HealthStoring: AnyObject {
    func requestAuthorization() async throws
    func saveMindfulSession(id: UUID, duration: TimeInterval, endedAt: Date) async throws
    func deleteMindfulSession(id: UUID) async throws
}

enum HealthStoreError: Error, Equatable {
    case healthDataUnavailable
    case notAuthorized
    case sampleNotFound
}

/// Real HealthKit implementation.
///
/// This store writes and queries samples on demand. It does not start
/// `HKObserverQuery` updates or call `enableBackgroundDelivery`, so the
/// app entitlements claim HealthKit without background delivery.
final class HealthKitMindfulStore: HealthStoring {
    private let store = HKHealthStore()

    private var mindfulType: HKCategoryType {
        HKCategoryType(.mindfulSession)
    }

    func requestAuthorization() async throws {
        guard HKHealthStore.isHealthDataAvailable() else {
            throw HealthStoreError.healthDataUnavailable
        }
        // `toShare` is write access; `read` is needed to find the sample
        // again when the user marks an episode unplayed.
        try await store.requestAuthorization(toShare: [mindfulType], read: [mindfulType])
    }

    func saveMindfulSession(id: UUID, duration: TimeInterval, endedAt: Date) async throws {
        guard duration > 0 else { return }
        try await requestAuthorization()

        let status = store.authorizationStatus(for: mindfulType)
        if status == .sharingDenied {
            throw HealthStoreError.notAuthorized
        }

        // Credit uses the episode length, not the wall-clock time spent
        // listening. The sample ends "now" and starts `duration` earlier
        // so Health shows a session of the full episode length.
        let start = endedAt.addingTimeInterval(-duration)
        let sample = HKCategorySample(
            type: mindfulType,
            value: HKCategoryValue.notApplicable.rawValue,
            start: start,
            end: endedAt,
            metadata: [
                // ExternalUUID labels the sample for withdrawal. HealthKit
                // does not treat that key as unique, so a retry could write
                // a second session with the same label.
                HKMetadataKeyExternalUUID: id.uuidString,
                // SyncIdentifier plus a stable version makes a retry of the
                // same award replace or ignore the existing sample instead
                // of inserting a duplicate. Both keys must be set together.
                HKMetadataKeySyncIdentifier: id.uuidString,
                HKMetadataKeySyncVersion: 1
            ]
        )
        try await store.save(sample)
    }

    func deleteMindfulSession(id: UUID) async throws {
        try await requestAuthorization()
        guard HKHealthStore.isHealthDataAvailable() else {
            throw HealthStoreError.healthDataUnavailable
        }

        let predicate = HKQuery.predicateForObjects(
            withMetadataKey: HKMetadataKeyExternalUUID,
            allowedValues: [id.uuidString]
        )
        // A thrown query is ambiguous: keep the local association.
        let samples = try await querySamples(predicate: predicate)
        if !samples.isEmpty {
            try await store.delete(samples)
            return
        }

        // HealthKit hides read-authorization status. An empty result after
        // sharing was denied is therefore ambiguous, so withdrawal fails
        // and played state stays put. A successful empty query while
        // sharing is authorized is treated as a genuine deletion, which
        // lets a restore still clear played state when the sample is gone.
        if store.authorizationStatus(for: mindfulType) != .sharingAuthorized {
            throw HealthStoreError.notAuthorized
        }
    }

    /// Wraps HealthKit's callback query in Swift concurrency.
    ///
    /// `withCheckedThrowingContinuation` is the bridge from a C-style
    /// completion handler to `async/await`, similar to turning a callback
    /// into a future.
    private func querySamples(predicate: NSPredicate) async throws -> [HKSample] {
        try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: mindfulType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                continuation.resume(returning: samples ?? [])
            }
            store.execute(query)
        }
    }
}

/// One in-memory mindful session. HealthKit can store more than one sample
/// with the same ExternalUUID, so the fake keeps a list rather than a
/// dictionary keyed by that label.
struct MemoryMindfulSample: Equatable {
    var externalUUID: UUID
    var syncIdentifier: String
    var syncVersion: Int
    var duration: TimeInterval
}

/// Test double that records credits in memory and applies the same
/// sync-identifier rule HealthKit uses: a retry with the same identifier
/// and version does not insert a second sample.
final class MemoryHealthStore: HealthStoring {
    var samples: [MemoryMindfulSample] = []
    var authorizationError: Error?
    var saveError: Error?
    var saveDelayNanoseconds: UInt64 = 0
    var deleteError: Error?

    /// Compatibility view used by older assertions. Prefer `samples` when
    /// checking that a retry did not create a duplicate.
    var sessions: [UUID: TimeInterval] {
        Dictionary(samples.map { ($0.externalUUID, $0.duration) }, uniquingKeysWith: { _, latest in latest })
    }

    func requestAuthorization() async throws {
        if let authorizationError {
            throw authorizationError
        }
    }

    func saveMindfulSession(id: UUID, duration: TimeInterval, endedAt: Date) async throws {
        if saveDelayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: saveDelayNanoseconds)
        }
        if let saveError {
            throw saveError
        }
        let incoming = MemoryMindfulSample(
            externalUUID: id,
            syncIdentifier: id.uuidString,
            syncVersion: 1,
            duration: duration
        )
        if let index = samples.firstIndex(where: { $0.syncIdentifier == incoming.syncIdentifier }) {
            // Same identifier and version: HealthKit ignores the retry.
            // A higher version would replace the existing sample.
            if incoming.syncVersion > samples[index].syncVersion {
                samples[index] = incoming
            }
            return
        }
        samples.append(incoming)
    }

    func deleteMindfulSession(id: UUID) async throws {
        if let deleteError {
            throw deleteError
        }
        samples.removeAll { $0.externalUUID == id }
    }

    func removeAllSamples() {
        samples.removeAll()
    }
}
