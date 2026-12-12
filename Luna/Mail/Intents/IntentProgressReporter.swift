//
//  IntentProgressReporter.swift
//  Luna
//
//  Stage-anchored progress for SaveIntent. Ungated (plain Foundation), so the
//  intent body reports stages without knowing whether an extended runtime is
//  actually consuming them.
//

import Foundation

/// Feeds the `progress` an extended-runtime intent must keep moving.
///
/// `LongRunningIntent` revokes the runtime extension if progress goes stale.
/// Apple's docs: "If you don't update this property regularly, the system can
/// cancel the background runtime extension and end your task prematurely."
/// Most of what Save does reports nothing on its own — an ingest race, a
/// keyless post search, a resolve step — so a real stage transition snaps the
/// value forward, and a heartbeat creeps it through the current stage's band
/// in between.
///
/// This is deliberately an estimate. The seemingly honest alternative, an
/// indeterminate `Progress` that never moves, is exactly what the system
/// cancels.
final class IntentProgressReporter: @unchecked Sendable {

    enum Stage {
        /// Screen read, post/page search, save + ingest.
        case saving
        /// The product kind's alternative-seller work: refreshing day-old seller
        /// prices and building the comparison summary.
        case findingSellers
        /// Post-save handoff (export, foregrounding).
        case finishing

        /// Where this stage sits in the overall 0–1 range.
        var band: ClosedRange<Double> {
            switch self {
            case .saving: return 0.0...0.02
            case .findingSellers: return 0.02...0.99
            case .finishing: return 0.99...1.0
            }
        }
    }

    private let lock = NSLock()
    private var stage: Stage = .saving
    private var value: Double = 0

    /// A real transition. Jumps to the floor of the new stage, never backward.
    func enter(_ stage: Stage) {
        lock.lock()
        defer { lock.unlock() }
        self.stage = stage
        value = max(value, stage.band.lowerBound)
    }

    /// One heartbeat: closes some of the remaining distance to the end of the
    /// current band. Asymptotic on purpose: the bar always moves, but it never
    /// claims a stage is finished while it is still running.
    func tick() {
        lock.lock()
        defer { lock.unlock() }
        let ceiling = stage.band.upperBound
        value = min(ceiling, value + (ceiling - value) * 0.12)
    }

    var fraction: Double {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
