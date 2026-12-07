import XCTest
@testable import iPadn

/// Round 3 item 4: requests whose URLs carry a token, an Apple ID and other
/// query parameters must leave none of those values in the diagnostics
/// outputs (the AppLog file, the request-failure ring and the install log).
/// Also pins the G1 fix: repeats are collapsed even across a new second.
final class LogRedactionTests: XCTestCase {
    private let token = "tok_9f3KqZ7LmN2pX8vR4sT6wY1"
    private let appleID = "alice.secret+ipadn@example.org"
    private let guid = "GUIDC0FFEE1234"
    private let password = "hunter2-PW-Secret"

    private var secrets: [String] {
        [token, appleID, guid, password, "alice.secret",
         appleID.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!]
    }

    private func assertNoSecrets(_ text: String, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        for secret in secrets {
            XCTAssertFalse(text.contains(secret), "\(label) leaked \(secret)", file: file, line: line)
        }
    }

    private func diagnosticsOutputs() -> [(String, String)] {
        AppLog.flushForTesting()
        let file = (try? String(contentsOf: AppLog.fileURL, encoding: .utf8)) ?? ""
        return [("AppLog file", file), ("RequestFailureLog", RequestFailureLog.text), ("InstallLog", InstallLog.shared.text)]
    }

    func testHTTPClientFailuresLogNoTokenAppleIDOrQuery() async throws {
        final class Failing: URLProtocol {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                let response = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: "HTTP/1.1", headerFields: [:])!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data())
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }
        let client = HTTPClient(protocolClasses: [Failing.self])
        let encodedID = appleID.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let urls = [
            "https://p25-buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/buyProduct?guid=\(guid)&token=\(token)&appleId=\(encodedID)",
            "https://auth.example.net/accounts/\(appleID)?password=\(password)",
            "https://cdn.example.net/\(token)/file.ipa?appleId=\(encodedID)"
        ]
        for string in urls {
            let url = try XCTUnwrap(URL(string: string))
            do {
                _ = try await client.request(url, headers: ["X-Token": token, "Cookie": "mz_at0=\(token)", "X-Apple-ID": appleID])
                XCTFail("503 must throw")
            } catch {}
        }
        for (label, text) in diagnosticsOutputs() { assertNoSecrets(text, label) }
        // The failure itself must still be diagnosable.
        AppLog.flushForTesting()
        XCTAssertTrue(AppLog.recent(lines: 400).contains("buyProduct http=503"))
    }

    func testLoopbackServerRequestsLogNoTokenAppleIDOrQuery() async throws {
        let server = LoopbackServer()
        try await server.start()
        let base = try XCTUnwrap(server.baseURL)
        let registered = try server.register(data: Data("<plist/>".utf8), contentType: "application/xml")
        let encodedID = appleID.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        var probes: [URL] = []
        var components = try XCTUnwrap(URLComponents(url: registered, resolvingAgainstBaseURL: false))
        components.percentEncodedQuery = "token=\(token)&appleId=\(encodedID)&guid=\(guid)"
        probes.append(try XCTUnwrap(components.url))
        var unknown = try XCTUnwrap(URLComponents(url: base, resolvingAgainstBaseURL: false))
        unknown.percentEncodedPath = "/\(token)/\(encodedID)/manifest.plist"
        unknown.percentEncodedQuery = "password=\(password)"
        probes.append(try XCTUnwrap(unknown.url))
        for url in probes {
            var request = URLRequest(url: url)
            request.setValue(token, forHTTPHeaderField: "X-Token")
            request.setValue(appleID, forHTTPHeaderField: "X-Apple-ID")
            _ = try? await URLSession.shared.data(for: request)
        }
        let install = InstallLog.shared.text
        XCTAssertTrue(install.contains("unknown path: 404"), install)
        for (label, text) in diagnosticsOutputs() { assertNoSecrets(text, label) }
    }

    func testAppLogRedactsWhatCallersShouldNeverHavePassed() {
        let redacted = AppLog.redact("keychain account \(appleID) unreadable; url https://h/p?token=\(token) Bearer \(password)")
        assertNoSecrets(redacted, "redact()")
        XCTAssertTrue(redacted.hasPrefix("keychain account [REDACTED] unreadable"), redacted)
        let kept = "job E621E1F8-C36C-495A-93FC-0C247A3E6E5F /var/mobile/Containers/Data/Application/Library/Caches what?"
        XCTAssertEqual(AppLog.redact(kept), kept, "UUIDs, paths and a plain question mark stay readable")
    }

    func testFingerprintIsStableAndHidesTheID() {
        let print1 = AppLog.fingerprint(appleID)
        XCTAssertEqual(print1, AppLog.fingerprint(appleID))
        XCTAssertNotEqual(print1, AppLog.fingerprint("bob@example.org"))
        XCTAssertEqual(print1.count, 8)
        XCTAssertFalse(print1.contains("alice"))
    }

    /// G1 regression: the throttle used to compare whole timestamped lines, so
    /// a repeat one second later counted as new. Twenty seconds of the same
    /// warning, one every 200 ms, must leave one line plus one summary.
    func testRepeatsAcrossSecondsCollapseToOneLineAndASummary() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("applog-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let file = AppLogFile(directory: directory, now: { clock })
        for _ in 0..<100 {
            file.append(.warn, "loopback https connection failed: 54")
            clock.addTimeInterval(0.2)
        }
        file.append(.info, "network back")
        let lines = try String(contentsOf: file.fileURL, encoding: .utf8)
            .split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 3, lines.joined(separator: "\n"))
        XCTAssertTrue(lines[0].hasSuffix("[W] loopback https connection failed: 54"), lines[0])
        XCTAssertTrue(lines[1].hasSuffix("[I] previous line repeated 99x"), lines[1])
        XCTAssertTrue(lines[2].hasSuffix("[I] network back"), lines[2])
        XCTAssertTrue(lines[0].hasPrefix("2027-01-15T"), "the stamp is still the event time: \(lines[0])")
    }

    func testRepeatAfterTheWindowIsWrittenAgain() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("applog-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let file = AppLogFile(directory: directory, now: { clock })
        file.append(.warn, "same")
        clock.addTimeInterval(6)
        file.append(.warn, "same")
        let lines = try String(contentsOf: file.fileURL, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
    }
}
