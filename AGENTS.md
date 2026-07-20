# Boring Notch contributor guidance

## Overview

This repository is a macOS SwiftUI menu-bar app. The main target is the `boringNotch` app, with an embedded XPC helper and the bundled MediaRemote adapter.

## Relevant architecture

- `boringNotch/ContentView.swift` owns the notch layout, hover/gesture behavior, and view routing.
- `boringNotch/BoringViewCoordinator.swift` owns shared notch navigation state such as `currentView`.
- `boringNotch/enums/generic.swift` defines shared view enums such as `NotchViews`.
- `boringNotch/components/Tabs/` defines the open-notch tab selector.
- `boringNotch/components/Notch/` contains the notch shell and primary views.
- `boringNotch/models/` contains shared observable models and persisted defaults.
- `boringNotch/sizing/matters.swift` contains the fixed notch/window dimensions.

New notch features should reuse the existing `NotchViews` and tab routing instead of creating a second window or parallel navigation system.

## Commands

The project requires macOS 15.6+ and Xcode 26+. From the repository root:

```bash
open boringNotch.xcodeproj
xcodebuild -project boringNotch.xcodeproj -scheme boringNotch -configuration Debug build
```

When Xcode.app is unavailable, use `swiftc -frontend -parse` on changed Swift files and `git diff --check` as fallback checks; do not treat those as a substitute for an Xcode build.

## Safety and scope

- Keep user-facing state local and deterministic unless a real integration boundary is explicitly requested.
- Do not add secrets, real credentials, or local build artifacts.
- Preserve existing SwiftUI styling, animation, accessibility, and tab behavior.
- Avoid editing generated build output, `.build/`, `DerivedData/`, or user-specific Xcode files.
