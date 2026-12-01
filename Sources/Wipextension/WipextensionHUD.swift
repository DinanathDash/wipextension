//
//  WipextensionHUD.swift
//  Wipextension
//

@_weakLinked import DroppyKit
import SwiftUI

@MainActor
enum WipextensionHUD {
    static let cleaningStartedHUDID = "wipextension.started"
    static let unlockedHUDID = "wipextension.unlocked"
    static let accessibilityHUDID = "wipextension.accessibility"
    static let errorHUDID = "wipextension.error"

    /// Presents a Droppy HUD card matching Fringe's screenshot card layout when cleaning starts.
    static func presentCleaningStarted(
        mode: CleaningMode,
        durationMinutes: Int,
        unlockHint: String,
        host: DropletHost?,
        onStop: @escaping @MainActor @Sendable () -> Void
    ) {
        guard let host, host.isGranted(.hud) else { return }

        let tint = mode.accentColor
        let title = "Cleaning started"
        let message = "\(mode.title) · \(durationMinutes)m · \(unlockHint)"

        let card = DropletHUDCard(
            title: title,
            message: message,
            art: DropletHUDArt {
                CleaningHUDArt(systemImage: mode.icon, tint: tint)
            },
            systemImage: mode.icon,
            tint: tint,
            progress: nil,
            trailingText: nil,
            actions: [
                DropletHUDAction(title: "Stop cleaning", isPrimary: true, perform: onStop)
            ]
        )

        let request = DropletHUDRequest(
            id: cleaningStartedHUDID,
            duration: 3.5,
            priority: .normal,
            accessibilityLabel: "\(title). \(message)",
            card: card,
            isExpanded: true
        ) {
            CleaningHUDThumbnail(systemImage: mode.icon, tint: tint, size: 24)
        } trailing: {
            Text("\(durationMinutes)m")
                .font(.system(size: 12, weight: .medium))
        }

        _ = host.hud.present(request)
    }

    /// Presents a Droppy HUD notification pill when Mac unlocks.
    static func presentMacUnlocked(
        completedNaturally: Bool,
        mode: CleaningMode,
        host: DropletHost?
    ) {
        guard let host, host.isGranted(.hud) else { return }

        let tint = mode.accentColor
        let title = "Mac unlocked"
        let message = completedNaturally ? "Cleaning session finished safely." : "Wipextension stopped."

        let card = DropletHUDCard(
            title: title,
            message: message,
            art: DropletHUDArt {
                CleaningHUDArt(systemImage: "lock.open.fill", tint: tint)
            },
            systemImage: "lock.open.fill",
            tint: tint,
            progress: nil,
            trailingText: "Unlocked",
            actions: []
        )

        let request = DropletHUDRequest(
            id: unlockedHUDID,
            duration: 3.5,
            priority: .normal,
            accessibilityLabel: "Cleaning completed. Mac unlocked.",
            card: card,
            isExpanded: true
        ) {
            CleaningHUDThumbnail(systemImage: "lock.open.fill", tint: tint, size: 24)
        } trailing: {
            Text("Unlocked")
                .font(.system(size: 12, weight: .medium))
        }

        _ = host.hud.present(request)
    }

    static func presentAccessibilityNeeded(
        host: DropletHost?,
        onOpenSettings: @escaping @MainActor @Sendable () -> Void
    ) {
        guard let host, host.isGranted(.hud) else { return }

        let card = DropletHUDCard(
            title: "Accessibility needed",
            message: "Allow Accessibility access so Wipextension can lock the keyboard and trackpad.",
            art: DropletHUDArt {
                CleaningHUDArt(systemImage: "hand.raised.slash.fill", tint: .orange)
            },
            systemImage: "hand.raised.slash.fill",
            tint: .orange,
            progress: nil,
            trailingText: nil,
            actions: [
                DropletHUDAction(id: "open_settings", title: "Open Settings", isPrimary: true, perform: onOpenSettings)
            ]
        )

        let request = DropletHUDRequest(
            id: accessibilityHUDID,
            duration: 6.0,
            priority: .normal,
            accessibilityLabel: "Accessibility permission is required to lock input.",
            card: card,
            isExpanded: true
        ) {
            CleaningHUDThumbnail(systemImage: "hand.raised.slash.fill", tint: .orange, size: 24)
        } trailing: {
            Text("Permission needed")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.orange)
        }

        _ = host.hud.present(request)
    }

    static func presentTapFailed(host: DropletHost?) {
        guard let host, host.isGranted(.hud) else { return }

        let card = DropletHUDCard(
            title: "Couldn't lock input",
            message: "Check Accessibility permission in System Settings and try again.",
            art: DropletHUDArt {
                CleaningHUDArt(systemImage: "exclamationmark.triangle.fill", tint: .red)
            },
            systemImage: "exclamationmark.triangle.fill",
            tint: .red,
            progress: nil,
            trailingText: "Failed",
            actions: []
        )

        let request = DropletHUDRequest(
            id: errorHUDID,
            duration: 4.0,
            priority: .normal,
            accessibilityLabel: "Could not lock keyboard input.",
            card: card,
            isExpanded: true
        ) {
            CleaningHUDThumbnail(systemImage: "exclamationmark.triangle.fill", tint: .red, size: 24)
        } trailing: {
            Text("Failed")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.red)
        }

        _ = host.hud.present(request)
    }

    static func dismissCleaningStarted(host: DropletHost?) {
        host?.hud.dismiss(id: cleaningStartedHUDID)
    }
}

private struct CleaningHUDArt: View {
    let systemImage: String
    let tint: Color

    var body: some View {
        ZStack {
            tint.opacity(0.18)
            Image(systemName: systemImage)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(tint)
        }
    }
}

private struct CleaningHUDThumbnail: View {
    let systemImage: String
    let tint: Color
    var size: CGFloat = 24

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(tint.opacity(0.18))
            Image(systemName: systemImage)
                .font(.system(size: size * 0.56, weight: .semibold))
                .foregroundStyle(tint)
        }
        .frame(width: size, height: size)
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(tint.opacity(0.35), lineWidth: 0.5)
        )
    }
}
