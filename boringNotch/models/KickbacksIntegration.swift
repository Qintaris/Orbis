//
//  KickbacksIntegration.swift
//  boringNotch
//
//  Reads only Kickbacks' sanitized display-only last-served creative.
//  Authentication, impression accounting, and telemetry remain owned by Kickbacks.
//

import Foundation

struct KickbacksCreative: Decodable, Equatable {
    let adId: String?
    let adText: String
    let clickUrl: URL
    let ts: Double?

    var stableIdentity: String {
        "\(adId ?? "legacy")|\(adText)|\(clickUrl.absoluteString)"
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.stableIdentity == rhs.stableIdentity
    }
}

@MainActor
final class KickbacksIntegration: ObservableObject {
    static let shared = KickbacksIntegration()
    private static let activeRefreshInterval = Duration.seconds(2)
    private static let idleRefreshInterval = Duration.seconds(30)
    private static let transientFailureGrace: TimeInterval = 15

    @Published private(set) var creative: KickbacksCreative?
    @Published private(set) var presentedCreative: KickbacksCreative?
    @Published private(set) var isConnected = false

    private let helper = XPCHelperClient.shared
    private var refreshTask: Task<Void, Never>?
    private var hasActiveWork = false
    private var isRefreshing = false
    private var refreshRequestedWhileBusy = false
    private var lastSuccessfulRefreshAt: Date?
    private var presentationPolicy = KickbacksPresentationPolicy()

    private init() {
        startRefreshLoop()
    }

    deinit {
        refreshTask?.cancel()
    }

    func setHasActiveWork(_ isActive: Bool) {
        guard hasActiveWork != isActive else { return }
        hasActiveWork = isActive
        presentationPolicy.setHasActiveWork(isActive, at: Date())
        synchronizePresentation()
        startRefreshLoop()
    }

    func setHasThinkingWork(_: Bool) {
        // Thinking transitions are used to request a fresh real creative, but
        // they must not hide an ad while another Codex task remains active.
    }

    func agentThinkingDidStart() {
        // Restarting wakes the cache reader immediately. Kickbacks still owns
        // serving and rotation; Orbis only mirrors its display-only creative.
        startRefreshLoop()
    }

    private func startRefreshLoop() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            guard let self else { return }

            while !Task.isCancelled {
                await refresh()
                let interval = hasActiveWork
                    ? Self.activeRefreshInterval
                    : Self.idleRefreshInterval
                try? await Task.sleep(for: interval)
            }
        }
    }

    func refresh() async {
        guard !isRefreshing else {
            refreshRequestedWhileBusy = true
            return
        }
        isRefreshing = true
        repeat {
            refreshRequestedWhileBusy = false
            await performRefresh()
        } while refreshRequestedWhileBusy
        isRefreshing = false
    }

    private func performRefresh() async {
        let result = await helper.currentKickbacksCreative()
        guard let data = result.data,
              let decoded = try? JSONDecoder().decode(KickbacksCreative.self, from: data)
        else {
            if let lastSuccessfulRefreshAt,
               Date().timeIntervalSince(lastSuccessfulRefreshAt) < Self.transientFailureGrace
            {
                return
            }
            creative = nil
            isConnected = false
            synchronizePresentation()
            return
        }

        creative = decoded
        isConnected = true
        lastSuccessfulRefreshAt = Date()
        synchronizePresentation()
    }

    private func synchronizePresentation(at date: Date = Date()) {
        let nextCreative = presentationPolicy.shouldPresentCreative(
            hasCreative: creative != nil,
            at: date
        ) ? creative : nil

        if presentedCreative != nextCreative {
            presentedCreative = nextCreative
        }

    }
}
