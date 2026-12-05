@testable import ClaudeMeterCore
import Foundation
import Testing

/// Claude's history follows the same recording rule as Codex's: a changed figure is
/// always recorded, an unchanged one at most every 5 minutes.
struct SampleHistoryTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func sample(_ offset: TimeInterval, session: Double = 12, weekly: Double = 30) -> UsageSample {
        UsageSample(timestamp: t0.addingTimeInterval(offset), sessionUtilization: session,
                    sessionResetsAt: nil, weeklyUtilization: weekly)
    }

    @Test func firstReadingIsRecorded() {
        #expect(SampleHistory.recording(sample(0), to: []) == [sample(0)])
    }

    @Test func unchangedReadingWithinSpacingIsSkipped() {
        let history = [sample(0)]
        #expect(SampleHistory.recording(sample(30), to: history) == history)
        #expect(SampleHistory.recording(sample(299), to: history) == history)
    }

    @Test func unchangedReadingAfterSpacingIsRecorded() {
        let history = [sample(0)]
        #expect(SampleHistory.recording(sample(300), to: history) == history + [sample(300)])
    }

    @Test func changedFigureIsAlwaysRecorded() {
        let history = [sample(0)]
        #expect(SampleHistory.recording(sample(30, session: 13), to: history).count == 2)
        #expect(SampleHistory.recording(sample(30, weekly: 31), to: history).count == 2)
    }

    @Test func aReadingNotNewerThanTheLastIsSkipped() {
        let history = [sample(600)]
        #expect(SampleHistory.recording(sample(600, session: 50), to: history) == history)
        #expect(SampleHistory.recording(sample(0, session: 50), to: history) == history)
    }

    @Test func recordingTrimsToTheSharedCap() {
        let history = (0 ..< SampleHistory.maxSamples).map { sample(Double($0) * 400) }
        let next = sample(Double(SampleHistory.maxSamples) * 400)
        let result = SampleHistory.recording(next, to: history)
        #expect(result.count == SampleHistory.maxSamples)
        #expect(result.last == next)
        #expect(result.first == history[1])
    }

    @Test func codexSharesTheCap() {
        #expect(CodexHistory.maxSamples == SampleHistory.maxSamples)
    }
}
