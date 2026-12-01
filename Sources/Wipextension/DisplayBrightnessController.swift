// droppykit-lint: allow-file own-window: unobtrusive borderless non-activating black cleaning overlay panels shown over each display only while display cleaning is active, covering both built-in and external monitors without private DisplayServices APIs; closed in stopCleaning() and deactivate().
//
//  DisplayBrightnessController.swift
//  Wipextension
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
    private var currentUnlockHint: String = ""
    private var currentAllowsEscapeKey: Bool = false
    private var currentOnStop: (@MainActor () -> Void)?

    func showCleaningOverlays(
        unlockHint: String,
        allowsEscapeKey: Bool,
        onStop: @escaping @MainActor () -> Void
    ) {
        currentUnlockHint = unlockHint
        currentAllowsEscapeKey = allowsEscapeKey
        currentOnStop = onStop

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
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
            screenObserver = nil
        }
        teardownPanels()
        currentUnlockHint = ""
        currentAllowsEscapeKey = false
        currentOnStop = nil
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
        for (index, screen) in screens.enumerated() {
            let panel = CleaningOverlayPanel(
                contentRect: screen.frame,
                allowsEscapeKey: currentAllowsEscapeKey,
                onEscapeUnlock: { [weak self] in
                    self?.currentOnStop?()
                }
            )
            panel.setFrame(screen.frame, display: true)

            let overlayView = CleaningOverlayView(
                unlockHint: currentUnlockHint,
                showPrompt: index == 0,
                onStop: { [weak self] in
                    self?.currentOnStop?()
                }
            )
            panel.contentView = NSHostingView(rootView: overlayView)

            if currentAllowsEscapeKey && index == 0 {
                panel.makeKeyAndOrderFront(nil)
            } else {
                panel.orderFrontRegardless()
            }
            panels.append(panel)
        }
    }
}

private final class CleaningOverlayPanel: NSPanel {
    private let allowsEscapeKey: Bool
    private let onEscapeUnlock: @MainActor () -> Void
    private var escapePressTimestamps: [UInt64] = []

    init(
        contentRect: NSRect,
        allowsEscapeKey: Bool,
        onEscapeUnlock: @escaping @MainActor () -> Void
    ) {
        self.allowsEscapeKey = allowsEscapeKey
        self.onEscapeUnlock = onEscapeUnlock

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

    override func keyDown(with event: NSEvent) {
        guard allowsEscapeKey,
              event.keyCode == UInt16(kVK_Escape),
              !event.isARepeat
        else {
            return
        }

        let now = DispatchTime.now().uptimeNanoseconds
        let windowNs: UInt64 = 2_000_000_000
        escapePressTimestamps.removeAll { now - $0 > windowNs }
        escapePressTimestamps.append(now)

        if escapePressTimestamps.count >= 5 {
            escapePressTimestamps.removeAll()
            onEscapeUnlock()
        }
    }
}

private struct CleaningOverlayView: View {
    let unlockHint: String
    let showPrompt: Bool
    let onStop: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black
                .ignoresSafeArea()

            if showPrompt {
                HStack(spacing: 12) {
                    Image(systemName: "display")
                        .font(.system(size: 12, weight: .medium))
                    Text("Display cleaning active · \(unlockHint)")
                        .font(.system(size: 12, weight: .medium))

                    Button("Stop cleaning", action: onStop)
                        .buttonStyle(DroppyQuietButtonStyle(size: .small))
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
