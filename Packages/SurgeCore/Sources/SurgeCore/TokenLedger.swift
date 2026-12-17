import Foundation

/// Persists 30 days of per-day token totals across app launches.
///
/// The state store holds live sessions rather than multi-day history, so this ledger watches each
/// agent's cumulative token counters and books only the increase into the day it arrives. Persisting
/// both the daily buckets and each agent's last-seen counters ensures relaunching never counts the
/// same tokens twice.
public struct DailyTokenLedger: Codable, Sendable, Equatable {
    public static let retentionDays = 30

    public struct DayTokens: Codable, Sendable, Equatable {
        public var input: Int
        public var output: Int
        public var cacheHit: Int

        public var total: Int { input + output + cacheHit }

        public init(input: Int = 0, output: Int = 0, cacheHit: Int = 0) {
            self.input = input
            self.output = output
            self.cacheHit = cacheHit
        }
    }

    private struct AgentTokens: Codable, Sendable, Equatable {
        var input: Int
        var output: Int
        var cacheHit: Int
        var lastSeenAt: Date
    }

    private var days: [Date: DayTokens]
    private var agentTokens: [String: AgentTokens]
    private var calendar: Calendar

    private enum CodingKeys: String, CodingKey {
        case days
        case agentTokens
    }

    public init(calendar: Calendar = .current) {
        days = [:]
        agentTokens = [:]
        self.calendar = calendar
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        days = try container.decodeIfPresent([Date: DayTokens].self, forKey: .days) ?? [:]
        agentTokens = try container.decodeIfPresent([String: AgentTokens].self, forKey: .agentTokens) ?? [:]
        calendar = .current
    }

    public static func == (lhs: DailyTokenLedger, rhs: DailyTokenLedger) -> Bool {
        lhs.days == rhs.days && lhs.agentTokens == rhs.agentTokens
    }

    /// Books what the live workspace sessions have added since the last call and prunes history
    /// older than `retentionDays`.
    public mutating func record(workspaces: [WorkspaceSession], at now: Date) {
        let day = calendar.startOfDay(for: now)
        for workspace in workspaces {
            for agent in [workspace.orchestrator] + workspace.workers {
                let previous = agentTokens[agent.id]
                let inputIncrease = max(agent.inputTokens - (previous?.input ?? 0), 0)
                let outputIncrease = max(agent.outputTokens - (previous?.output ?? 0), 0)
                let cacheHitIncrease = max(agent.cacheHitTokens - (previous?.cacheHit ?? 0), 0)

                if inputIncrease > 0 || outputIncrease > 0 || cacheHitIncrease > 0 {
                    var record = days[day] ?? DayTokens()
                    record.input += inputIncrease
                    record.output += outputIncrease
                    record.cacheHit += cacheHitIncrease
                    days[day] = record
                }

                agentTokens[agent.id] = AgentTokens(
                    input: agent.inputTokens,
                    output: agent.outputTokens,
                    cacheHit: agent.cacheHitTokens,
                    lastSeenAt: now
                )
            }
        }
        prune(before: calendar.date(byAdding: .day, value: -Self.retentionDays, to: day))
    }

    public func dayTokens(at date: Date) -> DayTokens {
        days[calendar.startOfDay(for: date)] ?? DayTokens()
    }

    public func summary(at now: Date) -> TokenSummary {
        let todayStart = calendar.startOfDay(for: now)
        let today = days[todayStart]?.total ?? 0
        let week = total(overLastDays: 7, endingAt: todayStart)
        let month = total(overLastDays: Self.retentionDays, endingAt: todayStart)
        return TokenSummary(today: today, week: week, month: month)
    }

    public static func load(from url: URL, calendar: Calendar = .current) -> DailyTokenLedger {
        guard let data = try? Data(contentsOf: url),
            var ledger = try? JSONDecoder().decode(DailyTokenLedger.self, from: data)
        else {
            return DailyTokenLedger(calendar: calendar)
        }
        ledger.calendar = calendar
        return ledger
    }

    public func save(to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(self)
        try data.write(to: url, options: .atomic)
    }

    private func total(overLastDays count: Int, endingAt today: Date) -> Int {
        (0..<max(count, 1)).reduce(0) { sum, offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return sum }
            return sum + (days[day]?.total ?? 0)
        }
    }

    private mutating func prune(before cutoff: Date?) {
        guard let cutoff else { return }
        for day in days.keys where day < cutoff {
            days[day] = nil
        }
        for (id, tokens) in agentTokens where tokens.lastSeenAt < cutoff {
            agentTokens[id] = nil
        }
    }
}

/// Aggregated token counts for Today, 7 days, and 30 days.
public struct TokenSummary: Codable, Sendable, Equatable {
    public let today: Int
    public let week: Int
    public let month: Int

    public init(today: Int = 0, week: Int = 0, month: Int = 0) {
        self.today = today
        self.week = week
        self.month = month
    }
}
