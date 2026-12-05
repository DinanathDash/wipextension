//
//  KeyWipeSettingsView.swift
//  KeyWipe
//

import AppKit
@_weakLinked import DroppyKit
import SwiftUI

/// Settings pane for KeyWipe conforming to DroppyKit guidelines.
struct KeyWipeSettingsView: View {
    @ObservedObject var droplet: KeyWipeDroplet
    @State private var currentShortcut: DropletKeyboardShortcut?

    private var modeBinding: Binding<CleaningMode> {
        Binding(
            get: { droplet.mode },
            set: { droplet.updateMode($0) }
        )
    }

    private var includeTrackpadBinding: Binding<Bool> {
        Binding(
            get: { droplet.includeTrackpad },
            set: { droplet.updateIncludeTrackpad($0) }
        )
    }

    private var durationOptions: [Int] {
        let presets = [1, 2, 5, 10, 15, 20, 30]
        let current = droplet.selectedDuration
        if !presets.contains(current) {
            return (presets + [current]).sorted()
        }
        return presets
    }

    private var defaultDurationBinding: Binding<Int> {
        Binding(
            get: { droplet.selectedDuration },
            set: { droplet.updateSelectedDuration($0) }
        )
    }

    var body: some View {
        DropletSettingsPane {
            // Main Settings Section: Target, Input, Timer, Shortcuts
            DropletSettingsSection {
                settingsSectionHeader("Settings")
            } content: {
                DropletSettingsCard {
                settingsUnifiedPickerRow(
                    title: "Cleaning target",
                    subtitle: "Choose what to clean when cleaning starts.",
                    options: CleaningMode.allCases,
                    groupPosition: .top,
                    isSelected: { $0 == modeBinding.wrappedValue },
                    action: { modeBinding.wrappedValue = $0 }
                ) { modeOption, isSelected, isEnabled in
                    settingsUnifiedSegmentLabel(
                        icon: modeOption.icon,
                        title: modeOption.title,
                        isSelected: isSelected,
                        isEnabled: isEnabled
                    )
                }
                .disabled(droplet.isBusy)

                DropletToggleRow(
                    title: "Clean trackpad",
                    subtitle: "Lock the built-in trackpad along with the keyboard. External mice remain active.",
                    isOn: includeTrackpadBinding
                )
                .disabled(droplet.isBusy || !droplet.mode.locksKeyboard)

                settingsUnifiedPickerRow(
                    title: "Default timer duration",
                    subtitle: "Default duration (1 to 30 minutes) used for sessions and global shortcuts.",
                    options: durationOptions,
                    groupPosition: .middle,
                    isSelected: { $0 == defaultDurationBinding.wrappedValue },
                    action: { defaultDurationBinding.wrappedValue = $0 }
                ) { minutes, isSelected, isEnabled in
                    settingsUnifiedSegmentLabel(
                        icon: "clock.fill",
                        title: minutes == 1 ? "1 minute" : "\(minutes) minutes",
                        isSelected: isSelected,
                        isEnabled: isEnabled
                    )
                }

                DropletControlRow(title: "Keyboard shortcuts", infoTip: "Every shortcut lives on the Shortcuts page.") {
                    Button {
                        droplet.openShortcuts()
                    } label: {
                        HStack(spacing: 6) {
                            Text(currentShortcut?.displayString ?? "Set up")
                                .foregroundStyle(.secondary)
                                .lineLimit(1)

                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.bordered)
                    .onAppear {
                        currentShortcut = droplet.currentShortcut()
                    }
                    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                        currentShortcut = droplet.currentShortcut()
                    }
                }

                DropletControlRow(
                    title: "Emergency unlock",
                    infoTip: "Always works during a cleaning session, even if your custom shortcut is cleared."
                ) {
                    Text("Press ⎋ 5 times")
                        .foregroundStyle(.secondary)
                }
            }
        }

            // Credits Section
            DropletSettingsSection {
                settingsSectionHeader("Credits")
            } content: {
                DropletSettingsCard {
                    DropletControlRow(
                        title: String(localized: "Based on Stay Awake by Jordy Spruit"),
                        infoTip: String(localized: "KeyWipe adapts the minute tape design language from Droppy's Stay Awake with permission from Jordy Spruit.")
                    ) {
                        Button(String(localized: "Acknowledgements")) {
                            droplet.openAcknowledgements()
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
    }
}
