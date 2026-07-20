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
    private static let refreshIntervalNanoseconds: UInt64 = 5_000_000_000
    private static let maxRecentIdleSessions = 40

    @Published private(set) var sessions: [AgentSession] = []
    @Published private(set) var sourceState: CodexSessionsSourceState
    @Published private(set) var sourceMessage: String?
    @Published var selectedSessionID: String?

    private var refreshTask: Task<Void, Never>?
    private var isRefreshing = false

    private init() {
        sourceState = Self.codexBookmarkData == nil ? .needsPermission : .loading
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

    var hasSessions: Bool {
        !sessions.isEmpty
    }

    var shouldShowAgentsTab: Bool {
        hasSessions || sourceState != .live
    }

    func showDetails(for sessionID: String) {
        selectedSessionID = selectedSessionID == sessionID ? nil : sessionID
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
                try await Task.sleep(nanoseconds: Self.refreshIntervalNanoseconds)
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
            let allSessions = snapshots.map(Self.makeSession)
            let activeSessions = allSessions.filter { $0.status.isActive }
            let recentIdleSessions = allSessions
                .filter { !$0.status.isActive }
                .prefix(Self.maxRecentIdleSessions)
            sessions = activeSessions + recentIdleSessions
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

    private static func makeSession(from snapshot: CodexThreadSnapshot) -> AgentSession {
        let status: AgentSessionStatus = snapshot.isActive ? .working : .idle
        let updatedAt = Date(timeIntervalSince1970: Double(snapshot.updatedAtMilliseconds) / 1_000)
        let relativeFormatter = RelativeDateTimeFormatter()
        relativeFormatter.unitsStyle = .abbreviated
        let relativeUpdate = relativeFormatter.localizedString(for: updatedAt, relativeTo: Date())
        let workspace = displayWorkspace(from: snapshot.cwd)
        let title = displayTitle(snapshot.title)
        let model = displayModel(snapshot.model)
        let summary = status == .working
            ? "Recent Codex activity detected"
            : "No active Codex turn"

        return AgentSession(
            id: snapshot.id,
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
                    detail: status == .working ? "Recent activity" : "Indexed thread"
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
