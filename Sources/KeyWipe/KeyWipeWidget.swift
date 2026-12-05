//
//  KeyWipeWidget.swift
//  KeyWipe
//

import AppKit
@_weakLinked import DroppyKit
import SwiftUI

/// Shelf widget for KeyWipe aligned 1:1 with Droppy's Stay Awake timer SSOT.
struct KeyWipeWidget: View {
    @ObservedObject var droplet: KeyWipeDroplet
    let layout: ShelfWidgetLayout

    nonisolated static let idleSoloUnwrappedContentHeight: CGFloat = 98
    nonisolated static let idleSoloWrappedContentHeight: CGFloat = 136
    nonisolated static let idleSplitContentHeight: CGFloat = 96
    nonisolated static let runningSoloContentHeight: CGFloat = 40

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var modeNoticeTimer: Task<Void, Never>?
    @State private var showingModeNotice: Bool = false
    @State private var modeSwitchPulse: Bool = false

    private var isCompact: Bool { layout.isSplit }
    private var isTight: Bool { layout.density == .tight }
    private var accent: Color { droplet.mode.accentColor }
    private var metrics: DroppyWidgetMetrics { layout.metrics }

    private var internalAnimation: Animation? {
        (reduceMotion || !layout.isInteractive) ? nil : DroppyAnimation.state
    }

    private var internalTransition: AnyTransition {
        (reduceMotion || !layout.isInteractive) ? .identity : DroppyTransition.compactContent
    }

    private func overlayTone(_ alpha: Double) -> Color {
        layout.usesAdaptiveForegrounds ? AdaptiveColors.overlayAuto(alpha) : Color.white.opacity(alpha)
    }

    private func primaryText(_ alpha: Double) -> Color {
        layout.usesAdaptiveForegrounds ? AdaptiveColors.primaryTextAuto.opacity(alpha) : Color.white.opacity(alpha)
    }

    var body: some View {
        Group {
            if isCompact {
                if droplet.isCleaning {
                    pairedRunningLayout
                        .id("paired-running")
                        .transition(internalTransition)
                } else {
                    compactLayout
                        .id("compact-idle")
                        .transition(internalTransition)
                }
            } else if droplet.isCleaning {
                runningLayout
                    .id("solo-running")
                    .transition(internalTransition)
            } else {
                soloLayout
                    .id("solo-idle")
                    .transition(internalTransition)
            }
        }
        .animation(internalAnimation, value: droplet.isCleaning)
        .onChange(of: droplet.isCleaning) { _, cleaning in
            if cleaning {
                modeNoticeTimer?.cancel()
                modeNoticeTimer = nil
                showingModeNotice = false
                modeSwitchPulse = false
            }
        }
        .onDisappear {
            modeNoticeTimer?.cancel()
            modeNoticeTimer = nil
            modeSwitchPulse = false
        }
    }

    // MARK: - Solo Slim Running HUD Layout

    private func wrappedRunningButtonMetrics(bandWidth: CGFloat) -> (diameter: CGFloat, iconSize: CGFloat, spacing: CGFloat, showsModeLabel: Bool) {
        let spacing: CGFloat = bandWidth < 96 ? 6 : 10
        let showsModeLabel = bandWidth >= 138
        let diameter: CGFloat = showsModeLabel ? 40 : max(24, min(40, floor((bandWidth - spacing) / 2)))
        let iconSize: CGFloat
        if diameter <= 28 {
            iconSize = 12
        } else if diameter <= 35 {
            iconSize = 15
        } else {
            iconSize = 17
        }
        return (diameter, iconSize, spacing, showsModeLabel)
    }

    private var runningLayout: some View {
        Group {
            if let wrap = layout.notchWrap {
                let rowMetrics = wrappedRunningButtonMetrics(bandWidth: wrap.bandWidth)
                ShelfWidgetNotchWrapRow(wrap) {
                    HStack(spacing: rowMetrics.spacing) {
                        stopCircleButton(diameter: rowMetrics.diameter, iconSize: rowMetrics.iconSize)
                        KeyWipeRunningModeBadge(
                            mode: droplet.mode,
                            diameter: rowMetrics.diameter,
                            iconSize: rowMetrics.iconSize,
                            showsName: rowMetrics.showsModeLabel,
                            usesAdaptiveForegrounds: layout.usesAdaptiveForegrounds
                        )
                    }
                    .frame(height: wrap.headerHeight, alignment: .leading)
                } trailing: {
                    runningReadout(timerFontSize: 30, noticeFontSize: 13)
                        .frame(height: wrap.headerHeight, alignment: .trailing)
                }
                .preference(key: ShelfWidgetHeaderPresenceKey.self, value: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                HStack(spacing: 10) {
                    stopCircleButton(diameter: 40, iconSize: 17)
                    KeyWipeRunningModeBadge(
                        mode: droplet.mode,
                        diameter: 40,
                        iconSize: 14,
                        showsName: true,
                        usesAdaptiveForegrounds: layout.usesAdaptiveForegrounds
                    )
                    Spacer(minLength: 8)
                    runningReadout(timerFontSize: 30, noticeFontSize: 13)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
    }

    // MARK: - Paired Running Layout (Center Row)

    private var pairedRunningLayout: some View {
        let diameter: CGFloat = isTight ? 30 : 34
        let iconSize: CGFloat = isTight ? 13 : 15
        let spacing: CGFloat = isTight ? 6 : 8
        let timeFontSize: CGFloat = isTight ? 19 : 24

        return HStack(spacing: spacing) {
            stopCircleButton(diameter: diameter, iconSize: iconSize)
            KeyWipeRunningModeBadge(
                mode: droplet.mode,
                diameter: diameter,
                iconSize: iconSize,
                showsName: false,
                usesAdaptiveForegrounds: layout.usesAdaptiveForegrounds
            )
            Spacer(minLength: 6)
            runningReadout(timerFontSize: timeFontSize, noticeFontSize: isTight ? 9.5 : 10.5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private func stopCircleButton(diameter: CGFloat, iconSize: CGFloat) -> some View {
        Button {
            withAnimation(internalAnimation) {
                droplet.stopCleaning()
            }
        } label: {
            Image(systemName: "stop.fill")
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(accent.opacity(0.30)))
                .contentShape(Circle())
        }
        .buttonStyle(KeyWipeTimerPressStyle())
        .help("Stop cleaning (\(droplet.unlockHintText))")
        .accessibilityLabel("Stop cleaning")
        .accessibilityHint(droplet.unlockHintText)
    }

    /// The running timer, or "Cleaning started" with the unlock hint for a
    /// moment when the host refused the HUD card (the shelf is open).
    private func runningReadout(timerFontSize: CGFloat, noticeFontSize: CGFloat) -> some View {
        ZStack(alignment: .trailing) {
            if droplet.inWidgetConfirmation == .started {
                confirmationNotice(
                    KeyWipeWidgetNotice(
                        title: "Cleaning started",
                        detail: droplet.unlockHintText,
                        compactDetail: "⎋ 5× to unlock"
                    ),
                    titleFontSize: noticeFontSize
                )
                .transition(internalTransition)
            } else {
                runningTimer(fontSize: timerFontSize)
                    .transition(internalTransition)
            }
        }
        .animation(internalAnimation, value: droplet.inWidgetConfirmation)
    }

    /// Title over a detail line. In a narrow band the detail falls back to
    /// its compact form, then to the title alone, rather than shrinking.
    private func confirmationNotice(_ notice: KeyWipeWidgetNotice, titleFontSize: CGFloat) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(notice.title)
                .font(.system(size: titleFontSize, weight: .semibold, design: .rounded))
                .foregroundStyle(notice.usesWarningTint ? Color.red : accent)
                .lineLimit(1)
                .minimumScaleFactor(0.55)
            ViewThatFits(in: .horizontal) {
                confirmationDetail(notice.detail, titleFontSize: titleFontSize)
                if let compactDetail = notice.compactDetail {
                    confirmationDetail(compactDetail, titleFontSize: titleFontSize)
                }
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .multilineTextAlignment(.trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(notice.title). \(notice.detail)")
    }

    private func confirmationDetail(_ text: String, titleFontSize: CGFloat) -> some View {
        Text(text)
            .font(.system(size: max(9, titleFontSize - 2.5), weight: .medium, design: .rounded))
            .foregroundStyle(primaryText(0.62))
            .lineLimit(1)
    }

    private func runningTimer(fontSize: CGFloat) -> some View {
        Text(formattedTime)
            .font(.system(size: fontSize, weight: .medium, design: .default))
            .monospacedDigit()
            .foregroundStyle(accent)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .multilineTextAlignment(.trailing)
            .padding(.trailing, -1.0)
            .contentTransition(reduceMotion || !layout.isInteractive ? .identity : .numericText(countsDown: true))
            .animation(internalAnimation, value: droplet.remainingSeconds)
    }

    // MARK: - Solo Idle Layout

    private var soloLayout: some View {
        Group {
            if let wrap = layout.notchWrap {
                VStack(spacing: 10) {
                    ShelfWidgetNotchWrapRow(wrap) {
                        wrappedModeControl
                            .frame(height: wrap.headerHeight, alignment: .leading)
                    } trailing: {
                        readoutView(
                            noticeFontSize: 13,
                            figureFontSize: 20,
                            trailingBearing: 0
                        )
                        .frame(height: wrap.headerHeight, alignment: .trailing)
                    }
                    .preference(key: ShelfWidgetHeaderPresenceKey.self, value: true)

                    durationScrubber(compact: false)

                    startCleaningPillButton(fillsWidth: true)
                }
                .frame(maxWidth: .infinity, alignment: .top)
            } else {
                VStack(spacing: 10) {
                    durationScrubber(compact: false)

                    HStack(spacing: 8) {
                        startCleaningPillButton(fillsWidth: false)
                        modeCycleCircleButton(diameter: 34, iconSize: 14.5)
                        Spacer(minLength: 8)
                        readoutView(
                            noticeFontSize: 13,
                            figureFontSize: 30,
                            trailingBearing: 0
                        )
                    }
                    .frame(height: 34)
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
    }

    private func startCleaningPillButton(fillsWidth: Bool) -> some View {
        Button {
            withAnimation(internalAnimation) {
                droplet.toggleCleaning()
            }
        } label: {
            KeyWipeStartPillLabel(
                title: "Start cleaning",
                accent: accent,
                fillsWidth: fillsWidth
            )
        }
        .buttonStyle(KeyWipeTimerPressStyle())
        .help("Start cleaning")
        .accessibilityLabel("Start cleaning")
    }

    private var wrappedModeControl: some View {
        Button {
            cycleMode()
        } label: {
            ViewThatFits(in: .horizontal) {
                KeyWipeWrappedModePill(
                    activeMode: droplet.mode,
                    accent: accent,
                    showsName: true,
                    pulseActive: modeSwitchPulse,
                    reduceMotion: reduceMotion,
                    usesAdaptiveForegrounds: layout.usesAdaptiveForegrounds
                )
                KeyWipeWrappedModePill(
                    activeMode: droplet.mode,
                    accent: accent,
                    showsName: false,
                    pulseActive: modeSwitchPulse,
                    reduceMotion: reduceMotion,
                    usesAdaptiveForegrounds: layout.usesAdaptiveForegrounds
                )
            }
        }
        .buttonStyle(KeyWipeTimerPressStyle())
        .disabled(droplet.isBusy)
        .opacity(droplet.isBusy ? 0.45 : 1.0)
        .help(droplet.isBusy ? "Stop cleaning before switching modes" : "Switch cleaning mode: \(droplet.mode.title)")
        .accessibilityLabel("Switch cleaning mode: \(droplet.mode.title)")
    }

    // MARK: - Compact / Paired Idle Layout (2 Rows)

    private var compactLayout: some View {
        let controlSize = metrics.controlSize
        let iconSize: CGFloat = isTight ? 11 : 12.5
        let figureFontSize: CGFloat = isTight ? 18 : 22
        let noticeFontSize: CGFloat = isTight ? 9.5 : 10.5

        return VStack(spacing: 8) {
            durationScrubber(compact: true)
                .frame(maxHeight: .infinity, alignment: .top)

            HStack(spacing: metrics.rowSpacing) {
                Button {
                    withAnimation(internalAnimation) {
                        droplet.toggleCleaning()
                    }
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: iconSize, weight: .semibold))
                        .foregroundStyle(accent)
                        .frame(width: controlSize, height: controlSize)
                        .background(Circle().fill(accent.opacity(0.30)))
                        .contentShape(Circle())
                }
                .buttonStyle(KeyWipeTimerPressStyle())
                .help("Start cleaning")
                .accessibilityLabel("Start cleaning")

                modeCycleCircleButton(diameter: controlSize, iconSize: iconSize)

                Spacer(minLength: 6)

                readoutView(
                    noticeFontSize: noticeFontSize,
                    figureFontSize: figureFontSize,
                    trailingBearing: metrics.readoutTrailingBearing
                )
            }
            .frame(height: metrics.controlRowHeight)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Shared Components & Helpers

    private func durationScrubber(compact: Bool) -> some View {
        TimerTapeScrubber(
            selectedMinutes: Binding(
                get: { droplet.selectedDuration },
                set: { droplet.updateSelectedDuration($0) }
            ),
            range: 1...30,
            accent: accent,
            compact: compact,
            infinityAtEnd: false,
            onDetent: { _ in
                droplet.playDetentFeedback()
            }
        )
        .allowsHitTesting(!droplet.isBusy && !layout.isPreview && layout.isInteractive)
    }

    /// "Mac unlocked" for a moment after a session, or why input could not
    /// be locked, when the host refused the HUD card (the shelf is open).
    /// A mode switch notice takes precedence.
    private var idleConfirmationNotice: KeyWipeWidgetNotice? {
        guard !showingModeNotice else { return nil }
        switch droplet.inWidgetConfirmation {
        case .finished(let completedNaturally):
            return KeyWipeWidgetNotice(
                title: "Mac unlocked",
                detail: completedNaturally ? "Cleaning finished" : "KeyWipe stopped"
            )
        case .inputLockFailed:
            return KeyWipeWidgetNotice(
                title: "Couldn't lock input",
                detail: "Check Accessibility in System Settings",
                compactDetail: "Check Accessibility",
                usesWarningTint: true
            )
        case .started, .none:
            return nil
        }
    }

    private func readoutView(noticeFontSize: CGFloat, figureFontSize: CGFloat, trailingBearing: CGFloat) -> some View {
        ZStack(alignment: .trailing) {
            if let notice = idleConfirmationNotice {
                confirmationNotice(notice, titleFontSize: noticeFontSize)
                    .transition(internalTransition)
            } else {
                Text(showingModeNotice ? droplet.mode.blockNoticeText : formattedTime)
                    .font(.system(
                        size: showingModeNotice ? noticeFontSize : figureFontSize,
                        weight: .semibold,
                        design: .rounded
                    ))
                    .monospacedDigit()
                    .foregroundStyle(accent)
                    .lineLimit(showingModeNotice ? 2 : 1)
                    .multilineTextAlignment(.trailing)
                    .minimumScaleFactor(0.55)
                    .padding(.trailing, showingModeNotice ? 0 : -trailingBearing)
                    .contentTransition(reduceMotion || !layout.isInteractive ? .identity : .numericText())
                    .transition(internalTransition)
            }
        }
        .animation(internalAnimation, value: droplet.inWidgetConfirmation)
    }

    private func modeCycleCircleButton(diameter: CGFloat, iconSize: CGFloat) -> some View {
        Button {
            cycleMode()
        } label: {
            Image(systemName: droplet.mode.icon)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(primaryText(0.74))
                .id(droplet.mode)
                .contentTransition(.opacity)
                .frame(width: diameter, height: diameter)
                .background(
                    Circle()
                        .fill(modeSwitchPulse ? accent.opacity(0.24) : overlayTone(0.15))
                )
                .overlay(
                    Circle()
                        .stroke(modeSwitchPulse ? accent.opacity(0.34) : .clear, lineWidth: 1)
                )
                .contentShape(Circle())
                .scaleEffect(modeSwitchPulse && !reduceMotion ? 1.06 : 1.0)
        }
        .buttonStyle(KeyWipeTimerPressStyle())
        .disabled(droplet.isBusy)
        .opacity(droplet.isBusy ? 0.45 : 1.0)
        .help(droplet.isBusy ? "Stop cleaning before switching modes" : "Switch cleaning mode: \(droplet.mode.title)")
        .accessibilityLabel("Switch cleaning mode: \(droplet.mode.title)")
    }

    private var formattedTime: String {
        let totalSeconds = droplet.isCleaning ? droplet.remainingSeconds : (droplet.selectedDuration * 60)
        let mins = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%d:%02d", mins, secs)
    }

    private func cycleMode() {
        guard !droplet.isBusy else { return }
        droplet.updateMode(droplet.mode.next)
        triggerModeNotice()
    }

    private func triggerModeNotice() {
        modeNoticeTimer?.cancel()
        withAnimation(reduceMotion || !layout.isInteractive ? .none : DroppyAnimation.pressSnap) {
            modeSwitchPulse = true
            showingModeNotice = true
        }
        modeNoticeTimer = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion || !layout.isInteractive ? .none : DroppyAnimation.pressSettle) {
                modeSwitchPulse = false
            }
            try? await Task.sleep(for: .milliseconds(1620))
            guard !Task.isCancelled else { return }
            withAnimation(internalAnimation) {
                showingModeNotice = false
            }
        }
    }
}

/// One in-widget confirmation: a title over a detail line, with an optional
/// shorter detail for narrow bands.
private struct KeyWipeWidgetNotice: Equatable {
    var title: String
    var detail: String
    var compactDetail: String? = nil
    var usesWarningTint: Bool = false
}

// MARK: - Stay Awake Timer Control Helpers

private struct KeyWipeTimerPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1.0)
            .animation(DroppyAnimation.hoverQuick, value: configuration.isPressed)
    }
}

private struct KeyWipeStartPillLabel: View {
    let title: String
    let accent: Color
    let fillsWidth: Bool

    var body: some View {
        Text(title)
            .font(.system(size: 15, weight: .semibold, design: .rounded))
            .foregroundStyle(accent)
            .lineLimit(1)
            .padding(.horizontal, 16)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .frame(height: 34)
            .background(Capsule(style: .continuous).fill(accent.opacity(0.22)))
            .contentShape(Capsule(style: .continuous))
    }
}

private struct KeyWipeRunningModeBadge: View {
    private static let capsuleWidth: CGFloat = 88

    let mode: CleaningMode
    let diameter: CGFloat
    let iconSize: CGFloat
    let showsName: Bool
    let usesAdaptiveForegrounds: Bool

    private func overlayTone(_ alpha: Double) -> Color {
        usesAdaptiveForegrounds ? AdaptiveColors.overlayAuto(alpha) : Color.white.opacity(alpha)
    }

    private func primaryText(_ alpha: Double) -> Color {
        usesAdaptiveForegrounds ? AdaptiveColors.primaryTextAuto.opacity(alpha) : Color.white.opacity(alpha)
    }

    var body: some View {
        Group {
            if showsName {
                HStack(spacing: 5) {
                    Image(systemName: mode.icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(primaryText(0.74))
                    Text(mode.shortTitle)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(primaryText(0.76))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .padding(.horizontal, 10)
                .frame(width: Self.capsuleWidth, height: diameter)
                .background(Capsule(style: .continuous).fill(overlayTone(0.15)))
            } else {
                Image(systemName: mode.icon)
                    .font(.system(size: iconSize, weight: .semibold))
                    .foregroundStyle(primaryText(0.74))
                    .frame(width: diameter, height: diameter)
                    .background(Circle().fill(overlayTone(0.15)))
            }
        }
        .help("Cleaning mode: \(mode.title)")
        .accessibilityLabel("Cleaning mode: \(mode.title)")
    }
}

private struct KeyWipeWrappedModePill: View {
    let activeMode: CleaningMode
    let accent: Color
    let showsName: Bool
    let pulseActive: Bool
    let reduceMotion: Bool
    let usesAdaptiveForegrounds: Bool

    private func overlayTone(_ alpha: Double) -> Color {
        usesAdaptiveForegrounds ? AdaptiveColors.overlayAuto(alpha) : Color.white.opacity(alpha)
    }

    private func primaryText(_ alpha: Double) -> Color {
        usesAdaptiveForegrounds ? AdaptiveColors.primaryTextAuto.opacity(alpha) : Color.white.opacity(alpha)
    }

    var body: some View {
        Group {
            if showsName {
                ZStack {
                    ForEach(CleaningMode.allCases) { mode in
                        rowContent(mode: mode, animated: false)
                            .hidden()
                            .accessibilityHidden(true)
                    }
                    rowContent(mode: activeMode, animated: true)
                }
            } else {
                glyphView(mode: activeMode, animated: true)
            }
        }
        .padding(.leading, showsName ? 6 : 0)
        .padding(.trailing, showsName ? 10 : 0)
        .frame(minWidth: 28)
        .frame(height: 28)
        .background(
            Capsule(style: .continuous)
                .fill(pulseActive ? accent.opacity(0.24) : overlayTone(0.15))
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(pulseActive ? accent.opacity(0.34) : .clear, lineWidth: 1)
        )
        .contentShape(Capsule(style: .continuous))
        .scaleEffect(pulseActive && !reduceMotion ? 1.06 : 1.0)
    }

    private func rowContent(mode: CleaningMode, animated: Bool) -> some View {
        HStack(spacing: 5) {
            glyphView(mode: mode, animated: animated)
            labelView(mode.shortTitle, animated: animated)
        }
    }

    @ViewBuilder
    private func glyphView(mode: CleaningMode, animated: Bool) -> some View {
        let base = Image(systemName: mode.icon)
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(primaryText(0.74))
            .frame(width: 21.5, height: 21.5)
        if animated {
            base.id(mode).contentTransition(.opacity)
        } else {
            base
        }
    }

    @ViewBuilder
    private func labelView(_ label: String, animated: Bool) -> some View {
        let base = Text(label)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(primaryText(0.76))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
        if animated {
            base.id(label).contentTransition(.opacity)
        } else {
            base
        }
    }
}
