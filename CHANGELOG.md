## [1.1.0] - 2026-12-01

- Released Wipextension (formerly Clean Keyboard) for safely cleaning your Mac's keyboard, trackpad, and displays.
- Added keyboard, display, and combined cleaning modes with mode-colored accents and notices.
- Added unobtrusive full-screen black cleaning overlays across all connected displays.
- Added an optional built-in trackpad lock that keeps external USB and Bluetooth mice active.
- Added a 1 to 30 minute scrollable minute tape scrubber with haptic detent feedback.
- Added a compact slim running HUD strip in solo shelf mode (`ShelfWidgetDynamicLayoutProviding`) and a centered running row in paired shelf mode, with smooth in-card transitions.
- Redesigned paired shelf mode into a two-row layout with a compact minute tape scrubber on top and matching start/stop controls, mode toggle, and interchangeable timer/status readout below.
- Standardized shelf, HUD, and overlay controls on DroppyKit button styles (`DroppyWashPillButtonStyle`, `DroppyWashCircleButtonStyle`, `DropletHUDCard`, and `DroppyQuietButtonStyle`).
- Added live countdown and Dynamic Island live activity integration, with slot-scaled companion icons and numeric countdown transitions.
- Added automatic safety unlocks on system sleep, screen lock, and pressing Escape five times rapidly.
- Added a customizable global shortcut and MCP tools to start, stop, and inspect cleaning sessions.
- Hardened event tap teardown, display overlay lifecycle cleanup, countdown accuracy, IORegistry traversal bounds, and scrubber resource cancellation.

## [1.0.1] - 2026-09-23

- Automatically stopped cleaning on system sleep or screen lock and updated live activity UI (Clean Keyboard).
- Updated DroppyKit integration, expanded view UI transitions, unlock confirmation state, and event tap timeout handling.
- Removed menu bar extra surface and redesigned live activity components.

## [1.0.0] - 2026-09-20

- Initialized Clean Keyboard droplet project with package structure and input blocking.
