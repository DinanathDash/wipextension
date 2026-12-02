//
//  WipextensionDroplet.swift
//  Wipextension
//

import AppKit
import Combine
@_weakLinked import DroppyKit
import SwiftUI

/// The class Droppy's loader instantiates, named in the bundle's
/// `NSPrincipalClass`. Keep it empty: it runs before the host is ready.
@objc(WipextensionPrincipal)
public final class WipextensionPrincipal: NSObject, DropletPrincipal {
    public override init() { super.init() }

    @MainActor public func makeDroplet() -> AnyObject { WipextensionDroplet() }
}

/// Wipextension.
@MainActor
public final class WipextensionDroplet: NSObject, ObservableObject, Droplet {
    public nonisolated static let id: DropletID = "wipextension"

    internal var host: DropletHost?
    private let activitySubject = CurrentValueSubject<LiveActivityState?, Never>(nil)

    public func currentShortcut() -> DropletKeyboardShortcut? {
        host?.shortcuts.currentShortcut(id: "toggle")
    }

    public func openShortcuts() {
        host?.workspace.openShortcuts()
    }

    public static let acknowledgementsGitLabURL = "https://gitlab.com/droppyformac1/droplets/-/blob/main/droplets/wipextension/NOTICE.md"

    public func openAcknowledgements() {
        if let legalURL = Bundle(for: WipextensionPrincipal.self).url(forResource: "Acknowledgements", withExtension: "txt", subdirectory: "Assets/Legal") {
            NSWorkspace.shared.open(legalURL)
        } else if let url = Bundle(for: WipextensionPrincipal.self).url(forResource: "ACKNOWLEDGEMENTS", withExtension: "md") {
            NSWorkspace.shared.open(url)
        } else if let url = Bundle(for: WipextensionPrincipal.self).url(forResource: "NOTICE", withExtension: "md") {
            NSWorkspace.shared.open(url)
        } else if let url = URL(string: Self.acknowledgementsGitLabURL) {
            NSWorkspace.shared.open(url)
        }
    }

    public func playDetentFeedback() {
        host?.feedback.play(.tick)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
    }

    @Published public private(set) var isCleaning: Bool = false
    @Published public private(set) var remainingSeconds: Int = 300
    @Published public private(set) var cleaningEndsAt: Date?
    @Published public var selectedDuration: Int = 5 {
        didSet {
            let clamped = min(max(selectedDuration, 1), 30)
            if selectedDuration != clamped { selectedDuration = clamped }
            if !isCleaning { remainingSeconds = selectedDuration * 60 }
            host?.preferences.setValue(selectedDuration, forKey: "selectedDuration")
        }
    }
    @Published public var mode: CleaningMode = .keyboard {
        didSet {
            if isCleaning && mode != oldValue {
                mode = oldValue
                return
            }
            host?.preferences.setValue(mode.rawValue, forKey: "cleaningMode")
        }
    }
    @Published public var includeTrackpad: Bool = false {
        didSet {
            if isCleaning && includeTrackpad != oldValue {
                includeTrackpad = oldValue
                return
            }
            host?.preferences.setValue(includeTrackpad, forKey: "includeTrackpad")
        }
    }
    @Published public private(set) var isShowingUnlockConfirmation: Bool = false

    public var formattedRemainingTime: String {
        let total = max(0, remainingSeconds)
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }

    public var unlockHintText: String {
        if let shortcut = currentShortcut() {
            return "\(shortcut.displayString) or ⎋ 5× to unlock"
        }
        return "Press ⎋ 5× to unlock"
    }

    private let brightnessController = DisplayBrightnessController()
    private var eventTapController: CleaningEventTap?
    private var notificationObservers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var countdownTask: Task<Void, Never>?
    private var unlockConfirmationTask: Task<Void, Never>?
    private var permissionTask: Task<Void, Never>?
    private var startTask: Task<Void, Never>?
    private var isStarting: Bool = false
    private let shelfWidgetLayoutInvalidationSubject = PassthroughSubject<ShelfWidgetID, Never>()

    public var defaultToggleShortcut: DropletKeyboardShortcut {
        DropletKeyboardShortcut(
            keyCode: 53,
            modifiers: NSEvent.ModifierFlags([.control, .command]).rawValue
        )
    }

    public func activate(host: DropletHost) throws {
        self.host = host
        host.log.info("Wipextension activated")

        let storedModeRaw = host.preferences.value(forKey: "cleaningMode", default: CleaningMode.keyboard.rawValue)
        self.mode = CleaningMode(rawValue: storedModeRaw) ?? .keyboard
        self.includeTrackpad = host.preferences.value(forKey: "includeTrackpad", default: false)
        let storedDuration = host.preferences.value(forKey: "selectedDuration", default: 5)
        self.selectedDuration = min(max(storedDuration, 1), 30)
        self.remainingSeconds = self.selectedDuration * 60

        if host.isGranted(.globalShortcuts) {
            host.shortcuts.register(id: "toggle", title: "Toggle Wipextension", defaultShortcut: defaultToggleShortcut) { [weak self] in
                self?.toggleCleaning()
            }
        }
    }

    public func deactivate() {
        startTask?.cancel()
        startTask = nil
        isStarting = false
        permissionTask?.cancel()
        permissionTask = nil
        unlockConfirmationTask?.cancel()
        unlockConfirmationTask = nil
        countdownTask?.cancel()
        countdownTask = nil
        if isCleaning {
            stopCleaning()
        } else {
            eventTapController?.stop()
            eventTapController = nil
            removeSystemSafetyObservers()
            brightnessController.hideOverlays()
        }
        host?.shortcuts.unregister(id: "toggle")
        isShowingUnlockConfirmation = false
        activitySubject.send(nil)
        host = nil
    }

    public func updateSelectedDuration(_ newDuration: Int) {
        let clamped = min(max(newDuration, 1), 30)
        guard clamped != selectedDuration else { return }
        selectedDuration = clamped
    }

    public func updateMode(_ newMode: CleaningMode) {
        guard !isCleaning, !isStarting, newMode != mode else { return }
        mode = newMode
    }

    public func updateIncludeTrackpad(_ newValue: Bool) {
        guard !isCleaning, !isStarting, newValue != includeTrackpad else { return }
        includeTrackpad = newValue
    }

    public func toggleCleaning() {
        if isCleaning || isStarting {
            stopCleaning()
        } else {
            startCleaning()
        }
    }

    public func startCleaning() {
        guard !isCleaning, !isStarting else { return }
        isStarting = true
        startTask?.cancel()
        startTask = Task { @MainActor [weak self] in
            await self?.performStartCleaning()
        }
    }

    internal func startCleaningAndWait() async {
        if let existingTask = startTask, isStarting {
            await existingTask.value
            return
        }
        guard !isCleaning, !isStarting else { return }
        isStarting = true
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.performStartCleaning()
        }
        startTask = task
        await task.value
    }

    private func performStartCleaning() async {
        guard !Task.isCancelled, isStarting, !isCleaning else {
            if !Task.isCancelled {
                isStarting = false
                startTask = nil
            }
            return
        }

        permissionTask?.cancel()
        permissionTask = nil
        unlockConfirmationTask?.cancel()
        unlockConfirmationTask = nil
        isShowingUnlockConfirmation = false

        let totalSeconds = selectedDuration * 60
        var sessionEndsAt = Date().addingTimeInterval(TimeInterval(totalSeconds))

        // Display-only mode uses overlay panels and needs no Accessibility event tap.
        if mode.locksKeyboard {
            let status = host?.permissions.status(for: .accessibility) ?? .notDetermined
            if status != .granted {
                isStarting = false
                startTask = nil
                WipextensionHUD.presentAccessibilityNeeded(host: host) { [weak self] in
                    self?.host?.permissions.openSystemSettings(for: .accessibility)
                }
                permissionTask = Task { [weak self] in
                    guard let self, !Task.isCancelled else { return }
                    if status == .notDetermined {
                        let granted = await self.host?.permissions.request(.accessibility) == .granted
                        guard !Task.isCancelled else { return }
                        if granted {
                            await MainActor.run {
                                guard !Task.isCancelled else { return }
                                self.startCleaning()
                            }
                        }
                    } else {
                        await MainActor.run {
                            guard !Task.isCancelled else { return }
                            self.host?.permissions.openSystemSettings(for: .accessibility)
                        }
                    }
                }
                return
            }

            let shortcut = host?.shortcuts.currentShortcut(id: "toggle")
            let shouldIncludeTrackpad = includeTrackpad
            let hardwareSnapshot: DeviceHardwareSnapshot
            if shouldIncludeTrackpad {
                hardwareSnapshot = await Task.detached(priority: .userInitiated) {
                    DeviceHardwareFilter.captureSnapshot()
                }.value
                guard !Task.isCancelled, isStarting, !isCleaning, host != nil else {
                    if !Task.isCancelled {
                        isStarting = false
                        startTask = nil
                    }
                    return
                }
            } else {
                hardwareSnapshot = .empty
            }

            sessionEndsAt = Date().addingTimeInterval(TimeInterval(totalSeconds))
            let tapController = CleaningEventTap(
                includeTrackpad: shouldIncludeTrackpad,
                hardwareSnapshot: hardwareSnapshot,
                shortcut: shortcut,
                endsAt: sessionEndsAt,
                onEmergencyUnlock: { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.host?.log.info("Emergency 5x Escape unlock triggered.")
                        self?.stopCleaning()
                    }
                },
                onSessionExpired: { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.stopCleaning(completedNaturally: true)
                    }
                }
            )

            guard tapController.start() else {
                isStarting = false
                startTask = nil
                host?.log.error("Failed to create CGEventTap; aborting cleaning start.")
                WipextensionHUD.presentTapFailed(host: host)
                return
            }
            self.eventTapController = tapController
        }

        if mode.dimsDisplay {
            brightnessController.showCleaningOverlays(
                unlockHint: unlockHintText,
                allowsEscapeKey: !mode.locksKeyboard,
                onStop: { [weak self] in
                    self?.stopCleaning()
                }
            )
        }

        isStarting = false
        startTask = nil
        isCleaning = true
        remainingSeconds = totalSeconds
        cleaningEndsAt = sessionEndsAt
        host?.log.info("Started Wipextension in \(self.mode.rawValue) mode for \(self.selectedDuration) minutes.")

        registerSystemSafetyObservers()
        startCountdownTask()
        publishActivity()
        shelfWidgetLayoutInvalidationSubject.send("wipextension")

        WipextensionHUD.presentCleaningStarted(
            mode: mode,
            durationMinutes: selectedDuration,
            unlockHint: unlockHintText,
            host: host,
            onStop: { [weak self] in
                self?.stopCleaning()
            }
        )
    }

    public func stopCleaning(completedNaturally: Bool = false) {
        startTask?.cancel()
        startTask = nil
        isStarting = false
        guard isCleaning else { return }

        brightnessController.hideOverlays()
        eventTapController?.stop()
        eventTapController = nil
        removeSystemSafetyObservers()

        countdownTask?.cancel()
        countdownTask = nil

        isCleaning = false
        cleaningEndsAt = nil
        remainingSeconds = selectedDuration * 60
        isShowingUnlockConfirmation = true
        host?.log.info("Wipextension stopped.")
        publishActivity()
        shelfWidgetLayoutInvalidationSubject.send("wipextension")

        WipextensionHUD.dismissCleaningStarted(host: host)
        WipextensionHUD.presentMacUnlocked(
            completedNaturally: completedNaturally,
            mode: mode,
            host: host
        )

        unlockConfirmationTask?.cancel()
        unlockConfirmationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, !Task.isCancelled else { return }
            if !self.isCleaning && self.isShowingUnlockConfirmation {
                self.isShowingUnlockConfirmation = false
                self.publishActivity()
            }
        }
    }

    private func registerSystemSafetyObservers() {
        removeSystemSafetyObservers()
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let distributedCenter = DistributedNotificationCenter.default()

        notificationObservers.append((
            workspaceCenter,
            workspaceCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.host?.log.info("System is sleeping, automatically disabling Wipextension.")
                    self?.stopCleaning()
                }
            }
        ))
        notificationObservers.append((
            workspaceCenter,
            workspaceCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.host?.log.info("Screens slept, automatically disabling Wipextension.")
                    self?.stopCleaning()
                }
            }
        ))
        notificationObservers.append((
            distributedCenter,
            distributedCenter.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.host?.log.info("Screen locked, automatically disabling Wipextension.")
                    self?.stopCleaning()
                }
            }
        ))
    }

    private func removeSystemSafetyObservers() {
        for entry in notificationObservers {
            entry.center.removeObserver(entry.token)
        }
        notificationObservers.removeAll()
    }

    private func startCountdownTask() {
        countdownTask?.cancel()
        countdownTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, let endDate = self.cleaningEndsAt {
                let remaining = max(0, Int(ceil(endDate.timeIntervalSinceNow)))
                if self.remainingSeconds != remaining {
                    self.remainingSeconds = remaining
                }
                if remaining <= 0 {
                    break
                }
                // Align next wake to the upcoming second boundary of cleaningEndsAt to avoid cumulative sleep drift.
                let nextBoundary = endDate.addingTimeInterval(-Double(remaining - 1))
                let delay = max(0.05, min(1.05, nextBoundary.timeIntervalSinceNow))
                try? await Task.sleep(for: .seconds(delay))
            }
            if let self, !Task.isCancelled && self.isCleaning {
                self.stopCleaning(completedNaturally: true)
            }
        }
    }

    private func publishActivity() {
        if isCleaning {
            activitySubject.send(
                LiveActivityState(
                    priority: .countdown,
                    kind: .custom,
                    accessibilityTitle: "Cleaning in progress",
                    accessibilityValue: { [weak self] in
                        guard let self = self else { return "" }
                        return "\(self.formattedRemainingTime) remaining"
                    },
                    isInteractive: false,
                    joinsPersistentActivitySet: true,
                    compactPresentation: CompactLiveActivityPresentationMetadata(
                        id: "wipextension",
                        accessibilityLabel: "Cleaning in progress",
                        accessibilityValue: formattedRemainingTime,
                        preferredWidth: 84
                    ),
                    expandedWidgetID: "wipextension"
                )
            )
        } else if isShowingUnlockConfirmation {
            activitySubject.send(
                LiveActivityState(
                    priority: .status,
                    kind: .custom,
                    accessibilityTitle: "Cleaning unlocked",
                    accessibilityValue: { "Unlocked" },
                    isInteractive: false,
                    joinsPersistentActivitySet: true,
                    compactPresentation: CompactLiveActivityPresentationMetadata(
                        id: "wipextension-unlocked",
                        accessibilityLabel: "Cleaning unlocked",
                        accessibilityValue: "Unlocked",
                        preferredWidth: 74
                    ),
                    expandedWidgetID: "wipextension"
                )
            )
        } else {
            activitySubject.send(nil)
        }
    }
}

// MARK: - Shelf widget

extension WipextensionDroplet: ShelfWidgetProviding, ShelfWidgetDynamicLayoutProviding {
    public var widgetDescriptors: [ShelfWidgetDescriptor] {
        [
            ShelfWidgetDescriptor(
                id: "wipextension",
                title: "Wipextension",
                systemImage: "sparkles",
                layoutTraits: layoutTraits(forCleaning: isCleaning)
            )
        ]
    }

    public func currentLayoutTraits(for id: ShelfWidgetID) -> ShelfWidgetLayoutTraits? {
        guard id == "wipextension" else { return nil }
        return layoutTraits(forCleaning: isCleaning)
    }

    public var shelfWidgetLayoutInvalidationPublisher: AnyPublisher<ShelfWidgetID, Never> {
        shelfWidgetLayoutInvalidationSubject.eraseToAnyPublisher()
    }

    private func layoutTraits(forCleaning cleaning: Bool) -> ShelfWidgetLayoutTraits {
        ShelfWidgetLayoutTraits(
            single: ShelfWidgetModeSize(
                width: 350,
                contentHeight: cleaning ? WipextensionWidget.runningSoloContentHeight : WipextensionWidget.idleSoloContentHeight
            ),
            split: ShelfWidgetModeSize(width: 175, contentHeight: WipextensionWidget.idleSplitContentHeight)
        )
    }

    public func makeWidgetView(_ id: ShelfWidgetID, context: ShelfWidgetContext) -> AnyView {
        AnyView(WipextensionWidget(droplet: self, context: context))
    }

    public func makeWidgetSettingsPopover(_ id: ShelfWidgetID) -> AnyView? { nil }
}

// MARK: - Live activity

extension WipextensionDroplet: LiveActivityProviding {
    public var liveActivityState: AnyPublisher<LiveActivityState?, Never> {
        activitySubject.eraseToAnyPublisher()
    }

    public func liveActivitySeatDidChange(_ seat: DropletLiveActivitySeat) {
        host?.log.debug("live activity seat is now \(seat)")
    }

    public func makeCompactLeading(context: CompactLiveActivityContext) -> AnyView {
        AnyView(WipextensionCompactLeading(droplet: self, context: context))
    }

    public func makeCompactTrailing(context: CompactLiveActivityContext) -> AnyView {
        AnyView(WipextensionCompactTrailing(droplet: self, context: context))
    }

    public func makeExpanded(context: LiveActivityContext) -> AnyView {
        AnyView(EmptyView())
    }

    public func makeCompanionCompact(context: CompactLiveActivityContext) -> AnyView {
        AnyView(WipextensionCompanionCompact(droplet: self, context: context))
    }
}

// MARK: - Settings

extension WipextensionDroplet: SettingsPaneProviding {
    public func makeSettingsPane(context: SettingsPaneContext) -> AnyView {
        AnyView(WipextensionSettingsView(droplet: self))
    }
}
