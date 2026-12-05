## [1.1.1] - 2026-12-04

- Added an in-widget confirmation when Droppy cannot show KeyWipe's HUD card, such as while the shelf is open: the running strip briefly shows "Cleaning started" with the unlock shortcut, and the shelf widget shows "Mac unlocked" when a session ends or "Couldn't lock input" when input cannot be locked. VoiceOver announces each one.
- Asked for Accessibility access straight away when cleaning starts without it and the HUD card cannot be shown.
- Showed the unlock confirmation in the live activity whenever the unlocked HUD card could not be shown, not only when the HUD permission is off.
- Cleared a confirmation as soon as the duration or mode changes.

## [1.1.0] - 2026-12-03

- Released KeyWipe (by Dinanath Dash) for safely cleaning your Mac's keyboard, trackpad, and displays.
- Added keyboard, display, and combined cleaning modes with mode-colored accents and status notices.
- Added unobtrusive full-screen black cleaning overlays across all connected displays.
- Added an optional built-in trackpad lock that keeps external USB and Bluetooth mice active.
- Added a 1 to 30 minute scrollable minute tape scrubber with haptic detent feedback.
- Added a compact running strip in solo shelf mode and a two-row paired shelf layout with matching start/stop controls, mode toggle, and live timer readout.
- Added Dynamic Island live activity integration with a live countdown and unlock confirmation.
- Added automatic safety unlocks on system sleep, screen lock, and pressing Escape five times rapidly.
- Added settings in Droppy Settings -> Droplets, a customizable global shortcut, and MCP tools to start, stop, and inspect cleaning sessions.
- Improved event tap teardown, display overlay focus and multi-display prompts, countdown timing, and hardware filtering reliability.

## [1.0.1] - 2026-09-23

- Automatically stopped cleaning on system sleep or screen lock and updated live activity UI (Clean Keyboard).
- Updated DroppyKit integration, expanded view UI transitions, unlock confirmation state, and event tap timeout handling.
- Removed menu bar extra surface and redesigned live activity components.

## [1.0.0] - 2026-09-20

- Initialized Clean Keyboard droplet project with package structure and input blocking.
