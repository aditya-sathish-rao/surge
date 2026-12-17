import AppKit
import SurgeCore
import SurgeStateStore
import SurgeUI
import SwiftUI

/// The Agents tab: workspace chips, the agent tree with expandable rows, then balances.
struct AgentsTab: View {
    let model: AppModel
    @Binding var filter: WorkspaceFilter
    @Binding var expandedAgentID: String?
    @State private var collapsedWorkspaces: Set<UUID> = []
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    private var workspaces: [WorkspaceRow] {
        let rows = model.storeModel.workspaces
        guard case .workspace(let id) = filter else { return rows }
        return rows.filter { $0.id == id }
    }

    var body: some View {
        VStack(spacing: SurgeSpacing.cardGap) {
            if model.storeModel.workspaces.isEmpty {
                EmptyAgentsCard(settings: model.settings)
            } else {
                treeCard
            }
            if !model.balances.isEmpty {
                BalancesCard(balances: model.balances, now: model.now)
            }
        }
    }

    private var treeCard: some View {
        SurgeCard {
            VStack(alignment: .leading, spacing: SurgeSpacing.space2) {
                WorkspaceChips(workspaces: model.workspaces, selection: $filter)
                ForEach(workspaces) { row in
                    workspaceSection(row)
                }
            }
        }
    }

    private func workspaceSection(_ row: WorkspaceRow) -> some View {
        let workspace = row.workspace
        let isCollapsed = collapsedWorkspaces.contains(workspace.id)
        return VStack(alignment: .leading, spacing: SurgeSpacing.space1) {
            workspaceHeader(row)
            AgentRowItem(
                model: model,
                workspace: workspace,
                agent: workspace.orchestrator,
                isSubAgent: false,
                expandedAgentID: $expandedAgentID
            )
            if !workspace.workers.isEmpty {
                workersToggle(workspace: workspace, isCollapsed: isCollapsed)
                if !isCollapsed {
                    ForEach(workspace.workers) { worker in
                        AgentRowItem(
                            model: model,
                            workspace: workspace,
                            agent: worker,
                            isSubAgent: true,
                            expandedAgentID: $expandedAgentID
                        )
                        .padding(.bottom, SurgeSpacing.space1)
                    }
                }
            }
        }
        .padding(.top, SurgeSpacing.space1)
        .animation(systemReduceMotion ? nil : .easeInOut(duration: 0.15), value: isCollapsed)
    }

    private func workersToggle(workspace: WorkspaceSession, isCollapsed: Bool) -> some View {
        let count = workspace.workers.count
        let label = count == 1 ? "1 worker" : "\(count) workers"
        return Button {
            if isCollapsed {
                collapsedWorkspaces.remove(workspace.id)
            } else {
                collapsedWorkspaces.insert(workspace.id)
            }
        } label: {
            HStack(spacing: SurgeSpacing.space1) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(SurgeTypography.label)
                Text(label)
                    .font(SurgeTypography.label)
                    .monospacedDigit()
            }
            .foregroundStyle(SurgeInk.tertiary(for: colorScheme, contrast: systemContrast))
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isCollapsed ? "Show \(label)" : "Hide \(label)")
    }

    private func workspaceHeader(_ row: WorkspaceRow) -> some View {
        let workspace = row.workspace
        return VStack(alignment: .leading, spacing: SurgeSpacing.space1) {
            HStack(spacing: SurgeSpacing.space2) {
                Text(workspace.name)
                    .font(SurgeTypography.title)
                    .foregroundStyle(SurgeInk.primary(for: colorScheme))
                    .lineLimit(1)
                if row.attentionCount > 0 {
                    HStack(spacing: SurgeSpacing.space1) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text("\(row.attentionCount)")
                            .monospacedDigit()
                    }
                    .font(SurgeTypography.label)
                    .foregroundStyle(SurgeColors.caution)
                }
                Spacer(minLength: SurgeSpacing.space2)
                Text(SurgeFormatting.spend(workspace.spendFigure))
                    .font(SurgeTypography.meta)
                    .foregroundStyle(SurgeInk.secondary(for: colorScheme, contrast: systemContrast))
                    .monospacedDigit()
            }
            Text(workspaceSummary(for: workspace))
                .font(SurgeTypography.meta)
                .foregroundStyle(SurgeInk.tertiary(for: colorScheme, contrast: systemContrast))
                .monospacedDigit()
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(workspaceAccessibilityLabel(workspace: workspace, attention: row.attentionCount))
    }

    private func workspaceSummary(for workspace: WorkspaceSession) -> String {
        let agents = [workspace.orchestrator] + workspace.workers
        let countText = agents.count == 1 ? "1 agent" : "\(agents.count) agents"

        var orderedModels: [String] = []
        var modelCounts: [String: Int] = [:]
        for agent in agents {
            let name = AgentRowPresentation.displayName(forModel: agent.modelName)
            if modelCounts[name] == nil {
                orderedModels.append(name)
            }
            modelCounts[name, default: 0] += 1
        }
        let visibleModels = orderedModels.prefix(2).map { name -> String in
            let count = modelCounts[name] ?? 1
            return count > 1 ? "\(count)× \(name)" : name
        }
        var modelsText = visibleModels.joined(separator: " + ")
        let overflow = orderedModels.count - visibleModels.count
        if overflow > 0 {
            modelsText += " +\(overflow)"
        }

        let totalInput = agents.reduce(0) { $0 + $1.inputTokens }
        let totalCache = agents.reduce(0) { $0 + $1.cacheHitTokens }
        let cacheDenominator = totalInput + totalCache
        var parts = [countText]
        if !modelsText.isEmpty {
            parts.append(modelsText)
        }
        if cacheDenominator > 0 {
            let cachePercent = Int((Double(totalCache) / Double(cacheDenominator) * 100).rounded())
            parts.append("\(cachePercent)% cache")
        }
        return parts.joined(separator: " · ")
    }

    private func workspaceAccessibilityLabel(workspace: WorkspaceSession, attention: Int) -> String {
        let summary = workspaceSummary(for: workspace)
        let spend = SurgeFormatting.spend(workspace.spendFigure)
        if attention > 0 {
            return "\(workspace.name). \(summary), \(attention) need you. \(spend)."
        }
        return "\(workspace.name). \(summary). \(spend)."
    }
}

/// One agent row, its inline detail when expanded, and its utility menu.
private struct AgentRowItem: View {
    let model: AppModel
    let workspace: WorkspaceSession
    let agent: AgentNode
    let isSubAgent: Bool
    @Binding var expandedAgentID: String?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var systemContrast

    private var isExpanded: Bool { expandedAgentID == agent.id }

    private var presentation: AgentRowPresentation {
        AgentRowPresentation(
            agent: agent,
            workspaceName: workspace.name,
            tokensPerSecond: model.tokensPerSecond(for: agent.id),
            now: model.now,
            kind: isSubAgent
                ? .subAgent(parentName: AgentRowPresentation.displayName(forModel: workspace.orchestrator.modelName))
                : .agent
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: SurgeSpacing.space1) {
                AgentRow(presentation)
                    .contentShape(Rectangle())
                    .onTapGesture { toggleExpanded() }
                    .focusable()
                    .focusEffectDisabled()
                    .onKeyPress(.return) {
                        toggleExpanded()
                        return .handled
                    }
                    .onKeyPress(.space) {
                        toggleExpanded()
                        return .handled
                    }
                jumpToWindowButton
            }
            .contextMenu { menuItems }
            if isExpanded {
                detail
            }
        }
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: SurgeSpacing.space1) {
            detailLine("Model ID", agent.modelName, monospaced: true)
            detailLine("Spend", SurgeFormatting.spend(agent.spendFigure))
            if let billing = presentation.billingText {
                detailLine("Billed to", billing)
            }
            if let harness = presentation.harnessText {
                detailLine("Harness", harness)
            }
            detailLine("Tokens", TokenCounts.text(for: agent))
            detailLine("Session ID", agent.id, monospaced: true)
            detailLine("Working directory", workspace.projectPath, monospaced: true)
        }
        .padding(.leading, isSubAgent ? AgentRowMetrics.subAgentIndent : 0)
        .padding(.vertical, SurgeSpacing.space1)
        .accessibilityElement(children: .combine)
    }

    private func detailLine(_ title: String, _ value: String, monospaced: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: SurgeSpacing.space2) {
            Text(title)
                .font(SurgeTypography.label)
                .foregroundStyle(SurgeInk.tertiary(for: colorScheme, contrast: systemContrast))
            Text(value)
                .font(monospaced ? SurgeTypography.path : SurgeTypography.meta)
                .foregroundStyle(SurgeInk.secondary(for: colorScheme, contrast: systemContrast))
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var jumpToWindowButton: some View {
        Button {
            WindowFocuser.focus(harness: agent.harness?.kind, projectPath: workspace.projectPath)
        } label: {
            Image(systemName: "arrow.up.forward.app")
                .font(SurgeTypography.meta)
                .foregroundStyle(
                    agent.status.needsYou
                        ? SurgeColors.caution
                        : SurgeInk.tertiary(for: colorScheme, contrast: systemContrast)
                )
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Jump to window")
        .accessibilityLabel("Jump to \(presentation.modelName) window")
    }

    @ViewBuilder
    private var menuItems: some View {
        Button("Jump to Window") {
            WindowFocuser.focus(harness: agent.harness?.kind, projectPath: workspace.projectPath)
        }
        Button("Copy Session ID") {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(agent.id, forType: .string)
        }
        Button(model.isMuted(agent.id) ? "Unmute Alerts for This Agent" : "Mute Alerts for This Agent") {
            model.toggleMute(agent.id)
        }
        Button("Reveal Working Directory in Finder") {
            revealWorkingDirectory()
        }
    }

    private func toggleExpanded() {
        expandedAgentID = isExpanded ? nil : agent.id
    }

    private func revealWorkingDirectory() {
        let path = workspace.projectPath
        guard FileManager.default.fileExists(atPath: path) else {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}

private enum TokenCounts {
    static func text(for agent: AgentNode) -> String {
        "\(agent.inputTokens) in · \(agent.outputTokens) out · \(agent.cacheHitTokens) cache"
    }
}

/// The sub-agent indent the design system gives `AgentRow`, repeated here for the inline detail.
private enum AgentRowMetrics {
    static let subAgentIndent: CGFloat = 16
}

/// First-run empty state showing detected local harnesses, proxy hint, and a shortcut to Settings.
private struct EmptyAgentsCard: View {
    let settings: SurgeSettings
    @State private var sources: [DetectedSource] = []
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.openSettings) private var openSettings

    private var detectedColor: Color {
        colorScheme == .dark ? SurgeColors.green : SurgeColors.emerald
    }

    private var detectedTextColor: Color {
        colorScheme == .dark ? SurgeColors.green : SurgeInk.primary(for: colorScheme)
    }

    var body: some View {
        SurgeCard {
            VStack(alignment: .leading, spacing: SurgeSpacing.space2) {
                Text("No active agents")
                    .font(SurgeTypography.title)
                    .foregroundStyle(SurgeInk.primary(for: colorScheme))
                VStack(alignment: .leading, spacing: SurgeSpacing.space1) {
                    ForEach(sources) { source in
                        HStack(spacing: SurgeSpacing.space2) {
                            Circle()
                                .fill(
                                    source.isDetected
                                        ? detectedColor
                                        : SurgeInk.tertiary(for: colorScheme, contrast: systemContrast).opacity(0.5)
                                )
                                .frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                            Text(source.displayName)
                                .font(SurgeTypography.meta)
                                .foregroundStyle(SurgeInk.primary(for: colorScheme))
                            Spacer(minLength: SurgeSpacing.space2)
                            Text(source.isDetected ? "Detected" : "Not found")
                                .font(SurgeTypography.meta)
                                .foregroundStyle(
                                    source.isDetected
                                        ? detectedTextColor
                                        : SurgeInk.secondary(for: colorScheme, contrast: systemContrast)
                                )
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                Text("Proxy workers: 127.0.0.1:8899/deepseek or /openrouter")
                    .font(SurgeTypography.meta)
                    .foregroundStyle(SurgeInk.secondary(for: colorScheme, contrast: systemContrast))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("Open Settings…") {
                    openSettings()
                }
                .buttonStyle(.plain)
                .font(SurgeTypography.meta)
                .foregroundStyle(SurgeInk.primary(for: colorScheme))
                .padding(.vertical, SurgeSpacing.space1)
                .contentShape(Rectangle())
            }
        }
        .task {
            sources = settings.detectedSources()
        }
        .onChange(of: settings.disabledSourceIDs) {
            sources = settings.detectedSources()
        }
    }
}
