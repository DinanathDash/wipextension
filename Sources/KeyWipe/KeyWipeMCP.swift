//
//  KeyWipeMCP.swift
//  KeyWipe
//

@_weakLinked import DroppyKit
import Foundation

extension KeyWipeDroplet: MCPToolProviding {
    public var mcpTools: [DropletMCPTool] {
        [
            DropletMCPTool(
                name: "start_cleaning",
                title: "Start cleaning",
                summary: "Locks keyboard input, trackpad gestures, and optionally dims displays to clean the Mac. Takes duration in minutes (1 to 30), mode ('keyboard', 'display', or 'both'), and include_trackpad (boolean).",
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
                summary: "Returns the current state of KeyWipe including whether cleaning is active, remaining seconds, selected mode, and trackpad lock state."
            )
        ]
    }

    public func performMCPTool(named name: String, argumentsJSON: String) async throws -> String {
        switch name {
        case "start_cleaning":
            if self.isBusy {
                let result: [String: Any] = [
                    "status": self.isCleaning ? "already_cleaning" : "already_starting",
                    "is_cleaning": self.isCleaning,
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
                self.updateSelectedDuration(duration)
            }
            if let modeRaw = args?.mode, let parsedMode = CleaningMode(rawValue: modeRaw) {
                self.updateMode(parsedMode)
            }
            if let trackpad = args?.include_trackpad {
                self.updateIncludeTrackpad(trackpad)
            }

            await self.startCleaningAndWait(isInteractive: false)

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
                domain: "KeyWipeMCP",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "Unknown MCP tool named '\(name)'."]
            )
        }
    }
}
