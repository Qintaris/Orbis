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

            sourceNotice

            if store.sessions.isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 6) {
                            if !store.activeSessions.isEmpty {
                                AgentSessionSectionLabel(title: "Recent activity", tint: .cyan)
                            }

                            ForEach(store.activeSessions) { session in
                                sessionRow(session)
                            }

                            let idleSessions = store.sessions.filter { !$0.status.isActive }
                            if !idleSessions.isEmpty {
                                AgentSessionSectionLabel(title: "Recent sessions", tint: .secondary)
                            }

                            ForEach(idleSessions) { session in
                                sessionRow(session)
                            }
                        }
                    }
                    .onChange(of: store.selectedSessionID) { _, sessionID in
                        guard let sessionID else { return }
                        DispatchQueue.main.async {
                            withAnimation(.easeInOut(duration: 0.25)) {
                                proxy.scrollTo(detailTargetID(for: sessionID), anchor: .bottom)
                            }
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func sessionRow(_ session: AgentSession) -> some View {
        AgentSessionRow(
            session: session,
            isSelected: store.selectedSessionID == session.id
        ) {
            store.showDetails(for: session.id)
        }

        if store.selectedSessionID == session.id {
            AgentSessionDetailView(session: session)
                .id(detailTargetID(for: session.id))
        }
    }

    private func detailTargetID(for sessionID: String) -> String {
        "session-detail-\(sessionID)"
    }

    private struct AgentSessionSectionLabel: View {
        let title: String
        let tint: Color

        var body: some View {
            HStack(spacing: 6) {
                Text(title.uppercased())
                    .font(.system(size: 8, weight: .bold, design: .rounded))
                    .foregroundStyle(tint)
                    .tracking(0.5)

                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 1)
            }
            .padding(.top, 2)
            .accessibilityAddTraits(.isHeader)
        }
    }

    @ViewBuilder
    private var sourceNotice: some View {
        switch store.sourceState {
        case .needsPermission:
            VStack(alignment: .leading, spacing: 7) {
                Label("Connect Codex", systemImage: "lock.shield")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.cyan)

                Text("Choose ~/.codex to read local session metadata, including short thread titles. Only local metadata is read; rollout contents and Codex data are never edited.")
                    .font(.system(size: 9, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button("Choose Codex folder") {
                    store.requestCodexAccess()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(.cyan)
            }
            .padding(9)
            .background(.cyan.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))

        case .loading where store.sessions.isEmpty:
            HStack(spacing: 7) {
                ProgressView()
                    .controlSize(.small)
                Text("Reading Codex sessions…")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)

        case .unavailable:
            VStack(alignment: .leading, spacing: 7) {
                Label("Codex unavailable", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.orange)

                if let sourceMessage = store.sourceMessage {
                    Text(sourceMessage)
                        .font(.system(size: 9, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 6) {
                    Button("Retry") {
                        store.refreshNow()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Choose folder") {
                        store.requestCodexAccess()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint(.orange)
                }
            }
            .padding(9)
            .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))

        case .loading, .live:
            EmptyView()
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 5) {
            Image(systemName: store.sourceState == .live ? "tray" : "clock.arrow.circlepath")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.secondary)

            Text(store.sourceState == .live ? "No recent Codex sessions" : "Waiting for Codex access")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.86))

            Text(store.sourceState == .live
                ? "Non-archived sessions will appear here as Codex updates them."
                : "The list will populate after the local Codex folder is authorized.")
                .font(.system(size: 9, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .padding(.top, 8)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.cyan)
                .frame(width: 20, height: 20)
                .accessibilityLabel("Agent sessions")

            VStack(alignment: .leading, spacing: 1) {
                Text("Agent sessions")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)

                Text("\(store.activeCount) recent · \(store.sessions.count) shown")
                    .font(.system(size: 9, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            sourcePill
        }
    }

    @ViewBuilder
    private var sourcePill: some View {
        switch store.sourceState {
        case .live:
            Text(store.hasActiveSessions ? "Recent" : "Idle")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .foregroundStyle(store.hasActiveSessions ? .green : .secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(
                    (store.hasActiveSessions ? Color.green : Color.white).opacity(0.12),
                    in: Capsule()
                )
        case .loading:
            ProgressView()
                .controlSize(.small)
        case .needsPermission:
            Button("Connect") {
                store.requestCodexAccess()
            }
            .font(.system(size: 9, weight: .bold, design: .rounded))
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .tint(.cyan)
        case .unavailable:
            Button("Retry") {
                store.refreshNow()
            }
            .font(.system(size: 9, weight: .bold, design: .rounded))
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }
}

struct AgentSessionRow: View {
    let session: AgentSession
    let isSelected: Bool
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
            .background(
                (isSelected ? session.status.color : Color.white).opacity(isSelected ? 0.12 : 0.055),
                in: RoundedRectangle(cornerRadius: 10)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(
                        isSelected ? session.status.color.opacity(0.5) : Color.white.opacity(0.07),
                        lineWidth: 1
                    )
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(session.workspace), \(session.status.label)")
        .accessibilityHint("Show or hide session details")
    }
}

struct AgentSessionDetailView: View {
    let session: AgentSession

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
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

            AgentEventTimeline(events: session.events)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(session.status.color.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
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
