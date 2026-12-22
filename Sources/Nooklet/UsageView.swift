import AppKit
import SwiftUI

@MainActor
struct UsageView: View {
    var onPresentationChange: (Bool) -> Void = { _ in }
    @StateObject private var model = UsageModel.shared
    @State private var refreshRequest: UUID?
    @State private var copied: Copied?
    @State private var showResets = false
    @State private var provider = Provider.codex

    private enum Provider: String, CaseIterable {
        case codex = "Codex"
        case claude = "Claude Code"
    }

    private enum Copied {
        case command
        case wrapper
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Picker("AI provider", selection: $provider) {
                        ForEach(Provider.allCases, id: \.self) { provider in
                            Text(provider.rawValue).tag(provider)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .fixedSize()
                    Spacer()
                    if let reading = provider == .codex ? model.codex : model.claude {
                        let stale = timeline.date.timeIntervalSince(reading.capturedAt) > (provider == .codex ? 600 : 900)
                        Text("\(stale ? "Stale" : "Updated") · \(reading.capturedAt, style: .time)")
                            .font(.caption2)
                            .foregroundStyle(stale ? Color.orange : .secondary)
                    }
                    Button {
                        refreshRequest = UUID()
                    } label: {
                        if model.loading {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.loading)
                    .accessibilityLabel("Refresh usage")
                    .help("Refresh Codex and Claude Code usage")
                }
                VStack(alignment: .leading, spacing: 6) {
                    switch provider {
                    case .codex: codexPage(now: timeline.date)
                    case .claude: claudePage(now: timeline.date)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 10))
            }
            .padding(.vertical, 3)
        }
        .onChange(of: showResets) { active in
            onPresentationChange(active)
        }
        .onDisappear { onPresentationChange(false) }
        .task(id: refreshRequest) {
            await model.refreshWhileVisible(manualRequest: refreshRequest)
        }
    }

    private static let setupGuide = URL(string: "https://code.claude.com/docs/en/statusline#manually-configure-a-status-line")!

    @ViewBuilder private func codexPage(now: Date) -> some View {
        if let codex = model.codex {
            HStack(alignment: .top, spacing: 12) {
                snapshot(codex, now: now, color: .teal)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    tokenActivity(codex, now: now)
                    codexResets(codex)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let error = model.codexError {
                message("\(error) Showing the last reading.", warning: true)
            }
        } else if let error = model.codexError {
            message(error)
        } else {
            message(model.loading ? "Reading account limits…" : "Waiting for Codex usage.")
        }
    }

    @ViewBuilder private func claudePage(now: Date) -> some View {
        if let claude = model.claude, claude.hasUsage {
            snapshot(claude, now: now, color: .orange)
            if !claude.meters.contains(where: { $0.usedPercent != nil }) {
                message("No account limits reported by this session.")
            }
            if model.claudeReadFailed {
                message("Couldn’t read the latest status line. Showing the last reading.", warning: true)
            }
            Link("Status line setup guide", destination: Self.setupGuide).font(.caption)
        } else {
            if model.claudeReadFailed {
                message("Couldn’t read the Claude Code status line snapshot.", warning: true)
            } else if model.claude != nil {
                message("Connected. Waiting for usage from a supported Claude Code session.")
            } else {
                message("Connect a recent Claude Code version through its status line.")
            }
            DisclosureGroup("Connect Claude Code") { claudeSetup }
        }
    }

    private func snapshot(_ snapshot: UsageSnapshot, now: Date, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Account limits").font(.subheadline.weight(.semibold))
            if !snapshot.hasUsage {
                message("No usage or limits reported by this account.")
            }
            ForEach(Array(snapshot.meters.enumerated()), id: \.offset) { _, meter in
                let percentageDescription = meter.kind == .rollingWindow ? "left" : "used"
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(meter.title).font(.caption.weight(.medium))
                        Spacer()
                        if meter.kind == .rollingWindow, (meter.usedPercent ?? 0) >= 90 {
                            Label("Low quota", systemImage: "exclamationmark.circle")
                                .labelStyle(.iconOnly).foregroundStyle(.orange)
                                .help("Low quota")
                        }
                        if let percent = meter.displayedPercent {
                            Text("\(percent.formatted(.number.precision(.fractionLength(0...1))))% \(percentageDescription)")
                                .font(.caption.weight(.medium)).monospacedDigit()
                        }
                    }
                    if let percent = meter.displayedPercent, let used = meter.usedPercent {
                        ProgressView(value: min(percent, 100), total: 100)
                            .tint(used >= 90 ? .orange : color)
                            .controlSize(.mini)
                            .accessibilityLabel(meter.title)
                            .accessibilityValue("\(percent.formatted(.number.precision(.fractionLength(0...1)))) percent \(percentageDescription)")
                    }
                    if let spend = meter.spend {
                        detail("Estimated spend", spend)
                    }
                    if let reset = meter.reset {
                        if reset > now {
                            HStack(spacing: 4) {
                                Text("Resets")
                                Text(reset, format: .relative(presentation: .numeric))
                            }
                            .font(.caption2).foregroundStyle(.secondary)
                            .help(reset.formatted(date: .abbreviated, time: .shortened))
                        } else {
                            message("Last reported reset has passed.", warning: true)
                        }
                    }
                }
            }
            if let credits = snapshot.credits { detail("Workspace credits", credits) }
            if let cost = snapshot.sessionCost { detail("Estimated session cost", cost) }

        }
    }

    @ViewBuilder
    private func codexResets(_ usage: UsageSnapshot) -> some View {
        if let count = usage.resetCredits {
            Divider()
            HStack {
                Text("Earned resets")
                Spacer()
                Button("\(count) available") { showResets = true }
                    .controlSize(.small)
                    .disabled(usage.availableResets?.isEmpty != false || model.loading || model.codexError != nil)
                    .popover(isPresented: $showResets) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Earned resets").font(.headline)
                            if let resets = usage.availableResets, !resets.isEmpty {
                                ForEach(resets) { reset in
                                    HStack {
                                        VStack(alignment: .leading) {
                                            Text(reset.title ?? "Rate limit reset")
                                            if let expiry = UsageMeter.resetDate(reset.expiresAt) {
                                                Text("Expires \(expiry.formatted(date: .abbreviated, time: .shortened))")
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        .padding()
                    }
            }
            .font(.caption)
        }
    }

    @ViewBuilder
    private func tokenActivity(_ usage: UsageSnapshot, now: Date) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Token activity").font(.subheadline.weight(.semibold))
            Spacer()
            let includesLocal = usage.dailyTokens?.contains { $0.isLocal == true } == true
            Text(includesLocal ? "UTC · includes local usage" : "UTC")
                .font(.caption2).foregroundStyle(.secondary)
                .help("Local Codex sessions fill gaps in the account’s token history.")
        }
        if let days = usage.dailyTokens {
            let totals = UsageTokenDay.totals(days, at: now)
            detail("Today", totals.today.formatted(.number.notation(.compactName)))
            detail("Yesterday", totals.yesterday.formatted(.number.notation(.compactName)))
            detail("Last 30 days", totals.month.formatted(.number.notation(.compactName)))
        } else {
            message("Account token history unavailable.")
        }
    }

    private func detail(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.caption)
    }

    private func message(_ text: String, warning: Bool = false) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(warning ? Color.orange : .secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var claudeSetup: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                Button(copied == .command ? "Copied" : "Copy command") {
                    copy(UsageClaudeStatusLine.command, kind: .command)
                }
                Link("Setup guide", destination: Self.setupGuide)
            }
            DisclosureGroup("Keep an existing status line") {
                VStack(alignment: .leading, spacing: 6) {
                    message("Copy the Bash wrapper into a status line script and replace the placeholder with your existing command. The wrapper passes along Claude Code’s input and keeps your existing output.")
                    Button(copied == .wrapper ? "Copied" : "Copy Bash wrapper") {
                        copy("""
                        #!/bin/bash
                        /usr/bin/tee >(\(UsageClaudeStatusLine.command)) | YOUR_EXISTING_STATUS_LINE_COMMAND
                        """, kind: .wrapper)
                    }
                }
                .padding(.top, 4)
            }
        }
        .font(.caption)
        .controlSize(.small)
    }

    private func copy(_ text: String, kind: Copied) {
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(text, forType: .string) {
            copied = kind
        }
    }
}

@MainActor
final class UsageModel: ObservableObject {
    static let shared = UsageModel()

    private static let cacheKey = "lastCodexUsageSnapshot"
    @Published private(set) var codex: UsageSnapshot? = UserDefaults.standard.data(forKey: cacheKey)
        .flatMap { try? JSONDecoder().decode(UsageSnapshot.self, from: $0) }

    private var currentRead: Task<Void, Never>?

    @Published private(set) var claude: UsageSnapshot?
    @Published private(set) var codexError: String?
    @Published private(set) var claudeReadFailed = false
    @Published private(set) var loading = false
    private let refreshInterval: Duration = .seconds(300)
    private var lastRequested: ContinuousClock.Instant?
    private var lastManualRequest: UUID?

    func refreshWhileVisible(manualRequest: UUID?) async {
        let force = manualRequest != nil && manualRequest != lastManualRequest
        if force { lastManualRequest = manualRequest }
        updateClaude()
        if force || lastRequested == nil {
            await updateCodex()
        }
        while !Task.isCancelled {
            let deadline = (lastRequested ?? .now) + refreshInterval
            do {
                try await ContinuousClock().sleep(until: deadline)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            updateClaude()
            await updateCodex()
        }
    }

    private func updateClaude() {
        do {
            claude = try UsageClaudeStatusLine.load()
            claudeReadFailed = false
        } catch {
            claudeReadFailed = true
        }
    }

    private func updateCodex() async {
        if let currentRead { await currentRead.value; return }
        let read = Task { await readCodex() }
        currentRead = read
        await read.value
        currentRead = nil
    }

    private func readCodex() async {
        lastRequested = .now
        loading = true
        defer { loading = false }
        do {
            #if SWIFT_PACKAGE
            let snapshot = try await UsageCodex.fetch()
            #else
            let snapshot = try await XPCHelperClient.shared.codexUsage()
            #endif
            try Task.checkCancellation()
            UserDefaults.standard.set(try? JSONEncoder().encode(snapshot), forKey: Self.cacheKey)
            codex = snapshot
            codexError = nil
        } catch is CancellationError {
            return
        } catch UsageCodexError.notInstalled {
            codexError = "Install the Codex CLI to read account limits."
        } catch UsageCodexError.signedOut {
            UserDefaults.standard.removeObject(forKey: Self.cacheKey)
            codex = nil
            codexError = "Sign in to Codex to read account limits."
        } catch UsageCodexError.unavailable {
            UserDefaults.standard.removeObject(forKey: Self.cacheKey)
            codex = nil
            codexError = "Codex usage is unavailable for the current sign-in."
        } catch UsageCodexError.timedOut {
            codexError = "Codex usage request timed out."
        } catch {
            codexError = "Couldn’t read Codex usage."
        }
    }
}
