//
//  CaptureIntentRuntime+LongRunning.swift
//  Luna
//
//  SaveIntent's guarded iOS 27 runtime, compiled into every app target.
//
//  ProvideContext is always a normal AppIntent. It performs a 20 s fast path,
//  then hands unfinished save work to this intent.
//

import AppIntents
import LunaIntents
import LunaStorage
import Foundation

/// Whether this app and OS grant the extended runtime, and with it the
/// system's own intent progress UI. One condition, two consequences:
///
/// - The save press may wait `IntentSaveTimeout.extendedRuntime` instead of
///   racing the ordinary budget.
enum CaptureIntentExtendedRuntime {
    static var isAvailable: Bool {
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) { return true }
        #endif
        return false
    }

    /// The save-press budget for whichever runtime this run got.
    static var saveTimeout: TimeInterval {
        isAvailable ? IntentSaveTimeout.extendedRuntime : IntentSaveTimeout.standard
    }
}

// MARK: - Extended background runtime

#if compiler(>=6.4)

// `LongRunningIntent` lifts the ~30 second ceiling for as long as the intent
// keeps reporting progress. Two gates, both required:
//
// - `#if compiler(>=6.4)`: the protocol is absent from iPhoneOS26.2.sdk
//   (0 occurrences in its AppIntents swiftinterface, 2 in the iOS 27 SDK), so a
//   stable-Xcode archive must not even name it. Same seam shape as
//   `FoundationModelsScreenCaptureSession`. A build archived with Xcode 26.2
// - `@available(iOS 27, *)`: the conformance compiles in unconditionally,
//   since Swift does not availability-check conformances at runtime, but its
//   extension methods exist only on iOS 27+.

@available(iOS 27.0, *)
extension SaveIntent: LongRunningIntent, CancellableIntent {}

@available(iOS 27.0, *)
extension LongRunningIntent where Self: CancellableIntent {

    /// Runs `operation` with the extended background runtime, pumping
    /// `progress` from `reporter` once a second for as long as it runs. The
    /// heartbeat is not decoration: a stalled `progress` gives the system
    /// grounds to cancel the extension (see `IntentProgressReporter`).
    ///
    /// `CancellableIntent` unlocks the `onCancel:` overload, so the two ways
    /// this run can end early are distinguishable and recorded:
    /// `.userCancelled` (dismissed from the system's progress UI) and
    /// `.timeout` (the system took the runtime back). The handler is
    func performTracked<T>(
        reporter: IntentProgressReporter,
        operation: @escaping () async throws -> T
    ) async throws -> T {
        let progress = self.progress
        progress.totalUnitCount = 1_000
        return try await performBackgroundTask {
            let heartbeat = Task {
                while !Task.isCancelled {
                    reporter.tick()
                    progress.completedUnitCount = Int64(reporter.fraction * 1_000)
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
            defer { heartbeat.cancel() }
            let value = try await operation()
            progress.completedUnitCount = progress.totalUnitCount
            return value
        } onCancel: { reason in
            SharedDiagnosticLog.record(
                "capture intent runtime ended early: \(reason.debugDescription)",
                category: "intents")
        }
    }
}

#endif

// MARK: - The concrete override

// This shadows `CaptureIntentRuntime`'s inline default on Save's concrete
// type, so `perform()` reads the same in every app while the runtime differs
// by compiler/OS availability. It lives on the intent rather than in one
// protocol extension because `performBackgroundTask` resolves against the
// concrete type.

extension SaveIntent {
    func withCaptureRuntime<T>(
        reporter: IntentProgressReporter,
        operation: @escaping () async throws -> T
    ) async throws -> T {
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            return try await performTracked(reporter: reporter, operation: operation)
        }
        #endif
        return try await operation()
    }

    var captureSaveTimeout: TimeInterval { CaptureIntentExtendedRuntime.saveTimeout }
}
