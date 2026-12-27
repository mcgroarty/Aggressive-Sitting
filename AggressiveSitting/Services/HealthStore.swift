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
                HKMetadataKeyExternalUUID: id.uuidString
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

/// Test double that records credits in memory.
final class MemoryHealthStore: HealthStoring {
    var sessions: [UUID: TimeInterval] = [:]
    var authorizationError: Error?
    var saveError: Error?
    var saveDelayNanoseconds: UInt64 = 0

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
        sessions[id] = duration
    }

    var deleteError: Error?

    func deleteMindfulSession(id: UUID) async throws {
        if let deleteError {
            throw deleteError
        }
        sessions.removeValue(forKey: id)
    }
}
