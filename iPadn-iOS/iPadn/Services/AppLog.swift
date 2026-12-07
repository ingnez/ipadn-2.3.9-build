import CryptoKit
import Foundation
import OSLog

/// Dependency-free logging: unified logging for live inspection plus a small
/// rotating file so the moments before a crash or a failed install survive a
/// relaunch and can be exported from the diagnostics screen.
/// Collapses repeats of the same line inside a short window. A retry storm
/// (offline HTTP, an installer that keeps reconnecting) would otherwise flush
/// the 256 KB diagnostics file and push out the lines that explain the failure.
/// Unified logging still receives every line; only the on-disk copy is thinned,
/// and the count of dropped repeats is written once the storm stops.
struct LogThrottle {
    enum Decision: Equatable {
        case write(String)
        case writeWithSummary(String, suppressed: Int)
        case drop
    }

    let window: TimeInterval
    private var lastLine: String?
    private var lastAt: Date?
    private var suppressed = 0

    init(window: TimeInterval = 5) { self.window = window }

    mutating func decide(_ line: String, at now: Date) -> Decision {
        defer {
            lastLine = line
            lastAt = now
        }
        if line == lastLine, let lastAt, now.timeIntervalSince(lastAt) < window {
            suppressed += 1
            return .drop
        }
        if suppressed > 0 {
            let count = suppressed
            suppressed = 0
            return .writeWithSummary(line, suppressed: count)
        }
        return .write(line)
    }
}

enum AppLog {
    enum Level: String {
        case debug = "D", info = "I", warn = "W", error = "E"
    }

    private static let logger = Logger(subsystem: "app.local.iPadn", category: "app")
    private static let queue = DispatchQueue(label: "app.local.iPadn.applog", qos: .utility)

    private static let directory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Logs", isDirectory: true)
    }()

    /// Serialised by `queue`.
    private static let file = AppLogFile(directory: directory)

    static var fileURL: URL { file.fileURL }

    static func debug(_ message: @autoclosure () -> String) { write(.debug, message()) }
    static func info(_ message: @autoclosure () -> String) { write(.info, message()) }
    static func warn(_ message: @autoclosure () -> String) { write(.warn, message()) }
    static func error(_ message: @autoclosure () -> String) { write(.error, message()) }

    /// The tail of the current file, oldest line first, for the diagnostics sheet.
    static func recent(lines: Int = 400) -> String {
        guard let data = try? Data(contentsOf: fileURL), let text = String(data: data, encoding: .utf8) else { return "" }
        let all = text.split(separator: "\n", omittingEmptySubsequences: true)
        return all.suffix(max(1, lines)).joined(separator: "\n")
    }

    static func export(to url: URL) throws {
        let text = recent(lines: 4000)
        try Data(text.utf8).write(to: url, options: [.atomic])
    }

    #if DEBUG
    /// Waits until every line logged so far has reached the file.
    static func flushForTesting() { queue.sync {} }
    #endif

    /// A stable 8-hex-digit stand-in for an identifier that must not be logged
    /// (an Apple ID e-mail): the same account always maps to the same value.
    static func fingerprint(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    /// Last line of defence for both unified logging (written `.public`) and
    /// the file: e-mail addresses, query strings, credentials in URLs, bearer
    /// tokens, JWTs and long opaque tokens (40+ characters without '/', '-' or
    /// '.', so paths and UUIDs stay readable) never leave as written. Callers
    /// should not pass such values in the first place.
    static func redact(_ message: String) -> String {
        var value = message
        for regex in redactions {
            value = regex.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value),
                                                   withTemplate: "[REDACTED]")
        }
        return value
    }

    private static let redactions: [NSRegularExpression] = [
        #"(?i)[A-Z0-9._%+\-]+(?:@|%40)[A-Z0-9.\-]+\.[A-Z]{2,}"#,
        #"(?i)\b[a-z][a-z0-9+.\-]*://[^\s/]+:[^\s@/]+@\S*"#,
        #"\?[^\s=?]*=\S*"#,
        #"(?i)\bBearer\s+\S+"#,
        #"\beyJ[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+"#,
        #"[A-Za-z0-9+=_]{40,}"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    private static func write(_ level: Level, _ raw: String) {
        let message = redact(raw)
        switch level {
        case .debug: logger.debug("\(message, privacy: .public)")
        case .info: logger.info("\(message, privacy: .public)")
        case .warn: logger.warning("\(message, privacy: .public)")
        case .error: logger.error("\(message, privacy: .public)")
        }
        queue.async { file.append(level, message) }
    }
}

/// The on-disk half of AppLog: a rotating 256 KB file with repeats collapsed.
/// Separate from AppLog so tests can give it their own directory and clock.
/// Not thread-safe; AppLog serialises every call on its queue.
final class AppLogFile {
    let directory: URL
    private let maxBytes: Int
    private let now: () -> Date
    private var throttle: LogThrottle
    private let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    init(directory: URL, maxBytes: Int = 256 * 1024, throttleWindow: TimeInterval = 5, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.maxBytes = maxBytes
        self.now = now
        throttle = LogThrottle(window: throttleWindow)
    }

    var fileURL: URL { directory.appendingPathComponent("ipadn.log") }
    var rotatedURL: URL { directory.appendingPathComponent("ipadn.previous.log") }

    /// Repeats are judged on level and message only; the timestamp is added
    /// afterwards, or every new second would count as a different line.
    func append(_ level: AppLog.Level, _ message: String) {
        let date = now()
        let entry = "[" + level.rawValue + "] " + message
        switch throttle.decide(entry, at: date) {
        case .drop:
            return
        case .write(let text):
            writeToFile(formatter.string(from: date) + " " + text + "\n")
        case .writeWithSummary(let text, let count):
            let stamp = formatter.string(from: date)
            writeToFile(stamp + " [I] previous line repeated " + String(count) + "x\n")
            writeToFile(stamp + " " + text + "\n")
        }
    }

    private func writeToFile(_ line: String) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        if let attributes = try? fm.attributesOfItem(atPath: fileURL.path),
           let size = attributes[.size] as? NSNumber, size.intValue > maxBytes {
            try? fm.removeItem(at: rotatedURL)
            try? fm.moveItem(at: fileURL, to: rotatedURL)
        }
        guard let data = line.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
