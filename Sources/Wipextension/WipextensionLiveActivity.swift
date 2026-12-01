//
//  WipextensionLiveActivity.swift
//  Wipextension
//

@_weakLinked import DroppyKit
import SwiftUI

/// Compact leading accessory: Mode icon color-coded as per the active mode during lock and unlock.
public struct WipextensionCompactLeading: View {
    @ObservedObject var droplet: WipextensionDroplet
    var context: CompactLiveActivityContext?

    public init(droplet: WipextensionDroplet, context: CompactLiveActivityContext? = nil) {
        self.droplet = droplet
        self.context = context
    }

    public var body: some View {
        Image(systemName: droplet.isShowingUnlockConfirmation ? "checkmark.circle.fill" : droplet.mode.icon)
            .font(.system(size: DroppyLiveActivityMetrics.iconSize, weight: .medium))
            .foregroundStyle(droplet.mode.accentColor)
            .id(droplet.isShowingUnlockConfirmation ? "unlocked" : droplet.mode.rawValue)
            .transition(DroppyTransition.compactContent)
    }
}

/// Compact trailing accessory: Lock icon followed by reverse countdown timer, color-coded as per the active mode.
public struct WipextensionCompactTrailing: View {
    @ObservedObject var droplet: WipextensionDroplet
    var context: CompactLiveActivityContext?

    public init(droplet: WipextensionDroplet, context: CompactLiveActivityContext? = nil) {
        self.droplet = droplet
        self.context = context
    }

    public var body: some View {
        HStack(spacing: 4) {
            Image(systemName: droplet.isShowingUnlockConfirmation ? "lock.open.fill" : "lock.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(droplet.mode.accentColor)
                .id(droplet.isShowingUnlockConfirmation)
                .transition(DroppyTransition.compactContent)

            if droplet.isCleaning, let endDate = droplet.cleaningEndsAt {
                DroppyCompactClock { now in
                    Text(verbatim: Self.formatRemaining(from: now, to: endDate))
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(droplet.mode.accentColor)
                        .lineLimit(1)
                }
                .transition(DroppyTransition.compactContent)
            }
        }
    }

    private static func formatRemaining(from now: Date, to endDate: Date) -> String {
        let total = max(0, Int(ceil(endDate.timeIntervalSince(now))))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

/// Companion pill compact mark: Color-coded icon when riding the secondary seat beside another active Live Activity.
public struct WipextensionCompanionCompact: View {
    @ObservedObject var droplet: WipextensionDroplet
    var context: CompactLiveActivityContext?

    public init(droplet: WipextensionDroplet, context: CompactLiveActivityContext? = nil) {
        self.droplet = droplet
        self.context = context
    }

    public var body: some View {
        let size: CGFloat = {
            if let slot = context?.slotSize, slot.width > 0 && slot.height > 0 {
                return min(slot.width, slot.height)
            }
            return 24
        }()
        Image(systemName: droplet.isShowingUnlockConfirmation ? "checkmark.circle.fill" : droplet.mode.icon)
            .font(.system(size: max(DroppyLiveActivityMetrics.iconSize, size * 0.65), weight: .medium))
            .foregroundStyle(droplet.mode.accentColor)
            .id(droplet.isShowingUnlockConfirmation ? "unlocked" : droplet.mode.rawValue)
            .transition(DroppyTransition.compactContent)
    }
}
