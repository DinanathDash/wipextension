//
//  WipextensionDroplet.swift
//  Wipextension
//

import ApplicationServices
import AppKit
import Carbon.HIToolbox
import Combine
import CoreGraphics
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
        guard !isCleaning, newMode != mode else { return }
        mode = newMode
    }

    public func updateIncludeTrackpad(_ newValue: Bool) {
        guard !isCleaning, newValue != includeTrackpad else { return }
        includeTrackpad = newValue
    }

    public func toggleCleaning() {
        if isCleaning {
            stopCleaning()
        } else {
            startCleaning()
        }
    }

    public func startCleaning() {
        guard !isCleaning else { return }

        permissionTask?.cancel()
        permissionTask = nil
        unlockConfirmationTask?.cancel()
        unlockConfirmationTask = nil
        isShowingUnlockConfirmation = false

        // Display-only mode uses overlay panels and needs no Accessibility event tap.
        if mode.locksKeyboard {
            let status = host?.permissions.status(for: .accessibility) ?? .notDetermined
            if status != .granted {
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
            let hardwareSnapshot = includeTrackpad ? DeviceHardwareFilter.captureSnapshot() : .empty
            let tapController = CleaningEventTap(
                includeTrackpad: includeTrackpad,
                hardwareSnapshot: hardwareSnapshot,
                shortcut: shortcut,
                onEmergencyUnlock: { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.host?.log.info("Emergency 5x Escape unlock triggered.")
                        self?.stopCleaning()
                    }
                }
            )

            guard tapController.start() else {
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

        let totalSeconds = selectedDuration * 60
        isCleaning = true
        remainingSeconds = totalSeconds
        cleaningEndsAt = Date().addingTimeInterval(TimeInterval(totalSeconds))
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

// MARK: - Dedicated Event Tap Controller

/// Owns the CGEventTap on a dedicated background thread and CFRunLoop so HID
/// input filtering never blocks Droppy's main UI thread or runs synchronous IOKit/AppKit work.
private final class CleaningEventTap: @unchecked Sendable {
    private static let senderIDField = CGEventField(rawValue: 87)!
    private static let touchMouseSubtype: Int64 = 3 // NX_SUBTYPE_MOUSE_TOUCH

    private let includeTrackpad: Bool
    private let hardwareSnapshot: DeviceHardwareSnapshot
    private let shortcutKeyCode: UInt16?
    private let shortcutModifierMask: CGEventFlags
    private let shortcutTargetFlags: CGEventFlags
    private let onEmergencyUnlock: @Sendable () -> Void

    private let stateLock = NSLock()
    private let exitGroup = DispatchGroup()
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    private var isStopped: Bool = false

    /// Tap-thread-only state (zero locks).
    private var deviceIsBuiltInCache: [UInt64: Bool]
    private var lastPointerWasBuiltIn: Bool = false
    private var escapePressTimestamps: [UInt64] = []

    init(
        includeTrackpad: Bool,
        hardwareSnapshot: DeviceHardwareSnapshot,
        shortcut: DropletKeyboardShortcut?,
        onEmergencyUnlock: @escaping @Sendable () -> Void
    ) {
        self.includeTrackpad = includeTrackpad
        self.hardwareSnapshot = hardwareSnapshot
        self.onEmergencyUnlock = onEmergencyUnlock

        var initialCache: [UInt64: Bool] = [:]
        for id in hardwareSnapshot.builtInTrackpadIDs {
            initialCache[id] = true
        }
        for id in hardwareSnapshot.externalMouseIDs {
            initialCache[id] = false
        }
        self.deviceIsBuiltInCache = initialCache

        if let shortcut {
            self.shortcutKeyCode = shortcut.keyCode
            let nsFlags = NSEvent.ModifierFlags(rawValue: shortcut.modifiers)
            var relevantMask: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
            if nsFlags.contains(.function) {
                relevantMask.insert(.maskSecondaryFn)
            }
            var target: CGEventFlags = []
            if nsFlags.contains(.command) { target.insert(.maskCommand) }
            if nsFlags.contains(.option) { target.insert(.maskAlternate) }
            if nsFlags.contains(.control) { target.insert(.maskControl) }
            if nsFlags.contains(.shift) { target.insert(.maskShift) }
            if nsFlags.contains(.function) { target.insert(.maskSecondaryFn) }
            self.shortcutModifierMask = relevantMask
            self.shortcutTargetFlags = target
        } else {
            self.shortcutKeyCode = nil
            self.shortcutModifierMask = []
            self.shortcutTargetFlags = []
        }
    }

    func start() -> Bool {
        let ready = DispatchSemaphore(value: 0)
        var created = false

        exitGroup.enter()
        let bgThread = Thread { [self] in
            defer {
                self.cleanupOnTapThread()
                self.exitGroup.leave()
            }

            let currentLoop = CFRunLoopGetCurrent()

            var mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) |
                                    (1 << CGEventType.keyUp.rawValue) |
                                    (1 << CGEventType.flagsChanged.rawValue) |
                                    (1 << 14) // NX_SYSDEFINED

            if self.includeTrackpad {
                mask |= (1 << CGEventType.leftMouseDown.rawValue) |
                        (1 << CGEventType.leftMouseUp.rawValue) |
                        (1 << CGEventType.rightMouseDown.rawValue) |
                        (1 << CGEventType.rightMouseUp.rawValue) |
                        (1 << CGEventType.mouseMoved.rawValue) |
                        (1 << CGEventType.leftMouseDragged.rawValue) |
                        (1 << CGEventType.rightMouseDragged.rawValue) |
                        (1 << CGEventType.scrollWheel.rawValue) |
                        (1 << CGEventType.otherMouseDown.rawValue) |
                        (1 << CGEventType.otherMouseUp.rawValue) |
                        (1 << CGEventType.otherMouseDragged.rawValue) |
                        (1 << 29) // Gesture events
            }

            // droppykit-lint: allow event-tap: Wipextension blocks keyboard keys, modifier/NX_SYSDEFINED media keys, and built-in trackpad pointer events during user-initiated cleaning sessions (which host.shortcuts cannot intercept); runs on its own dedicated thread and tears down in stopCleaning() and deactivate().
            let machPort = CGEvent.tapCreate(
                tap: .cghidEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: { _, type, event, refcon in
                    guard let refcon else { return Unmanaged.passUnretained(event) }
                    let controller = Unmanaged<CleaningEventTap>.fromOpaque(refcon).takeUnretainedValue()
                    return controller.handleEvent(type: type, event: event)
                },
                userInfo: UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
            )

            guard let machPort,
                  let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, machPort, 0)
            else {
                created = false
                ready.signal()
                return
            }

            self.stateLock.lock()
            if self.isStopped {
                self.stateLock.unlock()
                CFMachPortInvalidate(machPort)
                created = false
                ready.signal()
                return
            }
            self.runLoop = currentLoop
            self.tap = machPort
            self.runLoopSource = source
            self.stateLock.unlock()

            CFRunLoopAddSource(currentLoop, source, .commonModes)
            CGEvent.tapEnable(tap: machPort, enable: true)

            created = true
            ready.signal()
            CFRunLoopRun()
        }

        bgThread.name = "dev.droppy.wipextension.event-tap"
        bgThread.qualityOfService = .userInteractive
        stateLock.lock()
        self.thread = bgThread
        stateLock.unlock()
        bgThread.start()
        ready.wait()
        return created
    }

    func stop() {
        stateLock.lock()
        guard !isStopped else {
            stateLock.unlock()
            return
        }
        isStopped = true
        let activeTap = tap
        let activeLoop = runLoop
        let activeThread = thread
        stateLock.unlock()

        if let activeTap {
            CGEvent.tapEnable(tap: activeTap, enable: false)
        }
        if let activeLoop {
            CFRunLoopPerformBlock(activeLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                self?.cleanupOnTapThread()
                CFRunLoopStop(activeLoop)
            }
            CFRunLoopWakeUp(activeLoop)
        } else {
            cleanupOnTapThread()
        }

        if let activeThread, activeThread !== Thread.current {
            _ = exitGroup.wait(timeout: .now() + .milliseconds(250))
        }
    }

    private func cleanupOnTapThread() {
        stateLock.lock()
        let activeTap = tap
        let activeSource = runLoopSource
        let activeLoop = runLoop
        tap = nil
        runLoopSource = nil
        runLoop = nil
        thread = nil
        stateLock.unlock()

        if let activeTap {
            CGEvent.tapEnable(tap: activeTap, enable: false)
        }
        if let activeSource, let activeLoop {
            CFRunLoopRemoveSource(activeLoop, activeSource, .commonModes)
        }
        if let activeTap {
            CFMachPortInvalidate(activeTap)
        }

        escapePressTimestamps.removeAll(keepingCapacity: false)
        deviceIsBuiltInCache.removeAll(keepingCapacity: false)
        lastPointerWasBuiltIn = false
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        stateLock.lock()
        let activeTap = tap
        let stopped = isStopped
        stateLock.unlock()

        guard !stopped else {
            return Unmanaged.passUnretained(event)
        }

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let activeTap {
                CGEvent.tapEnable(tap: activeTap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        // Consume NX_SYSDEFINED (volume, brightness, media, Spotlight, Dictation, Mission Control).
        if type.rawValue == 14 {
            return nil
        }

        // Pass modifier state transitions so the global unlock shortcut stays functional
        // and never gets routed into the trackpad filter.
        if type == .flagsChanged {
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown || type == .keyUp {
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))

            // Hardcoded emergency escape hatch: pressing Escape 5 times within 2 seconds.
            if type == .keyDown,
               keyCode == UInt16(kVK_Escape),
               event.getIntegerValueField(.keyboardEventAutorepeat) == 0
            {
                let now = DispatchTime.now().uptimeNanoseconds
                let windowNs: UInt64 = 2_000_000_000
                escapePressTimestamps.removeAll { now - $0 > windowNs }
                escapePressTimestamps.append(now)
                if escapePressTimestamps.count >= 5 {
                    escapePressTimestamps.removeAll()
                    onEmergencyUnlock()
                    return nil
                }
            }

            if let shortcutKeyCode,
               keyCode == shortcutKeyCode,
               event.flags.intersection(shortcutModifierMask) == shortcutTargetFlags
            {
                return Unmanaged.passUnretained(event)
            }

            return nil
        }

        if includeTrackpad && Self.isPointerOrGestureEvent(type) {
            if shouldBlockPointerEvent(type: type, event: event) {
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        return Unmanaged.passUnretained(event)
    }

    private func shouldBlockPointerEvent(type: CGEventType, event: CGEvent) -> Bool {
        if type.rawValue == 29 {
            lastPointerWasBuiltIn = true
            return true
        }
        if type == .scrollWheel && event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 {
            lastPointerWasBuiltIn = true
            return true
        }

        let subtype = event.getIntegerValueField(.mouseEventSubtype)
        if subtype == Self.touchMouseSubtype {
            lastPointerWasBuiltIn = true
            return true
        }

        let senderID = UInt64(bitPattern: event.getIntegerValueField(Self.senderIDField))
        if senderID != 0 {
            let isBuiltIn: Bool
            if let cached = deviceIsBuiltInCache[senderID] {
                isBuiltIn = cached
            } else {
                let resolved = DeviceHardwareFilter.resolveIsBuiltInTrackpad(senderID: senderID)
                if deviceIsBuiltInCache.count >= 256 {
                    deviceIsBuiltInCache.removeAll(keepingCapacity: true)
                    for id in hardwareSnapshot.builtInTrackpadIDs {
                        deviceIsBuiltInCache[id] = true
                    }
                    for id in hardwareSnapshot.externalMouseIDs {
                        deviceIsBuiltInCache[id] = false
                    }
                }
                deviceIsBuiltInCache[senderID] = resolved
                isBuiltIn = resolved
            }
            lastPointerWasBuiltIn = isBuiltIn
            return isBuiltIn
        }

        // senderID == 0: tap-to-click or synthesized mouse events from the built-in trackpad
        let sourcePID = event.getIntegerValueField(.eventSourceUnixProcessID)
        if sourcePID == 0 && (lastPointerWasBuiltIn || hardwareSnapshot.externalMouseIDs.isEmpty) {
            return true
        }
        return false
    }

    private static func isPointerOrGestureEvent(_ type: CGEventType) -> Bool {
        switch type {
        case .leftMouseDown, .leftMouseUp,
             .rightMouseDown, .rightMouseUp,
             .mouseMoved,
             .leftMouseDragged, .rightMouseDragged,
             .scrollWheel,
             .otherMouseDown, .otherMouseUp, .otherMouseDragged:
            return true
        default:
            return type.rawValue == 29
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
        if cleaning {
            return ShelfWidgetLayoutTraits(
                single: ShelfWidgetModeSize(width: 350, contentHeight: WipextensionWidget.runningSoloContentHeight),
                split: ShelfWidgetModeSize(width: 175, contentHeight: WipextensionWidget.idleSplitContentHeight),
                header: ShelfWidgetHeaderTraits(
                    height: WipextensionWidget.runningHeaderHeight,
                    besideExtent: 78
                )
            )
        }
        return ShelfWidgetLayoutTraits(
            single: ShelfWidgetModeSize(width: 350, contentHeight: WipextensionWidget.idleSoloContentHeight),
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

// MARK: - MCP Tools (AI Apps)

extension WipextensionDroplet: MCPToolProviding {
    public var mcpTools: [DropletMCPTool] {
        [
            DropletMCPTool(
                name: "start_cleaning",
                title: "Start cleaning",
                summary: "Locks keyboard input, trackpad gestures, and optionally dims displays to clean the Mac. Takes duration in minutes (1–30), mode ('keyboard', 'display', or 'both'), and include_trackpad (boolean).",
                inputSchemaJSON: """
                {
                  "type": "object",
                  "properties": {
                    "duration_minutes": {
                      "type": "integer",
                      "minimum": 1,
                      "maximum": 30,
                      "description": "Cleaning duration in minutes (1 to 30)."
                    },
                    "mode": {
                      "type": "string",
                      "enum": ["keyboard", "display", "both"],
                      "description": "The cleaning mode to use."
                    },
                    "include_trackpad": {
                      "type": "boolean",
                      "description": "Whether to block built-in trackpad input alongside keyboard."
                    }
                  }
                }
                """,
                isDestructive: true
            ),
            DropletMCPTool(
                name: "stop_cleaning",
                title: "Stop cleaning",
                summary: "Stops an active cleaning session and restores displays, keyboard input, and trackpad functionality."
            ),
            DropletMCPTool(
                name: "get_status",
                title: "Get cleaning status",
                summary: "Returns the current state of Wipextension including whether cleaning is active, remaining seconds, selected mode, and trackpad lock state."
            )
        ]
    }

    public func performMCPTool(named name: String, argumentsJSON: String) async throws -> String {
        switch name {
        case "start_cleaning":
            if self.isCleaning {
                let result: [String: Any] = [
                    "status": "already_cleaning",
                    "is_cleaning": true,
                    "duration_minutes": self.selectedDuration,
                    "remaining_seconds": self.remainingSeconds,
                    "mode": self.mode.rawValue,
                    "include_trackpad": self.includeTrackpad
                ]
                let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted])
                return String(decoding: data, as: UTF8.self)
            }

            struct StartArgs: Decodable {
                let duration_minutes: Int?
                let mode: String?
                let include_trackpad: Bool?
            }

            let args = try? JSONDecoder().decode(StartArgs.self, from: Data(argumentsJSON.utf8))

            if let duration = args?.duration_minutes {
                self.selectedDuration = min(max(duration, 1), 30)
            }
            if let modeRaw = args?.mode, let parsedMode = CleaningMode(rawValue: modeRaw) {
                self.mode = parsedMode
            }
            if let trackpad = args?.include_trackpad {
                self.includeTrackpad = trackpad
            }

            self.startCleaning()

            let statusText: String
            if self.isCleaning {
                statusText = "cleaning_started"
            } else if self.mode.locksKeyboard && (self.host?.permissions.status(for: .accessibility) != .granted) {
                statusText = "accessibility_permission_required"
            } else {
                statusText = "failed_to_start"
            }

            let result: [String: Any] = [
                "status": statusText,
                "is_cleaning": self.isCleaning,
                "duration_minutes": self.selectedDuration,
                "remaining_seconds": self.remainingSeconds,
                "mode": self.mode.rawValue,
                "include_trackpad": self.includeTrackpad
            ]
            let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted])
            return String(decoding: data, as: UTF8.self)

        case "stop_cleaning":
            self.stopCleaning()
            let result: [String: Any] = [
                "status": "cleaning_stopped",
                "is_cleaning": self.isCleaning,
                "mode": self.mode.rawValue
            ]
            let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted])
            return String(decoding: data, as: UTF8.self)

        case "get_status":
            let result: [String: Any] = [
                "is_cleaning": self.isCleaning,
                "is_showing_unlock_confirmation": self.isShowingUnlockConfirmation,
                "remaining_seconds": self.remainingSeconds,
                "formatted_remaining_time": self.formattedRemainingTime,
                "selected_duration_minutes": self.selectedDuration,
                "mode": self.mode.rawValue,
                "include_trackpad": self.includeTrackpad
            ]
            let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted])
            return String(decoding: data, as: UTF8.self)

        default:
            throw NSError(
                domain: "WipextensionMCP",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "Unknown MCP tool named '\(name)'."]
            )
        }
    }
}

// MARK: - Settings

extension WipextensionDroplet: SettingsPaneProviding {
    public func makeSettingsPane(context: SettingsPaneContext) -> AnyView {
        AnyView(WipextensionSettingsView(droplet: self))
    }
}

// MARK: - Keyboard Shortcut String Helpers

extension DropletKeyboardShortcut {
    var displayString: String {
        var result = ""
        let flags = NSEvent.ModifierFlags(rawValue: modifiers)
        if flags.contains(.control) { result += "⌃" }
        if flags.contains(.option) { result += "⌥" }
        if flags.contains(.shift) { result += "⇧" }
        if flags.contains(.command) { result += "⌘" }

        if let keyString = keyString(for: keyCode) {
            result += keyString
        }
        return result
    }

    private func keyString(for keyCode: UInt16) -> String? {
        switch Int(keyCode) {
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Space: return "Space"
        case kVK_Delete: return "⌫"
        case kVK_Escape: return "⎋"
        case kVK_Command, kVK_RightCommand: return "⌘"
        case kVK_Shift, kVK_RightShift: return "⇧"
        case kVK_CapsLock: return "⇪"
        case kVK_Option, kVK_RightOption: return "⌥"
        case kVK_Control, kVK_RightControl: return "⌃"
        case kVK_Function: return "Fn"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        case kVK_F20: return "F20"
        case kVK_VolumeUp: return "Volume Up"
        case kVK_VolumeDown: return "Volume Down"
        case kVK_Mute: return "Mute"
        case kVK_Help: return "Help"
        case kVK_Home: return "↖"
        case kVK_PageUp: return "⇞"
        case kVK_ForwardDelete: return "⌦"
        case kVK_End: return "↘"
        case kVK_PageDown: return "⇟"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_DownArrow: return "↓"
        case kVK_UpArrow: return "↑"
        default: break
        }

        guard let unmanagedSource = TISCopyCurrentASCIICapableKeyboardInputSource() else { return nil }
        let source = unmanagedSource.takeRetainedValue()
        guard let layoutData = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let layout = unsafeBitCast(layoutData, to: CFData.self)
        let keyboardLayout = unsafeBitCast(CFDataGetBytePtr(layout), to: UnsafePointer<UCKeyboardLayout>.self)

        var deadKeyState: UInt32 = 0
        let maxLength = 4
        var length = 0
        var chars = [UniChar](repeating: 0, count: maxLength)

        UCKeyTranslate(keyboardLayout,
                       keyCode,
                       UInt16(kUCKeyActionDown),
                       0,
                       UInt32(LMGetKbdType()),
                       UInt32(kUCKeyTranslateNoDeadKeysBit),
                       &deadKeyState,
                       maxLength,
                       &length,
                       &chars)

        guard length > 0 else { return nil }
        return String(utf16CodeUnits: chars, count: length).uppercased()
    }
}
