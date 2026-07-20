//
//  KickbacksIntegration.swift
//  boringNotch
//
//  Reads only Kickbacks' sanitized display-only last-served creative.
//  Authentication, impression accounting, and telemetry remain owned by Kickbacks.
//

import Foundation

struct KickbacksCreative: Decodable, Equatable {
    let adText: String
    let clickUrl: URL
    let ts: Double?
}

@MainActor
final class KickbacksIntegration: ObservableObject {
    static let shared = KickbacksIntegration()
    private static let activeRefreshInterval = Duration.seconds(2)
    private static let idleRefreshInterval = Duration.seconds(30)
    private static let transientFailureGrace: TimeInterval = 15

    @Published private(set) var creative: KickbacksCreative?
    @Published private(set) var isConnected = false

    private let helper = XPCHelperClient.shared
    private var refreshTask: Task<Void, Never>?
    private var hasActiveWork = false
    private var isRefreshing = false
    private var refreshRequestedWhileBusy = false
    private var lastSuccessfulRefreshAt: Date?

    private init() {
        startRefreshLoop()
    }

    deinit {
        refreshTask?.cancel()
    }

    func setHasActiveWork(_ isActive: Bool) {
        guard hasActiveWork != isActive else { return }
        hasActiveWork = isActive
        startRefreshLoop()
    }

    func agentTurnDidStart() {
        // Restarting wakes the loop immediately. Kickbacks still owns serving
        // and rotation; Orbis only converges on its display-only creative.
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
            return
        }

        creative = decoded
        isConnected = true
        lastSuccessfulRefreshAt = Date()
    }
}
