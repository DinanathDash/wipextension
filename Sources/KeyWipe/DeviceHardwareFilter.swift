//
//  DeviceHardwareFilter.swift
//  KeyWipe
//

import CoreGraphics
import Foundation
import IOKit
import IOKit.hid

/// Pre-captured registry IDs for built-in trackpads and external pointing devices
/// so the CGEventTap callback performs only fast tap-thread lookups with no locks.
struct DeviceHardwareSnapshot: Sendable {
    let builtInTrackpadIDs: Set<UInt64>
    let externalMouseIDs: Set<UInt64>

    static let empty = DeviceHardwareSnapshot(builtInTrackpadIDs: [], externalMouseIDs: [])
}

enum DeviceHardwareFilter {
    private enum DeviceKind {
        case builtInTrackpad
        case externalMouse
        case other
    }

    private static let serviceClasses = [
        "IOHIDEventService",
        "IOHIDDevice",
        "IOHIDUserDevice",
        "IOHIDInterface",
        "AppleMultitouchDevice"
    ]

    /// Enumerates currently connected built-in trackpad and external mouse IORegistry entry IDs.
    static func captureSnapshot() -> DeviceHardwareSnapshot {
        var builtInIDs = Set<UInt64>()
        var externalIDs = Set<UInt64>()
        var visitedEntries = Set<UInt64>()

        for className in serviceClasses {
            guard let matching = IOServiceMatching(className) else { continue }
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
                continue
            }
            defer { IOObjectRelease(iterator) }

            while case let service = IOIteratorNext(iterator), service != 0 {
                defer { IOObjectRelease(service) }
                guard let entryID = registryEntryID(of: service),
                      !builtInIDs.contains(entryID),
                      !externalIDs.contains(entryID)
                else { continue }

                switch classify(service: service) {
                case .builtInTrackpad:
                    builtInIDs.insert(entryID)
                    collectSubtreeIDs(
                        from: service,
                        into: &builtInIDs,
                        visited: &visitedEntries,
                        builtInTrackpadOnly: true,
                        depth: 0
                    )
                case .externalMouse:
                    externalIDs.insert(entryID)
                case .other:
                    break
                }
            }
        }

        // Ensure built-in trackpad IDs always take precedence if a parent/child shared an interface.
        externalIDs.subtract(builtInIDs)
        return DeviceHardwareSnapshot(builtInTrackpadIDs: builtInIDs, externalMouseIDs: externalIDs)
    }

    /// Fallback resolver for a dynamically connected HID sender ID not seen in the startup snapshot.
    static func resolveIsBuiltInTrackpad(senderID: UInt64) -> Bool {
        guard senderID != 0,
              let matching = IORegistryEntryIDMatching(senderID)
        else {
            return false
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        return classify(service: service) == .builtInTrackpad
    }

    private static func registryEntryID(of entry: io_registry_entry_t) -> UInt64? {
        var entryID: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(entry, &entryID) == KERN_SUCCESS, entryID != 0 else {
            return nil
        }
        return entryID
    }

    private static func collectSubtreeIDs(
        from root: io_registry_entry_t,
        into ids: inout Set<UInt64>,
        visited: inout Set<UInt64>,
        builtInTrackpadOnly: Bool,
        depth: Int
    ) {
        guard depth < 16 else { return }
        var childIterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(root, kIOServicePlane, &childIterator) == KERN_SUCCESS else {
            return
        }
        defer { IOObjectRelease(childIterator) }

        while case let child = IOIteratorNext(childIterator), child != 0 {
            defer { IOObjectRelease(child) }
            guard let id = registryEntryID(of: child), visited.insert(id).inserted else {
                continue
            }
            let ioClass = stringProperty(child, key: "IOClass").lowercased()
            if ioClass.contains("keyboard") || hasKeyboardOnlyUsage(child) {
                continue
            }
            if builtInTrackpadOnly {
                ids.insert(id)
            }
            collectSubtreeIDs(
                from: child,
                into: &ids,
                visited: &visited,
                builtInTrackpadOnly: builtInTrackpadOnly,
                depth: depth + 1
            )
        }
    }

    private static func classify(service: io_registry_entry_t) -> DeviceKind {
        let ioClass = stringProperty(service, key: "IOClass").lowercased()
        // Never treat keyboard drivers as trackpads even on composite internal devices.
        if ioClass.contains("keyboard") || hasKeyboardOnlyUsage(service) {
            return .other
        }

        let isPointingOrMultitouch = hasPointingOrTouchCapability(service, ioClass: ioClass)
        guard isPointingOrMultitouch else {
            return .other
        }

        if isBuiltInHardware(service, ioClass: ioClass) {
            return .builtInTrackpad
        }

        return .externalMouse
    }

    private static func hasKeyboardOnlyUsage(_ entry: io_registry_entry_t) -> Bool {
        let primaryPage = intProperty(entry, key: "PrimaryUsagePage") ?? 0
        let primaryUsage = intProperty(entry, key: "PrimaryUsage") ?? 0
        if primaryPage == 1 && primaryUsage == 6 {
            return true
        }
        return false
    }

    private static func hasPointingOrTouchCapability(_ entry: io_registry_entry_t, ioClass: String) -> Bool {
        if ioClass.contains("trackpad") || ioClass.contains("multitouch") || ioClass.contains("actuator") {
            return true
        }

        let primaryPage = intProperty(entry, key: "PrimaryUsagePage") ?? 0
        let primaryUsage = intProperty(entry, key: "PrimaryUsage") ?? 0
        if (primaryPage == 1 && (primaryUsage == 1 || primaryUsage == 2))
            || (primaryPage == 13 && (primaryUsage == 4 || primaryUsage == 5)) {
            return true
        }

        if let pairs = IORegistryEntryCreateCFProperty(entry, "DeviceUsagePairs" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [[String: Any]] {
            for pair in pairs {
                let page = (pair["DeviceUsagePage"] as? NSNumber)?.intValue ?? 0
                let usage = (pair["DeviceUsage"] as? NSNumber)?.intValue ?? 0
                if (page == 1 && (usage == 1 || usage == 2)) || (page == 13 && (usage == 4 || usage == 5)) {
                    return true
                }
            }
        }

        return ioClass.contains("mouse")
    }

    private static func isBuiltInHardware(_ entry: io_registry_entry_t, ioClass: String) -> Bool {
        let maxDepth = 4
        var current: io_registry_entry_t = entry
        var ownsCurrent = false
        defer {
            if ownsCurrent {
                IOObjectRelease(current)
            }
        }

        for depth in 0..<maxDepth {
            let builtIn = boolProperty(current, key: "Built-In")
            let mtBuiltIn = boolProperty(current, key: "MT Built-In")
            let product = stringProperty(current, key: "Product").lowercased()
            let transport = stringProperty(current, key: "Transport").lowercased()
            let currentClass = stringProperty(current, key: "IOClass").lowercased()

            if builtIn || mtBuiltIn || product.contains("internal")
                || ((transport == "fifo" || transport == "spi")
                    && (product.contains("trackpad") || currentClass.contains("multitouch") || ioClass.contains("multitouch"))) {
                return true
            }

            guard depth + 1 < maxDepth else { break }

            var parent: io_registry_entry_t = 0
            let status = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent)
            guard status == KERN_SUCCESS, parent != 0 else { break }
            if ownsCurrent {
                IOObjectRelease(current)
            }
            current = parent
            ownsCurrent = true
        }

        return false
    }

    private static func stringProperty(_ entry: io_registry_entry_t, key: String) -> String {
        (IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String) ?? ""
    }

    private static func boolProperty(_ entry: io_registry_entry_t, key: String) -> Bool {
        (IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool) ?? false
    }

    private static func intProperty(_ entry: io_registry_entry_t, key: String) -> Int? {
        (IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? NSNumber)?.intValue
    }
}
