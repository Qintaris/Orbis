//
//  CodexSessionsProvider.swift
//  boringNotch
//
//  Read-only bridge to the local Codex session index.
//

import Foundation
import SQLite3

enum CodexSessionsProviderError: Error, Equatable {
    case authorizationRequired
    case invalidBookmark
    case databaseNotFound
    case databaseOpenFailed
    case databaseReadFailed

    var userMessage: String {
        switch self {
        case .authorizationRequired, .invalidBookmark:
            return "Select the ~/.codex folder to connect Codex."
        case .databaseNotFound:
            return "No local Codex session database was found."
        case .databaseOpenFailed, .databaseReadFailed:
            return "Codex session data could not be read right now."
        }
    }
}

struct CodexThreadSnapshot: Sendable {
    let id: String
    let cwd: String
    let title: String
    let model: String?
    let origin: CodexSessionOrigin
    let updatedAtMilliseconds: Int64
    let isActive: Bool
    let isThinking: Bool
    let recentThinkingRevisionIDs: [String]
}

private struct CodexTaskLifecycle {
    let isActive: Bool
    let isThinking: Bool
    let recentThinkingRevisionIDs: [String]

    static let inactive = CodexTaskLifecycle(
        isActive: false,
        isThinking: false,
        recentThinkingRevisionIDs: []
    )
}

enum CodexSessionOrigin: Sendable {
    case codex
    case terminal
    case automation
    case subagent

    var label: String {
        switch self {
        case .codex:
            return "Codex"
        case .terminal:
            return "Terminal"
        case .automation:
            return "Automation"
        case .subagent:
            return "Subagent"
        }
    }
}

struct CodexSessionsProvider: Sendable {
    private static let activeWriteWindow: TimeInterval = 90
    private static let recentTurnLookback: TimeInterval = 30
    private static let initialLifecycleScanBytes = 256 * 1_024
    private static let maximumLifecycleScanBytes = 8 * 1_024 * 1_024
    private static let maximumLifecycleLineBytes = 2 * 1_024 * 1_024
    private static let databaseNamePattern = #"^state(?:_\d+)?\.sqlite$"#

    let bookmarkData: Data

    func load() throws -> [CodexThreadSnapshot] {
        let codexHome = try resolveCodexHome()
        let startedSecurityScope = codexHome.startAccessingSecurityScopedResource()
        guard startedSecurityScope || FileManager.default.isReadableFile(atPath: codexHome.path) else {
            throw CodexSessionsProviderError.authorizationRequired
        }
        defer {
            if startedSecurityScope {
                codexHome.stopAccessingSecurityScopedResource()
            }
        }

        let databaseURL = try findStateDatabase(in: codexHome)
        let records = try readRecords(from: databaseURL)
        let sessionsRoot = codexHome
            .appendingPathComponent("sessions", isDirectory: true)
            .standardizedFileURL

        return records.map { record in
            let lifecycle = latestTaskLifecycle(
                rolloutPath: record.rolloutPath,
                sessionsRoot: sessionsRoot
            )
            return CodexThreadSnapshot(
                id: record.id,
                cwd: record.cwd,
                title: record.title,
                model: record.model,
                origin: record.origin,
                updatedAtMilliseconds: record.updatedAtMilliseconds,
                isActive: lifecycle.isActive,
                isThinking: lifecycle.isThinking,
                recentThinkingRevisionIDs: lifecycle.recentThinkingRevisionIDs
            )
        }
    }

    private func resolveCodexHome() throws -> URL {
        guard !bookmarkData.isEmpty else {
            throw CodexSessionsProviderError.authorizationRequired
        }

        var isStale = false
        do {
            let url = try URL(
                resolvingBookmarkData: bookmarkData,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            guard url.lastPathComponent == ".codex", !isStale else {
                throw CodexSessionsProviderError.invalidBookmark
            }
            return url.standardizedFileURL
        } catch let error as CodexSessionsProviderError {
            throw error
        } catch {
            // Older Orbis builds stored a plain bookmark. It still resolves
            // to the user-selected folder, but cannot be opened with a
            // security scope. Refresh that bookmark in place instead of
            // sending the user back through the picker.
            do {
                isStale = false
                let plainURL = try URL(
                    resolvingBookmarkData: bookmarkData,
                    options: [.withoutUI],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
                guard plainURL.lastPathComponent == ".codex", !isStale else {
                    throw CodexSessionsProviderError.invalidBookmark
                }

                let refreshedBookmark = try plainURL.bookmarkData(
                    options: [.withSecurityScope],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                UserDefaults.standard.set(
                    refreshedBookmark,
                    forKey: "agentSessions.codexHomeBookmark"
                )
                return plainURL.standardizedFileURL
            } catch let error as CodexSessionsProviderError {
                throw error
            } catch {
                throw CodexSessionsProviderError.invalidBookmark
            }
        }
    }

    private func findStateDatabase(in codexHome: URL) throws -> URL {
        let fileManager = FileManager.default
        let candidates: [URL]

        do {
            candidates = try fileManager
                .contentsOfDirectory(
                    at: codexHome,
                    includingPropertiesForKeys: [.contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                )
                .filter {
                    $0.lastPathComponent.range(
                        of: Self.databaseNamePattern,
                        options: .regularExpression
                    ) != nil && fileManager.isReadableFile(atPath: $0.path)
                }
        } catch {
            throw CodexSessionsProviderError.databaseNotFound
        }

        guard !candidates.isEmpty else {
            throw CodexSessionsProviderError.databaseNotFound
        }

        let sortedCandidates = candidates.sorted { lhs, rhs in
            let lhsDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let rhsDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return (lhsDate ?? .distantPast) > (rhsDate ?? .distantPast)
        }

        // Codex may leave an empty state.sqlite beside the active indexed
        // database. Pick the newest readable database that actually exposes
        // the threads table instead of failing on the placeholder file.
        for candidate in sortedCandidates where hasThreadsTable(in: candidate) {
            return candidate
        }

        throw CodexSessionsProviderError.databaseNotFound
    }

    private func hasThreadsTable(in databaseURL: URL) -> Bool {
        var database: OpaquePointer?
        let openResult = databaseURL.path.withCString { path in
            sqlite3_open_v2(path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil)
        }
        guard openResult == SQLITE_OK, let database else {
            if database != nil { sqlite3_close(database) }
            return false
        }
        defer { sqlite3_close(database) }

        let query = "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'threads' LIMIT 1;"
        var statement: OpaquePointer?
        let prepareResult = query.withCString { sql in
            sqlite3_prepare_v2(database, sql, -1, &statement, nil)
        }
        guard prepareResult == SQLITE_OK, let statement else {
            return false
        }
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_ROW
    }

    private struct DatabaseRecord {
        let id: String
        let cwd: String
        let title: String
        let model: String?
        let origin: CodexSessionOrigin
        let rolloutPath: String
        let updatedAtMilliseconds: Int64
    }

    private func readRecords(from databaseURL: URL) throws -> [DatabaseRecord] {
        var database: OpaquePointer?
        let openResult = databaseURL.path.withCString { path in
            sqlite3_open_v2(
                path,
                &database,
                SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX,
                nil
            )
        }
        guard openResult == SQLITE_OK, let database else {
            throw CodexSessionsProviderError.databaseOpenFailed
        }
        defer { sqlite3_close(database) }

        sqlite3_busy_timeout(database, 250)

        let query = """
        SELECT id, cwd, title, model, source, thread_source, rollout_path, updated_at_ms
        FROM threads
        WHERE archived = 0
        ORDER BY recency_at_ms DESC, id DESC;
        """

        var statement: OpaquePointer?
        let prepareResult = query.withCString { sql in
            sqlite3_prepare_v2(database, sql, -1, &statement, nil)
        }
        guard prepareResult == SQLITE_OK, let statement else {
            throw CodexSessionsProviderError.databaseReadFailed
        }
        defer { sqlite3_finalize(statement) }

        var records: [DatabaseRecord] = []
        while true {
            let stepResult = sqlite3_step(statement)
            if stepResult == SQLITE_DONE {
                break
            }
            guard stepResult == SQLITE_ROW else {
                throw CodexSessionsProviderError.databaseReadFailed
            }

            guard
                let id = textValue(in: statement, column: 0),
                let cwd = textValue(in: statement, column: 1),
                let title = textValue(in: statement, column: 2),
                let rolloutPath = textValue(in: statement, column: 6)
            else {
                continue
            }

            records.append(
                DatabaseRecord(
                    id: id,
                    cwd: cwd,
                    title: title,
                    model: textValue(in: statement, column: 3),
                    origin: origin(
                        source: textValue(in: statement, column: 4),
                        threadSource: textValue(in: statement, column: 5)
                    ),
                    rolloutPath: rolloutPath,
                    updatedAtMilliseconds: sqlite3_column_int64(statement, 7)
                )
            )
        }

        return records
    }

    private func textValue(in statement: OpaquePointer, column: Int32) -> String? {
        guard let value = sqlite3_column_text(statement, column) else { return nil }
        return String(cString: value)
    }

    private func origin(source: String?, threadSource: String?) -> CodexSessionOrigin {
        if threadSource == "subagent" || source?.hasPrefix("{\"subagent\"") == true {
            return .subagent
        }
        if threadSource == "automation" {
            return .automation
        }
        if source == "exec" {
            return .terminal
        }
        return .codex
    }

    private func latestTaskLifecycle(
        rolloutPath: String,
        sessionsRoot: URL
    ) -> CodexTaskLifecycle {
        let rolloutURL = URL(fileURLWithPath: rolloutPath).resolvingSymlinksInPath()
        let resolvedSessionsRoot = sessionsRoot.resolvingSymlinksInPath()
        let sessionsPath = resolvedSessionsRoot.path.hasSuffix("/")
            ? resolvedSessionsRoot.path
            : resolvedSessionsRoot.path + "/"

        guard rolloutURL.path.hasPrefix(sessionsPath) else {
            return .inactive
        }

        guard let attributes = try? FileManager.default.attributesOfItem(atPath: rolloutURL.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let modifiedAt = attributes[.modificationDate] as? Date,
              Date().timeIntervalSince(modifiedAt) >= -5,
              Date().timeIntervalSince(modifiedAt) <= Self.activeWriteWindow,
              let handle = try? FileHandle(forReadingFrom: rolloutURL)
        else {
            return .inactive
        }
        defer { try? handle.close() }

        guard let fileEndOffset = try? handle.seekToEnd() else { return .inactive }
        var latestIsActive: Bool?
        var latestIsThinking: Bool?
        var recentThinkingRevisionIDs: [String] = []
        let recentEventCutoff = Date().addingTimeInterval(-Self.recentTurnLookback)
        let timestampFormatter = ISO8601DateFormatter()
        timestampFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        do {
            var scanByteCount = min(UInt64(Self.initialLifecycleScanBytes), fileEndOffset)
            lifecycleScan: while scanByteCount > 0 {
                let chunkStartOffset = fileEndOffset - scanByteCount
                try handle.seek(toOffset: chunkStartOffset)
                guard var data = try handle.read(upToCount: Int(scanByteCount)), !data.isEmpty else {
                    return .inactive
                }

                // Chunks overlap by the maximum accepted line size so a marker
                // split across the initial tail triggers a larger bounded read.
                if chunkStartOffset > 0 {
                    guard let newline = data.firstIndex(of: 0x0A) else {
                        guard scanByteCount < UInt64(Self.maximumLifecycleScanBytes) else {
                            return .inactive
                        }
                        scanByteCount = min(
                            fileEndOffset,
                            min(UInt64(Self.maximumLifecycleScanBytes), scanByteCount * 4)
                        )
                        continue lifecycleScan
                    }
                    data.removeSubrange(data.startIndex ... newline)
                }

                for line in data.split(separator: 0x0A, omittingEmptySubsequences: true).reversed() {
                    guard line.count <= Self.maximumLifecycleLineBytes,
                          let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                          let recordType = object["type"] as? String,
                          let payload = object["payload"] as? [String: Any]
                    else { continue }

                    let timestamp = object["timestamp"] as? String
                    let eventDate = timestamp.flatMap(timestampFormatter.date(from:))

                    if recordType == "event_msg",
                       let eventType = payload["type"] as? String {
                        if latestIsThinking == nil,
                           let marker = CodexThinkingPhaseMarker.classify(
                               recordType: recordType,
                               payloadType: eventType
                           )
                        {
                            latestIsThinking = marker == .thinking
                        }
                        switch eventType {
                        case "task_started":
                            let turnID = (payload["turn_id"] as? String)?
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            if latestIsActive == nil {
                                latestIsActive = true
                            }
                            if let turnID,
                               !turnID.isEmpty,
                               let eventDate,
                               eventDate >= recentEventCutoff,
                               !recentThinkingRevisionIDs.contains(turnID)
                            {
                                recentThinkingRevisionIDs.append(turnID)
                            }
                        case "task_complete", "task_cancelled", "task_aborted":
                            if latestIsActive == nil {
                                latestIsActive = false
                            }
                        default:
                            break
                        }
                    } else if recordType == "response_item",
                              let itemType = payload["type"] as? String
                    {
                        if latestIsThinking == nil,
                           let marker = CodexThinkingPhaseMarker.classify(
                               recordType: recordType,
                               payloadType: itemType
                           )
                        {
                            latestIsThinking = marker == .thinking
                        }
                        if CodexThinkingPhaseMarker.startsThinkingRevision(
                            recordType: recordType,
                            payloadType: itemType
                        ) {
                            if let timestamp,
                               let eventDate,
                               eventDate >= recentEventCutoff
                            {
                                let revisionID = "\(timestamp):\(itemType)"
                                if !recentThinkingRevisionIDs.contains(revisionID) {
                                    recentThinkingRevisionIDs.append(revisionID)
                                }
                            }
                        }
                    }

                    if latestIsActive != nil,
                       latestIsThinking != nil,
                       latestIsThinking == false || !recentThinkingRevisionIDs.isEmpty
                    {
                        break lifecycleScan
                    }

                    if latestIsActive != nil,
                       latestIsThinking != nil,
                       let eventDate,
                       eventDate < recentEventCutoff
                    {
                        break lifecycleScan
                    }
                }

                guard chunkStartOffset > 0,
                      scanByteCount < UInt64(Self.maximumLifecycleScanBytes)
                else { break }
                scanByteCount = min(
                    fileEndOffset,
                    min(UInt64(Self.maximumLifecycleScanBytes), scanByteCount * 4)
                )
            }
        } catch {
            return .inactive
        }

        return CodexTaskLifecycle(
            isActive: latestIsActive ?? false,
            isThinking: (latestIsActive ?? false) && (latestIsThinking ?? false),
            recentThinkingRevisionIDs: recentThinkingRevisionIDs
        )
    }

}
