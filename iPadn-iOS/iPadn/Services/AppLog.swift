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
    private static let maxBytes = 256 * 1024

    private static let directory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Logs", isDirectory: true)
    }()

    static var fileURL: URL { directory.appendingPathComponent("ipadn.log") }
    private static var rotatedURL: URL { directory.appendingPathComponent("ipadn.previous.log") }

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

    private static func write(_ level: Level, _ message: String) {
        switch level {
        case .debug: logger.debug("\(message, privacy: .public)")
        case .info: logger.info("\(message, privacy: .public)")
        case .warn: logger.warning("\(message, privacy: .public)")
        case .error: logger.error("\(message, privacy: .public)")
        }
        let line = Self.formatter.string(from: Date()) + " [" + level.rawValue + "] " + message + "\n"
        queue.async { append(line) }
    }

    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    /// Serialised by `queue`, so the throttle state needs no extra lock.
    private static var throttle = LogThrottle()

    private static func append(_ line: String) {
        switch throttle.decide(line, at: Date()) {
        case .drop:
            return
        case .write(let text):
            writeToFile(text)
        case .writeWithSummary(let text, let count):
            let stamp = Self.formatter.string(from: Date())
            writeToFile(stamp + " [I] previous line repeated " + String(count) + "x")
            writeToFile(text)
        }
    }

    private static func writeToFile(_ line: String) {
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
