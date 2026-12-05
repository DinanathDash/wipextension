//
//  KeyWipeDroplet.swift
//  KeyWipe
//

import AppKit
import Combine
@_weakLinked import DroppyKit
import SwiftUI

/// The class Droppy's loader instantiates, named in the bundle's
/// `NSPrincipalClass`. Keep it empty: it runs before the host is ready.
@objc(KeyWipePrincipal)
public final class KeyWipePrincipal: NSObject, DropletPrincipal {
    public override init() { super.init() }

    @MainActor public func makeDroplet() -> AnyObject { KeyWipeDroplet() }
}

/// Result of attempting to start a cleaning session.
internal enum CleaningStartOutcome: Sendable, Equatable {
    case started
    case alreadyCleaning
    case accessibilityPermissionRequired
    case eventTapFailed
    case cancelled
}

/// What the shelf widget confirms in place when the host refuses KeyWipe's
/// HUD card, which it does while the shelf is open on that display.
internal enum KeyWipeInWidgetConfirmation: Equatable, Sendable {
    case started
    case finished(completedNaturally: Bool)
    case inputLockFailed

    /// What VoiceOver announces in place of the HUD card's label.
    var announcement: String {
        switch self {
        case .started: return "Cleaning started."
        case .finished(let completedNaturally):
            return completedNaturally ? "Cleaning completed. Mac unlocked." : "KeyWipe stopped. Mac unlocked."
        case .inputLockFailed: return "Could not lock keyboard input."
        }
    }
}

/// KeyWipe.
@MainActor
public final class KeyWipeDroplet: NSObject, ObservableObject, Droplet {
    public nonisolated static let id: DropletID = "keywipe"

    internal var host: DropletHost?
    private let activitySubject = CurrentValueSubject<LiveActivityState?, Never>(nil)

    public func currentShortcut() -> DropletKeyboardShortcut? {
        host?.shortcuts.currentShortcut(id: "toggle")
    }

    public func openShortcuts() {
        host?.workspace.openShortcuts()
    }

    public static let acknowledgementsGitLabURL = "https://gitlab.com/droppyformac1/droplets/-/blob/main/droplets/keywipe/NOTICE.md"

    public func openAcknowledgements() {
        if let legalURL = Bundle(for: KeyWipePrincipal.self).url(forResource: "Acknowledgements", withExtension: "txt", subdirectory: "Assets/Legal") {
            NSWorkspace.shared.open(legalURL)
        } else if let url = Bundle(for: KeyWipePrincipal.self).url(forResource: "ACKNOWLEDGEMENTS", withExtension: "md") {
            NSWorkspace.shared.open(url)
        } else if let url = Bundle(for: KeyWipePrincipal.self).url(forResource: "NOTICE", withExtension: "md") {
            NSWorkspace.shared.open(url)
        } else if let url = URL(string: Self.acknowledgementsGitLabURL) {
            NSWorkspace.shared.open(url)
        }
    }

    public func playDetentFeedback() {
        host?.feedback.play(.tick)
    }

    @Published public private(set) var isCleaning: Bool = false
    @Published public private(set) var isStarting: Bool = false
    @Published public private(set) var remainingSeconds: Int = 300
    @Published public private(set) var cleaningEndsAt: Date?
    @Published public var selectedDuration: Int = 5 {
        didSet {
            let clamped = min(max(selectedDuration, 1), 30)
            if selectedDuration != clamped { selectedDuration = clamped }
            if !isCleaning { remainingSeconds = selectedDuration * 60 }
            guard !isLoadingPreferences else { return }
            host?.preferences.setValue(selectedDuration, forKey: "selectedDuration")
        }
    }
    @Published public var mode: CleaningMode = .keyboard {
        didSet {
            if isBusy && mode != oldValue {
                mode = oldValue
                return
            }
            guard !isLoadingPreferences else { return }
            host?.preferences.setValue(mode.rawValue, forKey: "cleaningMode")
        }
    }
    @Published public var includeTrackpad: Bool = false {
        didSet {
            if isBusy && includeTrackpad != oldValue {
                includeTrackpad = oldValue
                return
            }
            guard !isLoadingPreferences else { return }
            host?.preferences.setValue(includeTrackpad, forKey: "includeTrackpad")
        }
    }
    @Published public private(set) var isShowingUnlockConfirmation: Bool = false
    /// Set only when the host refused the matching HUD card, so the user still
    /// sees that cleaning started or finished. Clears itself.
    @Published internal private(set) var inWidgetConfirmation: KeyWipeInWidgetConfirmation?

    public var isBusy: Bool { isCleaning || isStarting }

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
    private var inWidgetConfirmationTask: Task<Void, Never>?
    private var permissionTask: Task<Void, Never>?
    private var startTask: Task<CleaningStartOutcome, Never>?
    private var isLoadingPreferences: Bool = false
    private let shelfWidgetLayoutInvalidationSubject = PassthroughSubject<ShelfWidgetID, Never>()

    public var defaultToggleShortcut: DropletKeyboardShortcut {
        DropletKeyboardShortcut(
            keyCode: 53,
            modifiers: NSEvent.ModifierFlags([.control, .command]).rawValue
        )
    }

    public func activate(host: DropletHost) throws {
        self.host = host
        host.log.info("KeyWipe activated")

        isLoadingPreferences = true
        defer { isLoadingPreferences = false }
        let storedModeRaw = host.preferences.value(forKey: "cleaningMode", default: CleaningMode.keyboard.rawValue)
        self.mode = CleaningMode(rawValue: storedModeRaw) ?? .keyboard
        self.includeTrackpad = host.preferences.value(forKey: "includeTrackpad", default: false)
        let storedDuration = host.preferences.value(forKey: "selectedDuration", default: 5)
        self.selectedDuration = min(max(storedDuration, 1), 30)
        self.remainingSeconds = self.selectedDuration * 60

        if host.isGranted(.globalShortcuts) {
            host.shortcuts.register(id: "toggle", title: "Toggle KeyWipe", defaultShortcut: defaultToggleShortcut) { [weak self] in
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
        clearInWidgetConfirmation()
        activitySubject.send(nil)
        host = nil
    }

    public func updateSelectedDuration(_ newDuration: Int) {
        let clamped = min(max(newDuration, 1), 30)
        guard clamped != selectedDuration else { return }
        selectedDuration = clamped
        if !isBusy { clearInWidgetConfirmation() }
    }

    public func updateMode(_ newMode: CleaningMode) {
        guard !isBusy, newMode != mode else { return }
        mode = newMode
        clearInWidgetConfirmation()
    }

    public func updateIncludeTrackpad(_ newValue: Bool) {
        guard !isBusy, newValue != includeTrackpad else { return }
        includeTrackpad = newValue
    }

    public func toggleCleaning() {
        if isBusy {
            stopCleaning()
        } else {
            startCleaning()
        }
    }

    public func startCleaning() {
        guard !isBusy else { return }
        isStarting = true
        startTask?.cancel()
        startTask = Task { @MainActor [weak self] in
            guard let self else { return .cancelled }
            return await self.performStartCleaning(isInteractive: true)
        }
    }

    @discardableResult
    internal func startCleaningAndWait(isInteractive: Bool = true) async -> CleaningStartOutcome {
        if let existingTask = startTask, isStarting {
            return await existingTask.value
        }
        if isCleaning {
            return .alreadyCleaning
        }
        guard !isStarting else { return .cancelled }
        isStarting = true
        let task = Task<CleaningStartOutcome, Never> { @MainActor [weak self] in
            guard let self else { return .cancelled }
            return await self.performStartCleaning(isInteractive: isInteractive)
        }
        startTask = task
        return await task.value
    }

    private func performStartCleaning(isInteractive: Bool) async -> CleaningStartOutcome {
        if isCleaning {
            if !Task.isCancelled {
                isStarting = false
                startTask = nil
            }
            return .alreadyCleaning
        }
        guard !Task.isCancelled, isStarting else {
            if !Task.isCancelled {
                isStarting = false
                startTask = nil
            }
            return .cancelled
        }

        permissionTask?.cancel()
        permissionTask = nil
        unlockConfirmationTask?.cancel()
        unlockConfirmationTask = nil
        isShowingUnlockConfirmation = false
        clearInWidgetConfirmation()

        let totalSeconds = selectedDuration * 60
        var sessionEndsAt = Date().addingTimeInterval(TimeInterval(totalSeconds))

        // Display-only mode uses overlay panels and needs no Accessibility event tap.
        if mode.locksKeyboard {
            let status = host?.permissions.status(for: .accessibility) ?? .denied
            if status != .granted {
                isStarting = false
                startTask = nil
                if isInteractive {
                    // Without the card (no HUD permission, or the shelf is
                    // open), ask for Accessibility straight away.
                    let accessibilityHUDShown = KeyWipeHUD.presentAccessibilityNeeded(host: host) { [weak self] in
                        self?.requestAccessibilityPermission()
                    }
                    if !accessibilityHUDShown {
                        requestAccessibilityPermission()
                    }
                }
                return .accessibilityPermissionRequired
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
                    return isCleaning ? .alreadyCleaning : .cancelled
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
                if isInteractive, !KeyWipeHUD.presentTapFailed(host: host) {
                    showInWidgetConfirmation(.inputLockFailed, for: .seconds(4))
                }
                return .eventTapFailed
            }
            self.eventTapController = tapController
        }

        if mode.dimsDisplay {
            brightnessController.showCleaningOverlays(
                iconName: mode.icon,
                statusTitle: mode.overlayStatusTitle,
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
        host?.log.info("Started KeyWipe in \(self.mode.rawValue) mode for \(self.selectedDuration) minutes.")

        registerSystemSafetyObservers()
        startCountdownTask()
        publishActivity()
        shelfWidgetLayoutInvalidationSubject.send("keywipe")

        if !mode.dimsDisplay {
            let startedHUDShown = KeyWipeHUD.presentCleaningStarted(
                mode: mode,
                durationMinutes: selectedDuration,
                unlockHint: unlockHintText,
                host: host,
                onStop: { [weak self] in
                    self?.stopCleaning()
                }
            )
            if !startedHUDShown {
                showInWidgetConfirmation(.started, for: .seconds(3.5))
            }
        }

        return .started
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
        host?.log.info("KeyWipe stopped.")

        KeyWipeHUD.dismissCleaningStarted(host: host)
        let showsUnlockHUD = KeyWipeHUD.presentMacUnlocked(
            completedNaturally: completedNaturally,
            mode: mode,
            host: host
        )
        isShowingUnlockConfirmation = !showsUnlockHUD
        if showsUnlockHUD {
            clearInWidgetConfirmation()
        } else {
            showInWidgetConfirmation(.finished(completedNaturally: completedNaturally), for: .seconds(3.5))
        }
        publishActivity()
        shelfWidgetLayoutInvalidationSubject.send("keywipe")

        unlockConfirmationTask?.cancel()
        unlockConfirmationTask = nil
        if !showsUnlockHUD {
            unlockConfirmationTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard let self, !Task.isCancelled else { return }
                if !self.isCleaning && self.isShowingUnlockConfirmation {
                    self.isShowingUnlockConfirmation = false
                    self.publishActivity()
                }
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
                    self?.host?.log.info("System is sleeping, automatically disabling KeyWipe.")
                    self?.stopCleaning()
                }
            }
        ))
        notificationObservers.append((
            workspaceCenter,
            workspaceCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.host?.log.info("Screens slept, automatically disabling KeyWipe.")
                    self?.stopCleaning()
                }
            }
        ))
        notificationObservers.append((
            distributedCenter,
            distributedCenter.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.host?.log.info("Screen locked, automatically disabling KeyWipe.")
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

    private func requestAccessibilityPermission() {
        permissionTask?.cancel()
        permissionTask = Task { @MainActor [weak self] in
            _ = await self?.host?.permissions.request(.accessibility)
        }
    }

    private func showInWidgetConfirmation(_ confirmation: KeyWipeInWidgetConfirmation, for duration: Duration) {
        inWidgetConfirmationTask?.cancel()
        inWidgetConfirmation = confirmation
        AccessibilityNotification.Announcement(confirmation.announcement).post()
        inWidgetConfirmationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard let self, !Task.isCancelled else { return }
            self.inWidgetConfirmation = nil
            self.inWidgetConfirmationTask = nil
        }
    }

    private func clearInWidgetConfirmation() {
        inWidgetConfirmationTask?.cancel()
        inWidgetConfirmationTask = nil
        inWidgetConfirmation = nil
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
                        id: "keywipe",
                        accessibilityLabel: "Cleaning in progress",
                        accessibilityValue: formattedRemainingTime,
                        preferredWidth: 84
                    ),
                    expandedWidgetID: "keywipe"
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
                        id: "keywipe-unlocked",
                        accessibilityLabel: "Cleaning unlocked",
                        accessibilityValue: "Unlocked",
                        preferredWidth: 74
                    ),
                    expandedWidgetID: "keywipe"
                )
            )
        } else {
            activitySubject.send(nil)
        }
    }
}

// MARK: - Shelf widget

extension KeyWipeDroplet: ShelfWidgetCompositionProviding, ShelfWidgetDynamicLayoutProviding {
    public var widgetDescriptors: [ShelfWidgetDescriptor] {
        [
            ShelfWidgetDescriptor(
                id: "keywipe",
                title: "KeyWipe",
                systemImage: "sparkles",
                layoutTraits: layoutTraits(forCleaning: isCleaning)
            )
        ]
    }

    public func currentLayoutTraits(for id: ShelfWidgetID) -> ShelfWidgetLayoutTraits? {
        guard id == "keywipe" else { return nil }
        return layoutTraits(forCleaning: isCleaning)
    }

    public var shelfWidgetLayoutInvalidationPublisher: AnyPublisher<ShelfWidgetID, Never> {
        shelfWidgetLayoutInvalidationSubject.eraseToAnyPublisher()
    }

    private func layoutTraits(forCleaning cleaning: Bool) -> ShelfWidgetLayoutTraits {
        let singleSize: ShelfWidgetModeSize = cleaning
            ? ShelfWidgetModeSize(width: 373, contentHeight: KeyWipeWidget.runningSoloContentHeight)
            : ShelfWidgetModeSize(
                width: 373,
                height: .fitting(
                    range: KeyWipeWidget.idleSoloUnwrappedContentHeight...KeyWipeWidget.idleSoloWrappedContentHeight
                )
            )
        return ShelfWidgetLayoutTraits(
            single: singleSize,
            split: ShelfWidgetModeSize(width: 175, contentHeight: KeyWipeWidget.idleSplitContentHeight),
            header: ShelfWidgetHeaderTraits(
                height: cleaning ? 40 : 28,
                besideExtent: DroppyWidgetMetrics.wrapMinimumBandWidth
            )
        )
    }

    public func makeWidgetContent(_ id: ShelfWidgetID, layout: ShelfWidgetLayout) -> AnyView {
        AnyView(KeyWipeWidget(droplet: self, layout: layout))
    }

    public func makeWidgetSettingsPopover(_ id: ShelfWidgetID) -> AnyView? { nil }
}

// MARK: - Live activity

extension KeyWipeDroplet: LiveActivityProviding {
    public var liveActivityState: AnyPublisher<LiveActivityState?, Never> {
        activitySubject.eraseToAnyPublisher()
    }

    public func liveActivitySeatDidChange(_ seat: DropletLiveActivitySeat) {
        host?.log.debug("live activity seat is now \(seat)")
    }

    public func makeCompactLeading(context: CompactLiveActivityContext) -> AnyView {
        AnyView(KeyWipeCompactLeading(droplet: self, context: context))
    }

    public func makeCompactTrailing(context: CompactLiveActivityContext) -> AnyView {
        AnyView(KeyWipeCompactTrailing(droplet: self, context: context))
    }

    public func makeExpanded(context: LiveActivityContext) -> AnyView {
        AnyView(EmptyView())
    }

    public func makeCompanionCompact(context: CompactLiveActivityContext) -> AnyView {
        AnyView(KeyWipeCompanionCompact(droplet: self, context: context))
    }
}

// MARK: - HUD

extension KeyWipeDroplet: HUDPresenting {}

// MARK: - Settings

extension KeyWipeDroplet: SettingsPaneProviding {
    public func makeSettingsPane(context: SettingsPaneContext) -> AnyView {
        AnyView(KeyWipeSettingsView(droplet: self))
    }
}
