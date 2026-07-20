//
//  TabButton.swift
//  boringNotch
//
//  Created by Hugo Persson on 2024-08-24.
//

import SwiftUI

struct TabButton: View {
    let label: String
    let icon: String
    let assetName: String?
    let selected: Bool
    let onClick: () -> Void

    init(
        label: String,
        icon: String,
        assetName: String? = nil,
        selected: Bool,
        onClick: @escaping () -> Void
    ) {
        self.label = label
        self.icon = icon
        self.assetName = assetName
        self.selected = selected
        self.onClick = onClick
    }
    
    var body: some View {
        Button(action: onClick) {
            if let assetName {
                Image(assetName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 16, height: 16)
            } else {
                Image(systemName: icon)
            }
        }
        .padding(.horizontal, 15)
        .contentShape(Capsule())
        .buttonStyle(PlainButtonStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

#Preview {
    TabButton(label: "Home", icon: "tray.fill", selected: true) {
        print("Tapped")
    }
}
