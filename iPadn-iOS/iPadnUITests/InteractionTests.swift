import XCTest
import UIKit

final class InteractionTests: XCTestCase {
    /// The assertions here read Chinese copy, so the app runs in Chinese even
    /// when the simulator is set to another language. Each launch also replaces
    /// the feature flags, so a relaunch doesn't inherit an earlier `--accounts`.
    private static let languageArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    private static func launchableApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = languageArguments
        return app
    }

    /// Settings are grouped into pages; opens one from the first screen.
    private func openSettingsPage(_ name: String, in app: XCUIApplication) {
        let link = app.buttons["settings.page." + name]
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        link.tap()
    }

    func testTranslationSettingsAreOptInAndDoNotDownloadOnEnable() throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("Direct translation requires iOS 18") }
        let app = Self.launchableApp()
        app.launchArguments += ["--visual-preview", "--accounts"]
        func switchControl(for toggle: XCUIElement) -> XCUIElement {
            let inner = toggle.switches.firstMatch
            return inner.exists ? inner : toggle
        }
        func isClearOfBars(_ element: XCUIElement) -> Bool {
            guard element.exists else { return false }
            let winH = app.windows.firstMatch.frame.height
            let frame = element.frame
            guard winH > 0, frame.height > 0 else { return element.isHittable }
            return element.isHittable && frame.minY > 110 && frame.maxY < winH - 130
        }
        func openTranslationGroup() {
            let settings = app.buttons["accounts.settings"]
            for _ in 0..<4 { if settings.exists && settings.isHittable { break }; app.swipeUp() }
            XCTAssertTrue(settings.waitForExistence(timeout: 10)); settings.tap()
            XCTAssertFalse(app.buttons["settings.page.translation"].exists, "Translation must not add another settings page")
            openSettingsPage("appearance", in: app)
            let toggle = app.switches["settings.translation.direct"]
            for _ in 0..<6 { if isClearOfBars(switchControl(for: toggle)) { break }; app.swipeUp() }
            XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        }
        app.launch()
        openTranslationGroup()
        let direct = app.switches["settings.translation.direct"]
        if direct.value as? String == "1" {
            switchControl(for: direct).tap()
            let resetOff = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0'"), object: direct)
            _ = XCTWaiter.wait(for: [resetOff], timeout: 3)
        }
        XCTAssertFalse(app.buttons["settings.translation.prepare"].exists)
        for _ in 0..<4 { if isClearOfBars(switchControl(for: direct)) { break }; app.swipeUp() }
        switchControl(for: direct).tap()
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: direct)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 3), .completed, "Tapping the switch control must enable direct translation")
        let status = app.descendants(matching: .any)["settings.translation.status"].firstMatch
        for _ in 0..<4 { if status.exists && status.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["所需下载"].exists, "Enabling only checks availability; download requires an explicit tap")
        for _ in 0..<4 { if isClearOfBars(switchControl(for: direct)) { break }; app.swipeDown() }
        switchControl(for: direct).tap()
        let disabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0'"), object: direct)
        XCTAssertEqual(XCTWaiter.wait(for: [disabled], timeout: 3), .completed, "Tapping the switch control must disable direct translation")
        app.terminate()
        app.launch()
        openTranslationGroup()
        XCTAssertEqual(direct.value as? String, "0", "The user's mode choice must persist")
        XCTAssertFalse(app.buttons["settings.translation.prepare"].exists)
    }

    func testAppIDIsAlignedWithVersionInDetailHeader() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--detail"]
        app.launch()
        let copyID = app.buttons["app.copy-id"]
        let version = app.descendants(matching: .any)["app.version"].firstMatch
        XCTAssertTrue(copyID.waitForExistence(timeout: 10))
        XCTAssertTrue(version.waitForExistence(timeout: 5))
        XCTAssertTrue(version.label.hasPrefix("v26.5"), version.label) // PreviewData.favorite
        XCTAssertGreaterThan(copyID.frame.minX, version.frame.maxX)
        XCTAssertEqual(copyID.frame.midY, version.frame.midY, accuracy: 12)
        copyID.tap()
        attach("21-app-id-inline", app: app)
    }

    func testVersionHistoryShowsAnIconOnEachRowWithoutOpeningDetails() throws {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--detail", "--version-icons-preview"]
        app.launch()
        let first = app.descendants(matching: .any)["detail.version.icon.123456789"].firstMatch
        let second = app.descendants(matching: .any)["detail.version.icon.123456788"].firstMatch
        for _ in 0..<4 { if second.exists && second.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        let image = app.screenshot()
        let a = try screenshotPixel(image, at: CGPoint(x: first.frame.midX, y: first.frame.minY + 8), appFrame: app.frame)
        let b = try screenshotPixel(image, at: CGPoint(x: second.frame.midX, y: second.frame.minY + 8), appFrame: app.frame)
        XCTAssertNotEqual(Array(a.prefix(3)), Array(b.prefix(3)), "Each row must render its own cached image")
        XCTAssertTrue(app.buttons["detail.versions.refresh"].exists)
        attach("history-version-icons-inline", app: app)
    }

    func testMissingHistoricalIconNeverUsesCurrentStoreArtwork() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--detail", "--version-icons-preview", "--version-icon-missing-preview"]
        app.launch()
        let missing = app.descendants(matching: .any)["detail.version.icon-missing.123456788"].firstMatch
        for _ in 0..<4 { if missing.exists && missing.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(missing.waitForExistence(timeout: 10))
        XCTAssertEqual(missing.label, "未获取该版本图标")
        XCTAssertFalse(app.descendants(matching: .any)["detail.version.icon.123456788"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["detail.version.size.123456788"].exists)
        attach("history-version-icon-unavailable", app: app)
    }

    func testVersionHistoryDateRangeIncludesMatchesAndClearRestoresAllVersions() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--detail", "--version-dates-preview"]
        app.launch()
        let controls = app.buttons["按日期范围筛选"]
        for _ in 0..<4 { if controls.exists && controls.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(controls.waitForExistence(timeout: 10))
        controls.tap()
        let search = app.buttons["detail.versions.date.search"]
        for _ in 0..<3 { if search.exists && search.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertTrue(search.isEnabled)
        search.tap()
        let progress = app.staticTexts["detail.versions.date.progress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        XCTAssertEqual(progress.label, "已检查 3 / 3 个版本，找到 2 个")
        // The whole filter, its actions and the live result state stay one panel.
        attach("history-date-range-panel", app: app)
        // Collapse the controls to bring both result rows into one viewport.
        controls.tap()
        let included = app.staticTexts["detail.version.number.123456788"]
        for _ in 0..<3 { if included.exists && included.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(included.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["detail.version.number.123456787"].exists)
        attach("history-date-range-results", app: app)
        for _ in 0..<4 { if controls.isHittable { break }; app.swipeDown() }
        controls.tap()
        let clear = app.buttons["detail.versions.date.clear"]
        for _ in 0..<3 { if clear.exists && clear.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.tap()
        controls.tap()
        let restored = app.staticTexts["detail.version.number.123456787"]
        for _ in 0..<4 { if restored.exists && restored.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(restored.waitForExistence(timeout: 5))
        XCTAssertFalse(progress.exists)
    }

    func testVersionHistoryShowsEachPackagesOwnSize() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--detail"]
        app.launch()
        let newest = app.staticTexts["detail.version.size.123456789"]
        let older = app.staticTexts["detail.version.size.123456788"]
        // The screenshot strip may put the history below the first viewport.
        for _ in 0..<4 {
            if older.exists && older.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(newest.waitForExistence(timeout: 10))
        XCTAssertTrue(older.waitForExistence(timeout: 5))
        XCTAssertTrue(newest.label.contains("128"), newest.label)
        XCTAssertTrue(older.label.contains("96"), older.label)
        XCTAssertNotEqual(newest.label, older.label, "Old versions must not reuse the latest listing's size")
        attach("version-history-package-sizes", app: app)
    }

    func testVersionHistoryNativeMenuCopiesTheSelectedVersionID() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--detail"]
        app.launch()
        let version = app.staticTexts["detail.version.number.123456788"]
        for _ in 0..<4 {
            if version.exists && version.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(version.waitForExistence(timeout: 10))
        version.press(forDuration: 0.8)
        let copyID = app.buttons["detail.version.copy-id.123456788"]
        let copyNumber = app.buttons["detail.version.copy-number.123456788"]
        XCTAssertTrue(copyID.waitForExistence(timeout: 5))
        XCTAssertTrue(copyNumber.exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: copyID)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 5), .completed)
        version.press(forDuration: 0.8)
        XCTAssertTrue(copyID.waitForExistence(timeout: 5))
        copyID.tap()
        app.buttons["手动指定版本 ID"].tap()
        let field = app.textFields["内部版本 ID"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        // The system edit menu doesn't always open on the first press while the
        // keyboard is still animating in; press again, as a user would.
        let paste = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "粘贴")).firstMatch
        for _ in 0..<3 {
            field.press(forDuration: 0.8)
            if paste.waitForExistence(timeout: 3) { break }
            field.tap()
        }
        XCTAssertTrue(paste.exists)
        paste.tap()
        XCTAssertEqual(field.value as? String, "123456788", "Copy the selected old version, not the latest one")
    }

    func testVersionHistorySeparatesFactsAtLargeTextSizes() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--detail", "--large-text"]
        app.launch()
        let size = app.staticTexts["detail.version.size.123456789"]
        for _ in 0..<4 {
            if size.exists && size.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(size.waitForExistence(timeout: 10))
        let date = app.staticTexts["detail.version.date.123456789"]
        let identifier = app.staticTexts["detail.version.id.123456789"]
        XCTAssertTrue(date.exists)
        XCTAssertTrue(identifier.exists)
        XCTAssertGreaterThanOrEqual(size.frame.minY, date.frame.maxY - 1)
        XCTAssertGreaterThanOrEqual(identifier.frame.minY, size.frame.maxY - 1)
        attach("version-history-large-text", app: app)
    }

    func testDownloadPlatformBadgeAlignsWithFileSize() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--downloads"]
        app.launch()
        let size = app.descendants(matching: .any)["download.size.preview-1"].firstMatch
        let icons = app.descendants(matching: .any).matching(identifier: "download.platform.IPA")
        XCTAssertTrue(size.waitForExistence(timeout: 10))
        XCTAssertTrue(icons.firstMatch.waitForExistence(timeout: 10))
        // Every row has an IPA glyph; compare against the one in preview-1's
        // own row (the nearest), not whichever row the list puts first.
        let icon = icons.allElementsBoundByIndex.min { abs($0.frame.midY - size.frame.midY) < abs($1.frame.midY - size.frame.midY) } ?? icons.firstMatch
        // The platform glyph leads the version and size line.
        XCTAssertLessThan(icon.frame.maxX, size.frame.minX)
        XCTAssertEqual(icon.frame.midY, size.frame.midY, accuracy: 12)
        attach("22-download-platform-inline", app: app)
    }

    func testDownloadEditModeAllowsSelectingAndDeletingTasks() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--downloads"]
        app.launch()
        let edit = app.buttons["downloads.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        edit.tap()

        let deleteSelected = app.buttons["downloads.delete-selected"]
        XCTAssertTrue(deleteSelected.waitForExistence(timeout: 5))
        XCTAssertFalse(deleteSelected.isEnabled)
        let task = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "download.select.")).firstMatch
        XCTAssertTrue(task.waitForExistence(timeout: 5))
        task.tap()
        XCTAssertTrue(deleteSelected.isEnabled)
        XCTAssertTrue(app.staticTexts["已选 1 项"].exists)
        edit.tap()
        XCTAssertFalse(deleteSelected.exists)
    }

    func testCompletedActionsHaveEqualSizeAndOpenInstallationSettings() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--downloads"]
        app.launch()
        app.buttons["download.filter.menu"].tap()
        app.buttons["download.filter.已完成"].tap()
        let install = app.buttons["安装"].firstMatch
        if !install.waitForExistence(timeout: 10) { print(app.debugDescription) }
        XCTAssertTrue(install.exists)
        // Share lives in the row's swipe actions now; the card keeps only 安装.
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "download.export.")).firstMatch.exists)
        attach("17-completed-actions", app: app)
        install.tap()
        let settings = app.buttons["installation.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5)); settings.tap()
        let help = app.descendants(matching: .any)["installation.help"].firstMatch
        for _ in 0..<3 where !help.isHittable { app.swipeUp() }
        XCTAssertTrue(help.waitForExistence(timeout: 5))
        for _ in 0..<3 where !app.buttons["本机证书"].isHittable { app.swipeDown() }
        // One-tap installation is the default; the device-certificate mode is advanced.
        let localMode = app.buttons["本机证书"]
        XCTAssertTrue(localMode.waitForExistence(timeout: 5)); localMode.tap()
        XCTAssertTrue(app.buttons["installation.certificate"].waitForExistence(timeout: 5))
        attach("18-installation-settings", app: app)
        let create = app.buttons["installation.create-certificate"]
        if !create.isHittable { app.swipeUp() }
        XCTAssertTrue(create.waitForExistence(timeout: 5)); create.tap()
        XCTAssertTrue(app.buttons["installation.local-profile"].waitForExistence(timeout: 20))
        attach("20-local-certificate-created", app: app)
    }
    /// A custom local install address is saved on Return (not per keystroke),
    /// and saving it re-signs the device-created leaf to cover the address.
    func testCustomLocalInstallAddressRenewsCertificateOnReturn() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--downloads"]
        app.launch()
        app.buttons["download.filter.menu"].tap()
        app.buttons["download.filter.已完成"].tap()
        let install = app.buttons["安装"].firstMatch
        XCTAssertTrue(install.waitForExistence(timeout: 10)); install.tap()
        let settings = app.buttons["installation.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5)); settings.tap()
        let localMode = app.buttons["本机证书"]
        for _ in 0..<3 where localMode.exists && !localMode.isHittable { app.swipeDown() }
        XCTAssertTrue(localMode.waitForExistence(timeout: 5)); localMode.tap()
        let create = app.buttons["installation.create-certificate"]
        if !create.isHittable { app.swipeUp() }
        XCTAssertTrue(create.waitForExistence(timeout: 5)); create.tap()
        // Preview data may already hold a certificate: confirm the replacement.
        let replace = app.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["替换", "重新创建", "创建"])).firstMatch
        if replace.waitForExistence(timeout: 2) { replace.tap() }
        XCTAssertTrue(app.buttons["installation.local-profile"].waitForExistence(timeout: 20))
        // Let the "certificate created" notice leave the top of the screen.
        let created = app.buttons["notice.banner"]
        _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: created)], timeout: 8)

        let field = app.textFields["installation.local-host"]
        if !field.isHittable { app.swipeDown() }
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        let current = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 2))
        field.typeText("install.example.com")
        let renewed = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label BEGINSWITH %@",
                                                       "notice.banner", "安装证书已续期")).firstMatch
        // Typing alone saves nothing, so nothing is renewed yet.
        XCTAssertFalse(renewed.waitForExistence(timeout: 3), "address was saved before Return")
        field.typeText("\n")
        let shown = renewed.waitForExistence(timeout: 20)
        attach("20b-custom-host-renewed", app: app)
        XCTAssertTrue(shown, "certificate was not renewed for the new address")
        XCTAssertEqual(field.value as? String, "install.example.com")
    }
    func testSystemActuallyChangesAlternateIconAndRestoresDefault() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--accounts", "--system-icon-test"]
        app.launch()
        let settings = app.buttons["accounts.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        openSettingsPage("appearance", in: app)
        let flat = app.buttons["settings.icon.flat"]
        let dimensional = app.buttons["settings.icon.dimensional"]
        if !flat.isHittable { app.swipeUp() }
        XCTAssertTrue(flat.waitForExistence(timeout: 15))
        if !flat.isHittable { app.swipeUp() }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        // iOS confirms each icon change with an alert, and the completion
        // handler only fires once it is dismissed. A throttled (EAGAIN)
        // request is retried by the app and raises its own alert later, so
        // keep dismissing alerts for the whole wait, as a user would.
        func waitUntilSelected(_ button: XCUIElement, timeout: TimeInterval) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if button.value as? String == "已选中" && button.isEnabled { return true }
                if springboard.alerts.firstMatch.exists { springboard.alerts.firstMatch.buttons.firstMatch.tap() }
                else if app.alerts.firstMatch.exists { app.alerts.firstMatch.buttons.firstMatch.tap() }
                RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            }
            return button.value as? String == "已选中"
        }
        #if !targetEnvironment(simulator)
        if flat.isSelected {
            dimensional.tap()
            XCTAssertTrue(waitUntilSelected(dimensional, timeout: 40))
        }
        #endif
        if !flat.isSelected { flat.tap() }
        XCTAssertTrue(waitUntilSelected(flat, timeout: 40))
        attach("19-system-icon-switch", app: app)
        // Switch back in a later session, as a person would after seeing the
        // new icon: SpringBoard refuses a second change while the first one's
        // confirmation is still on screen.
        app.terminate()
        app.launch()
        let settingsAgain = app.buttons["accounts.settings"]
        XCTAssertTrue(settingsAgain.waitForExistence(timeout: 15))
        settingsAgain.tap()
        openSettingsPage("appearance", in: app)
        if !dimensional.isHittable { app.swipeUp() }
        XCTAssertTrue(dimensional.waitForExistence(timeout: 15))
        if !dimensional.isHittable { app.swipeUp() }
        XCTAssertEqual(flat.value as? String, "已选中", "The system kept the alternate icon across launches")
        #if targetEnvironment(simulator)
        // The iOS 26 simulator never completes setAlternateIconName(nil); restoring
        // the primary icon is verified on a device (confirmed working there).
        #else
        dimensional.tap()
        // The app retries a throttled change for about a minute.
        let restored = waitUntilSelected(dimensional, timeout: 90)
        if !restored {
            let status = app.staticTexts["settings.icon.status"]
            print("ICON-DIAG status=\(status.exists ? status.label : "none") enabled=\(dimensional.isEnabled)")
            print("ICON-DIAG springboard=\(springboard.debugDescription.prefix(3000))")
            attach("19b-icon-restore-stalled", app: app)
        }
        XCTAssertTrue(restored)
        #endif
    }

    func testIconSelectionAndSearchSubmitControl() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--accounts"]
        app.launch()
        let settings = app.buttons["accounts.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10)); settings.tap()
        openSettingsPage("appearance", in: app)
        let dimensional = app.buttons["settings.icon.dimensional"]
        let flat = app.buttons["settings.icon.flat"]
        if !flat.isHittable { app.swipeUp() }
        XCTAssertTrue(flat.waitForExistence(timeout: 5))
        XCTAssertTrue(dimensional.isSelected)
        // The change is applied asynchronously; a row that did not take the tap gets a second one.
        func choose(_ button: XCUIElement) -> Bool {
            // The row's value is what VoiceOver reads; the waitUntilSelected check above uses it too.
            let selected = NSPredicate(format: "value == '已选中' AND isEnabled == true")
            for _ in 0..<2 {
                // The swipe that brought 扁平 into view can leave 立体 under the
                // navigation bar, where a tap lands on the bar instead (isHittable
                // still reports true there), so keep the row clear of both bars.
                let nav = app.navigationBars.firstMatch, tabs = app.tabBars.firstMatch
                let top = nav.exists ? nav.frame.maxY : 120
                let bottom = tabs.exists ? tabs.frame.minY : app.frame.maxY - 100
                for _ in 0..<3 where button.frame.minY < top || button.frame.maxY > bottom {
                    if button.frame.minY < top { app.swipeDown(velocity: .slow) } else { app.swipeUp(velocity: .slow) }
                }
                button.tap()
                if XCTWaiter().wait(for: [expectation(for: selected, evaluatedWith: button)], timeout: 5) == .completed {
                    return true
                }
            }
            for row in [dimensional, flat] {
                print("ICON-DIAG \(row.identifier) value=\(row.value ?? "nil") selected=\(row.isSelected) enabled=\(row.isEnabled) hittable=\(row.isHittable) frame=\(row.frame)")
            }
            print("ICON-DIAG alerts=\(app.alerts.count) status=\(app.staticTexts["settings.icon.status"].exists)")
            return false
        }
        XCTAssertTrue(choose(flat))
        XCTAssertTrue(choose(dimensional))
        print("ICON-DIAG restored dimensional selected=\(dimensional.isSelected) flat selected=\(flat.isSelected)")
        attach("16-icon-settings", app: app)
        app.terminate()
        app.launchArguments = Self.languageArguments + ["--visual-preview"]
        app.launch()
        // App Store search bar: a capsule field that searches from the
        // keyboard; the clear control appears once something is typed.
        let input = app.textFields["应用名称、App ID 或链接"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["search.submit"].exists)
        XCTAssertFalse(app.buttons["清空输入"].exists)
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        for _ in 0..<3 {
            input.tap()
            if XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: focused, object: input)], timeout: 2) == .completed {
                break
            }
        }
        input.typeText("Test")
        XCTAssertTrue(app.buttons["清空输入"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["切换或管理账号"].exists)
    }
    func testFiltersAndDeleteConfirmation() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--downloads"]
        app.launch()
        let menu = app.buttons["download.filter.menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        for title in ["全部", "进行中", "已暂停", "已完成", "失败"] {
            menu.tap()
            let button = app.buttons["download.filter." + title]
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            XCTAssertTrue(button.isHittable)
            XCTAssertGreaterThanOrEqual(button.frame.minX, 0)
            XCTAssertLessThanOrEqual(button.frame.maxX, app.frame.maxX)
            button.tap()
        }
        menu.tap(); app.buttons["download.filter.全部"].tap()
        let row = app.descendants(matching: .any)["download.task.preview-2.paused"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        revealActions(on: row)
        let delete = app.buttons["删除"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        attach("10-download-swipe", app: app)
        delete.tap()
        // Swipe removes immediately and offers Undo, without confirmation.
        let undo = app.buttons["notice.undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        undo.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists, "Swipe delete must not ask for confirmation")
        row.press(forDuration: 0.7)
        let longDelete = app.buttons["删除任务及文件"].firstMatch
        XCTAssertTrue(longDelete.waitForExistence(timeout: 5))
        longDelete.tap()
        // Deleting from the menu asks first, in the system alert (actionConfirmation).
        let alert = deleteConfirmation(in: app)
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        let cancel = alert.buttons["取消"], confirm = alert.buttons["删除任务与文件"]
        XCTAssertTrue(cancel.isHittable)
        XCTAssertTrue(confirm.isHittable)
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "已下载的安装包也会一并删除")).firstMatch.exists)
        attach("12-delete-confirmation", app: app)
        cancel.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: alert)
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 5), .completed, "Cancel must close the confirmation")
        row.press(forDuration: 0.7); longDelete.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5)); confirm.tap()
        let notice = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "已删除 1 项任务与文件")).firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertLessThan(notice.frame.midY, app.frame.midY, "操作提示应该位于上方，不遮挡底部操作")
        attach("14-task-toast", app: app)
        XCTAssertFalse(row.exists)
    }

    func testWrappedSearchChipsRetainTheirOwnRoundedEdges() throws {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--history-wrap-preview"]
        app.launch()
        let first = app.buttons["history.效率工具"]
        let last = app.buttons["history.@"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        let upperFrame = first.frame
        let wrappedCandidates = ["history.照片编辑", "history.Apple Music", "history.@"].map { app.buttons[$0] }
        guard let lower = wrappedCandidates.first(where: {
            $0.exists && $0.frame.minY > upperFrame.maxY && abs($0.frame.minX - upperFrame.minX) < 2
        }) else {
            return XCTFail("The fixture must wrap to exercise both grouped-cell corners")
        }
        let lowerFrame = lower.frame
        let screenshot = app.screenshot()
        for (frame, fraction) in [(upperFrame, CGFloat(0.22)), (lowerFrame, CGFloat(0.78))] {
            // Just inside each capsule arc, but outside the old cell mask.
            // The neighboring transparent inset supplies the page color.
            let inside = try screenshotPixel(screenshot, at: CGPoint(x: frame.minX + 4, y: frame.minY + frame.height * fraction), appFrame: app.frame)
            let page = try screenshotPixel(screenshot, at: CGPoint(x: frame.minX - 4, y: frame.midY), appFrame: app.frame)
            let gain = zip(inside.prefix(3), page.prefix(3)).reduce(0) { $0 + Int($1.0) - Int($1.1) }
            XCTAssertGreaterThan(gain, 15, "Both left-hand capsule arcs must remain visible, not cut by the list cell")
        }
        attach("search-wrapped-capsule-edges", app: app)
    }

    func testInstalledAppWithoutStoreListingStillOpensLocalDetails() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--installed", "--installed-missing-preview"]
        app.launch()
        let row = app.buttons["installed.app.notion.id"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let bundleID = app.descendants(matching: .any)["installed.field.bundle-id"].firstMatch
        XCTAssertTrue(bundleID.waitForExistence(timeout: 5))
        XCTAssertEqual(bundleID.value as? String, "notion.id")
        let version = app.descendants(matching: .any)["installed.field.version"].firstMatch
        XCTAssertTrue(version.exists)
        XCTAssertEqual(version.value as? String, "1.7.353")
        XCTAssertTrue(app.staticTexts["当前地区未查到商店资料"].exists)
        XCTAssertTrue(app.staticTexts["未查到资料不代表应用已下架，也不影响查看本机信息。"].exists)
        XCTAssertTrue(app.buttons["installed.lookup.retry"].exists)
        attach("installed-missing-store-local-info", app: app)
    }

    func testInstalledAppStoreFailureCanRetryWithoutLosingLocalDetails() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--installed", "--installed-failed-preview"]
        app.launch()
        let row = app.buttons["installed.app.com.netflix.Netflix"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.staticTexts["商店查询失败"].waitForExistence(timeout: 5))
        let bundleID = app.descendants(matching: .any)["installed.field.bundle-id"].firstMatch
        XCTAssertTrue(bundleID.exists)
        XCTAssertEqual(bundleID.value as? String, "com.netflix.Netflix")
        XCTAssertFalse(app.staticTexts["当前地区未查到商店资料"].exists)
        app.buttons["installed.lookup.retry"].tap()
        let details = app.buttons["installed.store-details"]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        XCTAssertTrue(bundleID.exists, "Regrouping must not pop the local details page")
        XCTAssertEqual(bundleID.value as? String, "com.netflix.Netflix")
        details.tap()
        XCTAssertTrue(app.buttons["app.copy-id"].waitForExistence(timeout: 10))
        attach("installed-store-retry-restores-details", app: app)
    }

    func testInstalledAppWithoutStoreIDStillOpensLocalDetails() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--installed"]
        app.launch()
        let row = app.buttons["installed.app.com.example.tool"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        for _ in 0..<3 {
            if row.isHittable { break }
            app.swipeUp()
        }
        row.tap()
        let bundleID = app.descendants(matching: .any)["installed.field.bundle-id"].firstMatch
        XCTAssertTrue(bundleID.waitForExistence(timeout: 5))
        XCTAssertEqual(bundleID.value as? String, "com.example.tool")
        XCTAssertTrue(app.staticTexts["installed.lookup.no-id"].exists)
        XCTAssertFalse(app.buttons["installed.lookup.retry"].exists)
        attach("installed-local-only-info", app: app)
    }

    func testInstalledAppsUsesNeutralRecognitionHeading() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--installed"]
        app.launch()
        let heading = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "App Store 未识别的应用")).firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "App Store 不认的应用")).firstMatch.exists)
        attach("installed-app-recognition-heading", app: app)
    }

    func testHistoryAndFavoriteActions() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview"]
        app.launch()
        // Recent searches are chips; a long press offers Delete.
        let history = app.buttons["history.效率工具"]
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        history.press(forDuration: 1.0)
        XCTAssertTrue(app.buttons["删除"].firstMatch.waitForExistence(timeout: 5))
        attach("11-history-menu", app: app)
        // Dismissing the menu leaves the chip and runs no search.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
        let closed = NSPredicate(format: "exists == false")
        expectation(for: closed, evaluatedWith: app.buttons["删除"].firstMatch)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        let favorite = app.buttons["favorite.preview-app"]
        XCTAssertTrue(favorite.waitForExistence(timeout: 5))
        revealActions(on: favorite)
        XCTAssertTrue(app.buttons["取消关注"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["app.copy-id"].exists, "Swiping a favorite must not navigate")
        favorite.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        expectation(for: closed, evaluatedWith: app.buttons["取消关注"].firstMatch)
        waitForExpectations(timeout: 5)
        favorite.tap()
        // The preview starts signed out, so the primary control is Login,
        // not detail.get. Copy ID is present in either authentication state.
        XCTAssertTrue(app.buttons["app.copy-id"].waitForExistence(timeout: 10))
        app.terminate()
    }

    func testAccountSwipeAndSourceSettings() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--accounts"]
        app.launch()
        let account = app.buttons["account.demo@example.com"]
        XCTAssertTrue(account.waitForExistence(timeout: 10)); revealActions(on: account)
        let remove = app.buttons["移除"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        attach("13-account-swipe", app: app)
        remove.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.buttons["移除账号"].exists)
        alert.buttons["取消"].tap()
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: alert)
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 5), .completed, "Cancel must close the confirmation")
        XCTAssertTrue(account.waitForExistence(timeout: 5))
        app.buttons["accounts.settings"].tap()
        openSettingsPage("sources", in: app)
        let source = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "settings.source.")).firstMatch
        for _ in 0..<8 where !source.isHittable { app.swipeUp() }
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        source.tap()
        XCTAssertTrue(app.textFields["来源名称"].waitForExistence(timeout: 5))
        app.terminate()
    }

    func testDownloadImportPickerCanBeCancelled() {
        // The Files UI starts in a separate process. Keep its cold-start
        // budget independent of the history and account/settings scenarios;
        // all assertions stay covered under the same 120-second test cap.
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--downloads"]
        app.launch()
        let add = app.buttons["downloads.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 10)); add.tap()
        XCTAssertTrue(app.buttons["downloads.import"].waitForExistence(timeout: 5))
        app.buttons["downloads.import"].tap()
        let pickerCancel = app.buttons.matching(NSPredicate(format: "label IN %@ OR identifier IN %@",
            ["Cancel", "取消", "Close", "关闭"], ["Cancel", "Close"])).firstMatch
        // The Files picker runs in its own process and has taken over 11 s to appear on CI runners.
        XCTAssertTrue(pickerCancel.waitForExistence(timeout: 45))
        attach("15-import-picker", app: app)
        pickerCancel.tap()
        XCTAssertTrue(add.waitForExistence(timeout: 5))
    }
    func testHistoryDeletionHasNoUndoCountdown() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview"]
        app.launch()
        let history = app.buttons["history.效率工具"]
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        history.press(forDuration: 1.0)
        let delete = app.buttons["删除"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: history)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed)
        XCTAssertFalse(app.buttons["notice.undo"].exists)
    }

    func testFullDownloadSwipeDeletesWithoutConfirmationAndUndoRestores() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--downloads", "--stress-records=100"]
        app.launch()
        let row = app.descendants(matching: .any)["download.task.stress-0.paused"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)))
        let undo = app.buttons["notice.undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        undo.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists, "A full swipe deletes without confirmation")
        // Existence alone misses a stale transparent window overlay: prove a
        // real toolbar tap still reaches the restored list after Undo.
        app.buttons["downloads.edit"].tap()
        XCTAssertTrue(app.buttons["downloads.select-all"].waitForExistence(timeout: 5))
        app.buttons["downloads.edit"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
    }

    func testCompactNoticeAndAccessibleConfirmation() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--notice-preview"]
        app.launch()
        let notice = app.buttons["notice.banner"]
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(notice.frame.height, 44)
        XCTAssertLessThanOrEqual(notice.frame.height, 48)
        XCTAssertLessThanOrEqual(notice.frame.width, 320)
        attach("23-compact-notice", app: app)
        // The padded edge must dismiss too, beyond the text's ink bounds.
        notice.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)).tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: notice)
        waitForExpectations(timeout: 5)
        app.terminate()

        // The largest supported Dynamic Type size must wrap and scroll,
        // while both destructive and cancel controls stay reachable.
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--downloads", "--largest-text", "--dark"]
        app.launch()
        let edit = app.buttons["downloads.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 10)); edit.tap()
        let task = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "download.select.")).firstMatch
        XCTAssertTrue(task.waitForExistence(timeout: 5))
        // At the largest text size a row can be taller than the room above the
        // edit bar, so a tap at its centre may land on the bar instead. Tap its
        // top edge; if nothing got selected, fall back to Select All. Either
        // way the count label must say something is selected before Delete.
        task.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.08)).tap()
        let count = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ AND NOT (label BEGINSWITH %@)", "已选 ", "已选 0 ")).firstMatch
        if !count.waitForExistence(timeout: 3) {
            attach("24a-row-tap-did-not-select", app: app)
            let all = app.buttons["downloads.select-all"]
            XCTAssertTrue(all.waitForExistence(timeout: 5)); all.tap()
        }
        XCTAssertTrue(count.waitForExistence(timeout: 5), "a task must be selected before Delete")
        let selectedLabel = count.label
        let deleteSelected = app.buttons["downloads.delete-selected"]
        XCTAssertTrue(deleteSelected.waitForExistence(timeout: 5))
        XCTAssertTrue(deleteSelected.isEnabled, "Delete must be enabled once a task is selected")
        deleteSelected.tap()
        // The confirmation is the system alert; at the largest text size it
        // must stay on screen with its message and both buttons reachable.
        let alert = deleteConfirmation(in: app)
        if !alert.waitForExistence(timeout: 5) { attach("24b-no-alert-after-delete", app: app) }
        XCTAssertTrue(alert.exists, "Delete Selected must ask in the system alert")
        XCTAssertGreaterThanOrEqual(alert.frame.minX, 0)
        XCTAssertLessThanOrEqual(alert.frame.maxX, app.frame.maxX)
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "已下载的安装包也会一并删除")).firstMatch.exists)
        let confirm = alert.buttons["删除任务与文件"], cancel = alert.buttons["取消"]
        for _ in 0..<4 where !cancel.isHittable { alert.swipeUp() }
        XCTAssertTrue(cancel.isHittable)
        for _ in 0..<4 where !confirm.isHittable { alert.swipeDown() }
        XCTAssertTrue(confirm.isHittable)
        attach("24-accessible-confirmation", app: app)
        for _ in 0..<4 where !cancel.isHittable { alert.swipeUp() }
        cancel.tap()
        XCTAssertTrue(app.staticTexts[selectedLabel].waitForExistence(timeout: 5), "Cancel must preserve the selection")
    }

    // Keep every list size under its own unchanged per-test watchdog.
    func testDownloadList100RowsLaunchesAndScrolls() { checkDownloadList(count: 100) }
    func testDownloadList500RowsLaunchesAndScrolls() { checkDownloadList(count: 500) }
    func testDownloadList1000RowsLaunchesAndScrolls() { checkDownloadList(count: 1000) }

    private func checkDownloadList(count: Int) {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--downloads", "--stress-records=\(count)"]
        let started = Date()
        app.launch()
        XCTAssertTrue(app.buttons["downloads.edit"].waitForExistence(timeout: 15))
        print("PERF downloads rows=\(count) launch-to-controls=\(Date().timeIntervalSince(started))s")
        let first = app.descendants(matching: .any)["download.task.stress-0.paused"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        app.swipeUp()
        XCTAssertFalse(first.isHittable, "The list must actually scroll, not just accept the gesture")
        app.swipeDown()
        XCTAssertTrue(app.buttons["downloads.edit"].exists)
        attach("stress-\(count)", app: app)
        app.terminate()
    }

    func testDownloadCompletionOffersInstallAndCompletedRowsDoNotReplay() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--downloads", "--completion-preview"]
        app.launch()
        let pause = app.buttons["暂停"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout: 10))
        pause.tap() // Preview-only: running -> processing -> completed; no real download.
        let install = app.buttons["download.install.preview-1"]
        XCTAssertTrue(install.waitForExistence(timeout: 8), "The completion check must give way to Install")
        XCTAssertFalse(pause.exists)
        XCTAssertTrue(app.descendants(matching: .any)["download.task.preview-1.completed"].firstMatch.exists)
        attach("completion-offers-install", app: app)
        app.terminate()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--downloads"]
        app.launch()
        XCTAssertTrue(app.buttons["download.install.1232780281"].waitForExistence(timeout: 10), "Previously completed rows must offer Install without replaying the celebration")
    }

    func testTabReselectScrollsToTopWithoutResettingOnTabSwitch() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--downloads", "--stress-records=100"]
        app.launch()
        let first = app.descendants(matching: .any)["download.task.stress-0.paused"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        app.swipeUp()
        XCTAssertFalse(first.isHittable)
        let tabs = app.tabBars.firstMatch
        tabs.buttons["搜索"].tap()
        tabs.buttons["下载"].tap()
        XCTAssertFalse(first.isHittable, "Returning to Downloads must retain its scroll position")
        tabs.buttons["下载"].tap()
        let backAtTop = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: first)
        XCTAssertEqual(XCTWaiter.wait(for: [backAtTop], timeout: 5), .completed, "Reselecting Downloads must scroll to the first task")
    }

    func testDownloadSwipeSurfaceScreenshotsInBothDirections() throws {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--downloads"]
        app.launch()
        let row = app.descendants(matching: .any)["download.task.preview-2.paused"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        // Just outside the resting cell, but INSIDE the translated card after
        // a right swipe. A native inset-grouped cell mask used to leave this
        // pixel as page background, truncating the moving surface early.
        let probe = CGPoint(x: app.frame.maxX - 3, y: row.frame.minY + 3)
        let resting = try screenshotPixel(app.screenshot(), at: probe, appFrame: app.frame)
        revealActions(on: row)
        let delete = app.buttons["删除"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        attach("download-card-surface-left", app: app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: delete)
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 5), .completed)
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5)))
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        // Both edges are captured: the moving surface must keep its own
        // rounded corners, rather than being clipped to the resting row.
        attach("download-card-surface-right", app: app)
        let translated = try screenshotPixel(app.screenshot(), at: probe, appFrame: app.frame)
        let brightnessGain = zip(translated.prefix(3), resting.prefix(3)).reduce(0) { $0 + Int($1.0) - Int($1.1) }
        XCTAssertGreaterThan(brightnessGain, 20, "The white card must extend beyond the resting cell's right boundary")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        let closedAgain = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: delete)
        XCTAssertEqual(XCTWaiter.wait(for: [closedAgain], timeout: 5), .completed)
        let restored = try screenshotPixel(app.screenshot(), at: probe, appFrame: app.frame)
        for (before, after) in zip(resting, restored) {
            XCTAssertLessThanOrEqual(abs(Int(before) - Int(after)), 2, "Closing must restore the resting card and page margin")
        }
    }

    /// Normalize to RGBA, independent of simulator pixel format and scale.
    private func screenshotPixel(_ screenshot: XCUIScreenshot, at point: CGPoint, appFrame: CGRect) throws -> [UInt8] {
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let sx = CGFloat(image.width) / appFrame.width, sy = CGFloat(image.height) / appFrame.height
        let sample = try XCTUnwrap(image.cropping(to: CGRect(x: ((point.x - appFrame.minX) * sx).rounded(.down),
                                                           y: ((point.y - appFrame.minY) * sy).rounded(.down), width: 1, height: 1)))
        var rgba = [UInt8](repeating: 0, count: 4)
        try rgba.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                                 bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return rgba
    }

    func testNativeTaskMenuDismissesAndOpensDetails() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--downloads", "--stress-records=100"]
        app.launch()
        let first = app.descendants(matching: .any)["download.task.stress-0.paused"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        first.press(forDuration: 0.7)
        let details = app.buttons["任务详情"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["任务详情"].exists, "Long press must not also tap the row")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: details)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed)
        first.press(forDuration: 0.7)
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        details.tap()
        XCTAssertTrue(app.navigationBars["任务详情"].waitForExistence(timeout: 5))
    }

    func testPrioritizeDelistedSearchToggleDefaultOnAndTogglesCleanly() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--accounts"]
        app.launch()
        let settings = app.buttons["accounts.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10)); settings.tap()
        openSettingsPage("appearance", in: app)
        let toggle = app.switches["settings.prioritize-delisted-search"]
        for _ in 0..<5 { if toggle.exists && toggle.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertEqual(toggle.value as? String, "1", "Prioritize delisted apps toggle must default to ON")
        let target = toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle
        target.tap()
        XCTAssertEqual(toggle.value as? String, "0")
        target.tap()
        XCTAssertEqual(toggle.value as? String, "1")
        app.terminate()
    }

    func testAppDetailScreenshotsToggleDefaultOnAndPersists() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--accounts"]
        func openAppearance() {
            let settings = app.buttons["accounts.settings"]
            XCTAssertTrue(settings.waitForExistence(timeout: 10)); settings.tap()
            openSettingsPage("appearance", in: app)
        }
        app.launch()
        openAppearance()
        let toggle = app.switches["settings.show-screenshots"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertEqual(toggle.value as? String, "1")
        let control = toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle
        control.tap()
        XCTAssertEqual(toggle.value as? String, "0")
        app.terminate()

        app.launch()
        openAppearance()
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertEqual(toggle.value as? String, "0")
        let restore = toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle
        restore.tap()
        XCTAssertEqual(toggle.value as? String, "1")
        app.terminate()
    }

    func testAppDetailReviewsToggleDefaultOnPersistsAndHidesCard() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--accounts"]
        func openAppearance() {
            let settings = app.buttons["accounts.settings"]
            XCTAssertTrue(settings.waitForExistence(timeout: 10)); settings.tap()
            openSettingsPage("appearance", in: app)
        }
        app.launch()
        openAppearance()
        let toggle = app.switches["settings.show-reviews"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertEqual(toggle.value as? String, "1")
        let control = toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle
        control.tap()
        XCTAssertEqual(toggle.value as? String, "0")
        app.terminate()

        // Launch detail view directly with reviews disabled and verify ReviewsCard is not mounted.
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--detail"]
        app.launch()
        XCTAssertTrue(app.buttons["app.copy-id"].waitForExistence(timeout: 10))
        for _ in 0..<2 { app.swipeUp() }
        XCTAssertFalse(app.descendants(matching: .any)["detail.reviews"].firstMatch.exists)
        app.terminate()

        // Restore default ON and verify ReviewsCard is shown again.
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--accounts"]
        app.launch()
        openAppearance()
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertEqual(toggle.value as? String, "0")
        let restore = toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle
        restore.tap()
        XCTAssertEqual(toggle.value as? String, "1")
        app.terminate()

        app.launchArguments = Self.languageArguments + ["--visual-preview", "--detail"]
        app.launch()
        let reviewsLink = app.descendants(matching: .any)["detail.reviews"].firstMatch
        for _ in 0..<4 { if reviewsLink.exists { break }; app.swipeUp() }
        XCTAssertTrue(reviewsLink.waitForExistence(timeout: 10))
        app.terminate()
    }

    func testAccountsPageExposesProfileBackupActions() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--accounts"]
        app.launch()
        XCTAssertFalse(app.buttons["accounts.export-profiles"].exists)
        XCTAssertFalse(app.buttons["accounts.import-profiles"].exists)

        let settings = app.buttons["accounts.settings"]
        for _ in 0..<4 { if settings.exists { break }; app.swipeUp() }
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()

        let maintenance = app.buttons["settings.page.maintenance"]
        XCTAssertTrue(maintenance.waitForExistence(timeout: 10))
        maintenance.tap()

        let exportButton = app.buttons["settings.export-backup"]
        let importButton = app.buttons["settings.import-backup"]
        XCTAssertTrue(exportButton.waitForExistence(timeout: 10))
        XCTAssertTrue(importButton.waitForExistence(timeout: 5))
        XCTAssertTrue(exportButton.isEnabled)
        XCTAssertTrue(importButton.isEnabled)
        app.terminate()
    }

    func testProModeTogglePreservesSettingsNavigationAndReentry() {
        func switchControl(for toggle: XCUIElement) -> XCUIElement {
            let inner = toggle.switches.firstMatch
            return inner.exists ? inner : toggle
        }
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--accounts"]
        app.launch()

        let settings = app.buttons["accounts.settings"]
        _ = app.windows.firstMatch.waitForExistence(timeout: 10)
        for _ in 0..<4 { if settings.exists && settings.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()

        let proToggle = app.switches["settings.pro-mode"]
        for _ in 0..<5 { if proToggle.exists && switchControl(for: proToggle).isHittable { break }; app.swipeUp() }
        XCTAssertTrue(proToggle.waitForExistence(timeout: 10))
        if proToggle.value as? String == "1" {
            switchControl(for: proToggle).tap()
            let offFirst = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0'"), object: proToggle)
            _ = XCTWaiter.wait(for: [offFirst], timeout: 3)
        }
        switchControl(for: proToggle).tap()
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: proToggle)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 3), .completed)

        let credentials = app.buttons["settings.credentials"]
        for _ in 0..<3 { if credentials.exists && credentials.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(credentials.waitForExistence(timeout: 5))
        credentials.tap()
        XCTAssertTrue(app.buttons["pro.edit-device"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(proToggle.waitForExistence(timeout: 5))

        app.navigationBars.buttons.element(boundBy: 0).tap()
        for _ in 0..<4 { if settings.exists && settings.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(app.buttons["settings.page.downloads"].waitForExistence(timeout: 5))

        for _ in 0..<5 { if proToggle.exists && switchControl(for: proToggle).isHittable { break }; app.swipeUp() }
        XCTAssertTrue(proToggle.waitForExistence(timeout: 5))
        switchControl(for: proToggle).tap()
        let disabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0'"), object: proToggle)
        XCTAssertEqual(XCTWaiter.wait(for: [disabled], timeout: 3), .completed)
        app.terminate()
    }

    func testAccountsInstalledAppsSubNavigationPushesCleanly() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--accounts"]
        app.launch()

        _ = app.windows.firstMatch.waitForExistence(timeout: 10)
        let installedApps = app.buttons["accounts.installed-apps"]
        if installedApps.exists {
            for _ in 0..<4 { if installedApps.isHittable { break }; app.swipeUp() }
            installedApps.tap()
            XCTAssertTrue(app.navigationBars["本机应用"].waitForExistence(timeout: 5))
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }

        let settings = app.buttons["accounts.settings"]
        for _ in 0..<4 { if settings.exists && settings.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()

        openSettingsPage("sources", in: app)
        let firstSource = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Timbrd'")).firstMatch
        if firstSource.waitForExistence(timeout: 5) {
            firstSource.tap()
            XCTAssertTrue(app.navigationBars["Timbrd"].waitForExistence(timeout: 5))
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
        app.terminate()
    }

    // MARK: - A1 phase 3 regression flows (round 3)
    // Search, library (follow), a settings switch and the version page all
    // read ToolStore state that phase 3 moves into SearchState / LibraryState.
    // These run before and after the split; a split that breaks any is reverted.

    func testStoreFlowSearchFieldTypesAndClears() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview"]
        app.launch()
        let input = app.textFields["应用名称、App ID 或链接"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        for _ in 0..<3 {
            input.tap()
            if XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: focused, object: input)], timeout: 2) == .completed { break }
        }
        input.typeText("Clock")
        XCTAssertEqual(input.value as? String, "Clock", "every keystroke reaches the field")
        let clear = app.buttons["清空输入"]
        XCTAssertTrue(clear.waitForExistence(timeout: 3))
        clear.tap()
        let emptied = NSPredicate(format: "NOT (value CONTAINS 'Clock')")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: emptied, object: input)], timeout: 3), .completed)
        XCTAssertFalse(clear.exists, "the clear control goes away with the text")
        app.terminate()
    }

    func testStoreFlowUnfollowFromDetailUpdatesTheFollowedList() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview"]
        app.launch()
        let favorite = app.buttons["favorite.preview-app"]
        XCTAssertTrue(favorite.waitForExistence(timeout: 10))
        favorite.tap()
        let unfollow = app.buttons["取消关注"].firstMatch
        XCTAssertTrue(unfollow.waitForExistence(timeout: 10), "a followed app's detail offers unfollow")
        unfollow.tap()
        XCTAssertTrue(app.buttons["关注应用"].firstMatch.waitForExistence(timeout: 5), "the button flips in place")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let gone = NSPredicate(format: "exists == false")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: gone, object: favorite)], timeout: 5), .completed,
                       "the followed list on the search page reflects the change")
        app.terminate()
    }

    func testStoreFlowSettingsSwitchFlipsAndStays() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--accounts"]
        app.launch()
        let settings = app.buttons["accounts.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10)); settings.tap()
        openSettingsPage("downloads", in: app)
        let toggle = app.switches["settings.wifi-only"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        let before = toggle.value as? String
        let control = toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle
        control.tap()
        let flipped = NSPredicate(format: "value != %@", before ?? "")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: flipped, object: toggle)], timeout: 3), .completed)
        let after = toggle.value as? String
        app.navigationBars.buttons.element(boundBy: 0).tap()
        openSettingsPage("downloads", in: app)
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, after, "the setting survives leaving the page")
        app.terminate()
    }

    func testStoreFlowVersionPageListsVersions() {
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--detail"]
        app.launch()
        let newest = app.staticTexts["detail.version.size.123456789"]
        let older = app.staticTexts["detail.version.size.123456788"]
        for _ in 0..<4 {
            if older.exists && older.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(newest.waitForExistence(timeout: 10))
        XCTAssertTrue(older.waitForExistence(timeout: 5))
        app.terminate()
    }

    /// E2 on a simulator: a fixed download Live Activity with two tasks shows
    /// 暂停此项 and 全部暂停 on the Lock Screen. The widget follows the system
    /// language, so either the Chinese or the English label counts.
    func testLiveActivityLockScreenShowsPauseButtons() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Lock Screen buttons need iOS 17") }
        let app = Self.launchableApp()
        app.launchArguments = Self.languageArguments + ["--visual-preview", "--live-activity-preview"]
        app.launch()
        // The app reports how the request went in its notice banner (kept on
        // screen under this argument), so a failure here says whether
        // ActivityKit refused the activity or the system did not draw it.
        let status = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label BEGINSWITH %@",
                                                      "notice.banner", "LA preview")).firstMatch
        let reported = status.waitForExistence(timeout: 20)
        let appShot = XCTAttachment(screenshot: app.screenshot())
        appShot.name = "e2-app-after-request"; appShot.lifetime = .keepAlways; add(appShot)
        guard reported else {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "e2-app-tree"; tree.lifetime = .keepAlways; add(tree)
            XCTFail("the fixture did not report its Live Activity request within 20 s")
            return
        }
        let report = status.label
        let note = XCTAttachment(string: report)
        note.name = "e2-request-status"; note.lifetime = .keepAlways; add(note)
        XCTAssertTrue(report.hasPrefix("LA preview: started"), "Activity.request: \(report)")
        // Give the widget extension time to render before locking.
        sleep(5)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        // Widget buttons reach SpringBoard's accessibility tree with their
        // label; the element type they get there is not guaranteed to be
        // Button, so match the exact label on any element.
        let labelled = NSPredicate(format: "label IN %@ OR identifier == %@", ["暂停此项", "Pause This"], "live-activity.pause-one")
        let labelledAll = NSPredicate(format: "label IN %@ OR identifier == %@", ["全部暂停", "Pause All"], "live-activity.pause")
        let one = springboard.descendants(matching: .any).matching(labelled).firstMatch
        let all = springboard.descendants(matching: .any).matching(labelledAll).firstMatch
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(3)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "e2-lock-screen"; shot.lifetime = .keepAlways; add(shot)
        var found = one.waitForExistence(timeout: 15)
        if !found {
            let tree = XCTAttachment(string: springboard.debugDescription)
            tree.name = "e2-lock-screen-tree"; tree.lifetime = .keepAlways; add(tree)
            // Some simulator images only list activities in the Notification
            // Centre: unlock to the Home Screen and pull it down.
            springboard.swipeUp()
            sleep(2)
            let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.0))
            top.press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.6)))
            sleep(3)
            found = one.waitForExistence(timeout: 10)
            if !found {
                let centre = XCTAttachment(string: springboard.debugDescription)
                centre.name = "e2-notification-centre-tree"; centre.lifetime = .keepAlways; add(centre)
            }
        }
        let again = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        again.name = "e2-lock-screen-after-wait"; again.lifetime = .keepAlways; add(again)
        XCTAssertTrue(found, "pause-this button on the Lock Screen (\(report))")
        XCTAssertTrue(all.exists, "pause-all button on the Lock Screen")
    }

    /// Destructive confirmations are the system alert from actionConfirmation.
    private func deleteConfirmation(in app: XCUIApplication) -> XCUIElement {
        app.alerts.firstMatch
    }

    private func revealActions(on element: XCUIElement) {
        // A partial swipe deliberately tests the revealed button separately
        // from the full-swipe commit threshold.
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: element.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)))
    }

    /// iPhone Duo: screenshots of the main screens on whichever display the
    /// simulator shows, with its size in the name. Runs only on that simulator.
    func testDuoLayoutScreens() throws {
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? ""
        try XCTSkipUnless(device.localizedCaseInsensitiveContains("Duo"), "Only on the iPhone Duo simulator")
        let screens: [(name: String, arguments: [String])] = [
            ("search", []), ("downloads", ["--downloads"]), ("purchased", ["--purchased"]),
            ("accounts", ["--accounts"]), ("detail", ["--detail"]),
        ]
        for screen in screens {
            let app = Self.launchableApp()
            app.launchArguments = Self.languageArguments + ["--visual-preview"] + screen.arguments
            app.launch()
            _ = app.windows.firstMatch.waitForExistence(timeout: 10)
            sleep(2)
            let size = app.windows.firstMatch.frame.size
            attach("duo-\(screen.name)-\(Int(size.width))x\(Int(size.height))", app: app)
            app.terminate()
        }
    }

    private func attach(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
