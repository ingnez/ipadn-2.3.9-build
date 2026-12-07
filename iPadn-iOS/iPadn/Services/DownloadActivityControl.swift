import AppIntents
import Foundation

/// What a Lock Screen pause button refers to, parsed from the Live Activity's
/// `leadKey` (`job:<uuid>` for an App Store download, `tf:<app id>` for a
/// TestFlight one). Pure, so the dispatch rule is unit tested.
enum LiveActivityPauseTarget: Equatable {
    case job(UUID)
    case testFlight(String)

    init?(key: String) {
        if key.hasPrefix("job:"), let id = UUID(uuidString: String(key.dropFirst(4))) {
            self = .job(id)
        } else if key.hasPrefix("tf:"), key.count > 3 {
            self = .testFlight(String(key.dropFirst(3)))
        } else {
            return nil
        }
    }
}

/// The pause-all control on the download Live Activity (evaluation E2, iOS 17+).
/// This file is compiled into the app and into the widget extension: the
/// extension builds the Lock Screen button, and the system performs the action
/// in the app's process, where the download queue lives.
@available(iOS 17.0, *)
struct PauseDownloadsLiveActivityIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "暂停全部下载"
    static var description = IntentDescription("暂停正在进行和等待中的下载，进度会保留。")
    static var openAppWhenRun: Bool = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if IPADN_WIDGET_EXTENSION
        // The extension's copy only declares the action for the view; the
        // system runs the app's copy below.
        return .result()
        #else
        let manager = AppContainer.shared.downloads
        await manager.loaded()
        manager.pauseAll()
        #if canImport(TestFlightKit)
        // TestFlight downloads have their own queue and were left running.
        TFHomeModel.shared.pauseAllDownloads()
        #endif
        AppLog.info("pause all downloads from Live Activity")
        return .result()
        #endif
    }
}

/// Pauses only the download the card is showing (E2 single-task pause).
@available(iOS 17.0, *)
struct PauseDownloadLiveActivityIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "暂停这个下载"
    static var description = IntentDescription("暂停锁屏卡片上显示的这个下载，进度会保留。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "任务")
    var key: String

    init() {}
    init(key: String) { self.key = key }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if IPADN_WIDGET_EXTENSION
        return .result()
        #else
        switch LiveActivityPauseTarget(key: key) {
        case .job(let id):
            let manager = AppContainer.shared.downloads
            await manager.loaded()
            manager.pause(id)
        case .testFlight(let appID):
            #if canImport(TestFlightKit)
            let model = TFHomeModel.shared
            if let item = model.activeDownloads.first(where: { $0.id == appID }) { model.pause(item.app) }
            #endif
            _ = appID
        case nil:
            break
        }
        AppLog.info("pause one download from Live Activity")
        return .result()
        #endif
    }
}
