//
//  AgentSession.swift
//  boringNotch
//
//  Live local Codex session state for the Agent Sessions notch experience.
//

import AppKit
import Combine
import Foundation
import SwiftUI

enum AgentSessionStatus: String, Equatable {
    case working
    case waiting
    case idle
    case completed
    case blocked

    var label: String {
        switch self {
        case .working:
            return "Working"
        case .waiting:
            return "Waiting"
        case .idle:
            return "Idle"
        case .completed:
            return "Completed"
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
        case .idle:
            return "moon.zzz"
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
        case .idle:
            return .secondary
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

struct AgentSession: Identifiable {
    let id: String
    let cwd: String
    let workspace: String
    let title: String
    let agent: String
    let model: String
    let terminal: String
    var status: AgentSessionStatus
    var summary: String
    var lastUpdate: String
    var events: [AgentSessionEvent]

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

enum CodexSessionsSourceState: Equatable {
    case needsPermission
    case loading
    case live
    case unavailable
}

@MainActor
final class AgentSessionsStore: ObservableObject {
    static let shared = AgentSessionsStore()

    private static let codexBookmarkKey = "agentSessions.codexHomeBookmark"
    private static let activeRefreshIntervalNanoseconds: UInt64 = 1_000_000_000
    private static let idleRefreshIntervalNanoseconds: UInt64 = 5_000_000_000
    private static let maxRecentIdleSessions = 40

    @Published private(set) var sessions: [AgentSession] = []
    @Published private(set) var sourceState: CodexSessionsSourceState
    @Published private(set) var sourceMessage: String?
    @Published var selectedSessionID: String?
    @Published private(set) var controlState: CodexControlConnectionState = .disconnected
    @Published private(set) var transcripts: [String: [CodexLiveMessage]] = [:]
    @Published private(set) var pendingActions: [CodexPendingAction] = []
    @Published private(set) var resolvingActionIDs = Set<String>()
    @Published private(set) var interactionErrors: [String: String] = [:]
    @Published private(set) var unavailableTranscriptIDs = Set<String>()
    @Published private(set) var queuedMessages: [String: [String]] = [:]
    @Published private(set) var latestCompletedSessionID: String?
    @Published private(set) var latestAttentionSessionID: String?
    @Published private(set) var startedThinkingGeneration = 0
    @Published private(set) var thinkingSessionIDs = Set<String>()

    private var refreshTask: Task<Void, Never>?
    private var isRefreshing = false
    private var cancellables = Set<AnyCancellable>()
    private var managedActiveTurnIDs: [String: String] = [:]
    private var orbisThreadIDs = Set<String>()
    private var runtimeStatuses: [String: CodexThreadRuntimeStatus] = [:]
    private var lifecycleActiveThreadIDs = Set<String>()
    private var recentCompletions: [String: Date] = [:]
    private var confirmedCompletedThreadIDs = Set<String>()
    private var observedTurnRevisions = Set<String>()
    private var pendingQueuedMessages: [String: [String]] = [:]
    private let controlClient = CodexAppServerClient.shared

    private init() {
        sourceState = Self.codexBookmarkData == nil ? .needsPermission : .loading
        configureLiveControls()
        if Self.codexBookmarkData != nil {
            startPolling()
        }
    }

    deinit {
        refreshTask?.cancel()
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

    var hasThinkingSessions: Bool {
        !thinkingSessionIDs.isEmpty
    }

    var hasSessions: Bool {
        !sessions.isEmpty
    }

    var latestCompletedSession: AgentSession? {
        latestCompletedSessionID.flatMap { completedID in
            sessions.first(where: { $0.id == completedID })
        }
    }

    var shouldShowAgentsTab: Bool {
        hasSessions || sourceState != .live
    }

    func showDetails(for sessionID: String) {
        selectedSessionID = selectedSessionID == sessionID ? nil : sessionID
        if selectedSessionID == sessionID {
            interactionErrors.removeValue(forKey: sessionID)
            unavailableTranscriptIDs.remove(sessionID)
            controlClient.loadThread(sessionID)
        }
    }

    func transcript(for sessionID: String) -> [CodexLiveMessage] {
        transcripts[sessionID] ?? []
    }

    func actions(for sessionID: String) -> [CodexPendingAction] {
        pendingActions.filter { $0.threadID == sessionID }
    }

    func isManagedByOrbis(_ sessionID: String) -> Bool {
        managedActiveTurnIDs[sessionID] != nil
    }

    func isInteractive(_ sessionID: String) -> Bool {
        !unavailableTranscriptIDs.contains(sessionID)
    }

    func hasQueuedMessage(for sessionID: String) -> Bool {
        !(queuedMessages[sessionID] ?? []).isEmpty
    }

    func sendMessage(_ text: String, to sessionID: String) {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        interactionErrors.removeValue(forKey: sessionID)
        transcripts[sessionID, default: []].append(
            CodexLiveMessage(
                id: "local-\(UUID().uuidString)",
                role: .user,
                text: message,
                createdAt: Date()
            )
        )

        if let session = sessions.first(where: { $0.id == sessionID }),
           session.status.isActive,
           !isManagedByOrbis(sessionID) {
            queuedMessages[sessionID, default: []].append(message)
            updateSession(sessionID) { session in
                session.summary = "Reply queued — sends after the current turn"
            }
            return
        }
        controlClient.sendMessage(threadID: sessionID, text: message)
    }

    func startQuickTask(_ text: String) {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        let cwd = selectedSessionID
            .flatMap { id in sessions.first(where: { $0.id == id })?.cwd }
            ?? FileManager.default.homeDirectoryForCurrentUser.path
        sourceMessage = nil
        controlClient.startNewThread(cwd: cwd, text: message)
    }

    func approve(_ action: CodexPendingAction, forSession: Bool) {
        resolvingActionIDs.insert(action.id)
        interactionErrors.removeValue(forKey: action.threadID)
        controlClient.answer(action, decision: forSession ? "acceptForSession" : "accept")
    }

    func decline(_ action: CodexPendingAction) {
        resolvingActionIDs.insert(action.id)
        interactionErrors.removeValue(forKey: action.threadID)
        controlClient.answer(action, decision: "decline")
    }

    func answer(_ action: CodexPendingAction, questionID: String, answers: [String]) {
        answer(action, answers: [questionID: answers])
    }

    func answer(_ action: CodexPendingAction, answers: [String: [String]]) {
        resolvingActionIDs.insert(action.id)
        interactionErrors.removeValue(forKey: action.threadID)
        controlClient.answer(action, answers: answers)
    }

    func interrupt(_ sessionID: String) {
        controlClient.interrupt(threadID: sessionID)
    }

    func cancelPermissionRequest(_ action: CodexPendingAction) {
        resolvingActionIDs.insert(action.id)
        controlClient.interrupt(threadID: action.threadID)
    }

    func markReviewed(_ sessionID: String) {
        recentCompletions.removeValue(forKey: sessionID)
        confirmedCompletedThreadIDs.remove(sessionID)
        if latestCompletedSessionID == sessionID {
            latestCompletedSessionID = nil
        }
        updateSession(sessionID) { session in
            session.status = .idle
            session.summary = "Ready for a new message"
        }
    }

    func acknowledgeCompletion(_ sessionID: String) {
        if latestCompletedSessionID == sessionID {
            latestCompletedSessionID = nil
        }
    }

    func openCodex() {
        guard let url = URL(string: "codex://") else { return }
        NSWorkspace.shared.open(url)
    }

    func refreshNow() {
        startPolling()
        Task { [weak self] in
            await self?.refreshOnce()
        }
    }

    func requestCodexAccess() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.prompt = "Allow Codex"
        panel.message = "Choose the .codex folder so the notch can read local session metadata."

        let expectedFolder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex", isDirectory: true)
            .standardizedFileURL
        panel.directoryURL = expectedFolder.deletingLastPathComponent()

        guard panel.runModal() == .OK, let selectedURL = panel.url?.standardizedFileURL else {
            return
        }

        // NSOpenPanel can return the current directory rather than the
        // selected directory after opening a hidden folder. Validate the
        // semantic target, then bookmark the URL returned by the panel so
        // the sandbox receives the exact security-scoped resource the user
        // selected.
        guard selectedURL.lastPathComponent == ".codex" else {
            sourceState = .unavailable
            sourceMessage = "Choose the .codex folder inside your home folder."
            return
        }

        do {
            let bookmark = try selectedURL.bookmarkData(
                options: [.withSecurityScope],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            UserDefaults.standard.set(bookmark, forKey: Self.codexBookmarkKey)
            sessions = []
            selectedSessionID = nil
            sourceState = .loading
            sourceMessage = nil
            refreshNow()
        } catch {
            sourceState = .unavailable
            sourceMessage = "The selected Codex folder could not be authorized."
        }
    }

    private func startPolling() {
        guard refreshTask == nil else { return }

        refreshTask = Task { [weak self] in
            await self?.refreshLoop()
        }
    }

    private func refreshLoop() async {
        while !Task.isCancelled {
            await refreshOnce()

            do {
                let interval = hasActiveSessions
                    ? Self.activeRefreshIntervalNanoseconds
                    : Self.idleRefreshIntervalNanoseconds
                try await Task.sleep(nanoseconds: interval)
            } catch {
                return
            }
        }
    }

    private func refreshOnce() async {
        guard !isRefreshing else { return }
        guard let bookmarkData = Self.codexBookmarkData else {
            sourceState = .needsPermission
            return
        }

        isRefreshing = true
        if sessions.isEmpty {
            sourceState = .loading
        }
        defer { isRefreshing = false }

        do {
            let snapshots = try await Task.detached(priority: .utility) {
                try CodexSessionsProvider(bookmarkData: bookmarkData).load()
            }.value

            guard !Task.isCancelled else { return }
            let recentThinkingRevisions = Set(snapshots.flatMap { snapshot in
                snapshot.recentThinkingRevisionIDs.map { "\(snapshot.id):\($0)" }
            })
            let discoveredThinkingCount = recentThinkingRevisions
                .subtracting(observedTurnRevisions)
                .count
            observedTurnRevisions.formUnion(recentThinkingRevisions)
            if observedTurnRevisions.count > 2_048 {
                observedTurnRevisions = recentThinkingRevisions
            }
            if discoveredThinkingCount > 0 {
                startedThinkingGeneration += discoveredThinkingCount
            }
            lifecycleActiveThreadIDs = Set(snapshots.filter(\.isActive).map(\.id))
            thinkingSessionIDs = Set(snapshots.filter(\.isThinking).map(\.id))
            let previouslyActiveIDs = Set(
                sessions
                    .filter { $0.status.isActive && managedActiveTurnIDs[$0.id] == nil }
                    .map(\.id)
            )
            let newlyActiveIDs = Set(
                snapshots
                    .filter { runtimeStatuses[$0.id]?.isActive == true || $0.isActive }
                    .map(\.id)
            )
            let newlyCompletedIDs = previouslyActiveIDs.subtracting(newlyActiveIDs)
            let now = Date()
            for completedID in newlyCompletedIDs where !hasQueuedMessage(for: completedID) {
                recentCompletions[completedID] = now
                if managedActiveTurnIDs.isEmpty {
                    latestCompletedSessionID = completedID
                }
            }
            recentCompletions = recentCompletions.filter { now.timeIntervalSince($0.value) < 90 }

            let allSessions = snapshots.map { snapshot in
                var session = Self.makeSession(from: snapshot)
                if managedActiveTurnIDs[session.id] != nil {
                    session.status = pendingActions.contains(where: { $0.threadID == session.id }) ? .waiting : .working
                    session.summary = session.status == .waiting ? "Waiting for your decision" : "Codex is working from Orbis"
                } else if confirmedCompletedThreadIDs.contains(session.id) || recentCompletions[session.id] != nil {
                    session.status = .completed
                    session.summary = "Task finished — ready for review"
                } else if snapshot.isActive {
                    session.status = .working
                    session.summary = "Codex has an unfinished active turn"
                } else if let runtimeStatus = runtimeStatuses[session.id] {
                    if runtimeStatus.needsAttention {
                        session.status = .waiting
                        session.summary = "Waiting for your decision"
                    } else if runtimeStatus.hasSystemError {
                        session.status = .blocked
                        session.summary = "Codex reported a system error"
                    } else {
                        session.status = .idle
                        session.summary = "No active Codex turn"
                    }
                }
                if self.hasQueuedMessage(for: session.id), session.status.isActive {
                    session.summary = "Reply queued — sends after the current turn"
                }
                return session
            }
            let activeSessions = allSessions.filter { $0.status.isActive }
            let recentIdleSessions = allSessions
                .filter { !$0.status.isActive }
                .prefix(Self.maxRecentIdleSessions)
            sessions = activeSessions + recentIdleSessions
            for completedID in newlyCompletedIDs {
                sendQueuedMessagesIfNeeded(to: completedID)
            }
            controlClient.refreshThreadStatuses()
            sourceState = .live
            sourceMessage = nil

            if let selectedSessionID, !sessions.contains(where: { $0.id == selectedSessionID }) {
                self.selectedSessionID = nil
            }
        } catch let error as CodexSessionsProviderError {
            // A stored bookmark should never make Orbis reopen the picker on
            // every refresh. Keep the retry path visible and reserve the
            // permission state for a genuinely missing authorization.
            let hasStoredBookmark = Self.codexBookmarkData != nil
            sourceState = !hasStoredBookmark && (error == .authorizationRequired || error == .invalidBookmark)
                ? .needsPermission
                : .unavailable
            sourceMessage = error.userMessage
            sessions = []
            selectedSessionID = nil
        } catch {
            sourceState = .unavailable
            sourceMessage = CodexSessionsProviderError.databaseReadFailed.userMessage
            sessions = []
            selectedSessionID = nil
        }
    }

    private static var codexBookmarkData: Data? {
        UserDefaults.standard.data(forKey: codexBookmarkKey)
    }

    private func configureLiveControls() {
        controlClient.$connectionState
            .removeDuplicates()
            .sink { [weak self] state in
                guard let self else { return }
                self.controlState = state
                guard !state.isConnected else { return }

                // Refresh from bounded task lifecycle markers instead of
                // retaining stale app-server status.
                self.runtimeStatuses.removeAll(keepingCapacity: true)
                self.refreshNow()
            }
            .store(in: &cancellables)

        controlClient.onTranscriptLoaded = { [weak self] threadID, messages in
            guard let self else { return }
            self.unavailableTranscriptIDs.remove(threadID)
            let localMessages = self.transcripts[threadID, default: []].filter { $0.id.hasPrefix("local-") }
            self.transcripts[threadID] = Array((messages + localMessages).suffix(12))
        }
        controlClient.onTranscriptUnavailable = { [weak self] threadID in
            guard let self else { return }
            self.interactionErrors.removeValue(forKey: threadID)
            self.unavailableTranscriptIDs.insert(threadID)
            self.transcripts[threadID] = [
                CodexLiveMessage(
                    id: "unavailable-\(threadID)",
                    role: .system,
                    text: "History unavailable here — open this task in Codex.",
                    createdAt: Date()
                )
            ]
        }
        controlClient.onThreadCreated = { [weak self] threadID, cwd, message in
            guard let self else { return }
            let workspace = URL(fileURLWithPath: cwd).lastPathComponent
            let session = AgentSession(
                id: threadID,
                cwd: cwd,
                workspace: workspace.isEmpty ? "/" : workspace,
                title: String(message.prefix(120)),
                agent: "Codex",
                model: "Default model",
                terminal: "Orbis",
                status: .working,
                summary: "Starting from Orbis",
                lastUpdate: "now",
                events: []
            )
            self.sessions.removeAll { $0.id == threadID }
            self.sessions.insert(session, at: 0)
            self.orbisThreadIDs.insert(threadID)
            self.managedActiveTurnIDs[threadID] = "starting"
            self.selectedSessionID = threadID
            self.latestAttentionSessionID = threadID
            self.transcripts[threadID] = [
                CodexLiveMessage(
                    id: "local-\(UUID().uuidString)",
                    role: .user,
                    text: message,
                    createdAt: Date()
                )
            ]
        }
        controlClient.onThreadStatuses = { [weak self] statuses in
            guard let self else { return }
            for (threadID, status) in statuses
                where self.runtimeStatuses[threadID]?.isActive == true && !status.isActive && !status.hasSystemError
                    && !self.hasQueuedMessage(for: threadID)
            {
                self.recentCompletions[threadID] = Date()
                if self.managedActiveTurnIDs.isEmpty {
                    self.latestCompletedSessionID = threadID
                }
            }
            for (threadID, status) in statuses
                where self.orbisThreadIDs.contains(threadID)
                    && self.managedActiveTurnIDs[threadID] != nil
                    && self.managedActiveTurnIDs[threadID] != "starting"
                    && !status.isActive
                    && !status.hasSystemError
            {
                self.managedActiveTurnIDs.removeValue(forKey: threadID)
                self.recentCompletions[threadID] = Date()
                self.confirmedCompletedThreadIDs.insert(threadID)
                self.latestCompletedSessionID = threadID
            }
            self.runtimeStatuses.merge(statuses) { _, new in new }
            for (threadID, status) in statuses {
                self.updateSession(threadID) { session in
                    if self.managedActiveTurnIDs[threadID] != nil { return }
                    if self.confirmedCompletedThreadIDs.contains(threadID) || self.recentCompletions[threadID] != nil {
                        session.status = .completed
                        session.summary = "Task finished — ready for review"
                    } else if self.lifecycleActiveThreadIDs.contains(threadID) {
                        session.status = .working
                        session.summary = "Codex has an unfinished active turn"
                    } else if status.needsAttention {
                        session.status = .waiting
                        session.summary = "Waiting for your decision"
                    } else if status.isActive && self.orbisThreadIDs.contains(threadID) {
                        session.status = .working
                        session.summary = "Codex is working on this task"
                    } else if status.hasSystemError {
                        session.status = .blocked
                        session.summary = "Codex reported a system error"
                    } else {
                        session.status = .idle
                        session.summary = "No active Codex turn"
                    }
                }
                if !status.isActive && !status.hasSystemError
                    && !self.lifecycleActiveThreadIDs.contains(threadID)
                {
                    self.sendQueuedMessagesIfNeeded(to: threadID)
                }
            }
        }
        controlClient.onAgentDelta = { [weak self] threadID, delta in
            guard let self else { return }
            let streamingID = "stream-\(threadID)"
            if let index = self.transcripts[threadID, default: []].lastIndex(where: { $0.id == streamingID }) {
                let previous = self.transcripts[threadID]![index]
                self.transcripts[threadID]![index] = CodexLiveMessage(
                    id: streamingID,
                    role: .agent,
                    text: previous.text + delta,
                    createdAt: previous.createdAt
                )
            } else {
                self.transcripts[threadID, default: []].append(
                    CodexLiveMessage(id: streamingID, role: .agent, text: delta, createdAt: Date())
                )
            }
        }
        controlClient.onPendingAction = { [weak self] action in
            guard let self else { return }
            self.pendingActions.removeAll { $0.id == action.id }
            self.pendingActions.append(action)
            self.latestCompletedSessionID = nil
            self.latestAttentionSessionID = action.threadID
            self.updateSession(action.threadID) { session in
                session.status = .waiting
                session.summary = "Waiting for your decision"
            }
        }
        controlClient.onPendingActionResolved = { [weak self] actionID in
            guard let self else { return }
            self.pendingActions.removeAll { $0.id == actionID }
            self.resolvingActionIDs.remove(actionID)
            if self.pendingActions.isEmpty {
                self.latestAttentionSessionID = nil
            }
        }
        controlClient.onTurnStarted = { [weak self] threadID, turnID in
            guard let self else { return }
            self.pendingQueuedMessages.removeValue(forKey: threadID)
            self.managedActiveTurnIDs[threadID] = turnID
            self.recentCompletions.removeValue(forKey: threadID)
            self.latestAttentionSessionID = threadID
            self.thinkingSessionIDs.insert(threadID)
            self.startedThinkingGeneration += 1
            self.updateSession(threadID) { session in
                session.status = .working
                session.summary = "Codex is working from Orbis"
            }
        }
        controlClient.onTurnCompleted = { [weak self] threadID, succeeded in
            guard let self else { return }
            self.managedActiveTurnIDs.removeValue(forKey: threadID)
            self.thinkingSessionIDs.remove(threadID)
            if succeeded {
                self.confirmedCompletedThreadIDs.insert(threadID)
            } else {
                self.confirmedCompletedThreadIDs.remove(threadID)
            }
            self.pendingActions.removeAll { $0.threadID == threadID }
            self.resolvingActionIDs = self.resolvingActionIDs.filter { actionID in
                !actionID.hasPrefix("\(threadID)-")
            }
            self.latestAttentionSessionID = nil
            if succeeded {
                self.recentCompletions[threadID] = Date()
                self.latestCompletedSessionID = threadID
            } else {
                self.recentCompletions.removeValue(forKey: threadID)
            }
            self.updateSession(threadID) { session in
                session.status = succeeded ? .completed : .blocked
                session.summary = succeeded ? "Task finished — ready for review" : "Task stopped before completion"
            }
        }
        controlClient.onError = { [weak self] threadID, message in
            guard let self else { return }
            if let threadID {
                if self.managedActiveTurnIDs[threadID] == "queued" {
                    self.managedActiveTurnIDs.removeValue(forKey: threadID)
                    if let messages = self.pendingQueuedMessages.removeValue(forKey: threadID) {
                        self.queuedMessages[threadID, default: []].insert(contentsOf: messages, at: 0)
                    }
                }
                self.interactionErrors[threadID] = message
                for action in self.pendingActions where action.threadID == threadID {
                    self.resolvingActionIDs.remove(action.id)
                }
            } else {
                self.sourceMessage = message
            }
        }

        controlClient.connect()
    }

    private func updateSession(_ sessionID: String, mutation: (inout AgentSession) -> Void) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        mutation(&sessions[index])
    }

    private func sendQueuedMessagesIfNeeded(to sessionID: String) {
        guard let messages = queuedMessages.removeValue(forKey: sessionID), !messages.isEmpty else { return }
        pendingQueuedMessages[sessionID] = messages
        managedActiveTurnIDs[sessionID] = "queued"
        recentCompletions.removeValue(forKey: sessionID)
        if latestCompletedSessionID == sessionID {
            latestCompletedSessionID = nil
        }
        updateSession(sessionID) { session in
            session.status = .working
            session.summary = "Sending your queued reply"
        }
        controlClient.sendMessage(threadID: sessionID, text: messages.joined(separator: "\n\n"))
    }

    private static func makeSession(from snapshot: CodexThreadSnapshot) -> AgentSession {
        // A session is Working only when its bounded rollout tail contains a
        // task_started lifecycle marker newer than its completion marker.
        let status: AgentSessionStatus = snapshot.isActive ? .working : .idle
        let updatedAt = Date(timeIntervalSince1970: Double(snapshot.updatedAtMilliseconds) / 1_000)
        let relativeFormatter = RelativeDateTimeFormatter()
        relativeFormatter.unitsStyle = .abbreviated
        let relativeUpdate = relativeFormatter.localizedString(for: updatedAt, relativeTo: Date())
        let workspace = displayWorkspace(from: snapshot.cwd)
        let title = displayTitle(snapshot.title)
        let model = displayModel(snapshot.model)
        let summary = status == .working
            ? "Codex has an unfinished active turn"
            : "No active Codex turn"

        return AgentSession(
            id: snapshot.id,
            cwd: snapshot.cwd,
            workspace: workspace,
            title: title,
            agent: "Codex",
            model: model,
            terminal: snapshot.origin.label,
            status: status,
            summary: summary,
            lastUpdate: relativeUpdate,
            events: [
                AgentSessionEvent(
                    kind: .terminal,
                    title: "Local metadata",
                    detail: status == .working ? "Active turn marker" : "Indexed thread"
                ),
                AgentSessionEvent(
                    kind: .file,
                    title: "Last update",
                    detail: relativeUpdate
                )
            ]
        )
    }

    private static func displayWorkspace(from path: String) -> String {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let component = url.lastPathComponent
        return component.isEmpty ? "/" : component
    }

    private static func displayTitle(_ title: String) -> String {
        let collapsed = title
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return "Codex session" }
        return String(collapsed.prefix(120))
    }

    private static func displayModel(_ model: String?) -> String {
        guard let model else { return "Default model" }
        let collapsed = model
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return collapsed.isEmpty ? "Default model" : String(collapsed.prefix(48))
    }
}
