//
//  AgentSession.swift
//  boringNotch
//
//  Local session state for the Agent Sessions notch experience.
//

import Combine
import Foundation
import SwiftUI

enum AgentSessionStatus: String, Equatable {
    case working
    case waiting
    case completed
    case blocked

    var label: String {
        switch self {
        case .working:
            return "Working"
        case .waiting:
            return "Waiting"
        case .completed:
            return "Shipped"
        case .blocked:
            return "Blocked"
        }
    }

    var icon: String {
        switch self {
        case .working:
            return "circle.dotted.circle"
        case .waiting:
            return "pause.circle"
        case .completed:
            return "checkmark.circle.fill"
        case .blocked:
            return "exclamationmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .working:
            return .cyan
        case .waiting:
            return .orange
        case .completed:
            return .green
        case .blocked:
            return .red
        }
    }

    var isActive: Bool {
        self == .working || self == .waiting
    }
}

enum AgentSessionEventKind {
    case terminal
    case file
    case permission
    case question
    case completed

    var icon: String {
        switch self {
        case .terminal:
            return "terminal"
        case .file:
            return "doc.text"
        case .permission:
            return "lock.open"
        case .question:
            return "questionmark.circle"
        case .completed:
            return "checkmark"
        }
    }

    var color: Color {
        switch self {
        case .terminal:
            return .purple
        case .file:
            return .blue
        case .permission:
            return .orange
        case .question:
            return .pink
        case .completed:
            return .green
        }
    }
}

struct AgentSessionEvent: Identifiable {
    let id = UUID()
    let kind: AgentSessionEventKind
    let title: String
    let detail: String
}

struct AgentPermissionRequest: Identifiable {
    let id = UUID()
    let file: String
    let additions: Int
    let removals: Int
    let summary: String
}

struct AgentQuestionOption: Identifiable {
    let id: String
    let title: String
    let detail: String
}

struct AgentQuestionRequest: Identifiable {
    let id = UUID()
    let prompt: String
    let options: [AgentQuestionOption]
}

struct AgentSession: Identifiable {
    let id: String
    let workspace: String
    let title: String
    let agent: String
    let model: String
    let terminal: String
    var status: AgentSessionStatus
    var summary: String
    var lastUpdate: String
    var events: [AgentSessionEvent]
    var permissionRequest: AgentPermissionRequest?
    var questionRequest: AgentQuestionRequest?

    var agentColor: Color {
        switch agent {
        case "Claude":
            return .orange
        case "Codex":
            return .green
        default:
            return .purple
        }
    }
}

@MainActor
final class AgentSessionsStore: ObservableObject {
    static let shared = AgentSessionsStore()

    @Published private(set) var sessions: [AgentSession]
    @Published var isShowingAll: Bool = true
    @Published var selectedSessionID: String?

    private init() {
        sessions = Self.demoSessions()
    }

    var activeSessions: [AgentSession] {
        sessions.filter { $0.status.isActive }
    }

    var activeCount: Int {
        activeSessions.count
    }

    var hasActiveSessions: Bool {
        !activeSessions.isEmpty
    }

    var selectedSession: AgentSession? {
        guard let selectedSessionID else { return nil }
        return sessions.first { $0.id == selectedSessionID }
    }

    func showDetails(for sessionID: String) {
        selectedSessionID = sessionID
        isShowingAll = false
    }

    func showAllSessions() {
        selectedSessionID = nil
        isShowingAll = true
    }

    func allowPermission(for sessionID: String) {
        updateSession(withID: sessionID) { session in
            guard session.permissionRequest != nil else { return }

            session.permissionRequest = nil
            session.questionRequest = AgentQuestionRequest(
                prompt: "Which theme should the new dashboard default to?",
                options: [
                    AgentQuestionOption(
                        id: "dark",
                        title: "Dark",
                        detail: "Matches the terminal aesthetic"
                    ),
                    AgentQuestionOption(
                        id: "light",
                        title: "Light",
                        detail: "Better for daytime use"
                    ),
                    AgentQuestionOption(
                        id: "system",
                        title: "System",
                        detail: "Follow macOS appearance"
                    )
                ]
            )
            session.status = .waiting
            session.summary = "Needs a product decision"
            session.lastUpdate = "Question"
            session.events.append(
                AgentSessionEvent(
                    kind: .question,
                    title: "Question",
                    detail: "Waiting for a dashboard theme"
                )
            )
        }
    }

    func denyPermission(for sessionID: String) {
        updateSession(withID: sessionID) { session in
            guard session.permissionRequest != nil else { return }

            session.permissionRequest = nil
            session.questionRequest = nil
            session.status = .blocked
            session.summary = "Permission denied"
            session.lastUpdate = "Blocked"
            session.events.append(
                AgentSessionEvent(
                    kind: .permission,
                    title: "Permission denied",
                    detail: "The change was not applied"
                )
            )
        }
    }

    func bypassPermission(for sessionID: String) {
        updateSession(withID: sessionID) { session in
            guard session.permissionRequest != nil else { return }

            session.permissionRequest = nil
            session.questionRequest = nil
            session.status = .working
            session.summary = "Applying the requested change"
            session.lastUpdate = "Running"
            session.events.append(
                AgentSessionEvent(
                    kind: .permission,
                    title: "Permission bypassed",
                    detail: "Continuing without another prompt"
                )
            )
        }
    }

    func answerQuestion(for sessionID: String, option: AgentQuestionOption) {
        updateSession(withID: sessionID) { session in
            guard session.questionRequest != nil else { return }

            session.questionRequest = nil
            session.status = .working
            session.summary = "Implementing with \(option.title.lowercased()) theme"
            session.lastUpdate = "Running"
            session.events.append(
                AgentSessionEvent(
                    kind: .question,
                    title: "Answered: \(option.title)",
                    detail: option.detail
                )
            )
        }
    }

    private func updateSession(withID sessionID: String, _ update: (inout AgentSession) -> Void) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        update(&sessions[index])
    }

    private static func demoSessions() -> [AgentSession] {
        [
            AgentSession(
                id: "agent-runtime",
                workspace: "agent-runtime",
                title: "Trace the agent event pipeline and add coverage",
                agent: "Grok Build",
                model: "Grok 4.5",
                terminal: "iTerm2",
                status: .working,
                summary: "Running focused tests",
                lastUpdate: "Working",
                events: [
                    AgentSessionEvent(
                        kind: .terminal,
                        title: "Bash",
                        detail: "npm test -- agent-events"
                    ),
                    AgentSessionEvent(
                        kind: .file,
                        title: "Read",
                        detail: "Tests/AgentEventPipelineTests.swift"
                    )
                ],
                permissionRequest: nil,
                questionRequest: nil
            ),
            AgentSession(
                id: "desktop-app",
                workspace: "desktop-app",
                title: "Polish the multi-agent session pane for macOS",
                agent: "Claude",
                model: "Fable 6",
                terminal: "Cursor",
                status: .waiting,
                summary: "Permission needed",
                lastUpdate: "Review",
                events: [
                    AgentSessionEvent(
                        kind: .file,
                        title: "Inspect diff",
                        detail: "src/components/App.tsx +2 -2"
                    ),
                    AgentSessionEvent(
                        kind: .permission,
                        title: "Awaiting permission",
                        detail: "One file change is ready"
                    )
                ],
                permissionRequest: AgentPermissionRequest(
                    file: "src/components/App.tsx",
                    additions: 2,
                    removals: 2,
                    summary: "Update the session pane layout and focus state"
                ),
                questionRequest: nil
            ),
            AgentSession(
                id: "vibe-island",
                workspace: "vibe-island",
                title: "Make terminal routing deterministic across agents",
                agent: "Codex",
                model: "GPT-5.6",
                terminal: "Ghostty",
                status: .completed,
                summary: "All focused tests passing",
                lastUpdate: "Shipped",
                events: [
                    AgentSessionEvent(
                        kind: .file,
                        title: "Terminal routing",
                        detail: "Ghostty · iTerm2 · Cursor"
                    ),
                    AgentSessionEvent(
                        kind: .completed,
                        title: "Shipped",
                        detail: "All focused tests passing"
                    )
                ],
                permissionRequest: nil,
                questionRequest: nil
            )
        ]
    }
}
