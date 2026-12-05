//
//  KeyWipeHUD.swift
//  KeyWipe
//

@_weakLinked import DroppyKit
import SwiftUI

@MainActor
enum KeyWipeHUD {
    static let cleaningStartedHUDID = "keywipe.started"
    static let unlockedHUDID = "keywipe.unlocked"
    static let accessibilityHUDID = "keywipe.accessibility"
    static let errorHUDID = "keywipe.error"

    static func cleaningStartedRequest(
        mode: CleaningMode,
        durationMinutes: Int,
        unlockHint: String,
        onStop: @escaping @MainActor @Sendable () -> Void
    ) -> DropletHUDRequest {
        let tint = mode.accentColor
        let title = "Cleaning started"
        let message = "\(mode.title) · \(durationMinutes)m · \(unlockHint)"

        let card = DropletHUDCard(
            title: title,
            message: message,
            systemImage: mode.icon,
            tint: tint,
            actions: [
                DropletHUDAction(title: "Stop cleaning", isPrimary: true, perform: onStop)
            ]
        )

        return DropletHUDRequest(
            id: cleaningStartedHUDID,
            duration: 3.5,
            priority: .normal,
            accessibilityLabel: "\(title). \(message)",
            card: card,
            isExpanded: true
        ) {
            Image(systemName: mode.icon)
                .font(.system(size: DroppyLiveActivityMetrics.iconSize, weight: .semibold))
                .foregroundStyle(tint)
        } trailing: {
            Text("\(durationMinutes)m")
                .font(.system(size: DroppyLiveActivityMetrics.labelFontSize, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
        }
    }

    /// Returns whether the host put the card up. It refuses one while the
    /// shelf is open on that display, so the widget confirms in place instead.
    @discardableResult
    static func presentCleaningStarted(
        mode: CleaningMode,
        durationMinutes: Int,
        unlockHint: String,
        host: DropletHost?,
        onStop: @escaping @MainActor @Sendable () -> Void
    ) -> Bool {
        guard let host, host.isGranted(.hud) else { return false }
        return host.hud.present(
            cleaningStartedRequest(
                mode: mode,
                durationMinutes: durationMinutes,
                unlockHint: unlockHint,
                onStop: onStop
            )
        )
    }

    static func macUnlockedRequest(
        completedNaturally: Bool,
        mode: CleaningMode
    ) -> DropletHUDRequest {
        let tint = mode.accentColor
        let title = "Mac unlocked"
        let message = completedNaturally ? "Cleaning session finished safely." : "KeyWipe stopped."

        let card = DropletHUDCard(
            title: title,
            message: message,
            systemImage: "lock.open.fill",
            tint: tint
        )

        return DropletHUDRequest(
            id: unlockedHUDID,
            duration: 3.5,
            priority: .normal,
            accessibilityLabel: "Cleaning completed. Mac unlocked.",
            card: card,
            isExpanded: true
        ) {
            Image(systemName: "lock.open.fill")
                .font(.system(size: DroppyLiveActivityMetrics.iconSize, weight: .semibold))
                .foregroundStyle(tint)
        } trailing: {
            Text("Unlocked")
                .font(.system(size: DroppyLiveActivityMetrics.labelFontSize, weight: .medium))
                .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
        }
    }

    /// Returns whether the host put the card up (see `presentCleaningStarted`).
    @discardableResult
    static func presentMacUnlocked(
        completedNaturally: Bool,
        mode: CleaningMode,
        host: DropletHost?
    ) -> Bool {
        guard let host, host.isGranted(.hud) else { return false }
        return host.hud.present(
            macUnlockedRequest(
                completedNaturally: completedNaturally,
                mode: mode
            )
        )
    }

    static func accessibilityNeededRequest(
        onOpenSettings: @escaping @MainActor @Sendable () -> Void
    ) -> DropletHUDRequest {
        let card = DropletHUDCard(
            title: "Accessibility needed",
            message: "Allow Accessibility access so KeyWipe can lock input.",
            systemImage: "hand.raised.slash.fill",
            tint: .orange,
            actions: [
                DropletHUDAction(id: "open_settings", title: "Open Settings", isPrimary: true, perform: onOpenSettings)
            ]
        )

        return DropletHUDRequest(
            id: accessibilityHUDID,
            duration: 6.0,
            priority: .normal,
            accessibilityLabel: "Accessibility permission is required to lock input.",
            card: card,
            isExpanded: true
        ) {
            Image(systemName: "hand.raised.slash.fill")
                .font(.system(size: DroppyLiveActivityMetrics.iconSize, weight: .semibold))
                .foregroundStyle(Color.orange)
        } trailing: {
            Text("Permission needed")
                .font(.system(size: DroppyLiveActivityMetrics.labelFontSize, weight: .medium))
                .foregroundStyle(Color.orange)
        }
    }

    /// Returns whether the host put the card up (see `presentCleaningStarted`).
    @discardableResult
    static func presentAccessibilityNeeded(
        host: DropletHost?,
        onOpenSettings: @escaping @MainActor @Sendable () -> Void
    ) -> Bool {
        guard let host, host.isGranted(.hud) else { return false }
        return host.hud.present(accessibilityNeededRequest(onOpenSettings: onOpenSettings))
    }

    static func tapFailedRequest() -> DropletHUDRequest {
        let card = DropletHUDCard(
            title: "Couldn't lock input",
            message: "Check Accessibility permission in System Settings and try again.",
            systemImage: "exclamationmark.triangle.fill",
            tint: .red
        )

        return DropletHUDRequest(
            id: errorHUDID,
            duration: 4.0,
            priority: .normal,
            accessibilityLabel: "Could not lock keyboard input.",
            card: card,
            isExpanded: true
        ) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: DroppyLiveActivityMetrics.iconSize, weight: .semibold))
                .foregroundStyle(Color.red)
        } trailing: {
            Text("Failed")
                .font(.system(size: DroppyLiveActivityMetrics.labelFontSize, weight: .medium))
                .foregroundStyle(Color.red)
        }
    }

    /// Returns whether the host put the card up (see `presentCleaningStarted`).
    @discardableResult
    static func presentTapFailed(host: DropletHost?) -> Bool {
        guard let host, host.isGranted(.hud) else { return false }
        return host.hud.present(tapFailedRequest())
    }

    static func dismissCleaningStarted(host: DropletHost?) {
        host?.hud.dismiss(id: cleaningStartedHUDID)
    }
}
