//
//  WipextensionWidget.swift
//  Wipextension
//
//

import AppKit
@_weakLinked import DroppyKit
import SwiftUI

/// Shelf widget for Wipextension conforming to DroppyKit guidelines.
struct WipextensionWidget: View {
    @ObservedObject var droplet: WipextensionDroplet
    let context: ShelfWidgetContext

    nonisolated static let idleSoloContentHeight: CGFloat = 108
    nonisolated static let idleSplitContentHeight: CGFloat = 96
    nonisolated static let runningSoloContentHeight: CGFloat = 40

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var modeNoticeTimer: Task<Void, Never>?
    @State private var showingModeNotice: Bool = false

    private var isCompact: Bool { context.isCompact }
    private var accent: Color { droplet.mode.accentColor }
    private var metrics: DroppyWidgetMetrics { context.layout.metrics }

    private var internalAnimation: Animation? {
        (reduceMotion || context.isShelfTransitioning) ? nil : DroppyAnimation.state
    }

    private var internalTransition: AnyTransition {
        (reduceMotion || context.isShelfTransitioning) ? .identity : DroppyTransition.compactContent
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
        .padding(context.contentInsets)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: droplet.isCleaning ? .center : .topLeading)
        .allowsHitTesting(!context.isShelfTransitioning)
        .onChange(of: droplet.isCleaning) { _, cleaning in
            if cleaning {
                modeNoticeTimer?.cancel()
                modeNoticeTimer = nil
                showingModeNotice = false
            }
        }
        .onDisappear {
            modeNoticeTimer?.cancel()
            modeNoticeTimer = nil
        }
    }

    // MARK: - Solo Slim Running HUD Layout

    private var runningLayout: some View {
        Group {
            if let wrap = context.notchWrap {
                let buttonSize = DroppyWashSize.wrapped
                VStack(alignment: .leading, spacing: DroppySpacing.xs) {
                    ShelfWidgetNotchWrapRow(wrap) {
                        runningControls(diameter: buttonSize, spacing: DroppySpacing.sm)
                    } trailing: {
                        runningTimer(fontSize: 32)
                    }

                    unlockHintLabel
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                let buttonSize = context.washControlSize
                HStack(spacing: DroppySpacing.sm) {
                    runningControls(diameter: buttonSize, spacing: DroppySpacing.sm)

                    unlockHintLabel

                    Spacer(minLength: DroppySpacing.xs)

                    runningTimer(fontSize: 32)
                }
                .frame(height: buttonSize)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var unlockHintLabel: some View {
        Text(droplet.unlockHintText)
            .font(.system(size: metrics.captionTextSize, weight: .medium))
            .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
            .lineLimit(1)
            .truncationMode(.tail)
            .minimumScaleFactor(0.75)
    }

    // MARK: - Paired Running Layout (Center Row)

    private var pairedRunningLayout: some View {
        let isTight = metrics.density == .tight
        let buttonSize = isTight ? DroppyWashSize.paired : DroppyWashSize.solo
        let timerSize: CGFloat = isTight ? metrics.figureTextSize + 4 : 28

        return VStack(spacing: 0) {
            Spacer(minLength: 0)

            HStack(spacing: DroppySpacing.xs) {
                runningControls(diameter: buttonSize, spacing: metrics.controlSpacing)

                Spacer(minLength: DroppySpacing.xs)

                runningTimer(fontSize: timerSize)
            }
            .frame(height: buttonSize)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private func runningControls(diameter: CGFloat, spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            Button {
                withAnimation(internalAnimation) {
                    droplet.stopCleaning()
                }
            } label: {
                Image(systemName: "stop.fill")
            }
            .buttonStyle(
                DroppyWashCircleButtonStyle(
                    diameter: diameter,
                    tone: .accent(accent),
                    usesAdaptiveForegrounds: context.usesAdaptiveForegrounds
                )
            )
            .help("Stop cleaning and unlock")
            .accessibilityLabel("Stop cleaning")

            Image(systemName: droplet.mode.icon)
                .droppyWashCircle(
                    diameter: diameter,
                    tone: .neutral,
                    usesAdaptiveForegrounds: context.usesAdaptiveForegrounds
                )
                .opacity(0.75)
                .help("Cleaning mode: \(droplet.mode.title)")
                .accessibilityLabel("Cleaning mode: \(droplet.mode.title)")
        }
    }

    private func runningTimer(fontSize: CGFloat) -> some View {
        Text(formattedTime)
            .font(.system(size: fontSize, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .contentTransition(.numericText(countsDown: true))
            .animation(internalAnimation, value: droplet.remainingSeconds)
            .foregroundStyle(accent)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }

    // MARK: - Solo Idle Layout

    private var soloLayout: some View {
        let primaryButtonHeight: CGFloat = DroppyWashSize.solo
        return VStack(spacing: 0) {
            // Minute Tape Scrubber (1 - 30 minutes)
            durationScrubber(compact: false)

            Spacer(minLength: 0)

            // Bottom Controls & Readout
            HStack(spacing: DroppySpacing.sm) {
                Button {
                    withAnimation(internalAnimation) {
                        droplet.toggleCleaning()
                    }
                } label: {
                    Text(droplet.isCleaning ? "Stop cleaning" : "Start cleaning")
                }
                .buttonStyle(
                    DroppyWashPillButtonStyle(
                        height: primaryButtonHeight,
                        tone: .accent(accent),
                        usesAdaptiveForegrounds: context.usesAdaptiveForegrounds
                    )
                )

                modeCycleButton(diameter: primaryButtonHeight)

                Spacer(minLength: DroppySpacing.xs)

                readoutView(
                    noticeFontSize: metrics.titleTextSize - 1,
                    figureFontSize: 28
                )
            }
            .frame(height: primaryButtonHeight)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Compact / Paired Idle Layout (2 Rows)

    private var compactLayout: some View {
        let controlSize = metrics.controlSize
        return VStack(spacing: 0) {
            // Row 1: Compact Minute Tape Scrubber
            durationScrubber(compact: true)

            Spacer(minLength: DroppySpacing.xs)

            // Row 2: Leading Start/Stop + Mode circles, Trailing Timer / Notice readout
            HStack(spacing: DroppySpacing.xs) {
                HStack(spacing: metrics.controlSpacing) {
                    Button {
                        withAnimation(internalAnimation) {
                            droplet.toggleCleaning()
                        }
                    } label: {
                        Image(systemName: droplet.isCleaning ? "stop.fill" : "play.fill")
                    }
                    .buttonStyle(
                        DroppyWashCircleButtonStyle(
                            diameter: controlSize,
                            tone: .accent(accent),
                            usesAdaptiveForegrounds: context.usesAdaptiveForegrounds
                        )
                    )
                    .help(droplet.isCleaning ? "Stop cleaning" : "Start cleaning")
                    .accessibilityLabel(droplet.isCleaning ? "Stop cleaning" : "Start cleaning")

                    modeCycleButton(diameter: controlSize)
                }

                Spacer(minLength: DroppySpacing.xs)

                readoutView(
                    noticeFontSize: metrics.secondaryTextSize,
                    figureFontSize: metrics.figureTextSize
                )
            }
            .frame(height: metrics.controlRowHeight)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Shared Components & Helpers

    private func durationScrubber(compact: Bool) -> some View {
        TimerTapeScrubber(
            selectedMinutes: Binding(
                get: {
                    if droplet.isCleaning {
                        return max(1, Int(ceil(Double(droplet.remainingSeconds) / 60.0)))
                    }
                    return droplet.selectedDuration
                },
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
        .allowsHitTesting(!droplet.isCleaning && !context.isPreview && !context.isShelfTransitioning)
        .opacity(droplet.isCleaning ? 0.55 : 1.0)
    }

    private func readoutView(noticeFontSize: CGFloat, figureFontSize: CGFloat) -> some View {
        Text(showingModeNotice ? droplet.mode.blockNoticeText : formattedTime)
            .font(.system(
                size: showingModeNotice ? noticeFontSize : figureFontSize,
                weight: .semibold,
                design: showingModeNotice ? .default : .rounded
            ))
            .monospacedDigit()
            .contentTransition(.numericText(countsDown: droplet.isCleaning))
            .animation(droplet.isCleaning ? internalAnimation : nil, value: droplet.remainingSeconds)
            .foregroundStyle(accent)
            .lineLimit(showingModeNotice ? 2 : 1)
            .multilineTextAlignment(.trailing)
            .minimumScaleFactor(0.55)
    }

    private func modeCycleButton(diameter: CGFloat) -> some View {
        Button {
            cycleMode()
        } label: {
            Image(systemName: droplet.mode.icon)
        }
        .buttonStyle(
            DroppyWashCircleButtonStyle(
                diameter: diameter,
                tone: .neutral,
                usesAdaptiveForegrounds: context.usesAdaptiveForegrounds
            )
        )
        .disabled(droplet.isCleaning)
        .opacity(droplet.isCleaning ? 0.45 : 1.0)
        .help(droplet.isCleaning ? "Stop cleaning before switching modes" : "Switch cleaning mode: \(droplet.mode.title)")
        .accessibilityLabel("Switch cleaning mode")
    }

    private var formattedTime: String {
        let totalSeconds = droplet.isCleaning ? droplet.remainingSeconds : (droplet.selectedDuration * 60)
        let mins = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%d:%02d", mins, secs)
    }

    private func cycleMode() {
        guard !droplet.isCleaning else { return }
        withAnimation(internalAnimation) {
            droplet.updateMode(droplet.mode.next)
            triggerModeNotice()
        }
    }

    private func triggerModeNotice() {
        modeNoticeTimer?.cancel()
        withAnimation(internalAnimation) {
            showingModeNotice = true
        }
        modeNoticeTimer = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1800))
            guard !Task.isCancelled else { return }
            withAnimation(internalAnimation) {
                showingModeNotice = false
            }
        }
    }
}
