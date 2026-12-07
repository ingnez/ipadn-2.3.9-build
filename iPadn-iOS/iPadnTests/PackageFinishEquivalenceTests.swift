import XCTest
import ZIPFoundation
@testable import iPadn

/// Round 3 item 5 (evaluation B4): the same staged IPA goes through
/// `PackageService.finish` with the shipping write strategy and with the
/// candidate, and the two packages are compared entry by entry: order,
/// compression, CRC, size, timestamp and the SINF / metadata bytes.
/// The candidate may only replace the shipping strategy if every fixture
/// matches; the last test records where and why it does not.
final class PackageFinishEquivalenceTests: XCTestCase {
    private struct Snapshot: Equatable {
        let path: String
        let compressed: Bool
        let checksum: UInt32
        let size: UInt64
        let modified: Date?
    }

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("b4-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private let metadata = try! HTTPClient.encodePlist(["itemId": "2", "appleId": "test@example.com"])

    private func asset(sinfs: [Data]) -> DownloadAsset {
        DownloadAsset(app: StoreApp(id: "2", name: "Multi", bundleID: "multi.bundle", version: "1.0"),
                      url: URL(string: "https://example.com/app")!, sinf: sinfs[0], sinfs: sinfs,
                      metadata: metadata, externalVersionIDs: [], platform: "ios", account: "test@example.com")
    }

    /// Builds a staged package with entries in exactly the given order, half
    /// stored and half deflated, all stamped with the same old date.
    private func stage(_ entries: [(String, Data)], name: String) throws -> URL {
        let source = root.appendingPathComponent("src-\(name)", isDirectory: true)
        let url = root.appendingPathComponent("\(name).download")
        let archive = try Archive(url: url, accessMode: .create)
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        for (index, (path, data)) in entries.enumerated() {
            let file = source.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
            try archive.addEntry(with: path, relativeTo: source, compressionMethod: index.isMultiple(of: 2) ? .deflate : .none)
        }
        return url
    }

    private func run(_ staged: URL, strategy: PackageService.EntryReplaceStrategy, sinfs: [Data]) throws -> (snapshots: [Snapshot], bytes: [String: Data]) {
        let copy = root.appendingPathComponent(UUID().uuidString + ".download")
        try FileManager.default.copyItem(at: staged, to: copy)
        let result = try PackageService.finish(staging: copy, id: UUID(), asset: asset(sinfs: sinfs), strategy: strategy)
        let final = LocalResources.packages.appendingPathComponent(result.0)
        defer { try? FileManager.default.removeItem(at: final) }
        let archive = try Archive(url: final, accessMode: .read)
        var snapshots: [Snapshot] = []
        var bytes: [String: Data] = [:]
        for entry in archive {
            snapshots.append(Snapshot(path: entry.path, compressed: entry.isCompressed, checksum: entry.checksum,
                                      size: entry.uncompressedSize,
                                      modified: entry.fileAttributes[.modificationDate] as? Date))
            if entry.path.hasSuffix(".sinf") || entry.path == "iTunesMetadata.plist" {
                var data = Data()
                _ = try archive.extract(entry, consumer: { data.append($0) })
                bytes[entry.path] = data
            }
        }
        return (snapshots, bytes)
    }

    /// Entries written during finish carry the time of the run; two runs a
    /// moment apart may differ by the 2-second DOS resolution. Only carried-
    /// over entries must keep their timestamp.
    private func comparable(_ list: [Snapshot], rewritten: Set<String>) -> [Snapshot] {
        list.map { rewritten.contains($0.path)
            ? Snapshot(path: $0.path, compressed: $0.compressed, checksum: $0.checksum, size: $0.size, modified: nil) : $0 }
    }

    private func base(manifest: [String]) throws -> [(String, Data)] {
        [
            ("Payload/Multi.app/Info.plist", try HTTPClient.encodePlist(["CFBundleDisplayName": "Multi", "CFBundleIdentifier": "multi.bundle", "CFBundleShortVersionString": "1.0", "CFBundleExecutable": "Multi"])),
            ("Payload/Multi.app/SC_Info/Manifest.plist", try HTTPClient.encodePlist(["SinfPaths": manifest])),
            ("Payload/Multi.app/Multi", Data(repeating: 0xCF, count: 64 * 1024)),
            ("Payload/Multi.app/_CodeSignature/CodeResources", Data([7, 6, 5])),
            ("Payload/Multi.app/PlugIns/Widget.appex/Widget", Data(repeating: 0xAB, count: 16 * 1024))
        ]
    }

    private let sinfs = [Data([1, 2, 3, 4]), Data([5, 6, 7, 8])]
    private let manifest = ["SC_Info/Multi.sinf", "PlugIns/Widget.appex/SC_Info/Widget.sinf"]
    private var targets: Set<String> {
        ["iTunesMetadata.plist", "Payload/Multi.app/SC_Info/Multi.sinf",
         "Payload/Multi.app/PlugIns/Widget.appex/SC_Info/Widget.sinf"]
    }

    /// Apple CDN shape: no metadata, no SINF yet. Both strategies only append.
    func testFreshDownloadIsIdenticalUnderBothStrategies() throws {
        let staged = try stage(try base(manifest: manifest), name: "fresh")
        let shipping = try run(staged, strategy: .removeThenAppend, sinfs: sinfs)
        let candidate = try run(staged, strategy: .keepIdentical, sinfs: sinfs)
        XCTAssertEqual(comparable(shipping.snapshots, rewritten: targets), comparable(candidate.snapshots, rewritten: targets))
        XCTAssertEqual(shipping.bytes, candidate.bytes)
        XCTAssertEqual(shipping.bytes["Payload/Multi.app/SC_Info/Multi.sinf"], sinfs[0])
        XCTAssertEqual(shipping.bytes["Payload/Multi.app/PlugIns/Widget.appex/SC_Info/Widget.sinf"], sinfs[1])
        XCTAssertEqual(shipping.bytes["iTunesMetadata.plist"], metadata)
        XCTAssertEqual(Array(shipping.snapshots.map(\.path).suffix(3)),
                       ["iTunesMetadata.plist", "Payload/Multi.app/SC_Info/Multi.sinf",
                        "Payload/Multi.app/PlugIns/Widget.appex/SC_Info/Widget.sinf"],
                       "authorization entries are appended in write order")
        XCTAssertEqual(Set(shipping.snapshots.map(\.path)).count, shipping.snapshots.count, "no duplicate names")
    }

    /// Entries already present with different bytes: both strategies remove
    /// and append, so the packages match.
    func testStaleEntriesAreIdenticalUnderBothStrategies() throws {
        var entries = try base(manifest: manifest)
        entries.insert(("iTunesMetadata.plist", try HTTPClient.encodePlist(["itemId": "2", "artistName": "stale"])), at: 0)
        entries.insert(("Payload/Multi.app/SC_Info/Multi.sinf", Data([0, 0])), at: 3)
        let staged = try stage(entries, name: "stale")
        let shipping = try run(staged, strategy: .removeThenAppend, sinfs: sinfs)
        let candidate = try run(staged, strategy: .keepIdentical, sinfs: sinfs)
        XCTAssertEqual(comparable(shipping.snapshots, rewritten: targets), comparable(candidate.snapshots, rewritten: targets))
        XCTAssertEqual(shipping.bytes, candidate.bytes)
        XCTAssertEqual(shipping.bytes["Payload/Multi.app/SC_Info/Multi.sinf"], sinfs[0])
    }

    /// Entries already present with the same bytes (a re-processed package):
    /// the candidate leaves them in place, the shipping strategy moves them to
    /// the end with a new timestamp and deflate. Content is the same, layout
    /// is not, so the candidate is not equivalent and stays unused.
    func testIdenticalEntriesShowWhyTheCandidateIsNotMerged() throws {
        var entries = try base(manifest: manifest)
        entries.insert(("iTunesMetadata.plist", metadata), at: 0)
        entries.insert(("Payload/Multi.app/SC_Info/Multi.sinf", sinfs[0]), at: 3)
        let staged = try stage(entries, name: "same")
        let shipping = try run(staged, strategy: .removeThenAppend, sinfs: sinfs)
        let candidate = try run(staged, strategy: .keepIdentical, sinfs: sinfs)
        XCTAssertEqual(shipping.bytes, candidate.bytes, "the authorization bytes agree")
        XCTAssertEqual(Set(shipping.snapshots.map(\.path)), Set(candidate.snapshots.map(\.path)))
        let shippingOrder = shipping.snapshots.map(\.path), candidateOrder = candidate.snapshots.map(\.path)
        XCTAssertNotEqual(shippingOrder, candidateOrder, "entry order differs, so the strategies are not equivalent")
        XCTAssertEqual(candidateOrder.first, "iTunesMetadata.plist", "candidate keeps the entry in place")
        XCTAssertEqual(shippingOrder.first, "Payload/Multi.app/Info.plist", "shipping removes and appends it")
        print("B4 equivalence: shipping order \(shippingOrder)")
        print("B4 equivalence: candidate order \(candidateOrder)")
    }
}
