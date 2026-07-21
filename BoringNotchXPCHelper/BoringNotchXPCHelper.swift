//
//  BoringNotchXPCHelper.swift
//  BoringNotchXPCHelper
//
//  Created by Alexander on 2025-11-16.
//

import AppKit
import ApplicationServices
import Darwin
import IOKit
import SQLite3

class BoringNotchXPCHelper: NSObject, BoringNotchXPCHelperProtocol {

    private weak var connection: NSXPCConnection?

    private let lunarStateQueue = DispatchQueue(label: "BoringNotchXPCHelper.lunar.state")
    private let lunarExecutableURL = URL(fileURLWithPath: "/Applications/Lunar.app/Contents/MacOS/Lunar")
    private var lunarProcess: Process?
    private var lunarPipeHandler: JSONLinesPipeHandler?
    private var lunarStreamTask: Task<Void, Never>?
    private var lunarListener: BoringNotchXPCHelperLunarListener?

    private let codexStateQueue = DispatchQueue(label: "BoringNotchXPCHelper.codex.state")
    private var codexProcess: Process?
    private var codexInputPipe: Pipe?
    private var codexOutputPipe: Pipe?
    private var codexErrorPipe: Pipe?
    private var codexOutputBuffer = Data()
    private var codexMessages: [Data] = []
    private var pendingCodexServerRequestIDs = Set<String>()
    private var codexStopReason: String?
    private var codexLastError = ""
    private static let maximumCodexFrameSize = 4 * 1_024 * 1_024
    private static let maximumCodexRequestSize = 1 * 1_024 * 1_024
    private static let maximumQueuedCodexMessages = 500
    private static let allowedCodexClientMethods: Set<String> = [
        "initialize",
        "initialized",
        "thread/start",
        "thread/list",
        "thread/read",
        "thread/resume",
        "turn/start",
        "turn/steer",
        "turn/interrupt"
    ]

    init(connection: NSXPCConnection) {
        self.connection = connection
        super.init()
    }

    override init() {
        super.init()
    }

    deinit {
        var processToTerminate: Process?
        var taskToCancel: Task<Void, Never>?
        var pipeHandlerToClose: JSONLinesPipeHandler?

        lunarStateQueue.sync {
            processToTerminate = self.lunarProcess
            self.lunarProcess = nil

            taskToCancel = self.lunarStreamTask
            self.lunarStreamTask = nil

            pipeHandlerToClose = self.lunarPipeHandler
            self.lunarPipeHandler = nil

            self.lunarListener = nil
        }

        taskToCancel?.cancel()
        if let p = processToTerminate, p.isRunning { p.terminate() }
        if let ph = pipeHandlerToClose {
            Task { await ph.close() }
        }

        shutdownCodexBridge()
    }

    func shutdownCodexBridge() {
        var codexProcessToTerminate: Process?
        codexStateQueue.sync {
            self.codexOutputPipe?.fileHandleForReading.readabilityHandler = nil
            self.codexErrorPipe?.fileHandleForReading.readabilityHandler = nil
            codexProcessToTerminate = self.codexProcess
            self.codexProcess = nil
            self.codexInputPipe = nil
            self.codexOutputPipe = nil
            self.codexErrorPipe = nil
        }
        if let process = codexProcessToTerminate, process.isRunning {
            process.terminate()
        }
    }
    
    @objc func isAccessibilityAuthorized(with reply: @escaping (Bool) -> Void) {
        reply(AXIsProcessTrusted())
    }

    @objc func requestAccessibilityAuthorization() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    @objc func ensureAccessibilityAuthorization(_ promptIfNeeded: Bool, with reply: @escaping (Bool) -> Void) {
        if AXIsProcessTrusted() {
            reply(true)
            return
        }

        if promptIfNeeded {
            requestAccessibilityAuthorization()
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            reply(AXIsProcessTrusted())
        }
    }
    
    private class KeyboardBrightnessClient {
        private static let keyboardID: UInt64 = 1
        private var clientInstance: NSObject?
        private let getSelector = NSSelectorFromString("brightnessForKeyboard:")
        private let setSelector = NSSelectorFromString("setBrightness:forKeyboard:")

        init() {
            var loaded = false
            let bundlePaths = [
                "/System/Library/PrivateFrameworks/CoreBrightness.framework",
                "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness"
            ]
            for path in bundlePaths where !loaded {
                if let bundle = Bundle(path: path) {
                    loaded = bundle.load()
                }
            }
            if loaded, let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type {
                clientInstance = cls.init()
            }
        }

        var isAvailable: Bool { clientInstance != nil }

        func currentBrightness() -> Float? {
            guard let clientInstance,
                  let fn: BrightnessGetter = methodIMP(on: clientInstance, selector: getSelector, as: BrightnessGetter.self)
            else { return nil }
            return fn(clientInstance, getSelector, Self.keyboardID)
        }

        func setBrightness(_ value: Float) -> Bool {
            guard let clientInstance,
                  let fn: BrightnessSetter = methodIMP(on: clientInstance, selector: setSelector, as: BrightnessSetter.self)
            else { return false }
            return fn(clientInstance, setSelector, value, Self.keyboardID).boolValue
        }

        private typealias BrightnessGetter = @convention(c) (NSObject, Selector, UInt64) -> Float
        private typealias BrightnessSetter = @convention(c) (NSObject, Selector, Float, UInt64) -> ObjCBool

        private func methodIMP<T>(on object: NSObject, selector: Selector, as type: T.Type) -> T? {
            guard let cls = object_getClass(object),
                  let method = class_getInstanceMethod(cls, selector)
            else { return nil }
            let imp = method_getImplementation(method)
            return unsafeBitCast(imp, to: type)
        }
    }

    private static let keyboardClient = KeyboardBrightnessClient()

    @objc func isKeyboardBrightnessAvailable(with reply: @escaping (Bool) -> Void) {
        reply(Self.keyboardClient.isAvailable)
    }

    @objc func currentKeyboardBrightness(with reply: @escaping (NSNumber?) -> Void) {
        reply(Self.keyboardClient.currentBrightness().map { NSNumber(value: $0) })
    }

    @objc func setKeyboardBrightness(_ value: Float, with reply: @escaping (Bool) -> Void) {
        reply(Self.keyboardClient.setBrightness(value))
    }
    // MARK: - Screen Brightness (moved from client app into helper)

    private func brightnessDisplayID() -> CGDirectDisplayID {
        let mainDisplayID = CGMainDisplayID()
        var tmp: Float = 0

        if displayServicesGetBrightness(displayID: mainDisplayID, out: &tmp) || ioServiceFor(displayID: mainDisplayID) != nil {
            return mainDisplayID
        }

        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        let allocated = Int(count)
        var ids = [CGDirectDisplayID](repeating: 0, count: allocated)
        CGGetOnlineDisplayList(count, &ids, &count)
        for id in ids {
            if CGDisplayIsBuiltin(id) != 0 {
                return id
            }
        }

        return mainDisplayID
    }

    @objc func isScreenBrightnessAvailable(with reply: @escaping (Bool) -> Void) {
        let displayID = brightnessDisplayID()
        var b: Float = 0
        reply(displayServicesGetBrightness(displayID: displayID, out: &b) || ioServiceFor(displayID: displayID) != nil)
    }

    @objc func currentScreenBrightness(with reply: @escaping (NSNumber?) -> Void) {
        let displayID = brightnessDisplayID()
        var b: Float = 0
        if displayServicesGetBrightness(displayID: displayID, out: &b) {
            reply(NSNumber(value: b))
            return
        }
        if let io = ioServiceFor(displayID: displayID) {
            var level: Float = 0
            if IODisplayGetFloatParameter(io, 0, kIODisplayBrightnessKey as CFString, &level) == kIOReturnSuccess {
                IOObjectRelease(io)
                reply(NSNumber(value: level))
                return
            }
            IOObjectRelease(io)
        }
        reply(nil)
    }

    @objc func setScreenBrightness(_ value: Float, with reply: @escaping (Bool) -> Void) {
        let clamped = max(0, min(1, value))
        let displayID = brightnessDisplayID()
        if displayServicesSetBrightness(displayID: displayID, value: clamped) {
            reply(true)
            return
        }
        if let io = ioServiceFor(displayID: displayID) {
            let ok = IODisplaySetFloatParameter(io, 0, kIODisplayBrightnessKey as CFString, clamped) == kIOReturnSuccess
            IOObjectRelease(io)
            reply(ok)
            return
        }
        reply(false)
    }
    
    @objc func adjustScreenBrightness(by value: Float, with reply: @escaping (Bool) -> Void) {
        let displayID = brightnessDisplayID()
        if displayServicesSetBrightnessSmooth(displayID: displayID, value: value) {
            reply(true)
            return
        }
        if let io = ioServiceFor(displayID: displayID) {
            var ioCurrent: Float = 0
            if IODisplayGetFloatParameter(io, 0, kIODisplayBrightnessKey as CFString, &ioCurrent) == kIOReturnSuccess {
                let target = max(0, min(1, ioCurrent + value))
                let ok = IODisplaySetFloatParameter(io, 0, kIODisplayBrightnessKey as CFString, target) == kIOReturnSuccess
                IOObjectRelease(io)
                reply(ok)
                return
            }
            IOObjectRelease(io)
        }
        reply(false)
    }

    // MARK: - Lunar Events

    @objc func displayIDForBrightness(with reply: @escaping (NSNumber?) -> Void) {
        let id = brightnessDisplayID()
        reply(NSNumber(value: id))
    }

    @objc func isLunarAvailable(with reply: @escaping (Bool) -> Void) {
        reply(FileManager.default.isExecutableFile(atPath: lunarExecutableURL.path))
    }

    @objc func startLunarEventStream(with reply: @escaping (Bool) -> Void) {
        lunarStateQueue.async { [weak self] in
            guard let self else {
                reply(false)
                return
            }

            if let lunarProcess = self.lunarProcess, lunarProcess.isRunning {
                reply(true)
                return
            }

            guard FileManager.default.isExecutableFile(atPath: self.lunarExecutableURL.path) else {
                reply(false)
                return
            }

            guard let connection = self.connection else {
                reply(false)
                return
            }

            let listenerProxy = connection.remoteObjectProxyWithErrorHandler { _ in
                self.stopLunarEventStream()
            } as? BoringNotchXPCHelperLunarListener

            guard let listenerProxy else {
                reply(false)
                return
            }

            let process = Process()
            process.executableURL = self.lunarExecutableURL
            process.arguments = ["@", "listen", "--only-user-adjustments", "-j"]

            let pipeHandler = JSONLinesPipeHandler(decoder: JSONDecoder())
            process.standardOutput = pipeHandler.getPipe()
            process.standardError = FileHandle.nullDevice

            process.terminationHandler = { [weak self] _ in
                self?.stopLunarEventStream(reason: "Lunar stream ended")
            }

            do {
                try process.run()
            } catch {
                reply(false)
                return
            }

            self.lunarProcess = process
            self.lunarPipeHandler = pipeHandler
            self.lunarListener = listenerProxy

            let currentPipeHandler = pipeHandler
            self.lunarStreamTask = Task { [weak self] in
                await self?.readLunarEvents(pipeHandler: currentPipeHandler)
            }

            reply(true)
        }
    }

    @objc func stopLunarEventStream() {
        stopLunarEventStream(reason: nil)
    }

    // MARK: - Kickbacks

    private enum KickbacksCreativeReadResult {
        case notEnabled
        case creative(Data)
        case unavailable
    }

    @objc func currentKickbacksCreative(with reply: @escaping (Data?, String?) -> Void) {
        let homeDirectory = FileManager.default.homeDirectoryForCurrentUser
        let currentDirectory = homeDirectory.appendingPathComponent(".kickbacks", isDirectory: true)

        if kickbacksIsEnabled(in: currentDirectory),
           let data = kickbacksVSCodeCreative(homeDirectory: homeDirectory)
        {
            reply(data, nil)
            return
        }

        switch kickbacksCreative(in: currentDirectory) {
        case .creative(let data):
            reply(data, nil)
            return
        case .unavailable:
            reply(nil, "Kickbacks V2 has no current public creative for Orbis.")
            return
        case .notEnabled:
            break
        }

        let legacyDirectory = homeDirectory.appendingPathComponent(".vibe-ads", isDirectory: true)
        switch kickbacksCreative(in: legacyDirectory) {
        case .creative(let data):
            reply(data, nil)
        case .unavailable:
            reply(nil, "Kickbacks has no current public creative for Orbis.")
        case .notEnabled:
            reply(nil, "Kickbacks is not enabled for Codex.")
        }
    }

    private func kickbacksIsEnabled(in directoryURL: URL) -> Bool {
        var directoryMetadata = stat()
        guard directoryURL.path.withCString({ lstat($0, &directoryMetadata) }) == 0,
              directoryMetadata.st_mode & S_IFMT == S_IFDIR
        else {
            return false
        }

        let directoryDescriptor = directoryURL.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard directoryDescriptor >= 0 else { return false }
        defer { Darwin.close(directoryDescriptor) }

        var enabledMetadata = stat()
        return "codex.enabled".withCString {
            fstatat(directoryDescriptor, $0, &enabledMetadata, AT_SYMLINK_NOFOLLOW)
        } == 0 && (enabledMetadata.st_mode & S_IFMT) == S_IFREG
    }

    private func kickbacksVSCodeCreative(homeDirectory: URL) -> Data? {
        let databaseURL = homeDirectory
            .appendingPathComponent("Library/Application Support/Code/User/globalStorage", isDirectory: true)
            .appendingPathComponent("state.vscdb", isDirectory: false)

        var metadata = stat()
        guard databaseURL.path.withCString({ lstat($0, &metadata) }) == 0,
              metadata.st_mode & S_IFMT == S_IFREG
        else {
            return nil
        }

        var database: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW
        let openResult = databaseURL.path.withCString {
            sqlite3_open_v2($0, &database, flags, nil)
        }
        guard openResult == SQLITE_OK, let database else {
            if database != nil { sqlite3_close(database) }
            return nil
        }
        defer { sqlite3_close(database) }

        sqlite3_busy_timeout(database, 150)
        sqlite3_limit(database, SQLITE_LIMIT_LENGTH, 1 * 1_024 * 1_024)

        let query = """
        SELECT json_extract(value, '$."kickbacks.lastServedAd"')
        FROM ItemTable
        WHERE key = ?
          AND json_extract(value, '$."kickbacks.debug.on"') = 1
          AND EXISTS (
              SELECT 1
              FROM ItemTable
              WHERE key = 'secret://{"extensionId":"kickbacksai.kickbacks-ai","key":"kickbacks.access"}'
          )
        LIMIT 1;
        """
        var statement: OpaquePointer?
        guard query.withCString({ sqlite3_prepare_v2(database, $0, -1, &statement, nil) }) == SQLITE_OK,
              let statement
        else {
            return nil
        }
        defer { sqlite3_finalize(statement) }

        let extensionStateKey = "Kickbacksai.kickbacks-ai"
        let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard extensionStateKey.withCString({
            sqlite3_bind_text(statement, 1, $0, -1, sqliteTransient)
        }) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW
        else {
            return nil
        }

        let byteCount = Int(sqlite3_column_bytes(statement, 0))
        guard byteCount > 0,
              byteCount <= 1 * 1_024 * 1_024,
              let bytes = sqlite3_column_blob(statement, 0)
        else {
            return nil
        }

        let adData = Data(bytes: bytes, count: byteCount)
        guard let lastServedAd = try? JSONSerialization.jsonObject(with: adData) as? [String: Any]
        else {
            return nil
        }

        return sanitizedKickbacksCreative(
            from: lastServedAd,
            timestampKey: "savedAt",
            maximumAgeMilliseconds: 48 * 60 * 60 * 1_000
        )
    }

    private func kickbacksCreative(in directoryURL: URL) -> KickbacksCreativeReadResult {
        var directoryMetadata = stat()
        let lstatResult = directoryURL.path.withCString { lstat($0, &directoryMetadata) }
        guard lstatResult == 0 else {
            return errno == ENOENT ? .notEnabled : .unavailable
        }
        guard directoryMetadata.st_mode & S_IFMT == S_IFDIR else {
            return .unavailable
        }

        let directoryDescriptor = directoryURL.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard directoryDescriptor >= 0 else {
            return .unavailable
        }
        defer { Darwin.close(directoryDescriptor) }

        var enabledMetadata = stat()
        let enabledResult = "codex.enabled".withCString {
            fstatat(directoryDescriptor, $0, &enabledMetadata, AT_SYMLINK_NOFOLLOW)
        }
        guard enabledResult == 0 else {
            return errno == ENOENT ? .notEnabled : .unavailable
        }
        guard (enabledMetadata.st_mode & S_IFMT) == S_IFREG else {
            return .unavailable
        }

        guard let data = readBoundedRegularFile(
            named: "cli-ad.json",
            in: directoryDescriptor,
            maximumBytes: 64 * 1_024
        ), let sanitized = sanitizedKickbacksCreative(from: data)
        else {
            return .unavailable
        }

        return .creative(sanitized)
    }

    private func readBoundedRegularFile(
        named filename: String,
        in directoryDescriptor: Int32,
        maximumBytes: Int
    ) -> Data? {
        let fileDescriptor = filename.withCString {
            openat(directoryDescriptor, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fileDescriptor >= 0 else {
            return nil
        }
        defer { Darwin.close(fileDescriptor) }

        var metadata = stat()
        guard fstat(fileDescriptor, &metadata) == 0,
              metadata.st_mode & S_IFMT == S_IFREG,
              metadata.st_size >= 0,
              metadata.st_size <= maximumBytes
        else {
            return nil
        }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8 * 1_024)
        while data.count <= maximumBytes {
            let remaining = maximumBytes + 1 - data.count
            let requestedBytes = min(buffer.count, remaining)
            let bytesRead = buffer.withUnsafeMutableBytes {
                Darwin.read(fileDescriptor, $0.baseAddress, requestedBytes)
            }
            guard bytesRead >= 0 else {
                return nil
            }
            guard bytesRead > 0 else {
                break
            }
            data.append(contentsOf: buffer.prefix(bytesRead))
        }

        return data.count <= maximumBytes ? data : nil
    }

    private func sanitizedKickbacksCreative(from data: Data) -> Data? {
        do {
            guard let source = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            return sanitizedKickbacksCreative(
                from: source,
                timestampKey: "ts",
                maximumAgeMilliseconds: 10 * 60 * 1_000
            )
        } catch {
            return nil
        }
    }

    private func sanitizedKickbacksCreative(
        from source: [String: Any],
        timestampKey: String,
        maximumAgeMilliseconds: Double
    ) -> Data? {
        do {
            guard let rawText = source["adText"] as? String else { return nil }

            let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty,
                  text.count <= 240,
                  text.utf8.count <= 1_024,
                  let timestamp = source[timestampKey] as? NSNumber,
                  CFGetTypeID(timestamp) != CFBooleanGetTypeID(),
                  timestamp.doubleValue.isFinite,
                  timestamp.doubleValue.rounded() == timestamp.doubleValue
            else {
                return nil
            }

            let ageMilliseconds = Date().timeIntervalSince1970 * 1_000 - timestamp.doubleValue
            guard ageMilliseconds >= -60_000,
                  ageMilliseconds <= maximumAgeMilliseconds,
                  let rawClickURL = source["clickUrl"] as? String,
                  rawClickURL.utf8.count <= 2_048,
                  let components = URLComponents(string: rawClickURL),
                  components.scheme?.lowercased() == "https",
                  components.host?.isEmpty == false,
                  components.user == nil,
                  components.password == nil,
                  components.port == nil,
                  let clickURL = components.url
            else {
                return nil
            }

            var sanitized: [String: Any] = [
                "adText": text,
                "clickUrl": clickURL.absoluteString,
                "ts": timestamp
            ]

            if let rawAdID = source["adId"] as? String {
                let adID = rawAdID.trimmingCharacters(in: .whitespacesAndNewlines)
                if !adID.isEmpty,
                   adID.utf8.count <= 128,
                   adID.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
                {
                    sanitized["adId"] = adID
                }
            }

            return try JSONSerialization.data(withJSONObject: sanitized)
        } catch {
            return nil
        }
    }

    // MARK: - Codex App Server

    @objc func startCodexAppServer(with reply: @escaping (Bool, String?) -> Void) {
        codexStateQueue.async { [weak self] in
            guard let self else {
                reply(false, "The Orbis helper is unavailable.")
                return
            }

            if let process = self.codexProcess, process.isRunning {
                reply(true, nil)
                return
            }

            guard let executableURL = self.codexExecutableURL() else {
                NSLog("Orbis Codex bridge: executable not found")
                reply(false, "Install or update the Codex desktop app to enable live controls.")
                return
            }

            let process = Process()
            let inputPipe = Pipe()
            let outputPipe = Pipe()
            let errorPipe = Pipe()
            process.executableURL = executableURL
            process.arguments = ["app-server", "--listen", "stdio://"]
            process.standardInput = inputPipe
            process.standardOutput = outputPipe
            process.standardError = errorPipe

            self.codexOutputBuffer.removeAll(keepingCapacity: true)
            self.codexMessages.removeAll(keepingCapacity: true)
            self.pendingCodexServerRequestIDs.removeAll(keepingCapacity: true)
            self.codexStopReason = nil
            self.codexLastError = ""

            outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty else { return }
                self?.codexStateQueue.async {
                    self?.consumeCodexOutput(data)
                }
            }
            errorPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                self?.codexStateQueue.async {
                    guard let self else { return }
                    self.codexLastError = String((self.codexLastError + text).suffix(1_500))
                }
            }
            process.terminationHandler = { [weak self] process in
                self?.codexStateQueue.async {
                    self?.codexServerStopped(status: process.terminationStatus)
                }
            }

            do {
                try process.run()
                NSLog("Orbis Codex bridge: app-server started")
                self.codexProcess = process
                self.codexInputPipe = inputPipe
                self.codexOutputPipe = outputPipe
                self.codexErrorPipe = errorPipe
                reply(true, nil)
            } catch {
                NSLog("Orbis Codex bridge: start failed: %@", error.localizedDescription)
                outputPipe.fileHandleForReading.readabilityHandler = nil
                errorPipe.fileHandleForReading.readabilityHandler = nil
                reply(false, "Codex app-server could not be started.")
            }
        }
    }

    @objc func sendCodexAppServerMessage(_ message: Data, with reply: @escaping (Bool) -> Void) {
        codexStateQueue.async { [weak self] in
            guard
                let self,
                let process = self.codexProcess,
                process.isRunning,
                let input = self.codexInputPipe?.fileHandleForWriting,
                message.count <= Self.maximumCodexRequestSize,
                self.isAllowedCodexClientMessage(message)
            else {
                reply(false)
                return
            }

            var framedMessage = message
            framedMessage.append(0x0A)
            do {
                try input.write(contentsOf: framedMessage)
                reply(true)
            } catch {
                reply(false)
            }
        }
    }

    @objc func nextCodexAppServerMessage(with reply: @escaping (Data?, String?) -> Void) {
        codexStateQueue.async { [weak self] in
            guard let self else {
                reply(nil, "The Orbis helper is unavailable.")
                return
            }

            if !self.codexMessages.isEmpty {
                reply(self.codexMessages.removeFirst(), nil)
            } else if let reason = self.codexStopReason {
                reply(nil, reason)
            } else {
                // Keep XPC calls short. A long-poll here can monopolize wrappers
                // that serialize calls and prevent requests from reaching Codex.
                reply(nil, nil)
            }
        }
    }

    @objc func stopCodexAppServer() {
        codexStateQueue.async { [weak self] in
            guard let self else { return }
            self.codexOutputPipe?.fileHandleForReading.readabilityHandler = nil
            self.codexErrorPipe?.fileHandleForReading.readabilityHandler = nil
            if let process = self.codexProcess, process.isRunning {
                process.terminate()
            }
            self.codexServerStopped(status: 0, reason: "Codex controls disconnected.")
        }
    }

    private func codexExecutableURL() -> URL? {
        let fileManager = FileManager.default
        let candidates = [
            "/Applications/ChatGPT.app/Contents/Resources/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex"
        ]
        return candidates
            .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
            .first { fileManager.isExecutableFile(atPath: $0.path) }
    }

    private func consumeCodexOutput(_ data: Data) {
        codexOutputBuffer.append(data)

        guard codexOutputBuffer.count <= Self.maximumCodexFrameSize || codexOutputBuffer.contains(0x0A) else {
            stopCodexForProtocolViolation("Codex sent an oversized message.")
            return
        }

        while let newline = codexOutputBuffer.firstIndex(of: 0x0A) {
            var line = codexOutputBuffer.prefix(upTo: newline)
            codexOutputBuffer.removeSubrange(...newline)
            if line.last == 0x0D { line = line.dropLast() }
            guard !line.isEmpty else { continue }
            guard line.count <= Self.maximumCodexFrameSize else {
                stopCodexForProtocolViolation("Codex sent an oversized message.")
                return
            }
            deliverCodexMessage(Data(line))
        }
    }

    private func deliverCodexMessage(_ message: Data) {
        guard let payload = try? JSONSerialization.jsonObject(with: message) as? [String: Any] else { return }
        if payload["method"] != nil, let identifier = rpcIdentifierKey(payload["id"]) {
            pendingCodexServerRequestIDs.insert(identifier)
        }
        guard codexMessages.count < Self.maximumQueuedCodexMessages else {
            stopCodexForProtocolViolation("Codex produced messages faster than Orbis could process them.")
            return
        }
        codexMessages.append(message)
    }

    private func isAllowedCodexClientMessage(_ message: Data) -> Bool {
        guard let payload = try? JSONSerialization.jsonObject(with: message) as? [String: Any] else {
            return false
        }
        if let method = payload["method"] as? String {
            return Self.allowedCodexClientMethods.contains(method)
        }
        guard let identifier = rpcIdentifierKey(payload["id"]),
              pendingCodexServerRequestIDs.remove(identifier) != nil
        else { return false }
        return payload["result"] != nil || payload["error"] != nil
    }

    private func rpcIdentifierKey(_ value: Any?) -> String? {
        if let value = value as? Int { return "i:\(value)" }
        if let value = value as? String { return "s:\(value)" }
        return nil
    }

    private func stopCodexForProtocolViolation(_ reason: String) {
        if let process = codexProcess, process.isRunning {
            process.terminate()
        }
        codexServerStopped(status: -1, reason: reason)
    }

    private func codexServerStopped(status: Int32, reason: String? = nil) {
        guard codexProcess != nil || codexStopReason == nil else { return }
        codexOutputPipe?.fileHandleForReading.readabilityHandler = nil
        codexErrorPipe?.fileHandleForReading.readabilityHandler = nil
        codexProcess = nil
        codexInputPipe = nil
        codexOutputPipe = nil
        codexErrorPipe = nil
        pendingCodexServerRequestIDs.removeAll(keepingCapacity: false)

        let stderrSummary = codexLastError
            .split(whereSeparator: { $0.isNewline })
            .last
            .map(String.init)
        codexStopReason = reason
            ?? stderrSummary
            ?? "Codex app-server stopped (status \(status))."
    }

    private func stopLunarEventStream(reason: String?) {
        lunarStateQueue.async { [weak self] in
            guard let self else { return }

            self.lunarStreamTask?.cancel()
            self.lunarStreamTask = nil

            if let lunarProcess = self.lunarProcess, lunarProcess.isRunning {
                lunarProcess.terminate()
            }

            self.lunarProcess = nil

            if let pipeHandler = self.lunarPipeHandler {
                Task { await pipeHandler.close() }
            }

            self.lunarPipeHandler = nil

            if let reason {
                self.lunarListener?.lunarStreamDidStop(reason)
            }

            self.lunarListener = nil
        }
    }

    private func readLunarEvents(pipeHandler: JSONLinesPipeHandler) async {
        await pipeHandler.readJSONLines(as: LunarBrightnessEvent.self) { [weak self] event in
            self?.emitLunarEvent(event)
        }
    }

    private func emitLunarEvent(_ event: LunarBrightnessEvent) {
        let payload = BNLunarBrightnessEvent(
            brightness: event.brightness,
            display: event.display
        )
        lunarStateQueue.async { [weak self] in
            self?.lunarListener?.lunarEventDidUpdate(payload)
        }
    }

    // MARK: - Lunar OSD preference (hideOSD)

    private static let lunarBundleID = "fyi.lunar.Lunar"
    private static let lunarHideOSDKey = "hideOSD"

    @objc func setLunarOSDHidden(_ hide: Bool, with reply: @escaping (Bool) -> Void) {
        let appID = Self.lunarBundleID as CFString
        let key = Self.lunarHideOSDKey as CFString
        let value = hide as CFBoolean
        NSLog("Hide OSD in Lunar: \(hide)")
        CFPreferencesSetValue(key, value, appID, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        let ok = CFPreferencesSynchronize(appID, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        reply(ok)
    }

    // MARK: - Private helpers for DisplayServices / IOKit access
    private func displayServicesGetBrightness(displayID: CGDirectDisplayID, out: inout Float) -> Bool {
        guard let sym = dlsym(DisplayServicesHandle.handle, "DisplayServicesGetBrightness") else { return false }
        typealias Fn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
        let fn = unsafeBitCast(sym, to: Fn.self)
        var tmp: Float = 0
        let r = fn(displayID, &tmp)
        if r == 0 { out = tmp; return true }
        return false
    }

    private func displayServicesSetBrightness(displayID: CGDirectDisplayID, value: Float) -> Bool {
        guard let sym = dlsym(DisplayServicesHandle.handle, "DisplayServicesSetBrightness") else { return false }
        typealias Fn = @convention(c) (CGDirectDisplayID, Float) -> Int32
        let fn = unsafeBitCast(sym, to: Fn.self)
        return fn(displayID, value) == 0
    }
    
    private func displayServicesSetBrightnessSmooth(displayID: CGDirectDisplayID, value: Float) -> Bool {
        guard let sym = dlsym(DisplayServicesHandle.handle, "DisplayServicesSetBrightnessSmooth") else { return false }
        typealias Fn = @convention(c) (CGDirectDisplayID, Float) -> Int32
        let fn = unsafeBitCast(sym, to: Fn.self)
        return fn(displayID, value) == 0
    }

    private func ioServiceFor(displayID: CGDirectDisplayID) -> io_service_t? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IODisplayConnect"), &iterator) == kIOReturnSuccess else { return nil }
        defer { IOObjectRelease(iterator) }

        while case let service = IOIteratorNext(iterator), service != 0 {
            let info = IODisplayCreateInfoDictionary(service, 0).takeRetainedValue() as NSDictionary
            if let vendorID = info[kDisplayVendorID] as? UInt32,
               let productID = info[kDisplayProductID] as? UInt32,
               vendorID == CGDisplayVendorNumber(displayID),
               productID == CGDisplayModelNumber(displayID) {
                return service
            }
            IOObjectRelease(service)
        }
        return nil
    }

    // MARK: - Helper handle for private framework
    private enum DisplayServicesHandle {
        static let handle: UnsafeMutableRawPointer? = {
            let paths = [
                "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
                "/System/Library/PrivateFrameworks/DisplayServices.framework/Versions/Current/DisplayServices"
            ]
            for p in paths {
                if let h = dlopen(p, RTLD_LAZY) { return h }
            }
            return nil
        }()
    }
}

// MARK: - Lunar Parsing

private struct LunarBrightnessEvent: Decodable {
    let brightness: Double
    let display: Int

    init(from decoder: NSCoder) {
        display = decoder.decodeInteger(forKey: "display")
        brightness = decoder.decodeDouble(forKey: "brightness")
    }
}

private actor JSONLinesPipeHandler {
    nonisolated let pipe: Pipe
    private let fileHandle: FileHandle
    private var buffer = ""
    private let decoder: JSONDecoder

    init(decoder: JSONDecoder = JSONDecoder()) {
        let pipe = Pipe()
        self.pipe = pipe
        self.fileHandle = pipe.fileHandleForReading
        self.decoder = decoder
    }

    nonisolated func getPipe() -> Pipe {
        return pipe
    }

    func readJSONLines<T: Decodable>(as type: T.Type, onLine: @escaping (T) -> Void) async {
        do {
            try await processLines(as: type) { decodedObject in
                onLine(decodedObject)
            }
        } catch {
            // Ignore stream errors to keep the helper lightweight.
        }
    }

    private func processLines<T: Decodable>(as type: T.Type, onLine: @escaping (T) -> Void) async throws {
        while true {
            let data = try await readData()
            guard !data.isEmpty else { break }

            if let chunk = String(data: data, encoding: .utf8) {
                buffer.append(chunk)

                while let range = buffer.range(of: "\n") {
                    let line = String(buffer[..<range.lowerBound])
                    buffer = String(buffer[range.upperBound...])

                    if !line.isEmpty {
                        processJSONLine(line, as: type, onLine: onLine)
                    }
                }
            }
        }
    }

    private func processJSONLine<T: Decodable>(_ line: String, as type: T.Type, onLine: @escaping (T) -> Void) {
        guard let data = line.data(using: .utf8) else { return }
        if let decodedObject = try? decoder.decode(T.self, from: data) {
            onLine(decodedObject)
        }
    }

    private func readData() async throws -> Data {
        return try await withCheckedThrowingContinuation { continuation in
            fileHandle.readabilityHandler = { handle in
                let data = handle.availableData
                handle.readabilityHandler = nil
                continuation.resume(returning: data)
            }
        }
    }

    func close() async {
        do {
            fileHandle.readabilityHandler = nil

            try fileHandle.close()
            try pipe.fileHandleForWriting.close()
        } catch {
            // Ignore close errors.
        }
    }
}
