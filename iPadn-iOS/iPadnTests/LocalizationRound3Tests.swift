import XCTest
@testable import iPadn

/// Round 3 item 1: every user-visible string added on the optimisation branch
/// must resolve to a translation. A missing key falls back to the Chinese
/// source text, so each assertion checks the English (and one zh-Hant) value
/// the compiled catalog actually returns, including the interpolated formats.
final class LocalizationRound3Tests: XCTestCase {
    private let en = Locale(identifier: "en")
    private let hant = Locale(identifier: "zh_TW")

    func testPlainKeysResolveInEnglish() {
        let expected: [(String.LocalizationValue, String)] = [
            ("重试下载", "Retry Download"),
            ("存储空间不足：还需约 ", "Not enough storage: about "),
            (" 才能下载这个应用", " more is needed to download this app"),
            ("无法读取已保存的安装 CA 私钥", "Can't read the saved installation CA private key"),
            ("包含账号凭据与设备标识", "Include Account Credentials and Device IDs"),
            ("设置加密密码（含凭据时必填）", "Encryption password (required with credentials)"),
            ("文件加密（必填）", "File Encryption (Required)"),
            ("签名与诊断", "Signing & Diagnostics"),
            ("签名类型", "Signing Type"),
            ("企业 / 通用签名", "Enterprise / Universal"),
            ("开发签名", "Development"),
            ("分发签名", "Distribution"),
            ("描述文件剩余有效期", "Profile Validity Left"),
            ("到期时间", "Expires"),
            ("调试权限 (get-task-allow)", "Debugging (get-task-allow)"),
            ("未启用", "Off"),
            ("签名描述文件", "Provisioning Profile"),
            ("未检测到（免签或永久签名）", "Not found (unsigned or permanent signing)"),
            ("共享容器 (App Group)", "Shared Container (App Group)"),
            ("可用", "Available"),
            ("未授予", "Not Granted"),
            ("本机安装证书", "On-Device Install Certificate"),
            ("未记录签发时间", "Issue date not recorded"),
            ("续期本机安装证书", "Renew On-Device Install Certificate"),
            ("描述文件已过期，请尽快重签", "The provisioning profile has expired. Re-sign soon."),
            ("安装证书已续期，已信任的根证书继续有效。",
             "Install certificate renewed. The root certificate you already trust stays valid."),
        ]
        for (key, value) in expected {
            XCTAssertEqual(AppText.text(key, in: en), value)
        }
    }

    func testInterpolatedKeysUseTheCatalogFormats() {
        let hours = 3
        let days = 2
        let issued = "Dec 7, 2026"
        XCTAssertEqual(AppText.text("不足 1 天（约 \(hours) 小时）", in: en), "Less than 1 day (about 3 h)")
        XCTAssertEqual(AppText.text("签名证书约 \(hours) 小时后过期，建议尽快重签或导出备份", in: en),
                       "The signing certificate expires in about 3 h. Re-sign or export a backup soon.")
        XCTAssertEqual(AppText.text("签名证书将在 \(days) 天后过期，建议尽快重签或导出备份", in: en),
                       "The signing certificate expires in 2 days. Re-sign or export a backup soon.")
        XCTAssertEqual(AppText.text("签发自 \(issued)", in: en), "Issued Dec 7, 2026")
    }

    func testBackupFooterNoLongerOffersPlainExportWithCredentials() {
        let footer: String.LocalizationValue = "导出或恢复应用设置、版本来源、关注与应用记录、最近搜索，以及全部 Apple 账号资料、自定义头像、Cookie、登录令牌、密码与设备凭证。包含账号凭据时必须设置密码加密；只导出设置与关注记录时可以明文导出。不包含已下载的安装包。"
        let english = AppText.text(footer, in: en)
        XCTAssertTrue(english.contains("must be password-encrypted"), english)
        XCTAssertTrue(english.contains("custom avatars"), english)
        XCTAssertTrue(AppText.text(footer, in: hant).contains("自訂頭像"))
        XCTAssertFalse(AppText.text(footer, in: hant).contains("或直接明文"))
        XCTAssertTrue(AppText.text(footer, in: hant).contains("必須設定密碼加密"))
    }

    /// 2.4.0 port: the decrypt-options footer now says the cleanup is on by default.
    func testStripMetadataFooterSaysOnByDefault() {
        let footer: String.LocalizationValue = "默认开启。完全解密将自动移除 META-INF、iTunesMetadata.plist、_MASReceipt 与 SC_Info；部分解密仍保留 SC_Info。"
        XCTAssertTrue(AppText.text(footer, in: en).hasPrefix("Enabled by default."))
        XCTAssertTrue(AppText.text(footer, in: hant).hasPrefix("預設開啟。"))
        XCTAssertEqual(AppText.text("商店地区：\("US")", in: en), "Storefront: US")
    }

    func testTraditionalChineseIsNotTheSimplifiedSource() {
        XCTAssertEqual(AppText.text("续期本机安装证书", in: hant), "續期本機安裝憑證")
        XCTAssertEqual(AppText.text("重试下载", in: hant), "重試下載")
    }

    /// The Lock Screen pause button is looked up in the widget extension's own
    /// catalog, not the app's.
    func testLiveActivityCatalogHasThePauseStrings() throws {
        guard let plugins = Bundle.main.builtInPlugInsURL,
              let appex = Bundle(url: plugins.appendingPathComponent("iPadnLiveActivity.appex")) else {
            throw XCTSkip("iPadnLiveActivity.appex is not embedded in this test host")
        }
        let path = try XCTUnwrap(appex.path(forResource: "en", ofType: "lproj"), "extension has no en.lproj")
        let english = try XCTUnwrap(Bundle(path: path))
        XCTAssertEqual(english.localizedString(forKey: "暂停", value: nil, table: "Localizable"), "Pause")
        XCTAssertEqual(english.localizedString(forKey: "暂停全部下载", value: nil, table: "Localizable"),
                       "Pause all downloads")
    }
}
