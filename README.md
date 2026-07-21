<h1 align="center">
  <img src="boringNotch/Assets.xcassets/OrbisLogo.imageset/OrbisLogo.png" alt="Orbis" width="120">
  <br>
  Orbis
</h1>

<p align="center">
  A native macOS notch workspace for music, AirDrop and live Codex agent sessions.
</p>

<p align="center">
  <img src="docs/screenshots/orbis-agent-workspace.png" alt="Orbis Agents workspace showing active Codex sessions, an expanded session and an inline reply field" width="100%">
</p>

<p align="center"><sub>Live Codex sessions, status and replies—without leaving the notch.</sub></p>

> [!IMPORTANT]
> Orbis is an independent, experimental fork of
> [Boring Notch](https://github.com/TheBoredTeam/boring.notch). It is not
> affiliated with or endorsed by OpenAI or Kickbacks.

## What Orbis adds

Orbis keeps the original Boring Notch experience—including music controls,
the file shelf and AirDrop—and adds an **Agents** workspace designed around
Codex:

- real active and recent Codex sessions in one compact view;
- live working/idle state derived from local Codex metadata;
- inline session details and replies where the Codex app-server permits them;
- approvals and questions for sessions started through Orbis;
- completion notifications in the closed notch;
- hover-first tab navigation while preserving the original Music and AirDrop
  tabs.

## Privacy and local data

Orbis is local-first. Access to Codex data is explicitly granted by selecting
the user's `~/.codex` folder. The app:

- opens the selected Codex SQLite data read-only;
- never edits rollout files or Codex databases;
- uses Codex's local app-server for supported replies and approval actions;
- normalizes source labels instead of exposing raw provenance metadata;
- does not upload prompts, source code or rollout contents.

The sandboxed app delegates narrowly allowlisted operations to its bundled XPC
helper. The helper verifies the calling app identity and constrains file access
to the expected local Codex and VS Code locations.

## Kickbacks experiment

The current Kickbacks integration is deliberately **display-only**. When Codex
is genuinely working, Orbis can mirror the latest bounded creative cached by an
officially installed Kickbacks VS Code extension.

<p align="center">
  <img src="docs/screenshots/kickbacks-sponsored-status.png" alt="Compact sponsored status displayed in the closed Orbis notch" width="620">
</p>

<p align="center"><sub>A compact sponsored status mirrored while Codex is working.</sub></p>

Orbis does not read Kickbacks authentication values, call private advertising
or billing endpoints, fabricate impressions, or claim that mirrored views are
revenue-bearing. Kickbacks remains the owner of authentication, ad serving,
telemetry and revenue attribution. The integration is published as a prototype
for a possible sanctioned native macOS surface.

## Building from source

Requirements:

- macOS 15.6 or later;
- Xcode 26 or later.

```bash
git clone https://github.com/Qintaris/Orbis.git
cd Orbis
xcodebuild \
  -project boringNotch.xcodeproj \
  -scheme boringNotch \
  -configuration Debug \
  build
```

The internal Xcode project and scheme retain their upstream names to minimize a
large, unrelated migration. The built product is named **Orbis**.

## Current status

Orbis is an early public prototype. Local builds are ad-hoc signed and are not
notarized for distribution. No public downloadable release is currently
provided; build from source for evaluation.

## Upstream and licensing

Orbis is based on Boring Notch and includes substantial upstream work by
[The Bored Team and contributors](https://github.com/TheBoredTeam/boring.notch).
This modified fork was created in July 2026 and is distributed under the
**GNU General Public License v3.0**, matching the upstream project.

The complete license is in [LICENSE](LICENSE). Additional bundled-component
attributions are preserved in [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES).

Notable upstream components include
[MediaRemoteAdapter](https://github.com/ungive/mediaremote-adapter),
[NotchDrop](https://github.com/Lakr233/NotchDrop), Calendr, DynamicNotchKit and
Parrot. Their respective notices remain in the third-party license file.

## Contributing

Issues and focused pull requests are welcome. Please do not include personal
Codex databases, rollout files, VS Code state databases, credentials, signing
certificates or screenshots containing private session data.
