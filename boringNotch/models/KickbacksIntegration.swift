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

    @Published private(set) var creative: KickbacksCreative?
    @Published private(set) var isConnected = false

    private let helper = XPCHelperClient.shared
    private var refreshTask: Task<Void, Never>?

    private init() {
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    deinit {
        refreshTask?.cancel()
    }

    func refresh() async {
        let result = await helper.currentKickbacksCreative()
        guard let data = result.data,
              let decoded = try? JSONDecoder().decode(KickbacksCreative.self, from: data)
        else {
            creative = nil
            isConnected = false
            return
        }

        creative = decoded
        isConnected = true
    }
}
