import Foundation
import SurgeCore
import Testing

@testable import SurgeIngestTailer

@Suite("Awaits user signals")
struct AwaitsUserTests {
    @Test func piAwaitsUserReflectsStopReason() async throws {
        let fixture = try TailerFixture()
        defer { fixture.remove() }
        let url = fixture.piSessionURL(session: piSession)
        let lines = try [
            PiSessionFixtures.header(),
            PiSessionFixtures.turn(
                PiTurnFixture(input: 10, output: 2, stopReason: "toolUse")
            ),
            PiSessionFixtures.turn(
                PiTurnFixture(
                    input: 20,
                    output: 4,
                    timestamp: PiSessionFixtures.secondTimestamp,
                    stopReason: "stop"
                )
            ),
        ].joined(separator: "\n")
        try fixture.append(lines + "\n", to: url)

        let tailer = makePiTailer(fixture)
        let recorder = EventRecorder(tailer.events())
        await tailer.refresh()

        let events = await recorder.wait(forCount: 3)
        let turnEvents = turns(in: events)
        #expect(turnEvents.count == 2)
        #expect(turnEvents.first?.awaitsUser == false)
        #expect(turnEvents.last?.awaitsUser == true)
        await tailer.shutdown()
    }

    @Test func codexTaskCompleteEmitsAwaitsUserTurnWithoutDecodingContent() async throws {
        let fixture = try TailerFixture()
        defer { fixture.remove() }
        let url = fixture.codexSessionURL(session: "codex-task-complete")
        let taskCompleteRecord: [String: Any] = [
            "timestamp": "2026-11-18T10:00:05.000Z",
            "type": "event_msg",
            "payload": [
                "type": "task_complete",
                "turn_id": "turn-1",
                "last_agent_message": "SECRET_CODEX_RESPONSE_TEXT",
            ],
        ]
        let taskCompleteData = try JSONSerialization.data(
            withJSONObject: taskCompleteRecord,
            options: [.sortedKeys]
        )
        let taskCompleteLine = String(bytes: taskCompleteData, encoding: .utf8) ?? ""

        let sessionMetaRecord: [String: Any] = [
            "timestamp": "2026-11-18T10:00:00.000Z",
            "type": "session_meta",
            "payload": [
                "id": "0196a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b",
                "cwd": "/Users/dev/workspace",
                "cli_version": "0.24.0",
            ],
        ]
        let sessionMetaLine =
            String(
                bytes: try JSONSerialization.data(withJSONObject: sessionMetaRecord, options: [.sortedKeys]),
                encoding: .utf8
            ) ?? ""

        let turnContextRecord: [String: Any] = [
            "timestamp": "2026-11-18T10:00:00.000Z",
            "type": "turn_context",
            "payload": ["model": "gpt-5-codex"],
        ]
        let turnContextLine =
            String(
                bytes: try JSONSerialization.data(withJSONObject: turnContextRecord, options: [.sortedKeys]),
                encoding: .utf8
            ) ?? ""

        let tokenCountRecord: [String: Any] = [
            "timestamp": "2026-11-18T10:00:00.000Z",
            "type": "event_msg",
            "payload": [
                "type": "token_count",
                "info": [
                    "last_token_usage": [
                        "input_tokens": 100,
                        "cached_input_tokens": 50,
                        "output_tokens": 20,
                        "reasoning_output_tokens": 0,
                    ]
                ],
            ],
        ]
        let tokenCountLine =
            String(
                bytes: try JSONSerialization.data(withJSONObject: tokenCountRecord, options: [.sortedKeys]),
                encoding: .utf8
            ) ?? ""

        let lines = [
            sessionMetaLine,
            turnContextLine,
            tokenCountLine,
            taskCompleteLine,
        ].joined(separator: "\n")
        try fixture.append(lines + "\n", to: url)

        let tailer = TranscriptTailer(
            sources: [.codex(root: fixture.codexRoot)],
            clock: { fixture.clock.now() }
        )
        let recorder = EventRecorder(tailer.events())
        await tailer.refresh()

        let events = await recorder.wait(forCount: 3)
        let turnEvents = turns(in: events)
        #expect(turnEvents.count == 2)
        #expect(turnEvents.first?.awaitsUser == false)
        #expect(turnEvents.last?.awaitsUser == true)
        #expect(turnEvents.last?.inputTokens == 0)
        #expect(turnEvents.last?.outputTokens == 0)
        #expect(turnEvents.last?.cacheHitTokens == 0)
        #expect(turnEvents.last?.currentContextTokens == 150)
        #expect(turnEvents.last?.modelName == "gpt-5-codex")
        #expect(String(describing: events).contains("SECRET_CODEX_RESPONSE_TEXT") == false)
        await tailer.shutdown()
    }
}
