import Foundation

@main
enum KickbacksPresentationPolicyTests {
    static func main() {
        let start = Date(timeIntervalSince1970: 1_000)

        testActiveWorkPresentsContinuously(at: start)
        testCompletionHidesImmediately(at: start)
        testThinkingPhaseDoesNotInterruptAnActiveAd(at: start)
        testCreativeAvailability(at: start)
        testCodexThinkingPhaseClassification()

        print("KickbacksPresentationPolicyTests: passed")
    }

    private static func testCodexThinkingPhaseClassification() {
        expect(CodexThinkingPhaseMarker.classify(
            recordType: "event_msg",
            payloadType: "task_started"
        ) == .thinking)
        expect(CodexThinkingPhaseMarker.classify(
            recordType: "response_item",
            payloadType: "custom_tool_call"
        ) == .tool)
        expect(CodexThinkingPhaseMarker.classify(
            recordType: "response_item",
            payloadType: "custom_tool_call_output"
        ) == .thinking)
        expect(CodexThinkingPhaseMarker.classify(
            recordType: "response_item",
            payloadType: "message"
        ) == .output)
        expect(CodexThinkingPhaseMarker.classify(
            recordType: "event_msg",
            payloadType: "agent_message"
        ) == .output)
        expect(CodexThinkingPhaseMarker.classify(
            recordType: "event_msg",
            payloadType: "task_complete"
        ) == .inactive)
        expect(CodexThinkingPhaseMarker.classify(
            recordType: "event_msg",
            payloadType: "token_count"
        ) == nil)
        expect(CodexThinkingPhaseMarker.startsThinkingRevision(
            recordType: "response_item",
            payloadType: "custom_tool_call_output"
        ))
        expect(!CodexThinkingPhaseMarker.startsThinkingRevision(
            recordType: "response_item",
            payloadType: "reasoning"
        ))
    }

    private static func testActiveWorkPresentsContinuously(at start: Date) {
        var policy = KickbacksPresentationPolicy()
        policy.setHasActiveWork(true, at: start)

        expect(policy.shouldPresentCreative(hasCreative: true, at: start))
        expect(policy.shouldPresentCreative(hasCreative: true, at: start.addingTimeInterval(3_600)))
        expect(!policy.shouldPresentCreative(hasCreative: false, at: start))
    }

    private static func testCompletionHidesImmediately(at start: Date) {
        var policy = KickbacksPresentationPolicy()
        policy.setHasActiveWork(true, at: start)
        policy.setHasActiveWork(false, at: start.addingTimeInterval(2))

        expect(!policy.shouldPresentCreative(hasCreative: true, at: start.addingTimeInterval(2)))
    }

    private static func testThinkingPhaseDoesNotInterruptAnActiveAd(at start: Date) {
        var policy = KickbacksPresentationPolicy()
        policy.setHasActiveWork(true, at: start)
        expect(policy.shouldPresentCreative(hasCreative: true, at: start.addingTimeInterval(2)))
    }

    private static func testCreativeAvailability(at start: Date) {
        var policy = KickbacksPresentationPolicy()
        policy.setHasActiveWork(true, at: start)
        expect(!policy.shouldPresentCreative(hasCreative: false, at: start))
        expect(policy.shouldPresentCreative(hasCreative: true, at: start))
    }

    private static func expect(
        _ condition: @autoclosure () -> Bool,
        file: StaticString = #file,
        line: UInt = #line
    ) {
        guard condition() else {
            fatalError("Expectation failed", file: file, line: line)
        }
    }
}
