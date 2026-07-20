//
//  AgentSessionsView.swift
//  boringNotch
//
//  Dense local supervisor UI for parallel agent sessions.
//

import SwiftUI

@MainActor
struct AgentSessionsView: View {
    @ObservedObject private var store: AgentSessionsStore

    init(store: AgentSessionsStore) {
        self.store = store
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header

            if store.isShowingAll {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 6) {
                        ForEach(store.sessions) { session in
                            AgentSessionRow(session: session) {
                                store.showDetails(for: session.id)
                            }
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            } else if let selectedSession = store.selectedSession {
                ScrollView(.vertical, showsIndicators: false) {
                    AgentSessionDetailView(session: selectedSession, store: store)
                }
                    .frame(maxHeight: .infinity, alignment: .top)
            } else {
                Text("Select a session to inspect its latest activity.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.cyan)

            VStack(alignment: .leading, spacing: 1) {
                Text("Agent sessions")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)

                Text("\(store.sessions.count) connected · \(store.activeCount) active")
                    .font(.system(size: 9, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            if !store.isShowingAll {
                Button {
                    store.showAllSessions()
                } label: {
                    Label("All sessions", systemImage: "rectangle.3.group")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Show all agent sessions")
            } else {
                Text(store.hasActiveSessions ? "Live" : "Idle")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(store.hasActiveSessions ? .green : .secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(
                        (store.hasActiveSessions ? Color.green : Color.white).opacity(0.12),
                        in: Capsule()
                    )
            }
        }
    }
}

struct AgentSessionRow: View {
    let session: AgentSession
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 8) {
                Image(systemName: session.status.icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(session.status.color)
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(session.workspace)
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)

                        AgentTag(label: session.agent, tint: session.agentColor)
                        AgentTag(label: session.model, tint: .secondary)
                    }

                    Text(session.title)
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 4)

                VStack(alignment: .trailing, spacing: 3) {
                    AgentStatusPill(status: session.status)

                    Text(session.terminal)
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.white.opacity(0.07), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(session.workspace), \(session.status.label)")
        .accessibilityHint("Open session details")
    }
}

@MainActor
struct AgentSessionDetailView: View {
    let session: AgentSession
    @ObservedObject var store: AgentSessionsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Button {
                    store.showAllSessions()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 25, height: 25)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Back to all sessions")

                VStack(alignment: .leading, spacing: 1) {
                    Text(session.workspace)
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(session.title)
                        .font(.system(size: 9, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)
                AgentStatusPill(status: session.status)
            }

            HStack(spacing: 5) {
                AgentTag(label: session.agent, tint: session.agentColor)
                AgentTag(label: session.model, tint: .secondary)
                AgentTag(label: session.terminal, tint: .blue)
                Spacer(minLength: 0)
            }

            Text(session.summary)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(1)

            if let permissionRequest = session.permissionRequest {
                AgentPermissionCard(
                    request: permissionRequest,
                    onDeny: { store.denyPermission(for: session.id) },
                    onAllowOnce: { store.allowPermission(for: session.id) },
                    onBypass: { store.bypassPermission(for: session.id) }
                )
            } else if let questionRequest = session.questionRequest {
                AgentQuestionCard(agent: session.agent, question: questionRequest) { option in
                    store.answerQuestion(for: session.id, option: option)
                }
            } else {
                AgentEventTimeline(events: session.events)
            }
        }
    }
}

struct AgentPermissionCard: View {
    let request: AgentPermissionRequest
    let onDeny: () -> Void
    let onAllowOnce: () -> Void
    let onBypass: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label("Permission request", systemImage: "lock.open")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.orange)

                Spacer(minLength: 4)

                Text("+\(request.additions)  -\(request.removals)")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Text(request.file)
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.8))
                .lineLimit(1)

            Text(request.summary)
                .font(.system(size: 9, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            HStack(spacing: 6) {
                Button("Deny", action: onDeny)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.red)

                Spacer(minLength: 0)

                Button("Allow Once", action: onAllowOnce)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.green)

                Button("Bypass", action: onBypass)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint(.orange)
            }
        }
        .padding(9)
        .background(.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .stroke(.orange.opacity(0.25), lineWidth: 1)
        }
    }
}

struct AgentQuestionCard: View {
    let agent: String
    let question: AgentQuestionRequest
    let onAnswer: (AgentQuestionOption) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("\(agent) needs your input", systemImage: "questionmark.circle")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(.pink)

            Text(question.prompt)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(2)

            ForEach(question.options) { option in
                Button {
                    onAnswer(option)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "circle")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.pink)

                        Text(option.title)
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)

                        Text("/  \(option.detail)")
                            .font(.system(size: 9, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(9)
        .background(.pink.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .stroke(.pink.opacity(0.22), lineWidth: 1)
        }
    }
}

struct AgentEventTimeline: View {
    let events: [AgentSessionEvent]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(events.suffix(3).reversed())) { event in
                HStack(spacing: 7) {
                    Image(systemName: event.kind.icon)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(event.kind.color)
                        .frame(width: 16)

                    Text(event.title)
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.85))

                    Text(event.detail)
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .padding(.top, 1)
    }
}

struct AgentTag: View {
    let label: String
    let tint: Color

    var body: some View {
        Text(label)
            .font(.system(size: 8, weight: .bold, design: .rounded))
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(tint.opacity(0.13), in: Capsule())
    }
}

struct AgentStatusPill: View {
    let status: AgentSessionStatus

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(status.color)
                .frame(width: 5, height: 5)
            Text(status.label)
                .font(.system(size: 8, weight: .bold, design: .rounded))
        }
        .foregroundStyle(status.color)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(status.color.opacity(0.12), in: Capsule())
    }
}

@MainActor
struct AgentSessionCompactStatusView: View {
    @EnvironmentObject var vm: BoringViewModel
    @ObservedObject private var store: AgentSessionsStore

    init(store: AgentSessionsStore) {
        self.store = store
    }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "sparkles")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.cyan)

            Text(store.activeCount == 1 ? "Working…" : "\(store.activeCount) sessions")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)

            Spacer(minLength: 3)

            HStack(spacing: -3) {
                ForEach(Array(store.activeSessions.prefix(3))) { session in
                    Image(systemName: session.status.icon)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(session.status.color)
                        .frame(width: 18, height: 18)
                        .background(.black, in: Circle())
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(width: vm.closedNotchSize.width, height: vm.effectiveClosedNotchHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            store.activeCount == 1
                ? "One agent session is working"
                : "\(store.activeCount) agent sessions are active"
        )
    }
}
