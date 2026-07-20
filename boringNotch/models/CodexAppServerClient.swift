//
//  CodexAppServerClient.swift
//  boringNotch
//
//  Typed, local-only JSON-RPC bridge to Codex app-server.
//

import Combine
import Foundation

enum CodexControlConnectionState: Equatable {
    case disconnected
    case connecting
    case connected
    case unavailable(String)

    var isConnected: Bool {
        self == .connected
    }
}

struct CodexLiveMessage: Identifiable, Equatable {
    enum Role: Equatable {
        case user
        case agent
        case system
    }

    let id: String
    let role: Role
    let text: String
    let createdAt: Date
}

struct CodexThreadRuntimeStatus: Equatable {
    let isActive: Bool
    let needsAttention: Bool
    let hasSystemError: Bool
}

struct CodexQuestionOption: Identifiable, Equatable {
    let id: String
    let label: String
    let description: String
}

struct CodexQuestion: Identifiable, Equatable {
    let id: String
    let header: String
    let prompt: String
    let isSecret: Bool
    let options: [CodexQuestionOption]
}

enum CodexPendingActionKind: Equatable {
    case command
    case fileChange
    case permission
    case question
}

private enum CodexRPCIdentifier: Equatable {
    case integer(Int)
    case string(String)

    init?(_ value: Any) {
        if let value = value as? Int {
            self = .integer(value)
        } else if let value = value as? String {
            self = .string(value)
        } else {
            return nil
        }
    }

    var jsonValue: Any {
        switch self {
        case .integer(let value): value
        case .string(let value): value
        }
    }

    var displayValue: String {
        switch self {
        case .integer(let value): String(value)
        case .string(let value): value
        }
    }
}

struct CodexPendingAction: Identifiable, Equatable {
    let id: String
    let threadID: String
    let kind: CodexPendingActionKind
    let title: String
    let detail: String
    let command: String?
    let questions: [CodexQuestion]
    fileprivate let rpcIdentifier: CodexRPCIdentifier
}

@MainActor
final class CodexAppServerClient: ObservableObject {
    static let shared = CodexAppServerClient()

    @Published private(set) var connectionState: CodexControlConnectionState = .disconnected

    var onTranscriptLoaded: ((String, [CodexLiveMessage]) -> Void)?
    var onTranscriptUnavailable: ((String) -> Void)?
    var onThreadStatuses: (([String: CodexThreadRuntimeStatus]) -> Void)?
    var onThreadCreated: ((String, String, String) -> Void)?
    var onAgentDelta: ((String, String) -> Void)?
    var onPendingAction: ((CodexPendingAction) -> Void)?
    var onPendingActionResolved: ((String) -> Void)?
    var onTurnStarted: ((String, String) -> Void)?
    var onTurnCompleted: ((String, Bool) -> Void)?
    var onError: ((String?, String) -> Void)?

    private typealias RPCCompletion = (Result<[String: Any], Error>) -> Void

    private enum ClientError: LocalizedError {
        case unavailable(String)
        case invalidResponse

        var errorDescription: String? {
            switch self {
            case .unavailable(let message): message
            case .invalidResponse: "Codex returned an unreadable response."
            }
        }
    }

    private let helper = XPCHelperClient.shared
    private var listenTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var nextRequestID = 1
    private var pendingRequests: [Int: RPCCompletion] = [:]
    private var activeTurnIDs: [String: String] = [:]
    private var accumulatedAgentText: [String: String] = [:]
    private var isStarting = false

    private init() {}

    deinit {
        listenTask?.cancel()
        reconnectTask?.cancel()
    }

    func connect() {
        guard !connectionState.isConnected, !isStarting else { return }
        isStarting = true
        connectionState = .connecting

        Task { [weak self] in
            guard let self else { return }
            let result = await helper.startCodexAppServer()
            NSLog("Orbis Codex controls: start=%@ error=%@", result.started.description, result.error ?? "none")
            guard result.started else {
                await MainActor.run {
                    self.isStarting = false
                    self.connectionState = .unavailable(result.error ?? "Codex controls are unavailable.")
                }
                return
            }

            await MainActor.run {
                self.startListening()
                self.initializeConnection()
            }
        }
    }

    func disconnect() {
        listenTask?.cancel()
        listenTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        pendingRequests.removeAll()
        activeTurnIDs.removeAll()
        accumulatedAgentText.removeAll()
        isStarting = false
        connectionState = .disconnected
        Task { await helper.stopCodexAppServer() }
    }

    func loadThread(_ threadID: String) {
        connectIfNeeded { [weak self] in
            self?.readThread(threadID, resumeIfNeeded: true)
        }
    }

    func refreshThreadStatuses() {
        guard connectionState.isConnected else { return }
        request(
            method: "thread/list",
            params: [
                "limit": 100,
                "sortKey": "updated_at",
                "sortDirection": "desc",
                "archived": false,
                "useStateDbOnly": true
            ]
        ) { [weak self] result in
            guard let self, case .success(let response) = result,
                  let payload = response["result"] as? [String: Any],
                  let threads = payload["data"] as? [[String: Any]]
            else { return }
            var statuses: [String: CodexThreadRuntimeStatus] = [:]
            for thread in threads {
                guard let id = thread["id"] as? String,
                      let status = thread["status"] as? [String: Any],
                      let type = status["type"] as? String
                else { continue }
                let flags = status["activeFlags"] as? [String] ?? []
                statuses[id] = CodexThreadRuntimeStatus(
                    isActive: type == "active",
                    needsAttention: flags.contains("waitingOnApproval") || flags.contains("waitingOnUserInput"),
                    hasSystemError: type == "systemError"
                )
            }
            self.onThreadStatuses?(statuses)
        }
    }

    func sendMessage(threadID: String, text: String) {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }

        connectIfNeeded { [weak self] in
            guard let self else { return }
            if let turnID = self.activeTurnIDs[threadID] {
                self.request(
                    method: "turn/steer",
                    params: [
                        "threadId": threadID,
                        "expectedTurnId": turnID,
                        "input": [self.textInput(message)]
                    ]
                ) { [weak self] result in
                    if case .failure(let error) = result {
                        self?.onError?(threadID, error.localizedDescription)
                    }
                }
            } else {
                self.resumeAndStartTurn(threadID: threadID, text: message)
            }
        }
    }

    func startNewThread(cwd: String, text: String) {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }

        connectIfNeeded { [weak self] in
            guard let self else { return }
            self.request(
                method: "thread/start",
                params: [
                    "cwd": cwd,
                    "approvalPolicy": "on-request",
                    "approvalsReviewer": "user",
                    "ephemeral": false
                ]
            ) { [weak self] result in
                guard let self else { return }
                switch result {
                case .failure(let error):
                    self.onError?(nil, error.localizedDescription)
                case .success(let response):
                    guard let payload = response["result"] as? [String: Any],
                          let thread = payload["thread"] as? [String: Any],
                          let threadID = thread["id"] as? String
                    else {
                        self.onError?(nil, "Codex created an unreadable task.")
                        return
                    }
                    self.onThreadCreated?(threadID, cwd, message)
                    self.startTurn(threadID: threadID, text: message)
                }
            }
        }
    }

    func answer(_ action: CodexPendingAction, decision: String) {
        let result: [String: Any]
        switch action.kind {
        case .command, .fileChange:
            result = ["decision": decision]
        case .permission:
            // Permission-profile approvals carry a richer shape than a yes/no
            // decision. Keep them fail-closed until the exact requested profile
            // can be presented without hiding its scope.
            onError?(action.threadID, "Open Codex to review this permission profile in full.")
            return
        case .question:
            return
        }
        sendResponse(identifier: action.rpcIdentifier, result: result) { [weak self] sent in
            if !sent {
                self?.onError?(action.threadID, "The approval could not be sent to Codex.")
            }
        }
    }

    func answer(_ action: CodexPendingAction, answers: [String: [String]]) {
        guard action.kind == .question else { return }
        let payload = answers.reduce(into: [String: Any]()) { partial, entry in
            partial[entry.key] = ["answers": entry.value]
        }
        sendResponse(identifier: action.rpcIdentifier, result: ["answers": payload]) { [weak self] sent in
            if !sent {
                self?.onError?(action.threadID, "The answer could not be sent to Codex.")
            }
        }
    }

    func interrupt(threadID: String) {
        guard let turnID = activeTurnIDs[threadID] else { return }
        request(
            method: "turn/interrupt",
            params: ["threadId": threadID, "turnId": turnID]
        ) { [weak self] result in
            if case .failure(let error) = result {
                self?.onError?(threadID, error.localizedDescription)
            }
        }
    }

    private func connectIfNeeded(_ operation: @escaping () -> Void) {
        if connectionState.isConnected {
            operation()
            return
        }

        connect()
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            for _ in 0..<50 {
                guard !Task.isCancelled else { return }
                try? await Task.sleep(for: .milliseconds(100))
                guard let self else { return }
                if await MainActor.run(body: { self.connectionState.isConnected }) {
                    await MainActor.run { operation() }
                    return
                }
                if await MainActor.run(body: {
                    if case .unavailable = self.connectionState { return true }
                    return false
                }) {
                    return
                }
            }
        }
    }

    private func initializeConnection() {
        request(
            method: "initialize",
            params: [
                "clientInfo": [
                    "name": "orbis_notch",
                    "title": "Orbis",
                    "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
                ],
                "capabilities": ["experimentalApi": true]
            ]
        ) { [weak self] result in
            guard let self else { return }
            self.isStarting = false
            switch result {
            case .success:
                self.sendNotification(method: "initialized", params: [:])
                self.connectionState = .connected
            case .failure(let error):
                self.connectionState = .unavailable(error.localizedDescription)
            }
        }
    }

    private func resumeAndStartTurn(threadID: String, text: String) {
        request(
            method: "thread/resume",
            params: [
                "threadId": threadID,
                "approvalPolicy": "on-request",
                "approvalsReviewer": "user"
            ]
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.onError?(threadID, error.localizedDescription)
            case .success:
                self.startTurn(threadID: threadID, text: text)
            }
        }
    }

    private func readThread(_ threadID: String, resumeIfNeeded: Bool) {
        request(
            method: "thread/read",
            // Full rollouts can reach hundreds of megabytes. The notch loads
            // the compact preview, then streams new replies. Full history
            // remains available in Codex itself.
            params: ["threadId": threadID, "includeTurns": false]
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let response):
                self.onTranscriptLoaded?(threadID, self.messages(from: response))
            case .failure(let error)
                where resumeIfNeeded
                    && error.localizedDescription.localizedCaseInsensitiveContains("thread not loaded"):
                self.resumeThreadForPreview(threadID)
            case .failure(let error):
                if error.localizedDescription.localizedCaseInsensitiveContains("no rollout found") {
                    self.onTranscriptUnavailable?(threadID)
                } else {
                    self.onError?(threadID, error.localizedDescription)
                }
            }
        }
    }

    private func resumeThreadForPreview(_ threadID: String) {
        request(
            method: "thread/resume",
            params: [
                "threadId": threadID,
                "approvalPolicy": "on-request",
                "approvalsReviewer": "user"
            ]
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let response):
                let messages = self.messages(from: response)
                if messages.isEmpty {
                    self.readThread(threadID, resumeIfNeeded: false)
                } else {
                    self.onTranscriptLoaded?(threadID, messages)
                }
            case .failure(let error):
                if error.localizedDescription.localizedCaseInsensitiveContains("no rollout found") {
                    self.onTranscriptUnavailable?(threadID)
                } else {
                    self.onError?(threadID, error.localizedDescription)
                }
            }
        }
    }

    private func startTurn(threadID: String, text: String) {
        request(
            method: "turn/start",
            params: [
                "threadId": threadID,
                "input": [textInput(text)],
                "approvalPolicy": "on-request",
                "approvalsReviewer": "user"
            ]
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let response):
                if let payload = response["result"] as? [String: Any],
                   let turn = payload["turn"] as? [String: Any],
                   let turnID = turn["id"] as? String {
                    self.activeTurnIDs[threadID] = turnID
                    self.onTurnStarted?(threadID, turnID)
                }
            case .failure(let error):
                self.onError?(threadID, error.localizedDescription)
            }
        }
    }

    private func textInput(_ text: String) -> [String: Any] {
        ["type": "text", "text": text, "text_elements": []]
    }

    private func startListening() {
        listenTask?.cancel()
        listenTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let next = await helper.nextCodexAppServerMessage()
                guard !Task.isCancelled else { return }

                if let data = next.message {
                    await MainActor.run { self.receive(data) }
                    continue
                }

                if next.error == nil {
                    try? await Task.sleep(for: .milliseconds(50))
                    continue
                }

                await MainActor.run {
                    self.isStarting = false
                    self.connectionState = .unavailable(next.error ?? "The Codex connection ended.")
                    self.failPendingRequests(message: next.error ?? "The Codex connection ended.")
                }
                return
            }
        }
    }

    private func receive(_ data: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }

        if let responseID = message["id"] as? Int, message["method"] == nil {
            let completion = pendingRequests.removeValue(forKey: responseID)
            if let error = message["error"] as? [String: Any] {
                let text = error["message"] as? String ?? "Codex rejected the request."
                completion?(.failure(ClientError.unavailable(text)))
            } else {
                completion?(.success(message))
            }
            return
        }

        guard let method = message["method"] as? String else { return }
        let params = message["params"] as? [String: Any] ?? [:]

        if let rawID = message["id"], let identifier = CodexRPCIdentifier(rawID) {
            handleServerRequest(method: method, identifier: identifier, params: params)
        } else {
            handleNotification(method: method, params: params)
        }
    }

    private func handleNotification(method: String, params: [String: Any]) {
        let threadID = params["threadId"] as? String

        switch method {
        case "turn/started":
            guard
                let threadID,
                let turn = params["turn"] as? [String: Any],
                let turnID = turn["id"] as? String
            else { return }
            activeTurnIDs[threadID] = turnID
            accumulatedAgentText[threadID] = ""
            onTurnStarted?(threadID, turnID)

        case "thread/status/changed":
            guard let threadID, let status = params["status"] as? [String: Any],
                  let type = status["type"] as? String
            else { return }
            let flags = status["activeFlags"] as? [String] ?? []
            onThreadStatuses?([
                threadID: CodexThreadRuntimeStatus(
                    isActive: type == "active",
                    needsAttention: flags.contains("waitingOnApproval") || flags.contains("waitingOnUserInput"),
                    hasSystemError: type == "systemError"
                )
            ])

        case "item/agentMessage/delta":
            guard let threadID, let delta = params["delta"] as? String else { return }
            accumulatedAgentText[threadID, default: ""] += delta
            onAgentDelta?(threadID, delta)

        case "turn/completed":
            guard let threadID else { return }
            let turn = params["turn"] as? [String: Any]
            let status = turn?["status"] as? String
            let succeeded = status == "completed"
            activeTurnIDs.removeValue(forKey: threadID)
            accumulatedAgentText.removeValue(forKey: threadID)
            onTurnCompleted?(threadID, succeeded)

        case "serverRequest/resolved":
            guard let threadID, let rawRequestID = params["requestId"],
                  let requestID = CodexRPCIdentifier(rawRequestID)
            else { return }
            onPendingActionResolved?("\(threadID)-\(requestID.displayValue)")

        case "error":
            let message = (params["error"] as? [String: Any])?["message"] as? String
                ?? params["message"] as? String
                ?? "Codex reported an error."
            onError?(threadID, message)

        default:
            break
        }
    }

    private func handleServerRequest(
        method: String,
        identifier: CodexRPCIdentifier,
        params: [String: Any]
    ) {
        guard let threadID = params["threadId"] as? String else {
            sendResponse(identifier: identifier, error: "Missing thread identifier.")
            return
        }

        let actionID = "\(threadID)-\(identifier.displayValue)"
        switch method {
        case "item/commandExecution/requestApproval":
            let command = params["command"] as? String
            let reason = params["reason"] as? String
            onPendingAction?(
                CodexPendingAction(
                    id: actionID,
                    threadID: threadID,
                    kind: .command,
                    title: "Command approval",
                    detail: reason ?? "Codex wants to run a command.",
                    command: command,
                    questions: [],
                    rpcIdentifier: identifier
                )
            )

        case "item/fileChange/requestApproval":
            let reason = params["reason"] as? String
            let root = params["grantRoot"] as? String
            onPendingAction?(
                CodexPendingAction(
                    id: actionID,
                    threadID: threadID,
                    kind: .fileChange,
                    title: "File change",
                    detail: reason ?? "Codex wants to edit files.",
                    command: root,
                    questions: [],
                    rpcIdentifier: identifier
                )
            )

        case "item/permissions/requestApproval":
            onPendingAction?(
                CodexPendingAction(
                    id: actionID,
                    threadID: threadID,
                    kind: .permission,
                    title: "Extended permission",
                    detail: params["reason"] as? String ?? "Review this permission in Codex.",
                    command: params["cwd"] as? String,
                    questions: [],
                    rpcIdentifier: identifier
                )
            )

        case "item/tool/requestUserInput":
            let questions = parseQuestions(params["questions"] as? [[String: Any]] ?? [])
            onPendingAction?(
                CodexPendingAction(
                    id: actionID,
                    threadID: threadID,
                    kind: .question,
                    title: questions.first?.header ?? "Codex needs your input",
                    detail: questions.first?.prompt ?? "Answer to continue.",
                    command: nil,
                    questions: questions,
                    rpcIdentifier: identifier
                )
            )

        default:
            sendResponse(identifier: identifier, error: "This request must be reviewed in Codex.")
        }
    }

    private func parseQuestions(_ payload: [[String: Any]]) -> [CodexQuestion] {
        payload.compactMap { question -> CodexQuestion? in
            guard
                let id = question["id"] as? String,
                let prompt = question["question"] as? String
            else { return nil }
            let rawOptions = question["options"] as? [[String: Any]] ?? []
            let options: [CodexQuestionOption] = rawOptions.enumerated().compactMap { index, option -> CodexQuestionOption? in
                guard let label = option["label"] as? String else { return nil }
                return CodexQuestionOption(
                    id: "\(id)-\(index)",
                    label: label,
                    description: option["description"] as? String ?? ""
                )
            }
            return CodexQuestion(
                id: id,
                header: question["header"] as? String ?? "Question",
                prompt: prompt,
                isSecret: question["isSecret"] as? Bool ?? false,
                options: options
            )
        }
    }

    private func messages(from response: [String: Any]) -> [CodexLiveMessage] {
        guard let result = response["result"] as? [String: Any],
              let thread = result["thread"] as? [String: Any]
        else { return [] }
        let turns = thread["turns"] as? [[String: Any]] ?? []

        if turns.isEmpty, let preview = thread["preview"] as? String, !preview.isEmpty {
            return [
                CodexLiveMessage(
                    id: "preview-\(thread["id"] as? String ?? UUID().uuidString)",
                    role: .system,
                    text: preview,
                    createdAt: Date()
                )
            ]
        }

        var messages: [CodexLiveMessage] = []
        for turn in turns.suffix(6) {
            let timestamp = (turn["startedAt"] as? TimeInterval).map(Date.init(timeIntervalSince1970:)) ?? Date()
            for item in turn["items"] as? [[String: Any]] ?? [] {
                guard let type = item["type"] as? String else { continue }
                switch type {
                case "agentMessage":
                    guard let text = item["text"] as? String, !text.isEmpty else { continue }
                    messages.append(
                        CodexLiveMessage(
                            id: item["id"] as? String ?? UUID().uuidString,
                            role: .agent,
                            text: text,
                            createdAt: timestamp
                        )
                    )
                case "userMessage":
                    let content = item["content"] as? [[String: Any]] ?? []
                    let text = content.compactMap { $0["text"] as? String }.joined(separator: "\n")
                    guard !text.isEmpty else { continue }
                    messages.append(
                        CodexLiveMessage(
                            id: item["id"] as? String ?? UUID().uuidString,
                            role: .user,
                            text: text,
                            createdAt: timestamp
                        )
                    )
                default:
                    continue
                }
            }
        }
        return Array(messages.suffix(8))
    }

    private func request(
        method: String,
        params: [String: Any],
        completion: @escaping RPCCompletion
    ) {
        let identifier = nextRequestID
        nextRequestID += 1
        pendingRequests[identifier] = completion
        send(["method": method, "id": identifier, "params": params]) { [weak self] sent in
            guard !sent, let self else { return }
            let callback = self.pendingRequests.removeValue(forKey: identifier)
            callback?(.failure(ClientError.unavailable("Could not send the request to Codex.")))
        }
    }

    private func sendNotification(method: String, params: [String: Any]) {
        send(["method": method, "params": params]) { _ in }
    }

    private func sendResponse(
        identifier: CodexRPCIdentifier,
        result: [String: Any],
        completion: @escaping (Bool) -> Void = { _ in }
    ) {
        send(["id": identifier.jsonValue, "result": result], completion: completion)
    }

    private func sendResponse(identifier: CodexRPCIdentifier, error: String) {
        send([
            "id": identifier.jsonValue,
            "error": ["code": -32_000, "message": error]
        ]) { _ in }
    }

    private func send(_ message: [String: Any], completion: @escaping (Bool) -> Void) {
        guard JSONSerialization.isValidJSONObject(message), let data = try? JSONSerialization.data(withJSONObject: message) else {
            completion(false)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            let sent = await helper.sendCodexAppServerMessage(data)
            await MainActor.run { completion(sent) }
        }
    }

    private func failPendingRequests(message: String) {
        let callbacks = pendingRequests.values
        pendingRequests.removeAll()
        callbacks.forEach { $0(.failure(ClientError.unavailable(message))) }
    }
}
