//
//  AgentSessionsView.swift
//  boringNotch
//
//  Dense local supervisor UI for parallel agent sessions.
//

import AppKit
import SwiftUI

@MainActor
struct AgentSessionsView: View {
    @ObservedObject private var store: AgentSessionsStore
    @Binding private var isCreatingQuickTask: Bool
    @State private var quickTaskDraft = ""

    init(store: AgentSessionsStore, isCreatingQuickTask: Binding<Bool>) {
        self.store = store
        _isCreatingQuickTask = isCreatingQuickTask
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header

            sourceNotice

            if isCreatingQuickTask {
                quickTaskComposer
            }

            if store.sessions.isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 6) {
                            if !store.activeSessions.isEmpty {
                                AgentSessionSectionLabel(title: "Active", tint: .cyan)
                            }

                            ForEach(store.activeSessions) { session in
                                sessionRow(session)
                            }

                            let idleSessions = store.sessions.filter { !$0.status.isActive }
                            if !idleSessions.isEmpty {
                                AgentSessionSectionLabel(title: "Recent", tint: .secondary)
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
            AgentSessionDetailView(session: session, store: store)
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

                Text("Choose ~/.codex to read session metadata and task lifecycle markers. Prompt and response text is not indexed. Live chat and approvals use Codex’s official local app-server; Orbis never edits Codex files directly.")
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
                Text("Agents")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)

                let attentionCount = store.pendingActions.count
                Text(attentionCount > 0
                    ? "\(attentionCount) need you · \(store.activeCount) active"
                    : "\(store.activeCount) active · \(store.sessions.count) sessions")
                    .font(.system(size: 9, weight: .medium, design: .rounded))
                    .foregroundStyle(attentionCount > 0 ? .orange : .secondary)
            }

            Spacer(minLength: 4)

            if store.controlState.isConnected {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isCreatingQuickTask.toggle()
                    }
                } label: {
                    Label("New task", systemImage: "plus")
                        .font(.system(size: 8.5, weight: .bold, design: .rounded))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .tint(.cyan)
                .help("Start a lightweight Orbis-managed Codex task")
            }

            sourcePill
        }
    }

    private var quickTaskComposer: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.cyan)

            TextField("Ask Codex in this project…", text: $quickTaskDraft)
                .textFieldStyle(.plain)
                .font(.system(size: 9, weight: .medium, design: .rounded))
                .onSubmit(startQuickTask)

            Button(action: startQuickTask) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 8, weight: .bold))
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.circle)
            .controlSize(.mini)
            .tint(.cyan)
            .disabled(quickTaskDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 9)
        .frame(height: 30)
        .background(Color.cyan.opacity(0.08), in: Capsule())
        .overlay { Capsule().stroke(Color.cyan.opacity(0.2), lineWidth: 1) }
    }

    private func startQuickTask() {
        let message = quickTaskDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        quickTaskDraft = ""
        isCreatingQuickTask = false
        store.startQuickTask(message)
    }

    @ViewBuilder
    private var sourcePill: some View {
        switch store.sourceState {
        case .live:
            HStack(spacing: 5) {
                Circle()
                    .fill(store.controlState.isConnected ? Color.cyan : Color.orange)
                    .frame(width: 5, height: 5)
                Text(store.controlState.isConnected ? "Live" : "Read only")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
            }
            .foregroundStyle(store.controlState.isConnected ? .cyan : .orange)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                (store.controlState.isConnected ? Color.cyan : Color.orange).opacity(0.12),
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
            HStack(spacing: 9) {
                Circle()
                    .fill(session.status.color)
                    .frame(width: 7, height: 7)
                    .shadow(color: session.status.color.opacity(session.status.isActive ? 0.7 : 0), radius: 3)

                VStack(alignment: .leading, spacing: 2) {
                    Text(session.workspace)
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)

                    Text(session.title)
                        .font(.system(size: 9.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 4)

                Text(session.status.label)
                    .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(session.status.color)

                Image(systemName: isSelected ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                (isSelected ? session.status.color.opacity(0.10) : Color.clear),
                in: RoundedRectangle(cornerRadius: 9)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(
                        isSelected ? session.status.color.opacity(0.28) : Color.white.opacity(0.055),
                        lineWidth: 1
                    )
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(session.workspace), \(session.status.label)")
        .accessibilityHint("Show or hide session details")
    }
}

@MainActor
struct AgentSessionDetailView: View {
    let session: AgentSession
    @ObservedObject var store: AgentSessionsStore
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            detailHeader

            if case .unavailable(let message) = store.controlState {
                Label(message, systemImage: "bolt.slash.fill")
                    .font(.system(size: 8.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }

            ForEach(store.actions(for: session.id)) { action in
                CodexPendingActionView(action: action, store: store)
            }

            if let error = store.interactionErrors[session.id] {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 8.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }

            transcript
            composer
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.white.opacity(0.07), lineWidth: 1)
        }
        .overlay(alignment: .leading) {
            Capsule()
                .fill(session.status.color)
                .frame(width: 2)
                .padding(.vertical, 10)
        }
    }

    private var detailHeader: some View {
        HStack(spacing: 6) {
            AgentStatusPill(status: session.status)

            Text(session.summary)
                .font(.system(size: 9, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(1)

            Spacer(minLength: 4)

            Text(session.model)
                .font(.system(size: 8, weight: .medium, design: .rounded))
                .foregroundStyle(.tertiary)
                .lineLimit(1)

            if session.status == .completed {
                Button("Mark reviewed") {
                    store.markReviewed(session.id)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
                .tint(.green)
            }

            if session.status == .working && store.isManagedByOrbis(session.id) {
                Button {
                    store.interrupt(session.id)
                } label: {
                    Image(systemName: "stop.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Stop this Orbis-managed turn")
            }

            Button {
                store.openCodex()
            } label: {
                Image(systemName: "arrow.up.forward.app")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.cyan)
            .help("Open Codex")
        }
    }

    @ViewBuilder
    private var transcript: some View {
        let messages = store.transcript(for: session.id)
        if messages.isEmpty {
            HStack(spacing: 7) {
                Image(systemName: "waveform.path")
                    .foregroundStyle(.cyan)
                Text("Select this session to load its recent conversation.")
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 8.5, weight: .medium, design: .rounded))
        } else {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(messages.suffix(4)) { message in
                    CodexTranscriptMessageRow(message: message)
                }
            }
        }
    }

    private var composer: some View {
        HStack(spacing: 6) {
            TextField(composerPlaceholder, text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 9, weight: .medium, design: .rounded))
                .padding(.horizontal, 9)
                .frame(height: 27)
                .background(Color.white.opacity(0.07), in: Capsule())
                .overlay {
                    Capsule().stroke(Color.white.opacity(0.09), lineWidth: 1)
                }
                .onSubmit(sendDraft)
                .disabled(!canSendToSession)

            Button(action: sendDraft) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.circle)
            .controlSize(.small)
            .tint(.cyan)
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !canSendToSession)
            .help(sendButtonHelp)
        }
    }

    private var canSendToSession: Bool {
        store.controlState.isConnected
            && store.isInteractive(session.id)
    }

    private var composerPlaceholder: String {
        if !store.isInteractive(session.id) {
            return "Open in Codex to continue…"
        }
        if store.hasQueuedMessage(for: session.id) {
            return "Reply queued — add another…"
        }
        return "Reply to Codex…"
    }

    private var sendButtonHelp: String {
        guard canSendToSession else { return "Open this task in Codex to continue" }
        return session.status.isActive && !store.isManagedByOrbis(session.id)
            ? "Queue for the next Codex turn"
            : "Send"
    }

    private func sendDraft() {
        let message = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, canSendToSession else { return }
        draft = ""
        store.sendMessage(message, to: session.id)
    }
}

private struct CodexTranscriptMessageRow: View {
    let message: CodexLiveMessage

    private var isUser: Bool { message.role == .user }
    private var isSystem: Bool { message.role == .system }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: isUser ? "person.fill" : (isSystem ? "text.bubble.fill" : "sparkles"))
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(isUser || isSystem ? Color.secondary : Color.cyan)
                .frame(width: 12)

            Text(message.text)
                .font(.system(size: 8.5, weight: .medium, design: .rounded))
                .foregroundStyle(isUser ? Color.secondary : Color.white.opacity(0.88))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

@MainActor
private struct CodexPendingActionView: View {
    let action: CodexPendingAction
    @ObservedObject var store: AgentSessionsStore
    @State private var answers: [String: String] = [:]

    private var isResolving: Bool {
        store.resolvingActionIDs.contains(action.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: action.kind == .question ? "questionmark.bubble.fill" : "lock.shield.fill")
                    .foregroundStyle(.orange)
                Text(action.title)
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Spacer(minLength: 2)
                Text("NEEDS YOU")
                    .font(.system(size: 7, weight: .black, design: .rounded))
                    .foregroundStyle(.orange)
            }

            Text(action.detail)
                .font(.system(size: 8.5, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(2)

            if let command = action.command, !command.isEmpty {
                Text(command)
                    .font(.system(size: 8, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(2)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 6))
            }

            if action.kind == .question {
                questionControls
            } else {
                approvalControls
            }
        }
        .padding(8)
        .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .stroke(Color.orange.opacity(0.20), lineWidth: 1)
        }
        .disabled(isResolving)
        .opacity(isResolving ? 0.65 : 1)
    }

    @ViewBuilder
    private var approvalControls: some View {
        if action.kind == .permission {
            HStack(spacing: 5) {
                Button("Cancel turn") { store.cancelPermissionRequest(action) }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                Button("Review in Codex") { store.openCodex() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .tint(.orange)
            }
        } else {
            HStack(spacing: 5) {
                Button("Deny") { store.decline(action) }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                Button("Approve once") { store.approve(action, forSession: false) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .tint(.cyan)

                Button("For session") { store.approve(action, forSession: true) }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
            }
        }
    }

    private var questionControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(action.questions) { question in
                VStack(alignment: .leading, spacing: 4) {
                    Text(question.prompt)
                        .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.88))

                    if question.options.isEmpty {
                        Group {
                            if question.isSecret {
                                SecureField("Your answer", text: answerBinding(for: question.id))
                            } else {
                                TextField("Your answer", text: answerBinding(for: question.id))
                            }
                        }
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 8.5, design: .rounded))
                    } else {
                        HStack(spacing: 4) {
                            ForEach(question.options) { option in
                                Button(option.label) {
                                    answers[question.id] = option.label
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .tint(answers[question.id] == option.label ? .cyan : .secondary)
                                .help(option.description)
                            }
                        }
                    }
                }
            }

            Button("Continue") {
                let payload = answers.mapValues { [$0] }
                store.answer(action, answers: payload)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
            .tint(.cyan)
            .disabled(!hasAllAnswers)
        }
    }

    private var hasAllAnswers: Bool {
        !action.questions.isEmpty && action.questions.allSatisfy {
            !(answers[$0.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func answerBinding(for questionID: String) -> Binding<String> {
        Binding(
            get: { answers[questionID] ?? "" },
            set: { answers[questionID] = $0 }
        )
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
struct AgentSessionCompletionCompactView: View {
    @EnvironmentObject var vm: BoringViewModel
    let session: AgentSession
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 7) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .bold))

                VStack(alignment: .leading, spacing: 0) {
                    Text("Done")
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))

                    Text(session.workspace)
                        .font(.system(size: 8, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                }

                Spacer(minLength: 3)

                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .opacity(0.65)
            }
            .foregroundStyle(.white.opacity(0.94))
            .padding(.horizontal, 8)
            .frame(width: vm.closedNotchSize.width, height: vm.effectiveClosedNotchHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open completed Codex task")
        .accessibilityLabel("Codex task finished in \(session.workspace). Open task.")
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
            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.cyan)

            Text(store.activeCount == 1 ? "Working…" : "\(store.activeCount) sessions")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)

            Spacer(minLength: 3)

            HStack(spacing: 5) {
                ForEach(Array(store.activeSessions.prefix(3))) { session in
                    Circle()
                        .fill(session.status.color)
                        .frame(width: 6, height: 6)
                        .shadow(color: session.status.color.opacity(0.55), radius: 2)
                }

                if store.activeCount > 3 {
                    Text("+\(store.activeCount - 3)")
                        .font(.system(size: 8, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.62))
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

@MainActor
struct AgentSessionClosedStatusView: View {
    @ObservedObject private var store: AgentSessionsStore
    @ObservedObject private var kickbacks: KickbacksIntegration

    init(store: AgentSessionsStore, kickbacks: KickbacksIntegration) {
        self.store = store
        self.kickbacks = kickbacks
    }

    var body: some View {
        ZStack {
            if let creative = kickbacks.presentedCreative {
                KickbacksCompactAdView(creative: creative)
                    .transition(.opacity)
            } else {
                AgentSessionCompactStatusView(store: store)
                    .transition(.opacity)
            }
        }
        .animation(
            .easeInOut(duration: 0.18),
            value: kickbacks.presentedCreative?.stableIdentity
        )
    }
}

@MainActor
struct KickbacksCompactAdView: View {
    @EnvironmentObject var vm: BoringViewModel
    let creative: KickbacksCreative

    var body: some View {
        Button {
            NSWorkspace.shared.open(creative.clickUrl)
        } label: {
            HStack(spacing: 5) {
                Text("AD")
                    .font(.system(size: 7, weight: .black, design: .rounded))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(.green, in: Capsule())

                Text(creative.adText)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Image(systemName: "arrow.up.right")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(.green)
            }
            .padding(.horizontal, 8)
            .frame(width: vm.closedNotchSize.width, height: vm.effectiveClosedNotchHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Sponsored by Kickbacks — open advertiser")
        .accessibilityLabel("Sponsored by Kickbacks: \(creative.adText)")
    }
}
