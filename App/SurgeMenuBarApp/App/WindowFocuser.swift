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

    private struct HerdrAgentListResponse: Decodable {
        let result: HerdrAgentListResult?
    }

    private struct HerdrAgentListResult: Decodable {
        let agents: [HerdrAgent]?
    }

    private struct HerdrAgent: Decodable {
        let paneID: String?
        let workspaceID: String?
        let cwd: String?
        let foregroundCwd: String?
        let agent: String?
        let focused: Bool?

        enum CodingKeys: String, CodingKey {
            case paneID = "pane_id"
            case workspaceID = "workspace_id"
            case cwd
            case foregroundCwd = "foreground_cwd"
            case agent
            case focused
        }
    }

    private struct ProcessOutput: Sendable {
        let status: Int32
        let data: Data
    }

    @discardableResult
    static func focus(harness: HarnessIdentity.Kind?, projectPath: String) async -> Bool {
        if await focusHerdr(harness: harness, projectPath: projectPath) {
            return true
        }

        let runningApps = NSWorkspace.shared.runningApplications
        if harness == .antigravity {
            let antigravityApps = userFacingApps(in: runningApps).filter { matches($0, query: "antigravity") }
            for app in antigravityApps {
                if await activate(app) {
                    return true
                }
            }
        }

        let terminals = terminalCandidates(in: runningApps)
        if !terminals.isEmpty, await focusTerminal(terminals) {
            return true
        }

        guard !projectPath.isEmpty, FileManager.default.fileExists(atPath: projectPath) else {
            return false
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: projectPath)])
        return true
    }

    private static func focusHerdr(harness: HarnessIdentity.Kind?, projectPath: String) async -> Bool {
        guard let executable = herdrExecutable() else { return false }
        guard let listed = await run(executable, arguments: ["agent", "list"]),
            listed.status == 0,
            let response = try? JSONDecoder().decode(HerdrAgentListResponse.self, from: listed.data),
            let agents = response.result?.agents,
            !agents.isEmpty
        else { return false }

        let target = normalizedPath(projectPath)
        guard !target.isEmpty else { return false }
        let matching = agents.filter { agent in
            [agent.cwd, agent.foregroundCwd].compactMap { $0 }.contains { normalizedPath($0) == target }
        }
        guard let selected = selectHerdrAgent(matching, harness: harness) else { return false }

        if let paneID = selected.paneID, !paneID.isEmpty,
            let result = await run(executable, arguments: ["agent", "focus", paneID]),
            result.status == 0
        {
            return true
        }
        if let workspaceID = selected.workspaceID, !workspaceID.isEmpty,
            let result = await run(executable, arguments: ["workspace", "focus", workspaceID]),
            result.status == 0
        {
            return true
        }
        return false
    }

    private static func selectHerdrAgent(_ candidates: [HerdrAgent], harness: HarnessIdentity.Kind?) -> HerdrAgent? {
        let names = herdrAgentNames(for: harness)
        guard !names.isEmpty else { return nil }
        let eligible = candidates.filter { agent in
            guard let kind = agent.agent?.lowercased() else { return false }
            return names.contains(kind)
        }
        guard !eligible.isEmpty else { return nil }
        if eligible.count == 1 { return eligible[0] }
        return eligible.first(where: { $0.focused == true }) ?? eligible[0]
    }

    private static func herdrAgentNames(for harness: HarnessIdentity.Kind?) -> Set<String> {
        guard let harness else { return [] }
        switch harness {
        case .claudeCode: return ["claude", "claude-code", "claudecode"]
        case .piAgent: return ["pi"]
        case .codex: return ["codex"]
        case .antigravity: return ["antigravity"]
        case .opencode: return ["opencode"]
        case .generic: return []
        }
    }

    private static func userFacingApps(in runningApps: [NSRunningApplication]) -> [NSRunningApplication] {
        runningApps.filter { !$0.isTerminated && $0.activationPolicy == .regular }
    }

    private static func terminalCandidates(in runningApps: [NSRunningApplication]) -> [NSRunningApplication] {
        let apps = userFacingApps(in: runningApps)
        var result: [NSRunningApplication] = []
        var seen: Set<pid_t> = []
        for candidate in terminalAndIDEPriority {
            for app in apps where matches(app, query: candidate) {
                if seen.insert(app.processIdentifier).inserted {
                    result.append(app)
                }
            }
        }
        return result
    }

    private static func focusTerminal(_ terminals: [NSRunningApplication]) async -> Bool {
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let preferred = terminals.first { $0.processIdentifier == frontmostPID } ?? terminals[0]
        var ordered = [preferred]
        ordered.append(contentsOf: terminals.filter { $0.processIdentifier != preferred.processIdentifier })
        for app in ordered {
            if await activate(app) {
                return true
            }
        }
        return false
    }

    private static func activate(_ app: NSRunningApplication) async -> Bool {
        guard !app.isTerminated else { return false }
        if isActive(app) {
            return true
        }
        NSApplication.shared.yieldActivation(to: app)
        if let url = app.bundleURL {
            _ = await openApplication(at: url)
        }
        if await waitUntilActive(app) {
            return true
        }
        let activated = app.activate(from: NSRunningApplication.current, options: [.activateAllWindows])
        if activated, await waitUntilActive(app) {
            return true
        }
        return await waitUntilActive(app)
    }

    private static func openApplication(at url: URL) async -> Bool {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        configuration.promptsUserIfNeeded = false
        configuration.addsToRecentItems = false
        return await withCheckedContinuation { continuation in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
                continuation.resume(returning: error == nil)
            }
        }
    }

    private static func isActive(_ app: NSRunningApplication) -> Bool {
        app.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    private static func waitUntilActive(_ app: NSRunningApplication) async -> Bool {
        for attempt in 0..<20 {
            if isActive(app) {
                return true
            }
            if attempt < 19 {
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
        return false
    }

    private static func herdrExecutable() -> String? {
        var directories: [String] = []
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            directories.append(contentsOf: path.split(separator: ":").map(String.init))
        }
        directories.append(contentsOf: ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"])
        for directory in directories {
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent("herdr").path
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private static func run(_ executable: String, arguments: [String]) async -> ProcessOutput? {
        guard FileManager.default.isExecutableFile(atPath: executable) else { return nil }
        return await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let output = Pipe()
            process.standardOutput = output
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                return nil
            }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return ProcessOutput(status: process.terminationStatus, data: data)
        }.value
    }

    private static func normalizedPath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return URL(fileURLWithPath: trimmed).standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func matches(_ app: NSRunningApplication, query: String) -> Bool {
        guard !app.isTerminated, app.activationPolicy == .regular else { return false }
        if let name = app.localizedName, name.caseInsensitiveCompare(query) == .orderedSame {
            return true
        }
        if let bundleID = app.bundleIdentifier?.lowercased() {
            let normalized = query.lowercased()
            if bundleID == normalized || bundleID.hasSuffix(".\(normalized)") {
                return true
            }
        }
        return false
    }
}
