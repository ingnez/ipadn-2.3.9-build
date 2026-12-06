import Foundation
import UserNotifications

/// Local notification categories, route payload helpers, and badge maintenance.
enum AppNotifications {
    static let routeKey = "route"
    static let jobIDKey = "jobID"
    static let downloadFailedCategory = "ipadn.download.failed"
    static let retryDownloadAction = "ipadn.download.retry"

    static func registerCategories() {
        let retry = UNNotificationAction(
            identifier: retryDownloadAction,
            title: AppText.text("重试下载"),
            options: []
        )
        let failedCategory = UNNotificationCategory(
            identifier: downloadFailedCategory,
            actions: [retry],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([failedCategory])
    }

    static func requestAuthorization(options: UNAuthorizationOptions = [.alert, .sound, .badge]) {
        UNUserNotificationCenter.current().requestAuthorization(options: options) { _, _ in }
    }

    static func updateBadgeCount(_ count: Int) {
        let clamped = max(0, count)
        UNUserNotificationCenter.current().setBadgeCount(clamped) { _ in }
    }

    static func clearBadge() {
        updateBadgeCount(0)
    }

    /// Converts a `userInfo["route"]` value into an `ipadn://` URL handled by `ToolStore.receiveExternalURL`.
    static func url(for route: String) -> URL? {
        let trimmed = route.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed == "downloads" {
            return URL(string: "ipadn://open?tab=downloads")
        }
        if trimmed == "updates" {
            return URL(string: "ipadn://open?tab=downloads")
        }
        if trimmed == "appUpdate" {
            return URL(string: "ipadn://open?page=appUpdate")
        }
        if trimmed == "accounts" {
            return URL(string: "ipadn://open?tab=accounts")
        }
        if trimmed == "search" {
            return URL(string: "ipadn://open?tab=search")
        }
        if trimmed.hasPrefix("search:") {
            let rawID = String(trimmed.dropFirst("search:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawID.isEmpty else { return URL(string: "ipadn://open?tab=search") }
            var components = URLComponents()
            components.scheme = "ipadn"
            components.host = "open"
            components.queryItems = [URLQueryItem(name: "id", value: rawID)]
            return components.url
        }
        return nil
    }
}
