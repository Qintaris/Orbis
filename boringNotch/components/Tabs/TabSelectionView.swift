//
//  TabSelectionView.swift
//  boringNotch
//
//  Created by Hugo Persson on 2024-08-25.
//

import Defaults
import SwiftUI

struct TabModel: Identifiable {
    let id = UUID()
    let label: String
    let icon: String
    let assetName: String?
    let view: NotchViews

    init(label: String, icon: String, assetName: String? = nil, view: NotchViews) {
        self.label = label
        self.icon = icon
        self.assetName = assetName
        self.view = view
    }
}

let tabs = [
    TabModel(label: "Music", icon: "music.note", view: .home),
    TabModel(label: "AirDrop", icon: "tray.fill", view: .shelf),
    TabModel(label: "Agents", icon: "square.stack.3d.up.fill", view: .agents)
]

struct TabSelectionView: View {
    @ObservedObject var coordinator = BoringViewCoordinator.shared
    @Namespace var animation
    @State private var hoveredTab: NotchViews?
    @State private var hoverSelectionTask: Task<Void, Never>?

    private var visibleTabs: [TabModel] {
        tabs.filter { tab in
            tab.view != .shelf || Defaults[.boringShelf]
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(visibleTabs) { tab in
                TabButton(
                    label: tab.label,
                    icon: tab.icon,
                    assetName: tab.assetName,
                    selected: coordinator.currentView == tab.view
                ) {
                    select(tab.view)
                }
                .onHover { isHovering in
                    handleHover(isHovering, over: tab.view)
                }
                .frame(height: 26)
                .foregroundStyle(tab.view == coordinator.currentView ? .white : .gray)
                .background {
                    if tab.view == coordinator.currentView {
                        Capsule()
                            .fill(coordinator.currentView == tab.view ? Color(nsColor: .secondarySystemFill) : Color.clear)
                            .matchedGeometryEffect(id: "capsule", in: animation)
                    } else {
                        Capsule()
                            .fill(coordinator.currentView == tab.view ? Color(nsColor: .secondarySystemFill) : Color.clear)
                            .matchedGeometryEffect(id: "capsule", in: animation)
                            .hidden()
                    }
                }
            }
        }
        .clipShape(Capsule())
        .onDisappear {
            hoverSelectionTask?.cancel()
            hoverSelectionTask = nil
            hoveredTab = nil
        }
    }

    private func handleHover(_ isHovering: Bool, over view: NotchViews) {
        if isHovering {
            hoveredTab = view
            hoverSelectionTask?.cancel()
            guard coordinator.currentView != view else { return }

            hoverSelectionTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(140))
                guard !Task.isCancelled, hoveredTab == view else { return }
                select(view)
            }
        } else if hoveredTab == view {
            hoveredTab = nil
            hoverSelectionTask?.cancel()
            hoverSelectionTask = nil
        }
    }

    private func select(_ view: NotchViews) {
        guard coordinator.currentView != view else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            coordinator.currentView = view
        }
    }
}

#Preview {
    BoringHeader().environmentObject(BoringViewModel())
}
