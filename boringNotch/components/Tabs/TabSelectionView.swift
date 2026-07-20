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
                        withAnimation(.smooth) {
                            coordinator.currentView = tab.view
                        }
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
    }
}

#Preview {
    BoringHeader().environmentObject(BoringViewModel())
}
