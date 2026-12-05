# KeyWipe

KeyWipe is a community droplet for [Droppy](https://getdroppy.app) by [Dinanath Dash](https://dinanath.dev) that safely locks your keyboard, blocks built-in trackpad input, and blacks out your displays so you can clean your Mac without unintended keystrokes or clicks.

## Features

- **Multi-mode cleaning:** Clean your keyboard, displays, or both.
- **Full-screen black display overlays:** Blacks out all connected displays (both built-in and external monitors) with an unobtrusive unlock prompt so smudges and dust are easy to see and wipe. Display-only mode works without Accessibility permission.
- **Optional built-in trackpad lock:** Blocks built-in trackpad gestures and clicks while keeping external USB and Bluetooth mice active.
- **Full top-row key blocking:** Blocks standard keys as well as media, volume, brightness, Spotlight, Dictation, and Mission Control keys during keyboard cleaning.
- **Minute tape timer:** 1 to 30 minute scrollable tick tape scrubber to dial in your cleaning duration with haptic detent feedback.
- **Safety nets & emergency exit:** Press **Escape (`⎋`) 5 times rapidly** at any time to unlock immediately, even if no global shortcut is configured. Also unlocks automatically on system sleep or screen lock.
- **Live Activity & HUD cards:** Shows live countdown and unlock hints across the shelf widget (solo running HUD strip and paired centered controls), Dynamic Island, and Droppy HUD cards.
- **AI / MCP tools:** Exposes `start_cleaning` (requires confirmation), `stop_cleaning`, and `get_status` for MCP-connected assistants.

## Usage

1. Open Droppy and add the KeyWipe widget to your shelf.
2. Pick your cleaning mode (**Keyboard**, **Display**, or **Keyboard & Display**) and scroll the tape to set a duration (1 to 30 minutes).
3. Click **Start cleaning** or press your configured global shortcut (`⌃⌘⎋` by default).
4. Clean your Mac!
5. Click **Stop cleaning**, press your unlock shortcut, press **Escape (`⎋`) 5 times rapidly**, or let the countdown finish.
6. Configure your default target, built-in trackpad lock, default duration, and shortcut in **Droppy Settings -> Droplets**.

## The surfaces

| Surface | Protocol |
| --- | --- |
| Shelf widget | `ShelfWidgetProviding`, `ShelfWidgetDynamicLayoutProviding` |
| Live activity (compact & companion) | `LiveActivityProviding` |
| Settings pane (Droppy Settings -> Droplets) | `SettingsPaneProviding` |
| MCP tools | `MCPToolProviding` |

## Repository layout

```
Sources/KeyWipe/                the droplet's code
Assets/                         bundled assets (Creator.png, Legal/)
CHANGELOG.md                    release history
NOTICE.md                       attributions and design credits
LICENSE                         MIT licence
Package.swift                   Swift package manifest
droplet.json                    the manifest
```

## Notices

- **Author:** [Dinanath Dash](https://dinanath.dev) (`@DinanathDash`).
- **Stay Awake by Jordy Spruit:** The minute tape scrubber and velocity energy model adapt the design language and mechanics of Droppy's Stay Awake timer, provided by Jordy Spruit with permission. Learn more at [Droppy](https://getdroppy.app).
- See [NOTICE.md](NOTICE.md) for full attribution.

## Licence

MIT. See [LICENSE](LICENSE).
