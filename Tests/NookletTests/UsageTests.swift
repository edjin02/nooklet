import Foundation
import XCTest
@testable import Nooklet

final class UsageTests: XCTestCase {
    func testAvailableResetCreditsAndExpiry() throws {
        let response = Data(#"""
        {"id":2,"result":{"rateLimitResetCredits":{"availableCount":1,"credits":[
          {"id":"current","status":"available","expiresAt":1893502800},
          {"id":"old","status":"expired"}
        ]}}}
        """#.utf8)
        let snapshot = try UsageCodex.snapshot(from: response)
        XCTAssertEqual(snapshot.resetCredits, 1)
        XCTAssertEqual(snapshot.availableResets?.map(\.id), ["current"])
        XCTAssertEqual(snapshot.availableResets?.first?.expiresAt, 1893502800)
    }

    func testCodexTokenWindowsCrossYearAtUTC() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-01-01T00:01:00Z"))
        let totals = UsageTokenDay.totals([
            .init(startDate: "2027-01-01", tokens: 2),
            .init(startDate: "2026-12-31", tokens: 3),
            .init(startDate: "2026-12-03", tokens: 4),
            .init(startDate: "2026-12-02", tokens: 5),
            .init(startDate: "2027-01-02", tokens: 6)
        ], at: now)
        XCTAssertEqual(totals.today, 2)
        XCTAssertEqual(totals.yesterday, 3)
        XCTAssertEqual(totals.month, 9)
    }

    func testCodexFillsMissingAccountDaysFromLocalSessionCounters() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-01-01T00:30:00Z"))
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let sessions = home.appending(path: "sessions/2026/12/30")
        let archive = home.appending(path: "archived_sessions")
        defer { try? FileManager.default.removeItem(at: home) }

        func event(_ timestamp: String, _ total: Int64) -> String {
            #"{"timestamp":"\#(timestamp)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":\#(total)}}}}"#
        }

        func writeRollout(_ name: String, in directory: URL, lines: [String]) throws {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appending(path: "rollout-\(name).jsonl")
            try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        }

        let history = [
            event("2026-12-30T23:59:00.000Z", 100),
            event("2026-12-31T23:59:00.000Z", 125),
            event("2027-01-01T00:01:00.000Z", 150),
        ]
        try writeRollout("original", in: sessions, lines: history + [
            event("2027-01-01T00:02:00.000Z", 150),
            #"{"timestamp":"2027-01-01T00:03:00.000Z","type":"event_msg","payload":{"type":"token_count""#
        ])
        try writeRollout("fork", in: archive, lines: history + [event("2027-01-01T00:04:00.000Z", 160)])

        let account = [UsageTokenDay(startDate: "2026-12-30", tokens: 300)]
        let days = try XCTUnwrap(UsageCodexHistory.fillingGaps(in: account, codexHome: home, at: now))
        XCTAssertEqual(days.map(\.startDate), ["2026-12-30", "2026-12-31", "2027-01-01"])
        XCTAssertEqual(days.map(\.isLocal), [nil, true, true])
        let totals = UsageTokenDay.totals(days, at: now)
        XCTAssertEqual(totals.today, 35)
        XCTAssertEqual(totals.yesterday, 25)
        XCTAssertEqual(totals.month, 360)
    }

    func testCodexReadsReportedWindowsAndCredits() throws {
        let response = Data(#"""
        {"id":2,"result":{"rateLimits":{"primary":{"usedPercent":29,"windowDurationMins":300,"resetsAt":1893502800},"secondary":null,"credits":{"hasCredits":true,"unlimited":false,"balance":"12.5"}}}}
        """#.utf8)
        let snapshot = try UsageCodex.snapshot(from: response)

        XCTAssertEqual(snapshot.meters.map(\.title), ["5-hour limit"])
        XCTAssertEqual(snapshot.meters.first?.usedPercent, 29)
        XCTAssertEqual(snapshot.meters.first?.displayedPercent, 71)
        XCTAssertEqual(snapshot.meters.first?.reset?.timeIntervalSince1970, 1893502800)
        XCTAssertEqual(snapshot.credits, "12.5")
    }

    func testClaudeStatusLineKeepsOnlyReportedUsageFields() throws {
        let payload = Data(#"""
        {"session_id":"private","transcript_path":"/path/not-for-sharing","rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1893502800},"spend_limit":{"used_percentage":63,"used_usd":314.12,"limit_usd":500,"period":"monthly"}},"cost":{"total_cost_usd":1.75}}
        """#.utf8)
        let snapshot = try UsageClaudeStatusLine.snapshot(from: payload)
        let saved = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)

        XCTAssertEqual(snapshot.meters.map(\.usedPercent), [23.5, 63])
        XCTAssertEqual(snapshot.meters.map(\.displayedPercent), [76.5, 63])
        XCTAssertEqual(snapshot.meters.last?.spend, "$314.12 / $500.00")
        XCTAssertEqual(snapshot.sessionCost, "$1.75")
        XCTAssertFalse(saved.contains("private"))
        XCTAssertFalse(saved.contains("not-for-sharing"))
    }

    func testClaudeAbsentUsageRemainsUnknown() throws {
        let snapshot = try UsageClaudeStatusLine.snapshot(from: Data(#"{"cost":{},"rate_limits":{}}"#.utf8))

        XCTAssertTrue(snapshot.meters.isEmpty)
        XCTAssertNil(snapshot.sessionCost)
    }

    func testClaudeKeepsLastUsableSnapshotWhenNewSessionHasNoUsage() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appending(path: "claude.json")

        func write(_ payload: String) throws {
            let pipe = Pipe()
            try pipe.fileHandleForWriting.write(contentsOf: Data(payload.utf8))
            try pipe.fileHandleForWriting.close()
            XCTAssertEqual(UsageClaudeStatusLine.run(input: pipe.fileHandleForReading, destination: destination), 0)
        }

        try write(#"{"rate_limits":{"spend_limit":{"used_percentage":112}}}"#)
        let first = try XCTUnwrap(UsageClaudeStatusLine.load(from: destination))
        try write(#"{"cost":{}}"#)
        let latest = try XCTUnwrap(UsageClaudeStatusLine.load(from: destination))

        XCTAssertEqual(latest.capturedAt, first.capturedAt)
        XCTAssertEqual(latest.meters.first?.usedPercent, 112)
    }
}
