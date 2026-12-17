import AppKit
import Foundation
import SurgeCore

/// Brings the app or terminal window running an agent to the front.
@MainActor
enum WindowFocuser {
    private static let terminalAndIDEPriority = [
        "Ghostty",
        "iTerm2",
        "Warp",
        "WezTerm",
        "kitty",
        "Alacritty",
        "Cursor",
        "Visual Studio Code",
        "Zed",
        "Terminal",
    ]

    @discardableResult
    static func focus(harness: HarnessIdentity.Kind?, projectPath: String) -> Bool {
        let runningApps = NSWorkspace.shared.runningApplications

        switch harness {
        case .antigravity:
            if let app = runningApps.first(where: { matches($0, query: "antigravity") }) {
                return app.activate()
            }
        case .claudeCode, .codex, .piAgent, .opencode, .generic, nil:
            for candidate in terminalAndIDEPriority {
                if let app = runningApps.first(where: { matches($0, query: candidate) }) {
                    return app.activate()
                }
            }
        }

        guard FileManager.default.fileExists(atPath: projectPath) else {
            return false
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: projectPath)])
        return true
    }

    private static func matches(_ app: NSRunningApplication, query: String) -> Bool {
        if let name = app.localizedName, name.localizedCaseInsensitiveContains(query) {
            return true
        }
        if let bundleID = app.bundleIdentifier, bundleID.localizedCaseInsensitiveContains(query) {
            return true
        }
        return false
    }
}
