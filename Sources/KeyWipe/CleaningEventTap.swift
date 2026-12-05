//
//  CleaningEventTap.swift
//  KeyWipe
//

import AppKit
import Carbon.HIToolbox
import CoreGraphics
@_weakLinked import DroppyKit
import Foundation

/// Owns the CGEventTap on a dedicated background thread and CFRunLoop so HID
/// input filtering never blocks Droppy's main UI thread or runs synchronous IOKit/AppKit work.
final class CleaningEventTap: @unchecked Sendable {
    private static let senderIDField = CGEventField(rawValue: 87)!
    private static let sysDefinedSubtypePrimaryField = CGEventField(rawValue: 99)
    private static let sysDefinedSubtypeSecondaryField = CGEventField(rawValue: 83)
    private static let auxControlButtonsSubtype: Int64 = 8 // NX_SUBTYPE_AUX_CONTROL_BUTTONS

    private let includeTrackpad: Bool
    private let hardwareSnapshot: DeviceHardwareSnapshot
    private let shortcutKeyCode: UInt16?
    private let shortcutModifierMask: CGEventFlags
    private let shortcutTargetFlags: CGEventFlags
    private let endsAtAbsoluteTime: CFAbsoluteTime
    private let onEmergencyUnlock: @Sendable () -> Void
    private let onSessionExpired: @Sendable () -> Void

    private let stateLock = NSLock()
    private let exitGroup = DispatchGroup()
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var sessionTimer: CFRunLoopTimer?
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    private var isStopped: Bool = false

    /// Tap-thread-only state (zero locks).
    private var deviceIsBuiltInCache: [UInt64: Bool]
    private var lastPointerWasBuiltIn: Bool = false
    private var hasSeenExternalPointer: Bool
    private var escapePressTimestamps: [UInt64] = []

    init(
        includeTrackpad: Bool,
        hardwareSnapshot: DeviceHardwareSnapshot,
        shortcut: DropletKeyboardShortcut?,
        endsAt: Date,
        onEmergencyUnlock: @escaping @Sendable () -> Void,
        onSessionExpired: @escaping @Sendable () -> Void
    ) {
        self.includeTrackpad = includeTrackpad
        self.hardwareSnapshot = hardwareSnapshot
        self.endsAtAbsoluteTime = endsAt.timeIntervalSinceReferenceDate
        self.onEmergencyUnlock = onEmergencyUnlock
        self.onSessionExpired = onSessionExpired
        self.hasSeenExternalPointer = !hardwareSnapshot.externalMouseIDs.isEmpty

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

            // droppykit-lint: allow event-tap: KeyWipe blocks keyboard keys, modifier/NX_SYSDEFINED media keys, and built-in trackpad pointer events during user-initiated cleaning sessions (which host.shortcuts cannot intercept); runs on its own dedicated thread and tears down in stopCleaning() and deactivate().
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

            // Self-stop the tap at session end on its own run loop so input never stays locked if main hangs.
            let timer = CFRunLoopTimerCreateWithHandler(
                kCFAllocatorDefault,
                self.endsAtAbsoluteTime,
                0,
                0,
                0
            ) { [weak self] _ in
                guard let self else { return }
                if self.stopFromTapThread() {
                    self.onSessionExpired()
                }
            }

            self.stateLock.lock()
            if self.isStopped {
                self.stateLock.unlock()
                if let timer {
                    CFRunLoopTimerInvalidate(timer)
                }
                CFMachPortInvalidate(machPort)
                created = false
                ready.signal()
                return
            }
            self.runLoop = currentLoop
            self.tap = machPort
            self.runLoopSource = source
            self.sessionTimer = timer
            self.stateLock.unlock()

            CFRunLoopAddSource(currentLoop, source, .commonModes)
            if let timer {
                CFRunLoopAddTimer(currentLoop, timer, .commonModes)
            }
            CGEvent.tapEnable(tap: machPort, enable: true)

            created = true
            ready.signal()
            CFRunLoopRun()
        }

        bgThread.name = "dev.droppy.keywipe.event-tap"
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
        let activeTimer = sessionTimer
        sessionTimer = nil
        stateLock.unlock()

        if let activeTap {
            CGEvent.tapEnable(tap: activeTap, enable: false)
        }
        if let activeTimer {
            CFRunLoopTimerInvalidate(activeTimer)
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

    @discardableResult
    private func stopFromTapThread() -> Bool {
        stateLock.lock()
        guard !isStopped else {
            stateLock.unlock()
            return false
        }
        isStopped = true
        let activeTap = tap
        let activeLoop = runLoop
        let activeTimer = sessionTimer
        sessionTimer = nil
        stateLock.unlock()

        if let activeTap {
            CGEvent.tapEnable(tap: activeTap, enable: false)
        }
        if let activeTimer {
            CFRunLoopTimerInvalidate(activeTimer)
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
        return true
    }

    private func cleanupOnTapThread() {
        stateLock.lock()
        let activeTap = tap
        let activeSource = runLoopSource
        let activeTimer = sessionTimer
        let activeLoop = runLoop
        tap = nil
        runLoopSource = nil
        sessionTimer = nil
        runLoop = nil
        thread = nil
        stateLock.unlock()

        if let activeTap {
            CGEvent.tapEnable(tap: activeTap, enable: false)
        }
        if let activeTimer {
            if let activeLoop {
                CFRunLoopRemoveTimer(activeLoop, activeTimer, .commonModes)
            }
            CFRunLoopTimerInvalidate(activeTimer)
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

        if CFAbsoluteTimeGetCurrent() >= endsAtAbsoluteTime {
            if stopFromTapThread() {
                onSessionExpired()
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let activeTap {
                CGEvent.tapEnable(tap: activeTap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        // Consume NX_SYSDEFINED media/volume/brightness aux control events (subtype 8),
        // while passing through non-media system-defined events (such as external mouse aux buttons, subtype 7).
        if type.rawValue == 14 {
            if isAuxControlSystemEvent(event) {
                return nil
            }
            return Unmanaged.passUnretained(event)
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
                    // Disable on the tap thread first so a hung main thread never leaves input locked.
                    if stopFromTapThread() {
                        onEmergencyUnlock()
                    }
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
            if shouldBlockPointerEvent(event: event) {
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        return Unmanaged.passUnretained(event)
    }

    private func isAuxControlSystemEvent(_ event: CGEvent) -> Bool {
        // Read the NX_SYSDEFINED subtype directly on the tap thread when CoreGraphics exposes it
        // consistently on both subtype fields, avoiding main-thread hops and off-main NSEvent/TSM crashes.
        if let primaryField = Self.sysDefinedSubtypePrimaryField,
           let secondaryField = Self.sysDefinedSubtypeSecondaryField
        {
            let primary = event.getIntegerValueField(primaryField)
            let secondary = event.getIntegerValueField(secondaryField)
            if primary == secondary {
                return primary == Self.auxControlButtonsSubtype
            }
        }

        // Fallback if the CoreGraphics subtype fields ever disagree: decode NSEvent on the main
        // thread with a tight timeout so a busy main thread never stalls the HID event tap.
        final class SubtypeResultBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Int16?

            func set(_ newValue: Int16) {
                lock.lock()
                value = newValue
                lock.unlock()
            }

            func get() -> Int16? {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }

        let box = SubtypeResultBox()
        let semaphore = DispatchSemaphore(value: 0)
        let retainedAddress = UInt(bitPattern: Unmanaged.passRetained(event).toOpaque())

        DispatchQueue.main.async {
            defer {
                if let pointer = UnsafeRawPointer(bitPattern: retainedAddress) {
                    Unmanaged<CGEvent>.fromOpaque(pointer).release()
                }
                semaphore.signal()
            }
            guard let pointer = UnsafeRawPointer(bitPattern: retainedAddress) else { return }
            let retainedEvent = Unmanaged<CGEvent>.fromOpaque(pointer).takeUnretainedValue()
            if let nsEvent = NSEvent(cgEvent: retainedEvent) {
                box.set(nsEvent.subtype.rawValue)
            }
        }

        guard semaphore.wait(timeout: .now() + .milliseconds(15)) == .success,
              let subtype = box.get()
        else {
            return false
        }
        return Int64(subtype) == Self.auxControlButtonsSubtype
    }

    private func shouldBlockPointerEvent(event: CGEvent) -> Bool {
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
            if !isBuiltIn {
                hasSeenExternalPointer = true
            }
            return isBuiltIn
        }

        // senderID == 0: tap-to-click, gestures, or continuous/momentum scroll without a sender ID.
        // Only block when a built-in trackpad is present and input isn't coming from an active external device.
        let sourcePID = event.getIntegerValueField(.eventSourceUnixProcessID)
        guard sourcePID == 0, !hardwareSnapshot.builtInTrackpadIDs.isEmpty else {
            return false
        }
        return lastPointerWasBuiltIn || !hasSeenExternalPointer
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
