import Darwin
import Foundation

struct UsageSnapshot: Codable, Sendable {
    let capturedAt: Date
    let meters: [UsageMeter]
    var credits: String? = nil
    var resetCredits: Int? = nil
    var availableResets: [UsageReset]? = nil
    var dailyTokens: [UsageTokenDay]? = nil
    var sessionCost: String? = nil

    var hasUsage: Bool {
        !meters.isEmpty || credits != nil || resetCredits != nil || sessionCost != nil || dailyTokens != nil
    }

    func tightestQuota(at now: Date) -> UsageMeter? {
        meters.filter {
            $0.kind == .rollingWindow && $0.usedPercent != nil && ($0.reset ?? .distantFuture) > now
        }.max { ($0.usedPercent ?? 0) < ($1.usedPercent ?? 0) }
    }
}

struct UsageReset: Codable, Sendable, Identifiable {
    let id: String
    let title: String?
    let expiresAt: Double?
    let status: String
}

struct UsageTokenDay: Codable, Sendable {
    let startDate: String
    let tokens: Int64
    var isLocal: Bool? = nil

    static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    static func dateKey(_ date: Date) -> String {
        date.formatted(.iso8601.year().month().day().dateSeparator(.dash))
    }

    static func totals(_ days: [Self], at date: Date) -> (today: Int64, yesterday: Int64, month: Int64) {
        let today = dateKey(date)
        let yesterday = dateKey(utcCalendar.date(byAdding: .day, value: -1, to: date)!)
        let first = dateKey(utcCalendar.date(byAdding: .day, value: -29, to: date)!)
        var result: (today: Int64, yesterday: Int64, month: Int64) = (0, 0, 0)
        for day in days where day.startDate >= first && day.startDate <= today {
            result.month += day.tokens
            if day.startDate == today { result.today += day.tokens }
            if day.startDate == yesterday { result.yesterday += day.tokens }
        }
        return result
    }
}

enum UsageCodexHistory {
    private struct TokenEvent: Decodable, Hashable {
        struct Payload: Decodable, Hashable {
            struct Info: Decodable, Hashable {
                struct Usage: Decodable, Hashable { let totalTokens: Int64 }
                let totalTokenUsage: Usage
            }
            let type: String
            let info: Info?
        }
        let type: String
        let timestamp: String
        let payload: Payload
    }

    static func fillingGaps(in accountDays: [UsageTokenDay]?, codexHome: URL, at date: Date) throws -> [UsageTokenDay]? {
        let calendar = UsageTokenDay.utcCalendar
        let today = calendar.startOfDay(for: date)
        let reported = Set((accountDays ?? []).map(\.startDate))
        let missingDates = (0..<30)
            .compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
            .filter { !reported.contains(UsageTokenDay.dateKey($0)) }
        guard let oldestMissing = missingDates.last else { return accountDays }
        let missingKeys = Set(missingDates.map(UsageTokenDay.dateKey))

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var localTotals: [String: Int64] = [:]
        var countedEvents: Set<TokenEvent> = []
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
        for directory in ["sessions", "archived_sessions"] {
            let root = codexHome.appending(path: directory, directoryHint: .isDirectory)
            guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                              options: .skipsHiddenFiles) else { continue }
            for case let file as URL in files {
                try Task.checkCancellation()
                guard file.lastPathComponent.hasPrefix("rollout-"), file.pathExtension == "jsonl",
                      let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                      let modified = values.contentModificationDate, modified >= oldestMissing,
                      let stream = fopen(file.path, "r") else { continue }
                defer { fclose(stream) }

                var line: UnsafeMutablePointer<CChar>?
                var capacity = 0
                defer { free(line) }
                var previousTotal: Int64 = 0
                while case let length = getline(&line, &capacity, stream), length > 0, let line {
                    guard strstr(line, #""token_count""#) != nil,
                          let event = try? decoder.decode(TokenEvent.self, from: Data(bytes: line, count: length)),
                          event.type == "event_msg", event.payload.type == "token_count",
                          let total = event.payload.info?.totalTokenUsage.totalTokens, total >= 0 else { continue }
                    let delta = total - previousTotal
                    previousTotal = total
                    // Codex timestamps are UTC. Replayed counters and copied fork history can repeat.
                    let day = String(event.timestamp.prefix(10))
                    guard delta > 0, missingKeys.contains(day), countedEvents.insert(event).inserted else { continue }
                    localTotals[day, default: 0] += delta
                }
            }
        }

        guard !localTotals.isEmpty else { return accountDays }
        let estimates = localTotals.map { day, tokens in
            UsageTokenDay(startDate: day, tokens: tokens, isLocal: true)
        }.sorted { $0.startDate < $1.startDate }
        return (accountDays ?? []) + estimates
    }
}

struct UsageMeter: Codable, Sendable {
    enum Kind: String, Codable, Sendable { case rollingWindow, spend }

    let title: String
    let usedPercent: Double?
    let reset: Date?
    var spend: String? = nil
    var kind: Kind = .rollingWindow

    var displayedPercent: Double? {
        usedPercent.map { kind == .rollingWindow ? max(100 - $0, 0) : $0 }
    }

    static func percent(_ value: Double?, allowsOverage: Bool = false) -> Double? {
        guard let value, value.isFinite, value >= 0, allowsOverage || value <= 100 else { return nil }
        return value
    }

    static func resetDate(_ seconds: Double?) -> Date? {
        guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    static func dollars(_ amount: Double?) -> String? {
        guard let amount, amount.isFinite, amount >= 0 else { return nil }
        return amount.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
    }
}

enum UsageCodexError: String, Error, Sendable {
    case notInstalled
    case timedOut
    case unavailable
    case signedOut
    case protocolError
}

enum UsageCodex {
    private struct ResponseHeader: Decodable {
        let id: Int?
    }

    private struct Reply<Result: Decodable>: Decodable {
        struct Failure: Decodable {
            let code: Int
            let data: Details?
            struct Details: Decodable { let reason: String? }
        }

        let result: Result?
        let error: Failure?
    }

    private struct Acknowledgement: Decodable {}

    private struct Account: Decodable {
        struct Identity: Decodable { let type: String? }
        let account: Identity?
        let requiresOpenaiAuth: Bool?
    }

    private struct Limits: Decodable {
        struct Snapshot: Decodable {
            struct Window: Decodable {
                let usedPercent: Double?
                let windowDurationMins: Int?
                let resetsAt: Double?

                func meter(fallback: String) -> UsageMeter? {
                    let used = UsageMeter.percent(usedPercent)
                    let reset = UsageMeter.resetDate(resetsAt)
                    guard used != nil || reset != nil else { return nil }
                    return UsageMeter(title: title(fallback: fallback), usedPercent: used, reset: reset)
                }

                private func title(fallback: String) -> String {
                    guard let minutes = windowDurationMins, minutes > 0 else { return fallback }
                    if minutes.isMultiple(of: 1_440) { return "\(minutes / 1_440)-day limit" }
                    if minutes.isMultiple(of: 60) { return "\(minutes / 60)-hour limit" }
                    return "\(minutes)-minute limit"
                }
            }

            struct Credits: Decodable {
                let hasCredits: Bool?
                let unlimited: Bool?
                let balance: String?

                var display: String? {
                    if unlimited == true { return "Unlimited" }
                    if let balance, let value = Decimal(string: balance, locale: Locale(identifier: "en_US_POSIX")),
                       value >= 0, balance.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }) {
                        return balance
                    }
                    if hasCredits == false { return "None available" }
                    if hasCredits == true { return "Available" }
                    return nil
                }
            }

            struct IndividualLimit: Decodable {
                let used: String?
                let limit: String?
                let unit: String?
                let remainingPercent: Double?
                let resetsAt: Double?

                var meter: UsageMeter? {
                    let percent = limit == "unlimited" ? nil : UsageMeter.percent(remainingPercent).map { 100 - $0 }
                    let reset = UsageMeter.resetDate(resetsAt)
                    let spent = unit == "usd" ? UsageMeter.dollars(used.flatMap(Double.init)) : nil
                    let ceiling = unit == "usd" ? UsageMeter.dollars(limit.flatMap(Double.init)) : nil
                    let spend = spent.map { amount in ceiling.map { "\(amount) / \($0)" } ?? amount }
                    guard percent != nil || reset != nil || spend != nil else { return nil }
                    return UsageMeter(title: "Monthly spend", usedPercent: percent, reset: reset, spend: spend, kind: .spend)
                }
            }

            let primary: Window?
            let secondary: Window?
            let credits: Credits?
            let individualLimit: IndividualLimit?
        }

        struct ResetCredits: Decodable {
            let availableCount: Int?
            let credits: [UsageReset]?
        }

        let rateLimits: Snapshot?
        let rateLimitResetCredits: ResetCredits?
    }

    static func snapshot(from response: Data, capturedAt: Date = .now) throws -> UsageSnapshot {
        let limits = try decode(Limits.self, response: response)
        let rate = limits.rateLimits
        let meters = [
            rate?.primary?.meter(fallback: "Primary limit"),
            rate?.secondary?.meter(fallback: "Secondary limit"),
            rate?.individualLimit?.meter,
        ].compactMap { $0 }
        let resetCredits = limits.rateLimitResetCredits?.availableCount.flatMap { $0 >= 0 ? $0 : nil }
        return UsageSnapshot(capturedAt: capturedAt, meters: meters, credits: rate?.credits?.display,
                             resetCredits: resetCredits, availableResets: limits.rateLimitResetCredits?.credits?.filter { $0.status == "available" })
    }

    static func fetch() async throws -> UsageSnapshot {
        let worker = Task.detached(priority: .utility) {
            var current = try withAppServer(readUsage)
            let home = FileManager.default.homeDirectoryForCurrentUser
            let customHome = ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            let codexHome = customHome.map { URL(fileURLWithPath: $0, isDirectory: true, relativeTo: home) }
                ?? home.appending(path: ".codex", directoryHint: .isDirectory)
            current.dailyTokens = try UsageCodexHistory.fillingGaps(in: current.dailyTokens, codexHome: codexHome,
                                                                    at: current.capturedAt)
            return current
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func withAppServer<T>(_ operation: ((String) throws -> Void, (Int) throws -> Data) throws -> T) throws -> T {
        try Task.checkCancellation()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let commonPaths = [
            home.appendingPathComponent(".local/bin").path,
            home.appendingPathComponent(".codex/packages/standalone/current/bin").path,
            "/opt/homebrew/bin", "/usr/local/bin",
        ]
        let shellPaths = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        guard let path = (commonPaths + shellPaths).map({ "\($0)/codex" })
            .first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw UsageCodexError.notInstalled
        }

        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["app-server", "--listen", "stdio://"]
        process.currentDirectoryURL = home
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = (commonPaths + shellPaths + ["/usr/bin", "/bin"]).joined(separator: ":")
        process.environment = environment
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw UsageCodexError.protocolError
        }
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            for _ in 0..<10 where process.isRunning {
                usleep(20_000)
            }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }

        let deadline = ContinuousClock.now + .seconds(12)
        let readHandle = output.fileHandleForReading
        let writeHandle = input.fileHandleForWriting
        var buffered = Data()

        func send(_ message: String) throws {
            try Task.checkCancellation()
            try writeHandle.write(contentsOf: Data((message + "\n").utf8))
        }

        func receive(id: Int) throws -> Data {
            var descriptor = pollfd(fd: readHandle.fileDescriptor, events: Int16(POLLIN), revents: 0)
            var chunk = [UInt8](repeating: 0, count: 8_192)
            while ContinuousClock.now < deadline {
                try Task.checkCancellation()
                if let delimiter = buffered.firstIndex(of: 0x0a) {
                    let line = Data(buffered[..<delimiter])
                    buffered.removeSubrange(...delimiter)
                    let header = try? JSONDecoder().decode(ResponseHeader.self, from: line)
                    if header?.id == id { return line }
                    continue
                }

                let ready = poll(&descriptor, 1, 100)
                if ready == 0 || (ready == -1 && errno == EINTR) { continue }
                guard ready > 0 else { throw UsageCodexError.protocolError }
                let count = read(descriptor.fd, &chunk, chunk.count)
                if count == -1 && errno == EINTR { continue }
                guard count > 0 else { throw UsageCodexError.protocolError }
                buffered.append(contentsOf: chunk.prefix(count))
                guard buffered.count <= 1_048_576 else { throw UsageCodexError.protocolError }
            }
            throw UsageCodexError.timedOut
        }

        try send(#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"nooklet","title":"Nooklet","version":"0.1.0"},"capabilities":{"explicitGatewayOauth":true,"experimentalApi":true}}}"#)
        _ = try decode(Acknowledgement.self, response: receive(id: 1))
        try send(#"{"method":"initialized","params":{}}"#)
        return try operation(send, receive)
    }

    private static func readUsage(send: (String) throws -> Void, receive: (Int) throws -> Data) throws -> UsageSnapshot {
        struct TokenResponse: Decodable { let dailyUsageBuckets: [UsageTokenDay]? }
        try send(#"{"id":2,"method":"account/rateLimits/read"}"#)
        let rateResponse = try receive(2)
        do {
            var current = try snapshot(from: rateResponse)
            do {
                try send(#"{"id":4,"method":"account/usage/read","params":{}}"#)
                current.dailyTokens = try decode(TokenResponse.self, response: receive(4)).dailyUsageBuckets
            } catch {
                try Task.checkCancellation()
            }
            return current
        } catch UsageCodexError.protocolError {
            try send(#"{"id":3,"method":"account/read","params":{"refreshToken":false}}"#)
            let account = try decode(Account.self, response: receive(3))
            if account.account == nil, account.requiresOpenaiAuth == true {
                throw UsageCodexError.signedOut
            }
            if account.account?.type == "apiKey" {
                throw UsageCodexError.unavailable
            }
            throw UsageCodexError.protocolError
        }
    }

    private static func decode<Result: Decodable>(_ type: Result.Type, response: Data) throws -> Result {
        let reply = try JSONDecoder().decode(Reply<Result>.self, from: response)
        if let result = reply.result { return result }
        if reply.error?.data?.reason == "usageUnavailable" {
            throw UsageCodexError.unavailable
        }
        throw UsageCodexError.protocolError
    }
}

enum UsageClaudeStatusLine {
    private struct Payload: Decodable {
        struct RateLimits: Decodable {
            struct Window: Decodable {
                let usedPercentage: Double?
                let resetsAt: Double?
                let usedUsd: Double?
                let limitUsd: Double?
                let period: String?

                func meter(title: String, includeSpend: Bool = false) -> UsageMeter? {
                    let used = UsageMeter.percent(usedPercentage, allowsOverage: includeSpend)
                    let reset = UsageMeter.resetDate(resetsAt)
                    let spent = includeSpend ? UsageMeter.dollars(usedUsd) : nil
                    let ceiling = includeSpend ? UsageMeter.dollars(limitUsd) : nil
                    let spend = spent.map { amount in ceiling.map { "\(amount) / \($0)" } ?? amount }
                    guard used != nil || reset != nil || spend != nil else { return nil }
                    return UsageMeter(
                        title: title, usedPercent: used, reset: reset, spend: spend,
                        kind: includeSpend ? .spend : .rollingWindow
                    )
                }

                var spendTitle: String {
                    switch period {
                    case "daily": "Daily spend"
                    case "weekly": "Weekly spend"
                    case "monthly": "Monthly spend"
                    default: "Spend limit"
                    }
                }
            }

            let fiveHour: Window?
            let sevenDay: Window?
            let spendLimit: Window?
        }

        struct Cost: Decodable {
            let totalCostUsd: Double?
        }

        let rateLimits: RateLimits?
        let cost: Cost?
    }

    private static let snapshotFile = URL.applicationSupportDirectory
        .appending(path: "Nooklet/Usage/claude.json", directoryHint: .notDirectory)

    static var command: String {
        let executable = Bundle.main.executableURL?.path ?? CommandLine.arguments[0]
        let escaped = executable.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)' --claude-status-line"
    }

    static func snapshot(from payload: Data, capturedAt: Date = .now) throws -> UsageSnapshot {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let data = try decoder.decode(Payload.self, from: payload)
        let rate = data.rateLimits
        let meters = [
            rate?.fiveHour?.meter(title: "5-hour limit"),
            rate?.sevenDay?.meter(title: "7-day limit"),
            rate?.spendLimit.flatMap { $0.meter(title: $0.spendTitle, includeSpend: true) },
        ].compactMap { $0 }
        return UsageSnapshot(capturedAt: capturedAt, meters: meters, sessionCost: UsageMeter.dollars(data.cost?.totalCostUsd))
    }

    static func load(from file: URL = snapshotFile) throws -> UsageSnapshot? {
        do {
            let data = try Data(contentsOf: file)
            return try JSONDecoder().decode(UsageSnapshot.self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    static func run(input: FileHandle = .standardInput, destination: URL = snapshotFile) -> Int32 {
        do {
            var data = Data()
            while let chunk = try input.read(upToCount: 8_192), !chunk.isEmpty {
                data.append(chunk)
                guard data.count <= 1_048_576 else { return 1 }
            }
            let current = try snapshot(from: data)
            if !current.hasUsage, let previous = try? load(from: destination), previous.hasUsage { return 0 }
            let directory = destination.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try JSONEncoder().encode(current).write(to: destination, options: .atomic)
            return 0
        } catch {
            return 1
        }
    }
}
