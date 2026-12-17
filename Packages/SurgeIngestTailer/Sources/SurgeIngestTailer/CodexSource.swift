import Foundation
import SurgeCore

/// Tails OpenAI Codex CLI transcripts, one JSONL file per session.
struct CodexAdapter: TranscriptSourceAdapter {
    static let provider = "openai"

    static let capabilities = SourceCapabilities(
        transport: .appendOnlyJSONLFile,
        checkpoint: .byteOffset,
        providesUsage: true,
        // Codex transcripts record token counts, not billed USD. The turn cost is priced locally.
        providesCost: false,
        providesCompactionMarkers: false,
        providesParentSessionLink: false
    )

    let root: URL
    let pricing: PricingTable
    let now: @Sendable () -> Date

    var info: TranscriptSourceInfo {
        TranscriptSourceInfo(
            kind: .codex,
            provider: Self.provider,
            displayName: "Codex",
            root: root,
            capabilities: Self.capabilities
        )
    }

    func discover(now: Date) -> [SourceFile] {
        SourceScanner(root: root, now: self.now, identity: SourceLayout.codex).discover()
    }

    func makeReader() -> any TranscriptFileReader {
        CodexReader(pricing: pricing)
    }
}

/// One Codex CLI transcript line at a time.
///
/// Codex writes `session_meta` and `turn_context` on separate lines from `token_count` events, so
/// the reader carries the working directory, CLI version, model, and previous cumulative token
/// snapshot across lines.
struct CodexReader: TranscriptFileReader {
    let pricing: PricingTable
    private var model: String?
    private var projectPath: String?
    private var harnessVersion: String?
    private var previousTotalUsage: CodexTokenUsage?
    private var lastContextTokens: Int = 0
    private var awaitsResumeBaseline = false

    init(pricing: PricingTable) {
        self.pricing = pricing
    }

    mutating func prepareForResume() {
        awaitsResumeBaseline = true
    }

    mutating func ingest(line: Data, at date: Date) -> SourceEntry {
        guard let record = try? JSONDecoder().decode(CodexRecord.self, from: line) else {
            return SourceEntry()
        }
        switch record.type {
        case "session_meta":
            if let cwd = record.payload?.cwd, !cwd.isEmpty {
                projectPath = cwd
            }
            if let version = record.payload?.cliVersion, !version.isEmpty {
                harnessVersion = version
            }
            return SourceEntry(projectPath: projectPath, harnessVersion: harnessVersion)
        case "turn_context":
            if let nextModel = record.payload?.model, !nextModel.isEmpty {
                model = nextModel
            }
            return SourceEntry(projectPath: projectPath, harnessVersion: harnessVersion)
        case "event_msg":
            if record.payload?.type == "task_complete" {
                return taskComplete(from: record)
            }
            guard record.payload?.type == "token_count" else { return SourceEntry() }
            return turn(from: record)
        default:
            return SourceEntry()
        }
    }

    private mutating func turn(from record: CodexRecord) -> SourceEntry {
        guard let info = record.payload?.info, let modelName = model else {
            return SourceEntry()
        }

        // Codex sometimes emits duplicate `token_count` events with identical cumulative totals.
        if let totalUsage = info.totalTokenUsage, totalUsage == previousTotalUsage {
            return SourceEntry()
        }

        let turnUsage: CodexTokenUsage
        if let lastUsage = info.lastTokenUsage {
            turnUsage = lastUsage
        } else if let totalUsage = info.totalTokenUsage {
            if awaitsResumeBaseline, previousTotalUsage == nil {
                awaitsResumeBaseline = false
                previousTotalUsage = totalUsage
                return SourceEntry(
                    projectPath: projectPath,
                    provider: CodexAdapter.provider,
                    harnessVersion: harnessVersion,
                    modelContextWindow: info.modelContextWindow
                )
            }
            turnUsage = totalUsage.delta(from: previousTotalUsage)
        } else {
            return SourceEntry()
        }

        awaitsResumeBaseline = false
        if let totalUsage = info.totalTokenUsage {
            previousTotalUsage = totalUsage
        }

        let inputTokens = max(0, turnUsage.inputTokens)
        let cacheHitTokens = max(0, turnUsage.cachedInputTokens)
        let outputTokens = max(0, turnUsage.outputTokens)
        let currentContextTokens = inputTokens + cacheHitTokens
        lastContextTokens = currentContextTokens
        let cost =
            pricing.estimatedCostUSD(
                forModel: modelName,
                inputTokens: inputTokens,
                outputTokens: outputTokens,
                cacheHitTokens: cacheHitTokens
            ).map(TurnCost.locallyEstimated) ?? .unavailable

        return SourceEntry(
            projectPath: projectPath,
            provider: CodexAdapter.provider,
            turn: SourceTurn(
                model: modelName,
                inputTokens: inputTokens,
                outputTokens: outputTokens,
                cacheHitTokens: cacheHitTokens,
                currentContextTokens: currentContextTokens,
                occurredAt: record.timestamp.flatMap(TranscriptTimestamp.parse),
                cost: cost,
                maxContextWindow: info.modelContextWindow
            ),
            harnessVersion: harnessVersion,
            modelContextWindow: info.modelContextWindow
        )
    }

    private func taskComplete(from record: CodexRecord) -> SourceEntry {
        guard let modelName = model else { return SourceEntry() }
        return SourceEntry(
            projectPath: projectPath,
            provider: CodexAdapter.provider,
            turn: SourceTurn(
                model: modelName,
                inputTokens: 0,
                outputTokens: 0,
                cacheHitTokens: 0,
                currentContextTokens: lastContextTokens,
                occurredAt: record.timestamp.flatMap(TranscriptTimestamp.parse),
                cost: .unavailable,
                awaitsUser: true
            ),
            harnessVersion: harnessVersion
        )
    }
}

/// The part of one Codex transcript line the tailer reads.
///
/// Only metadata and token counts are declared. Prompt, response, and tool-output text are never
/// decoded, stored, logged, or published.
struct CodexRecord: Decodable {
    let timestamp: String?
    let type: String?
    let payload: CodexPayload?
}

struct CodexPayload: Decodable {
    let type: String?
    let id: String?
    let cwd: String?
    let cliVersion: String?
    let model: String?
    let info: CodexTokenInfo?

    enum CodingKeys: String, CodingKey {
        case type
        case id
        case cwd
        case cliVersion = "cli_version"
        case model
        case info
    }
}

struct CodexTokenInfo: Decodable {
    let totalTokenUsage: CodexTokenUsage?
    let lastTokenUsage: CodexTokenUsage?
    let modelContextWindow: Int?

    enum CodingKeys: String, CodingKey {
        case totalTokenUsage = "total_token_usage"
        case lastTokenUsage = "last_token_usage"
        case modelContextWindow = "model_context_window"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        totalTokenUsage = try? container.decodeIfPresent(CodexTokenUsage.self, forKey: .totalTokenUsage)
        lastTokenUsage = try? container.decodeIfPresent(CodexTokenUsage.self, forKey: .lastTokenUsage)
        modelContextWindow = TokenCount.int(in: container, forKey: .modelContextWindow)
    }
}

struct CodexTokenUsage: Decodable, Equatable {
    let inputTokens: Int
    let cachedInputTokens: Int
    let outputTokens: Int
    let reasoningOutputTokens: Int

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case cachedInputTokens = "cached_input_tokens"
        case outputTokens = "output_tokens"
        case reasoningOutputTokens = "reasoning_output_tokens"
    }

    init(
        inputTokens: Int,
        cachedInputTokens: Int,
        outputTokens: Int,
        reasoningOutputTokens: Int
    ) {
        self.inputTokens = inputTokens
        self.cachedInputTokens = cachedInputTokens
        self.outputTokens = outputTokens
        self.reasoningOutputTokens = reasoningOutputTokens
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        inputTokens = TokenCount.int(in: container, forKey: .inputTokens) ?? 0
        cachedInputTokens = TokenCount.int(in: container, forKey: .cachedInputTokens) ?? 0
        outputTokens = TokenCount.int(in: container, forKey: .outputTokens) ?? 0
        reasoningOutputTokens = TokenCount.int(in: container, forKey: .reasoningOutputTokens) ?? 0
    }

    func delta(from previous: CodexTokenUsage?) -> CodexTokenUsage {
        CodexTokenUsage(
            inputTokens: max(0, inputTokens - (previous?.inputTokens ?? 0)),
            cachedInputTokens: max(0, cachedInputTokens - (previous?.cachedInputTokens ?? 0)),
            outputTokens: max(0, outputTokens - (previous?.outputTokens ?? 0)),
            reasoningOutputTokens: max(0, reasoningOutputTokens - (previous?.reasoningOutputTokens ?? 0))
        )
    }
}
