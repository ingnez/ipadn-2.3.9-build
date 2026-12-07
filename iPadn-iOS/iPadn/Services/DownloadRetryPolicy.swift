import Foundation

/// The narrow download rules from evaluation B3 (pre-flight space, transient
/// retries, poisoned resume data), as pure functions so they can be unit
/// tested without a URLSession or a real volume.
enum DownloadRetryPolicy {
    /// Retries per job for transient network failures only.
    static let maxAttempts = 2
    /// Headroom added on top of the package size: the ZIP rebuild during
    /// finish and a little slack.
    static let extraHeadroom: Int64 = 128 * 1024 * 1024

    /// -1001 timed out and -1005 connection lost say nothing about the link
    /// itself, so one more try is worth it. Offline and cancelled do not, and
    /// HTTP-level failures (403/416) must never loop against Apple.
    static func isTransient(domain: String, code: Int) -> Bool {
        domain == NSURLErrorDomain && (code == NSURLErrorTimedOut || code == NSURLErrorNetworkConnectionLost)
    }

    /// True when the failure may be retried and the job has retries left.
    static func shouldRetry(domain: String, code: Int, attempts: Int) -> Bool {
        isTransient(domain: domain, code: code) && attempts < maxAttempts
    }

    /// Backoff before the next attempt: 2 s, then 6 s.
    static func retryDelay(attempt: Int) -> TimeInterval {
        attempt <= 1 ? 2 : 6
    }

    /// A signed CDN link rejected with 403/410/416 can never serve the saved
    /// resume blob, so the blob is dropped and a fresh link is requested.
    static func clearsResumeData(status: Int?) -> Bool {
        guard let status else { return false }
        return [403, 410, 416].contains(status)
    }

    /// Space the download still needs: the bytes not yet on disk, plus a
    /// quarter of the whole package for the rebuilt ZIP and the fixed
    /// headroom. `downloaded` counts only when the transfer really resumes
    /// (a usable resume blob); a restart from zero passes 0.
    static func requiredBytes(expected: Int64, downloaded: Int64 = 0) -> Int64 {
        guard expected > 0 else { return 0 }
        let remaining = expected - min(max(downloaded, 0), expected)
        return remaining + expected / 4 + extraHeadroom
    }

    /// Unknown capacity means "go ahead": a failed measurement must never
    /// block a download the system would otherwise allow.
    static func hasRoom(expected: Int64, downloaded: Int64 = 0, available: Int64?) -> Bool {
        guard expected > 0 else { return true }
        guard let available else { return true }
        return available >= requiredBytes(expected: expected, downloaded: downloaded)
    }
}

/// Where the download pre-flight reads free space from. Injectable so the
/// space check can be tested without filling a real volume.
protocol VolumeCapacityReading {
    /// Bytes available for important usage, or nil when it cannot be measured.
    func availableBytes() -> Int64?
}

/// The volume holding Application Support, where downloads are staged.
struct SupportVolumeCapacity: VolumeCapacityReading {
    func availableBytes() -> Int64? {
        (try? LocalResources.support.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }
}
