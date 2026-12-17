import AppKit
import CoreGraphics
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
            if let app = runningApps.first(where: { matches($0, query: "antigravity") }), activate(app) {
                return true
            }
        case .claudeCode, .codex, .piAgent, .opencode, .generic, nil:
            break
        }

        if focusTerminal(harness: harness, projectPath: projectPath, runningApps: runningApps) {
            return true
        }

        guard !projectPath.isEmpty, FileManager.default.fileExists(atPath: projectPath) else {
            return false
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: projectPath)])
        return true
    }

    /// Jumps to a terminal or editor window for this project. A window whose title names the
    /// project folder wins; with several terminals open and no title match, guessing would land
    /// on the wrong window, so the caller falls back to revealing the project folder instead.
    /// A single running terminal is unambiguous and is activated directly.
    private static func focusTerminal(
        harness: HarnessIdentity.Kind?,
        projectPath: String,
        runningApps: [NSRunningApplication]
    ) -> Bool {
        let terminals = terminalAndIDEPriority.compactMap { candidate in
            runningApps.first(where: { matches($0, query: candidate) })
        }
        guard !terminals.isEmpty else { return false }

        let projectName = URL(fileURLWithPath: projectPath).lastPathComponent
        let titled = terminals.first { app in
            windowTitles(for: app).contains { $0.localizedCaseInsensitiveContains(projectName) }
        }
        if !projectName.isEmpty, let app = titled {
            return activate(app)
        }
        if terminals.count == 1 {
            return activate(terminals[0])
        }
        _ = harness
        return false
    }

    /// Brings a running app to the foreground from an accessory menu bar app. LaunchServices
    /// activates the existing instance without spawning another, and the cooperative yield lets
    /// macOS hand activation over cleanly.
    private static func activate(_ app: NSRunningApplication) -> Bool {
        if let url = app.bundleURL {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.createsNewApplicationInstance = false
            configuration.promptsUserIfNeeded = false
            configuration.addsToRecentItems = false
            NSWorkspace.shared.openApplication(at: url, configuration: configuration, completionHandler: nil)
        }
        NSApplication.shared.yieldActivation(to: app)
        return app.activate(from: NSRunningApplication.current, options: [.activateAllWindows])
    }

    private static func windowTitles(for app: NSRunningApplication) -> [String] {
        let ownerPID = app.processIdentifier
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return windows.compactMap { window in
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid == ownerPID else { return nil }
            return window[kCGWindowName as String] as? String
        }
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
