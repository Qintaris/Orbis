//
//  CodexThinkingPhase.swift
//  boringNotch
//
//  Content-free classification of Codex rollout event types.
//

import Foundation

enum CodexThinkingPhaseMarker: Equatable {
    case thinking
    case tool
    case output
    case inactive

    static func classify(recordType: String, payloadType: String) -> Self? {
        switch (recordType, payloadType) {
        case ("event_msg", "task_started"):
            return .thinking
        case ("event_msg", "task_complete"),
             ("event_msg", "task_cancelled"),
             ("event_msg", "task_aborted"):
            return .inactive
        case ("response_item", "custom_tool_call"),
             ("response_item", "function_call"):
            return .tool
        case ("response_item", "message"),
             ("event_msg", "agent_message"),
             ("event_msg", "agent_message_delta"):
            return .output
        case ("response_item", "reasoning"),
             ("response_item", "custom_tool_call_output"),
             ("response_item", "function_call_output"):
            return .thinking
        default:
            return nil
        }
    }

    static func startsThinkingRevision(recordType: String, payloadType: String) -> Bool {
        switch (recordType, payloadType) {
        case ("event_msg", "task_started"),
             ("response_item", "custom_tool_call_output"),
             ("response_item", "function_call_output"):
            return true
        default:
            return false
        }
    }
}
