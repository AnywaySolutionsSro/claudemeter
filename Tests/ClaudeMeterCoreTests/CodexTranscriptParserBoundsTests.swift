@testable import ClaudeMeterCore
import Foundation
import Testing

/// Codex token fields get the same clamp as Claude's (`TranscriptParser.maxTokenField`):
/// an `Int.max` reading would trap in `TokenBreakdown.total` and crash the app on
/// every launch, since the scanner re-folds every rollout at start.
struct CodexTranscriptParserBoundsTests {
    private func tokenCount(input: String, cached: String, output: String) -> String {
        """
        {"timestamp":"2026-11-27T10:00:00.000Z","type":"event_msg","payload":{"type":"token_count",\
        "info":{"total_token_usage":{"input_tokens":\(input),"cached_input_tokens":\(cached),\
        "output_tokens":\(output)}},"rate_limits":null}}
        """
    }

    @Test func absurdTokenCountsAreClampedNotTrapped() {
        let state = CodexSessionState().folding([
            tokenCount(input: "9223372036854775807", cached: "0", output: "9223372036854775807"),
        ])
        #expect(state.tokens.input == TranscriptParser.maxTokenField)
        #expect(state.tokens.output == TranscriptParser.maxTokenField)
        _ = state.tokens.total // must not trap
        _ = state.tokens + state.tokens
    }

    @Test func negativeTokenCountsBecomeZero() {
        let state = CodexSessionState().folding([tokenCount(input: "-5", cached: "-3", output: "-1")])
        #expect(state.tokens == TokenBreakdown(input: 0, output: 0, cacheRead: 0))
    }

    @Test func cachedAboveInputLeavesNoNegativeInput() {
        let state = CodexSessionState().folding([tokenCount(input: "10", cached: "9223372036854775807", output: "1")])
        #expect(state.tokens.input == 0)
        #expect(state.tokens.cacheRead == TranscriptParser.maxTokenField)
    }
}
