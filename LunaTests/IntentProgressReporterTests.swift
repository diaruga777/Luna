//
//  IntentProgressReporterTests.swift
//  LunaTests
//

import LunaIngest
import LunaIntents
import XCTest
@testable import Luna

/// The extended-runtime plumbing: progress must always move (the system revokes
/// the runtime extension if it stalls) without ever claiming a stage finished
/// early, and the system-progress hand-off must be scoped to the intent.
final class IntentProgressReporterTests: XCTestCase {

    func testStartsAtZeroInTheSavingStage() {
        XCTAssertEqual(IntentProgressReporter().fraction, 0)
    }

    func testEveryTickMovesTheValue() {
        let reporter = IntentProgressReporter()
        var previous = reporter.fraction
        for _ in 0..<20 {
            reporter.tick()
            XCTAssertGreaterThan(
                reporter.fraction, previous, "a stalled progress gets the runtime cancelled")
            previous = reporter.fraction
        }
    }

    func testTicksNeverLeaveTheCurrentStageBand() {
        let reporter = IntentProgressReporter()
        for _ in 0..<500 { reporter.tick() }
        // Saving tops out below the downloading band — a save that hasn't
        // finished must not report the download as started.
        let band = IntentProgressReporter.Stage.saving.band
        XCTAssertLessThanOrEqual(reporter.fraction, band.upperBound)
        // Expressed against the band, not a literal: ticks close on its top
        // asymptotically, and the split between stages is free to change.
        XCTAssertGreaterThan(
            reporter.fraction,
            band.lowerBound + (band.upperBound - band.lowerBound) * 0.9)
    }

    /// The save is a sliver on purpose. It is fast, and the bytes are the only
    /// part with an honest measure, so the transfer owns essentially the whole
    /// bar. When the save had half of it, a failed save looked to the user like a
    /// download that died halfway through.
    func testEnteringAStageSnapsForwardToItsFloor() {
        let reporter = IntentProgressReporter()
        reporter.enter(.findingSellers)
        XCTAssertEqual(
            reporter.fraction, IntentProgressReporter.Stage.findingSellers.band.lowerBound)
        reporter.enter(.finishing)
        XCTAssertEqual(
            reporter.fraction, IntentProgressReporter.Stage.finishing.band.lowerBound)
    }

    func testProgressNeverGoesBackward() {
        let reporter = IntentProgressReporter()
        reporter.enter(.finishing)
        let advanced = reporter.fraction
        reporter.enter(.saving)
        XCTAssertEqual(reporter.fraction, advanced)
    }

    func testStageBandsAreContiguousAndCoverTheWholeRange() {
        XCTAssertEqual(IntentProgressReporter.Stage.saving.band.lowerBound, 0)
        XCTAssertEqual(
            IntentProgressReporter.Stage.saving.band.upperBound,
            IntentProgressReporter.Stage.findingSellers.band.lowerBound)
        XCTAssertEqual(
            IntentProgressReporter.Stage.findingSellers.band.upperBound,
            IntentProgressReporter.Stage.finishing.band.lowerBound)
        XCTAssertEqual(IntentProgressReporter.Stage.finishing.band.upperBound, 1)
    }

    // MARK: - Who owns the progress UI



    // MARK: - How long a save press may wait

    func testExtendedRuntimeWaitsPastThePipelinesOwnHardTimeout() {
        // The whole point of the longer budget: the ingest pipeline always
        // resolves within its own timeout, so waiting past it makes the race a
        // backstop and a failed fetch gets REPORTED instead of timing out into a
        // reported success.
        XCTAssertGreaterThan(
            IntentSaveTimeout.extendedRuntime, IngestPipeline.processTimeout)
        XCTAssertGreaterThan(IntentSaveTimeout.extendedRuntime, IntentSaveTimeout.standard)
    }

    func testSaveIntentTakesTheRuntimesBudgetNotTheDefault() {
        // Proves the concrete-type override actually shadows
        // `CaptureIntentRuntime`'s default. If it silently stopped winning, both
        // intents would quietly keep racing 12 s under the extended runtime —
        // invisible at runtime, so it gets a test.
        let expected: TimeInterval
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            expected = IntentSaveTimeout.extendedRuntime
        } else {
            expected = IntentSaveTimeout.standard
        }
        #else
        expected = IntentSaveTimeout.standard
        #endif
        XCTAssertEqual(SaveIntent().captureSaveTimeout, expected)
    }
}
