//
//  DisplayBrightnessController.swift
//  KeyWipe
//

import AppKit
import Carbon.HIToolbox
@_weakLinked import DroppyKit
import SwiftUI

/// Presents unobtrusive full-screen black cleaning overlay panels on all displays
/// (built-in and external) while display cleaning is active.
@MainActor
final class DisplayBrightnessController {
    private var panels: [CleaningOverlayPanel] = []
    private var screenObserver: NSObjectProtocol?
    private var keyDownMonitor: Any?
    private var currentIconName: String = "display"
    private var currentStatusTitle: String = ""
    private var currentUnlockHint: String = ""
    private var currentAllowsEscapeKey: Bool = false
    private var currentOnStop: (@MainActor () -> Void)?
    private var escapePressTimestamps: [TimeInterval] = []
    private var lastHandledEscapeTimestamp: TimeInterval = -1

    func showCleaningOverlays(
        iconName: String,
        statusTitle: String,
        unlockHint: String,
        allowsEscapeKey: Bool,
        onStop: @escaping @MainActor () -> Void
    ) {
        currentIconName = iconName
        currentStatusTitle = statusTitle
        currentUnlockHint = unlockHint
        currentAllowsEscapeKey = allowsEscapeKey
        currentOnStop = onStop
        escapePressTimestamps.removeAll(keepingCapacity: false)
        lastHandledEscapeTimestamp = -1

        updateKeyDownMonitor(enabled: allowsEscapeKey)
        rebuildPanels()

        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.currentOnStop != nil else { return }
                    self.rebuildPanels()
                }
            }
        }
    }

    func hideOverlays() {
        updateKeyDownMonitor(enabled: false)
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
            screenObserver = nil
        }
        teardownPanels()
        escapePressTimestamps.removeAll(keepingCapacity: false)
        lastHandledEscapeTimestamp = -1
        currentIconName = "display"
        currentStatusTitle = ""
        currentUnlockHint = ""
        currentAllowsEscapeKey = false
        currentOnStop = nil
    }

    private func updateKeyDownMonitor(enabled: Bool) {
        if let monitor = keyDownMonitor {
            NSEvent.removeMonitor(monitor)
            keyDownMonitor = nil
        }
        guard enabled else { return }
        // droppykit-lint: allow global-monitor: local keyDown monitor catches 5x Escape unlock in display-only cleaning mode before NSHostingView/Button swallows it; only active while overlays are visible and removed in hideOverlays().
        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  self.currentAllowsEscapeKey,
                  self.currentOnStop != nil,
                  !self.panels.isEmpty,
                  event.keyCode == UInt16(kVK_Escape)
            else {
                return event
            }
            if !event.isARepeat {
                self.recordEscapePress(eventTimestamp: event.timestamp)
            }
            return nil
        }
    }

    private func recordEscapePress(eventTimestamp: TimeInterval?) {
        guard currentAllowsEscapeKey, currentOnStop != nil else { return }
        if let eventTimestamp, eventTimestamp > 0 {
            guard eventTimestamp != lastHandledEscapeTimestamp else { return }
            lastHandledEscapeTimestamp = eventTimestamp
        }

        let now = ProcessInfo.processInfo.systemUptime
        let windowSeconds: TimeInterval = 2.0
        escapePressTimestamps.removeAll { now - $0 > windowSeconds }
        escapePressTimestamps.append(now)

        if escapePressTimestamps.count >= 5 {
            escapePressTimestamps.removeAll(keepingCapacity: false)
            currentOnStop?()
        }
    }

    private func teardownPanels() {
        for panel in panels {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        panels.removeAll(keepingCapacity: false)
    }

    private func rebuildPanels() {
        teardownPanels()

        let screens = NSScreen.screens
        let primaryScreen = NSScreen.main ?? screens.first
        var primaryPanel: CleaningOverlayPanel?

        for screen in screens {
            let panel = CleaningOverlayPanel(
                contentRect: screen.frame,
                allowsEscapeKey: currentAllowsEscapeKey,
                onEscapePress: { [weak self] eventTimestamp in
                    self?.recordEscapePress(eventTimestamp: eventTimestamp)
                }
            )
            panel.setFrame(screen.frame, display: true)

            let overlayView = CleaningOverlayView(
                iconName: currentIconName,
                statusTitle: currentStatusTitle,
                unlockHint: currentUnlockHint,
                showPrompt: true,
                onStop: { [weak self] in
                    self?.currentOnStop?()
                }
            )
            panel.contentView = NSHostingView(rootView: overlayView)
            panel.orderFrontRegardless()

            if screen === primaryScreen || primaryPanel == nil {
                primaryPanel = panel
            }
            panels.append(panel)
        }

        if currentAllowsEscapeKey, let primaryPanel {
            NSApp.activate(ignoringOtherApps: true)
            primaryPanel.makeKeyAndOrderFront(nil)
        }
    }
}

// droppykit-lint: allow own-window: unobtrusive borderless non-activating black cleaning overlay panels shown over each display only while display cleaning is active, covering both built-in and external monitors without private DisplayServices APIs; closed in stopCleaning() and deactivate().
private final class CleaningOverlayPanel: NSPanel {
    private let allowsEscapeKey: Bool
    private let onEscapePress: @MainActor (TimeInterval?) -> Void

    init(
        contentRect: NSRect,
        allowsEscapeKey: Bool,
        onEscapePress: @escaping @MainActor (TimeInterval?) -> Void
    ) {
        self.allowsEscapeKey = allowsEscapeKey
        self.onEscapePress = onEscapePress

        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isReleasedWhenClosed = false
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        hidesOnDeactivate = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        ignoresMouseEvents = false
        isMovable = false
    }

    override var canBecomeKey: Bool { allowsEscapeKey }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if allowsEscapeKey,
           event.type == .leftMouseDown || event.type == .rightMouseDown
        {
            if !NSApp.isActive {
                NSApp.activate(ignoringOtherApps: true)
            }
            if !isKeyWindow {
                makeKeyAndOrderFront(nil)
            }
        }
        super.sendEvent(event)
    }

    override func keyDown(with event: NSEvent) {
        guard allowsEscapeKey,
              event.keyCode == UInt16(kVK_Escape),
              !event.isARepeat
        else {
            return
        }
        onEscapePress(event.timestamp)
    }

    override func cancelOperation(_ sender: Any?) {
        guard allowsEscapeKey else { return }
        if let event = NSApp.currentEvent {
            guard event.type == .keyDown,
                  event.keyCode == UInt16(kVK_Escape),
                  !event.isARepeat
            else {
                return
            }
            onEscapePress(event.timestamp)
        } else {
            onEscapePress(nil)
        }
    }
}

private struct CleaningOverlayView: View {
    let iconName: String
    let statusTitle: String
    let unlockHint: String
    let showPrompt: Bool
    let onStop: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black
                .ignoresSafeArea()

            if showPrompt {
                HStack(spacing: 12) {
                    Image(systemName: iconName)
                        .font(.system(size: 12, weight: .medium))
                    Text("\(statusTitle) · \(unlockHint)")
                        .font(.system(size: 12, weight: .medium))

                    Button("Stop cleaning", action: onStop)
                        .buttonStyle(DroppyQuietButtonStyle(size: .small))
                        .droppyFlatGlassControls()
                        .opacity(0.6)
                }
                .foregroundStyle(Color.white.opacity(0.32))
                .padding(.bottom, 36)
                .environment(\.colorScheme, .dark)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
