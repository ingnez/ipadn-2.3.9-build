import AppIntents
import Foundation

/// The pause control on the download Live Activity (evaluation E2, iOS 17+).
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
        AppLog.info("pause all downloads from Live Activity")
        return .result()
        #endif
    }
}
