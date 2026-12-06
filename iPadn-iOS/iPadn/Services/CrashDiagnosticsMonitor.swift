import Foundation
import UIKit
#if canImport(MetricKit)
import MetricKit
#endif

/// Collects system MetricKit crash/hang/CPU diagnostic payloads (no third-party SDK,
/// no entitlements required) and maintains a lightweight launch sentinel so restarts
/// after an abnormal termination surface in exported diagnostics.
final class CrashDiagnosticsMonitor: NSObject, @unchecked Sendable {
    static let shared = CrashDiagnosticsMonitor()

    struct SentinelState: Codable {
        var version: String
        var build: String
        var startedAt: Date
        var inBackground: Bool
        var updatedAt: Date
    }

    struct DiagnosticSummary: Codable {
        var recordedAt: Date
        var periodStart: Date
        var periodEnd: Date
        var kind: String
        var appVersion: String
        var detail: String
        var callStackSnippet: String
    }

    enum PreviousLaunchOutcome: String {
        case firstOrClean = "clean"
        case foregroundAbnormalExit = "foreground-abnormal-exit"
        case backgroundTerminated = "background-terminated"
    }

    private let queue = DispatchQueue(label: "app.local.iPadn.crash-diagnostics", qos: .utility)
    private let lock = NSLock()
    private var started = false
    private var previousOutcome: PreviousLaunchOutcome = .firstOrClean
    private var previousSentinel: SentinelState?
    private var cachedSummaries: [DiagnosticSummary] = []
    private var observers: [NSObjectProtocol] = []

    private static let maxStoredSummaries = 5
    private static let maxCallStackChars = 8 * 1024

    private static var sentinelURL: URL {
        LocalResources.support.appendingPathComponent("session-alive.json")
    }

    private static var diagnosticsURL: URL {
        LocalResources.support.appendingPathComponent("diagnostics-mx.json")
    }

    private override init() {
        super.init()
    }

    func start() {
        guard !LocalResources.isPreview else { return }
        lock.lock()
        guard !started else {
            lock.unlock()
            return
        }
        started = true
        lock.unlock()

        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? ""
        let now = Date()

        queue.async { [weak self] in
            guard let self else { return }
            LocalResources.ensureDirectoriesExist()
            self.evaluatePreviousSentinel()
            self.loadStoredSummaries()
            let fresh = SentinelState(version: version, build: build, startedAt: now, inBackground: false, updatedAt: now)
            self.writeSentinel(fresh)
        }

        let center = NotificationCenter.default
        let bgToken = center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.updateSentinelBackgroundState(true)
        }
        let fgToken = center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
            self?.updateSentinelBackgroundState(false)
        }
        lock.lock()
        observers = [bgToken, fgToken]
        lock.unlock()

        #if canImport(MetricKit)
        MXMetricManager.shared.add(self)
        #endif
    }

    func markCleanTermination() {
        guard !LocalResources.isPreview else { return }
        queue.sync {
            try? FileManager.default.removeItem(at: Self.sentinelURL)
        }
    }

    var previousSessionAbnormalExit: Bool {
        lock.lock()
        defer { lock.unlock() }
        return previousOutcome == .foregroundAbnormalExit
    }

    func diagnosticsSummary() -> String {
        let (outcome, prev, summaries): (PreviousLaunchOutcome, SentinelState?, [DiagnosticSummary]) = lock.withLock {
            (previousOutcome, previousSentinel, cachedSummaries)
        }
        var lines: [String] = []
        if let prev {
            let stamp = ISO8601DateFormatter().string(from: prev.startedAt)
            lines.append("Previous launch sentinel: \(outcome.rawValue) (v\(prev.version) (\(prev.build)), started \(stamp))")
        } else {
            lines.append("Previous launch sentinel: \(outcome.rawValue)")
        }
        if summaries.isEmpty {
            lines.append("MetricKit payloads: none recorded")
        } else {
            lines.append("MetricKit payloads (\(summaries.count)):")
            let formatter = ISO8601DateFormatter()
            for item in summaries {
                let ts = formatter.string(from: item.recordedAt)
                lines.append("  - [\(item.kind)] v\(item.appVersion) @ \(ts): \(item.detail)")
                if !item.callStackSnippet.isEmpty {
                    let preview = String(item.callStackSnippet.prefix(1024))
                    lines.append("    stack: \(preview)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Private persistence

    private func evaluatePreviousSentinel() {
        let url = Self.sentinelURL
        guard let data = try? Data(contentsOf: url) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let state = try? decoder.decode(SentinelState.self, from: data) else {
            lock.withLock { previousOutcome = .foregroundAbnormalExit }
            return
        }
        lock.withLock {
            previousSentinel = state
            previousOutcome = state.inBackground ? .backgroundTerminated : .foregroundAbnormalExit
        }
    }

    private func updateSentinelBackgroundState(_ inBackground: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            let url = Self.sentinelURL
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let data = try? Data(contentsOf: url),
                  var state = try? decoder.decode(SentinelState.self, from: data) else { return }
            state.inBackground = inBackground
            state.updatedAt = Date()
            self.writeSentinel(state)
        }
    }

    private func writeSentinel(_ state: SentinelState) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(state) else { return }
        try? data.write(to: Self.sentinelURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func loadStoredSummaries() {
        guard let data = try? Data(contentsOf: Self.diagnosticsURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let list = try? decoder.decode([DiagnosticSummary].self, from: data) {
            lock.withLock { cachedSummaries = Array(list.suffix(Self.maxStoredSummaries)) }
        }
    }

    private func appendSummaries(_ newItems: [DiagnosticSummary]) {
        guard !newItems.isEmpty else { return }
        queue.async { [weak self] in
            guard let self else { return }
            LocalResources.ensureDirectoriesExist()
            var combined: [DiagnosticSummary] = self.lock.withLock { self.cachedSummaries }
            combined.append(contentsOf: newItems)
            if combined.count > Self.maxStoredSummaries {
                combined = Array(combined.suffix(Self.maxStoredSummaries))
            }
            self.lock.withLock { self.cachedSummaries = combined }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(combined) {
                try? data.write(to: Self.diagnosticsURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        }
    }

    private static func truncatedUTF8(_ data: Data, maxChars: Int = maxCallStackChars) -> String {
        let raw = String(decoding: data.prefix(maxChars * 2), as: UTF8.self)
        let compact = raw.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
        let sanitized = DiagnosticRedactor.sanitize(compact)
        return String(sanitized.prefix(maxChars))
    }
}

#if canImport(MetricKit)
extension CrashDiagnosticsMonitor: MXMetricManagerSubscriber {
    func didReceive(_ payloads: [MXMetricPayload]) {
        // Only diagnostic payloads (crash/hang/CPU) are persisted locally.
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let now = Date()
        var collected: [DiagnosticSummary] = []
        for payload in payloads {
            let start = payload.timeStampBegin
            let end = payload.timeStampEnd
            for crash in payload.crashDiagnostics ?? [] {
                var parts: [String] = []
                if let reason = crash.terminationReason, !reason.isEmpty {
                    parts.append("reason=\(DiagnosticRedactor.sanitize(reason))")
                }
                if let signal = crash.signal {
                    parts.append("sig=\(signal.intValue)")
                }
                if let excType = crash.exceptionType {
                    parts.append("excType=\(excType.intValue)")
                }
                if let excCode = crash.exceptionCode {
                    parts.append("excCode=\(excCode.intValue)")
                }
                let stack = Self.truncatedUTF8(crash.callStackTree.jsonRepresentation())
                collected.append(DiagnosticSummary(
                    recordedAt: now,
                    periodStart: start,
                    periodEnd: end,
                    kind: "crash",
                    appVersion: crash.applicationVersion,
                    detail: parts.isEmpty ? "crash" : parts.joined(separator: ", "),
                    callStackSnippet: stack
                ))
            }
            for hang in payload.hangDiagnostics ?? [] {
                let seconds = hang.hangDuration.converted(to: .seconds).value
                let stack = Self.truncatedUTF8(hang.callStackTree.jsonRepresentation())
                collected.append(DiagnosticSummary(
                    recordedAt: now,
                    periodStart: start,
                    periodEnd: end,
                    kind: "hang",
                    appVersion: hang.applicationVersion,
                    detail: String(format: "duration=%.2fs", seconds),
                    callStackSnippet: stack
                ))
            }
            for cpu in payload.cpuExceptionDiagnostics ?? [] {
                let cpuSeconds = cpu.totalCPUTime.converted(to: .seconds).value
                let sampledSeconds = cpu.totalSampledTime.converted(to: .seconds).value
                let stack = Self.truncatedUTF8(cpu.callStackTree.jsonRepresentation())
                collected.append(DiagnosticSummary(
                    recordedAt: now,
                    periodStart: start,
                    periodEnd: end,
                    kind: "cpu-exception",
                    appVersion: cpu.applicationVersion,
                    detail: String(format: "cpu=%.1fs/%.1fs", cpuSeconds, sampledSeconds),
                    callStackSnippet: stack
                ))
            }
        }
        appendSummaries(collected)
    }
}
#endif
