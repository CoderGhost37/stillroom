import Foundation
import XCTest
@testable import PhotoIndex
#if canImport(Darwin)
import Darwin
#endif

final class FileWorkspaceTests: XCTestCase {
    private var fixtureRoot: URL!

    override func setUpWithError() throws {
        fixtureRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("stillroom-fileworkspace-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixtureRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let fixtureRoot {
            // Ensure any chmod-restricted subdirs become writable before cleanup.
            restorePermissionsRecursively(at: fixtureRoot)
            try? FileManager.default.removeItem(at: fixtureRoot)
        }
    }

    // MARK: - Catalog, Protections, Where-From & Search

    func testCatalogProtectsSymlinksPhotosLibrariesAndHiddenMedia() async throws {
        let docs = fixtureRoot.appendingPathComponent("Documents", isDirectory: true)
        let pictures = fixtureRoot.appendingPathComponent("Pictures", isDirectory: true)
        let downloads = fixtureRoot.appendingPathComponent("Downloads", isDirectory: true)
        let outside = fixtureRoot.appendingPathComponent("OutsideSecret", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

        let visibleDoc = docs.appendingPathComponent("contract.pdf")
        try Data(repeating: 0x41, count: 4096).write(to: visibleDoc)

        let hiddenPhoto = pictures.appendingPathComponent("private-vacation.jpg")
        try Data(repeating: 0x42, count: 2048).write(to: hiddenPhoto)

        let photosLib = pictures.appendingPathComponent("Photos Library.photoslibrary", isDirectory: true)
        try FileManager.default.createDirectory(at: photosLib.appendingPathComponent("originals", isDirectory: true), withIntermediateDirectories: true)
        try Data(repeating: 0x43, count: 1024).write(to: photosLib.appendingPathComponent("originals/inside.jpg"))

        let outsideFile = outside.appendingPathComponent("secret.txt")
        try Data("secret".utf8).write(to: outsideFile)
        try FileManager.default.createSymbolicLink(at: docs.appendingPathComponent("link-dir"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: docs.appendingPathComponent("link-file.txt"), withDestinationURL: outsideFile)

        let downloadedArchive = downloads.appendingPathComponent("release.zip")
        try Data(repeating: 0x50, count: 1500).write(to: downloadedArchive)
        setWhereFromXattr(url: downloadedArchive, urls: ["https://www.GitHub.com/org/repo/releases/download/v1/release.zip?token=secret"])

        let unsafeDownload = downloads.appendingPathComponent("local-drop.zip")
        try Data(repeating: 0x51, count: 1200).write(to: unsafeDownload)
        setWhereFromXattr(url: unsafeDownload, urls: ["file:///Users/test/Desktop/x.zip", "http://127.0.0.1:8080/a.zip"])

        let scopes = [
            FileScope(id: "docs", kind: .documents, displayName: "Documents", rootPath: docs.path),
            FileScope(id: "pics", kind: .pictures, displayName: "Pictures", rootPath: pictures.path),
            FileScope(id: "dl", kind: .downloads, displayName: "Downloads", rootPath: downloads.path)
        ]

        let snapshot = try await DiskCatalogScanner.scan(
            scopes: scopes,
            options: DiskCatalogOptions(hiddenFilePaths: [hiddenPhoto.path])
        )

        let paths = Set(snapshot.entries.map(\.path))
        XCTAssertTrue(paths.contains(FileWorkspacePaths.normalize(visibleDoc.path)))
        XCTAssertTrue(paths.contains(FileWorkspacePaths.normalize(downloadedArchive.path)))
        XCTAssertFalse(paths.contains(FileWorkspacePaths.normalize(hiddenPhoto.path)))
        XCTAssertFalse(paths.contains { $0.contains(".photoslibrary") })
        XCTAssertFalse(paths.contains { $0.contains("OutsideSecret") || $0.contains("link-") })
        XCTAssertEqual(snapshot.skippedHiddenCount, 1)
        XCTAssertGreaterThanOrEqual(snapshot.skippedProtectedCount, 1)
        XCTAssertGreaterThanOrEqual(snapshot.skippedSymlinkCount, 2)

        #if canImport(Darwin)
        // Safe where-from grouping (Darwin xattr)
        let groups = snapshot.downloadHostGroups
        XCTAssertEqual(groups.first?.host, "github.com")
        XCTAssertEqual(groups.first?.entries.map(\.name), ["release.zip"])
        XCTAssertEqual(groups.last?.host, "")
        XCTAssertEqual(groups.last?.entries.map(\.name), ["local-drop.zip"])
        #endif
    }

    func testWhereFromSanitization() {
        XCTAssertEqual(WhereFromExtractor.safeHost(fromRawURL: "https://WWW.Example.ORG/path?a=1#frag"), "example.org")
        XCTAssertEqual(WhereFromExtractor.safeHost(fromRawURL: "http://cdn.apple.com/file.dmg"), "cdn.apple.com")
        XCTAssertNil(WhereFromExtractor.safeHost(fromRawURL: "file:///etc/passwd"))
        XCTAssertNil(WhereFromExtractor.safeHost(fromRawURL: "javascript:alert(1)"))
        XCTAssertNil(WhereFromExtractor.safeHost(fromRawURL: "http://localhost:3000/a"))
        XCTAssertNil(WhereFromExtractor.safeHost(fromRawURL: "http://192.168.1.5/file.zip"))
    }

    func testNaturalLanguageSearchParsingAndFiltering() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = date(2026, 12, 8, calendar: cal)

        let bigVideo = DiskFileEntry(
            id: "/v.mp4", scopeID: "movies", scopeKind: .movies, path: "/v.mp4", relativePath: "v.mp4",
            name: "trip-movie.mp4", fileExtension: "mp4", parentDirectory: "/", kind: .videos,
            byteSize: 120_000_000, createdAt: nil, modifiedAt: date(2026, 3, 12, calendar: cal), lastOpenedAt: nil
        )
        let smallPdf = DiskFileEntry(
            id: "/c.pdf", scopeID: "docs", scopeKind: .documents, path: "/c.pdf", relativePath: "c.pdf",
            name: "signed-contract.pdf", fileExtension: "pdf", parentDirectory: "/", kind: .documents,
            byteSize: 250_000, createdAt: nil, modifiedAt: date(2026, 3, 20, calendar: cal), lastOpenedAt: nil,
            whereFromHost: "docusign.com"
        )
        let recentAudio = DiskFileEntry(
            id: "/song.mp3", scopeID: "music", scopeKind: .music, path: "/song.mp3", relativePath: "song.mp3",
            name: "demo.mp3", fileExtension: "mp3", parentDirectory: "/", kind: .music,
            byteSize: 4_000_000, createdAt: nil, modifiedAt: date(2026, 12, 6, calendar: cal), lastOpenedAt: nil
        )
        let entries = [bigVideo, smallPdf, recentAudio]

        let q1 = FileWorkspaceSearch.parse("videos over 50 MB", now: now, calendar: cal)
        XCTAssertEqual(FileWorkspaceSearch.filter(entries: entries, query: q1).map(\.name), ["trip-movie.mp4"])
        XCTAssertFalse(q1.interpretations.isEmpty)

        let q2 = FileWorkspaceSearch.parse("contract pdfs March 2026 from:docusign.com", now: now, calendar: cal)
        XCTAssertEqual(FileWorkspaceSearch.filter(entries: entries, query: q2).map(\.name), ["signed-contract.pdf"])

        let q3 = FileWorkspaceSearch.parse("music last 7 days", now: now, calendar: cal)
        XCTAssertEqual(FileWorkspaceSearch.filter(entries: entries, query: q3).map(\.name), ["demo.mp3"])
    }

    func testNaturalLanguageQueryBoundariesOverflowAndMalformedTokens() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = date(2026, 12, 8, calendar: cal)

        let marchContract = DiskFileEntry(
            id: "/contract.pdf", scopeID: "docs", scopeKind: .documents, path: "/contract.pdf", relativePath: "contract.pdf",
            name: "contract.pdf", fileExtension: "pdf", parentDirectory: "/", kind: .documents,
            byteSize: 50_000_000, createdAt: nil, modifiedAt: date(2026, 3, 18, calendar: cal), lastOpenedAt: nil
        )
        let aprilContract = DiskFileEntry(
            id: "/contract-apr.pdf", scopeID: "docs", scopeKind: .documents, path: "/contract-apr.pdf", relativePath: "contract-apr.pdf",
            name: "contract-apr.pdf", fileExtension: "pdf", parentDirectory: "/", kind: .documents,
            byteSize: 50_000_001, createdAt: nil, modifiedAt: date(2026, 4, 2, calendar: cal), lastOpenedAt: nil
        )
        let marchContractPhoto = DiskFileEntry(
            id: "/contract.jpg", scopeID: "pics", scopeKind: .pictures, path: "/contract.jpg", relativePath: "contract.jpg",
            name: "contract.jpg", fileExtension: "jpg", parentDirectory: "/", kind: .images,
            byteSize: 49_999_999, createdAt: nil, modifiedAt: date(2026, 3, 18, calendar: cal), lastOpenedAt: nil
        )
        let all = [marchContract, aprilContract, marchContractPhoto]

        // Brello natural query: "the contract I signed in March"
        let brelloQ = FileWorkspaceSearch.parse("the contract I signed in March", now: now, calendar: cal)
        XCTAssertEqual(brelloQ.kinds, [.documents])
        XCTAssertEqual(FileWorkspaceSearch.filter(entries: all, query: brelloQ).map(\.name), ["contract.pdf"])

        // Strict > / < vs inclusive >= / <= boundaries
        let strictOver = FileWorkspaceSearch.parse("over 50 MB", now: now, calendar: cal)
        XCTAssertEqual(FileWorkspaceSearch.filter(entries: all, query: strictOver).map(\.name), ["contract-apr.pdf"])

        let inclusiveMin = FileWorkspaceSearch.parse("at least 50 MB", now: now, calendar: cal)
        XCTAssertEqual(Set(FileWorkspaceSearch.filter(entries: all, query: inclusiveMin).map(\.name)), Set(["contract.pdf", "contract-apr.pdf"]))

        let strictUnder = FileWorkspaceSearch.parse("under 50 MB", now: now, calendar: cal)
        XCTAssertEqual(FileWorkspaceSearch.filter(entries: all, query: strictUnder).map(\.name), ["contract.jpg"])

        let inclusiveMax = FileWorkspaceSearch.parse("at most 50 MB", now: now, calendar: cal)
        XCTAssertEqual(Set(FileWorkspaceSearch.filter(entries: all, query: inclusiveMax).map(\.name)), Set(["contract.pdf", "contract.jpg"]))

        // Overflow safety: huge Double size and huge week count must not trap and must remain literal
        let hugeSize = FileWorkspaceSearch.parse("over 999999999999999999999999 TB", now: now, calendar: cal)
        XCTAssertNil(hugeSize.minBytes)
        XCTAssertFalse(hugeSize.textTerms.isEmpty)
        XCTAssertTrue(FileWorkspaceSearch.filter(entries: all, query: hugeSize).isEmpty)

        let hugeWeeks = FileWorkspaceSearch.parse("older than 9999999999999999999 weeks", now: now, calendar: cal)
        XCTAssertNil(hugeWeeks.modifiedBefore)
        XCTAssertFalse(hugeWeeks.textTerms.isEmpty)
        XCTAssertTrue(FileWorkspaceSearch.filter(entries: all, query: hugeWeeks).isEmpty)

        // Malformed structured tokens stay literal instead of matching everything
        for malformed in ["kind:bogus", "ext:!!!", "from:localhost", "2026-99-99"] {
            let parsed = FileWorkspaceSearch.parse(malformed, now: now, calendar: cal)
            XCTAssertFalse(parsed.textTerms.isEmpty, "Malformed query \(malformed) should remain literal")
            XCTAssertTrue(FileWorkspaceSearch.filter(entries: all, query: parsed).isEmpty, "Malformed query \(malformed) must not match everything")
        }
    }

    // MARK: - Byte-Confirmed Duplicates (Partial Chunk, Exact Chunk, 50 KB Minimum)

    func testByteConfirmedDuplicatesHandlesPartialAndExactChunkSizesAndMinimum() async throws {
        let docs = fixtureRoot.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)

        // 65,537 bytes (64 KB + 1 byte partial trailing chunk): two identical PDFs + one different PDF
        let partialSize = 65_537
        let pdfBytesA = Data((0..<partialSize).map { UInt8($0 % 251) })
        var pdfBytesDifferent = pdfBytesA
        pdfBytesDifferent[partialSize - 1] ^= 0xFF

        let pdf1 = docs.appendingPathComponent("report.pdf")
        let pdf2 = docs.appendingPathComponent("report copy.pdf")
        let pdf3 = docs.appendingPathComponent("other.pdf")
        try pdfBytesA.write(to: pdf1)
        try pdfBytesA.write(to: pdf2)
        try pdfBytesDifferent.write(to: pdf3)

        // Exact 64 KB chunk boundary (65,536 bytes): two identical files
        let exact64K = Data(repeating: 0x3A, count: 65_536)
        let exactA = docs.appendingPathComponent("chunk64k-a.bin")
        let exactB = docs.appendingPathComponent("chunk64k-b.bin")
        try exact64K.write(to: exactA)
        try exact64K.write(to: exactB)

        // Exact 128 KB (2 full chunks): two identical files
        let exact128K = Data(repeating: 0x7C, count: 131_072)
        let twoChunkA = docs.appendingPathComponent("chunk128k-a.bin")
        let twoChunkB = docs.appendingPathComponent("chunk128k-b.bin")
        try exact128K.write(to: twoChunkA)
        try exact128K.write(to: twoChunkB)

        // Below 50 KB threshold (49,999 bytes): should NOT produce a duplicate cohort under Brello 50 KB rule
        let smallBytes = Data(repeating: 0x11, count: 49_999)
        try smallBytes.write(to: docs.appendingPathComponent("tiny-a.bin"))
        try smallBytes.write(to: docs.appendingPathComponent("tiny-b.bin"))

        let scope = FileScope(id: "docs", kind: .documents, displayName: "Documents", rootPath: docs.path)
        let snapshot = try await DiskCatalogScanner.scan(scopes: [scope])
        let env = CleanupEnvironment(
            homeDirectory: fixtureRoot,
            applicationsDirectories: [],
            includeStorageAndJunk: false
        )
        let report = try await CleanupAnalyzer.analyze(snapshot: snapshot, environment: env)

        XCTAssertEqual(report.duplicateCohorts.count, 3)

        let pdfCohort = try XCTUnwrap(report.duplicateCohorts.first { $0.byteSize == Int64(partialSize) })
        XCTAssertEqual(pdfCohort.keeper.displayName, "report.pdf")
        XCTAssertTrue(pdfCohort.keeper.isKeeper)
        XCTAssertEqual(pdfCohort.keeper.safetyBlock, .duplicateKeeperProtected)
        XCTAssertEqual(pdfCohort.duplicates.map(\.displayName), ["report copy.pdf"])

        XCTAssertTrue(report.duplicateCohorts.contains { $0.byteSize == 65_536 })
        XCTAssertTrue(report.duplicateCohorts.contains { $0.byteSize == 131_072 })
        XCTAssertFalse(report.duplicateCohorts.contains { $0.byteSize == 49_999 })
    }

    // MARK: - Brello Clean Up Thresholds & Actual Last-Use Metadata

    func testBrelloCleanupThresholdsAndActualLastUseMetadata() async throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = date(2026, 12, 8, calendar: cal)

        let desktop = fixtureRoot.appendingPathComponent("Desktop", isDirectory: true)
        let downloads = fixtureRoot.appendingPathComponent("Downloads", isDirectory: true)
        let movies = fixtureRoot.appendingPathComponent("Movies", isDirectory: true)
        let apps = fixtureRoot.appendingPathComponent("Applications", isDirectory: true)
        for dir in [desktop, downloads, movies, apps] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // Screenshots: 30 days
        let oldShot = desktop.appendingPathComponent("Screenshot 2026-10-01.png")
        let freshShot = desktop.appendingPathComponent("Screenshot 2026-12-01.png")
        try Data(repeating: 1, count: 1024).write(to: oldShot)
        try Data(repeating: 2, count: 1024).write(to: freshShot)
        try setModifiedDate(oldShot, to: date(2026, 10, 1, calendar: cal))
        try setModifiedDate(freshShot, to: date(2026, 12, 1, calendar: cal))

        // Installers: > 2 weeks (14 days)
        let oldDmg = downloads.appendingPathComponent("OldTool.dmg")
        let recentDmg = downloads.appendingPathComponent("FreshTool.dmg")
        try Data(repeating: 3, count: 2048).write(to: oldDmg)
        try Data(repeating: 4, count: 2048).write(to: recentDmg)
        try setModifiedDate(oldDmg, to: date(2026, 11, 15, calendar: cal))
        try setModifiedDate(recentDmg, to: date(2026, 12, 1, calendar: cal))

        // Downloads: 3 calendar months since BOTH last use and modification
        let forgottenDL = downloads.appendingPathComponent("archive-old.zip")
        let recentlyUsedOldDL = downloads.appendingPathComponent("archive-used.zip")
        try Data(repeating: 5, count: 4096).write(to: forgottenDL)
        try Data(repeating: 6, count: 4096).write(to: recentlyUsedOldDL)
        try setModifiedDate(forgottenDL, to: date(2026, 8, 1, calendar: cal))
        setLastUsedXattr(url: forgottenDL, date: date(2026, 8, 15, calendar: cal))
        try setModifiedDate(recentlyUsedOldDL, to: date(2026, 8, 1, calendar: cal))
        setLastUsedXattr(url: recentlyUsedOldDL, date: date(2026, 11, 25, calendar: cal))

        // Big old videos: >100 MB (we test with 5000 byte threshold override for fast fixture, plus verify real 6 calendar months & actual last-use)
        let oldUsedVideo = movies.appendingPathComponent("old-used.mp4")
        let unknownLastUseVideo = movies.appendingPathComponent("unknown-lastuse.mp4")
        let recentUsedVideo = movies.appendingPathComponent("recent-used.mp4")
        for url in [oldUsedVideo, unknownLastUseVideo, recentUsedVideo] {
            try Data(repeating: 7, count: 6000).write(to: url)
            try setModifiedDate(url, to: date(2026, 1, 1, calendar: cal))
        }
        setLastUsedXattr(url: oldUsedVideo, date: date(2026, 5, 1, calendar: cal))
        setLastUsedXattr(url: recentUsedVideo, date: date(2026, 10, 1, calendar: cal))

        // Unused apps: 6 calendar months since actual last use; OS app & unknown-last-use app excluded; running app blocked
        let staleApp = try createFixtureApp(in: apps, name: "LegacyTool", bundleID: "com.example.legacytool")
        try setModifiedDate(staleApp, to: date(2025, 1, 1, calendar: cal))
        setLastUsedXattr(url: staleApp, date: date(2026, 4, 1, calendar: cal))

        let unknownApp = try createFixtureApp(in: apps, name: "NeverTracked", bundleID: "com.example.nevertracked")
        try setModifiedDate(unknownApp, to: date(2025, 1, 1, calendar: cal))

        let runningStaleApp = try createFixtureApp(in: apps, name: "ActiveTool", bundleID: "com.example.activetool")
        try setModifiedDate(runningStaleApp, to: date(2025, 1, 1, calendar: cal))
        setLastUsedXattr(url: runningStaleApp, date: date(2026, 4, 1, calendar: cal))

        let appleApp = try createFixtureApp(in: apps, name: "AppleUtil", bundleID: "com.apple.fakeutil")
        try setModifiedDate(appleApp, to: date(2025, 1, 1, calendar: cal))
        setLastUsedXattr(url: appleApp, date: date(2026, 4, 1, calendar: cal))

        let scopes = [
            FileScope(id: "desktop", kind: .desktop, displayName: "Desktop", rootPath: desktop.path),
            FileScope(id: "downloads", kind: .downloads, displayName: "Downloads", rootPath: downloads.path),
            FileScope(id: "movies", kind: .movies, displayName: "Movies", rootPath: movies.path),
            FileScope(id: "apps", kind: .userApplications, displayName: "Apps", rootPath: apps.path)
        ]

        let snapshot = try await DiskCatalogScanner.scan(scopes: scopes, now: now)
        var thresholds = CleanupThresholds.standard
        thresholds.bigVideoMinBytes = 5_000 // Keep default 6 calendar months & actual last-use requirement

        let env = CleanupEnvironment(
            homeDirectory: fixtureRoot,
            applicationsDirectories: [apps],
            runningApps: RunningAppSnapshot(
                bundleIdentifiers: ["com.example.activetool"],
                appNamesByBundleID: ["com.example.activetool": "ActiveTool"]
            ),
            thresholds: thresholds,
            includeStorageAndJunk: false
        )

        let report = try await CleanupAnalyzer.analyze(snapshot: snapshot, environment: env, now: now, calendar: cal)

        XCTAssertEqual(report.items(for: .oldScreenshots).map(\.displayName), ["Screenshot 2026-10-01.png"])
        XCTAssertEqual(report.items(for: .installers).map(\.displayName), ["OldTool.dmg"])
        #if canImport(Darwin)
        XCTAssertEqual(report.items(for: .forgottenDownloads).map(\.displayName), ["archive-old.zip"])
        XCTAssertEqual(report.items(for: .bigOldVideos).map(\.displayName), ["old-used.mp4"])

        let unusedApps = report.items(for: .unusedApps)
        XCTAssertEqual(Set(unusedApps.map(\.displayName)), Set(["LegacyTool.app", "ActiveTool.app"]))
        XCTAssertFalse(unusedApps.contains { $0.displayName == "NeverTracked.app" })
        XCTAssertFalse(unusedApps.contains { $0.displayName == "AppleUtil.app" })
        let activeEntry = try XCTUnwrap(unusedApps.first { $0.displayName == "ActiveTool.app" })
        XCTAssertEqual(activeEntry.safetyBlock, .activeAppRunning("ActiveTool"))
        XCTAssertFalse(activeEntry.isEligible)
        #endif
    }

    // MARK: - Storage & Junk + App Uninstaller + 30-Day Holding Vault

    func testStorageJunkAndAppUninstallWith30DayHolding() async throws {
        let library = fixtureRoot.appendingPathComponent("Library", isDirectory: true)
        let apps = fixtureRoot.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)

        // User cache, browser cache (Chrome running!), developer cache, logs, device backup (30-day holding), mail downloads
        try writeFixtureFile(library.appendingPathComponent("Caches/com.example.widget/cache.dat"), size: 3000)
        try writeFixtureFile(library.appendingPathComponent("Caches/Google/Chrome/data_0"), size: 5000)
        try writeFixtureFile(library.appendingPathComponent("Developer/Xcode/DerivedData/MyApp-abc/build.o"), size: 8000)
        try writeFixtureFile(library.appendingPathComponent("Logs/com.example.widget/run.log"), size: 1500)
        try writeFixtureFile(library.appendingPathComponent("Application Support/MobileSync/Backup/device-001/Manifest.db"), size: 9000)
        try writeFixtureFile(library.appendingPathComponent("Mail Downloads/attach.pdf"), size: 2200)

        // App + owned support data
        let sampleApp = try createFixtureApp(in: apps, name: "SketchBox", bundleID: "com.example.sketchbox")
        try writeFixtureFile(library.appendingPathComponent("Application Support/com.example.sketchbox/settings.db"), size: 4000)
        try writeFixtureFile(library.appendingPathComponent("Preferences/com.example.sketchbox.plist"), size: 512)
        try writeFixtureFile(library.appendingPathComponent("Caches/com.example.sketchbox/thumbs.bin"), size: 6000)
        try writeFixtureFile(library.appendingPathComponent("Application Support/com.other.unrelated/keep.db"), size: 7000)

        let scope = FileScope(id: "apps", kind: .userApplications, displayName: "Apps", rootPath: apps.path)
        let snapshot = try await DiskCatalogScanner.scan(scopes: [scope])
        let env = CleanupEnvironment(
            homeDirectory: fixtureRoot,
            applicationsDirectories: [apps],
            runningApps: RunningAppSnapshot(
                bundleIdentifiers: ["com.google.Chrome"],
                appNamesByBundleID: ["com.google.Chrome": "Google Chrome"]
            ),
            includeStorageAndJunk: true
        )
        let report = try await CleanupAnalyzer.analyze(snapshot: snapshot, environment: env)

        XCTAssertEqual(Set(report.items(for: .userCaches).map(\.displayName)), Set(["com.example.sketchbox", "com.example.widget"]))
        let chromeCache = try XCTUnwrap(report.items(for: .browserCaches).first)
        XCTAssertEqual(chromeCache.safetyBlock, .activeAppRunning("Google Chrome"))
        XCTAssertEqual(report.items(for: .developerCaches).map(\.displayName), ["MyApp-abc"])
        XCTAssertEqual(report.items(for: .logs).map(\.displayName), ["com.example.widget"])
        let backup = try XCTUnwrap(report.items(for: .deviceBackupsAndSoftware).first)
        XCTAssertEqual(backup.disposition, .hold30Days)
        XCTAssertEqual(report.items(for: .mailDownloads).map(\.displayName), ["attach.pdf"])

        let plan = try XCTUnwrap(report.uninstallPlans.first { $0.bundleIdentifier == "com.example.sketchbox" })
        XCTAssertEqual(plan.appItem.path, FileWorkspacePaths.normalize(sampleApp.path))
        let associatedPaths = plan.associatedItems.map(\.path)
        XCTAssertTrue(associatedPaths.contains { $0.hasSuffix("Application Support/com.example.sketchbox") })
        XCTAssertTrue(associatedPaths.contains { $0.hasSuffix("Preferences/com.example.sketchbox.plist") })
        XCTAssertTrue(associatedPaths.contains { $0.hasSuffix("Caches/com.example.sketchbox") })
        XCTAssertFalse(associatedPaths.contains { $0.contains("com.other.unrelated") })

        let supportItem = try XCTUnwrap(plan.associatedItems.first { $0.path.hasSuffix("Application Support/com.example.sketchbox") })
        XCTAssertEqual(supportItem.disposition, .hold30Days)
        let cacheItem = try XCTUnwrap(plan.associatedItems.first { $0.path.hasSuffix("Caches/com.example.sketchbox") })
        XCTAssertEqual(cacheItem.disposition, .trash)
    }

    // MARK: - Durable Receipts, Unwritable Gate, Rollback, Hidden Descendant & Directory Drift

    func testUnwritableReceiptDirectoryFailsBeforeMovingFirstFile() throws {
        let docs = fixtureRoot.appendingPathComponent("Documents", isDirectory: true)
        let trashDir = fixtureRoot.appendingPathComponent("FixtureTrash", isDirectory: true)
        let holdingDir = fixtureRoot.appendingPathComponent("Holding", isDirectory: true)
        let receiptsDir = fixtureRoot.appendingPathComponent("LockedReceipts", isDirectory: true)
        for dir in [docs, trashDir, holdingDir, receiptsDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let fileA = docs.appendingPathComponent("a.dmg")
        let fileB = docs.appendingPathComponent("b.dmg")
        try Data(repeating: 0xAA, count: 1024).write(to: fileA)
        try Data(repeating: 0xBB, count: 1024).write(to: fileB)

        let itemA = makeTestCleanupItem(url: fileA, approvedRoot: docs, category: .installers)
        let itemB = makeTestCleanupItem(url: fileB, approvedRoot: docs, category: .installers)

        // Lock receipt directory read-only
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: receiptsDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: receiptsDir.path) }

        let executor = CleanupExecutor(
            trashMover: DirectoryTrashMover(trashDirectory: trashDir),
            holdingDirectory: holdingDir,
            receiptStore: CleanupReceiptStore(receiptsDirectory: receiptsDir)
        )
        let context = CleanupValidationContext(homeDirectory: fixtureRoot, approvedRoots: [docs.path])

        XCTAssertThrowsError(try executor.executeConfirmed(
            items: [itemA, itemB],
            category: .installers,
            title: "Installers",
            context: context
        ))

        // Zero files moved!
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileA.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileB.path))
        XCTAssertTrue((try? FileManager.default.contentsOfDirectory(atPath: trashDir.path))?.isEmpty ?? true)
    }

    func testCheckpointFailureRollsBackMovedFile() throws {
        let docs = fixtureRoot.appendingPathComponent("Documents", isDirectory: true)
        let trashDir = fixtureRoot.appendingPathComponent("FixtureTrash", isDirectory: true)
        let holdingDir = fixtureRoot.appendingPathComponent("Holding", isDirectory: true)
        let receiptsDir = fixtureRoot.appendingPathComponent("Receipts", isDirectory: true)
        for dir in [docs, trashDir, holdingDir, receiptsDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let file1 = docs.appendingPathComponent("first.dmg")
        let file2 = docs.appendingPathComponent("second.dmg")
        try Data("first-payload".utf8).write(to: file1)
        try Data("second-payload".utf8).write(to: file2)

        let item1 = makeTestCleanupItem(url: file1, approvedRoot: docs, category: .installers)
        let item2 = makeTestCleanupItem(url: file2, approvedRoot: docs, category: .installers)

        let failingTrash = LockAfterNthMoveTrashMover(
            inner: DirectoryTrashMover(trashDirectory: trashDir),
            directoryToLock: receiptsDir,
            lockOnMoveNumber: 2
        )
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: receiptsDir.path) }

        let executor = CleanupExecutor(
            trashMover: failingTrash,
            holdingDirectory: holdingDir,
            receiptStore: CleanupReceiptStore(receiptsDirectory: receiptsDir)
        )
        let context = CleanupValidationContext(homeDirectory: fixtureRoot, approvedRoots: [docs.path])

        XCTAssertThrowsError(try executor.executeConfirmed(
            items: [item1, item2],
            category: .installers,
            title: "Installers",
            context: context
        ))

        // Restore read/write so we can inspect receipts
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: receiptsDir.path)

        // Item 1 was moved and checkpointed; Item 2 was rolled back when its checkpoint failed!
        XCTAssertFalse(FileManager.default.fileExists(atPath: file1.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file2.path))
        XCTAssertEqual(try Data(contentsOf: file2), Data("second-payload".utf8))

        let savedReceipts = try CleanupReceiptStore(receiptsDirectory: receiptsDir).loadAll()
        XCTAssertEqual(savedReceipts.count, 1)
        XCTAssertEqual(savedReceipts[0].items[0].status, .moved)
        XCTAssertEqual(savedReceipts[0].items[1].status, .pending)
    }

    func testHiddenDescendantAndDirectoryModificationDriftBlockValidation() throws {
        let caches = fixtureRoot.appendingPathComponent("Library/Caches", isDirectory: true)
        let parentDir = caches.appendingPathComponent("com.example.dir", isDirectory: true)
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        let child = parentDir.appendingPathComponent("nested/secret.png")
        try writeFixtureFile(child, size: 1000)

        let dirItem = makeTestCleanupItem(url: parentDir, approvedRoot: caches, category: .userCaches, isDirectory: true)

        // 1. Hidden descendant inside parentDir MUST block moving parentDir
        let hiddenContext = CleanupValidationContext(
            homeDirectory: fixtureRoot,
            approvedRoots: [caches.path],
            hiddenFilePaths: [child.path]
        )
        let hiddenResult = CleanupSafetyValidator.validate(item: dirItem, context: hiddenContext)
        XCTAssertEqual(hiddenResult.block, .hiddenMedia)

        // 2. Without hidden flag, directory is valid initially
        let cleanContext = CleanupValidationContext(homeDirectory: fixtureRoot, approvedRoots: [caches.path])
        XCTAssertNil(CleanupSafetyValidator.validate(item: dirItem, context: cleanContext).block)

        // 3. Adding a file inside the directory changes directory size -> blocked with .modifiedSinceScan
        let extra = parentDir.appendingPathComponent("added-later.txt")
        try Data("added".utf8).write(to: extra)
        XCTAssertEqual(CleanupSafetyValidator.validate(item: dirItem, context: cleanContext).block, .modifiedSinceScan)

        // 4. Replacing directory with a fresh directory of same size (different inode) -> blocked with .modifiedSinceScan
        let dir2 = caches.appendingPathComponent("com.example.replaced", isDirectory: true)
        try writeFixtureFile(dir2.appendingPathComponent("data.bin"), size: 500)
        let dir2Item = makeTestCleanupItem(url: dir2, approvedRoot: caches, category: .userCaches, isDirectory: true)
        try FileManager.default.removeItem(at: dir2)
        try writeFixtureFile(dir2.appendingPathComponent("data.bin"), size: 500)
        try setModifiedDate(dir2, to: dir2Item.modifiedAt)
        XCTAssertEqual(CleanupSafetyValidator.validate(item: dir2Item, context: cleanContext).block, .modifiedSinceScan)
    }

    // MARK: - Safe Restore: No-Overwrite, Idempotency, Replaced Destination & Symlinked Parent Refusal

    func testRestoreNoOverwriteIdempotencyAndRefusals() throws {
        let docs = fixtureRoot.appendingPathComponent("Documents", isDirectory: true)
        let sub = docs.appendingPathComponent("Subfolder", isDirectory: true)
        let trashDir = fixtureRoot.appendingPathComponent("FixtureTrash", isDirectory: true)
        let holdingDir = fixtureRoot.appendingPathComponent("Holding", isDirectory: true)
        let receiptsDir = fixtureRoot.appendingPathComponent("Receipts", isDirectory: true)
        for dir in [docs, sub, trashDir, holdingDir, receiptsDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let executor = CleanupExecutor(
            trashMover: DirectoryTrashMover(trashDirectory: trashDir),
            holdingDirectory: holdingDir,
            receiptStore: CleanupReceiptStore(receiptsDirectory: receiptsDir)
        )
        let context = CleanupValidationContext(homeDirectory: fixtureRoot, approvedRoots: [docs.path])

        // Case A: Conflict no-overwrite restore + idempotent second call
        let conflictFile = docs.appendingPathComponent("notes.txt")
        try Data("original-notes".utf8).write(to: conflictFile)
        let receiptA = try executor.executeConfirmed(
            items: [makeTestCleanupItem(url: conflictFile, approvedRoot: docs, category: .forgottenDownloads)],
            category: .forgottenDownloads,
            title: "Batch A",
            context: context
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: conflictFile.path))

        // New file created at original path before Put Back
        try Data("newer-notes".utf8).write(to: conflictFile)
        let outcomeA1 = try executor.restore(receiptID: receiptA.id, conflictPolicy: .allocateUniqueName)
        XCTAssertEqual(outcomeA1.renamedCount, 1)
        XCTAssertEqual(try Data(contentsOf: conflictFile), Data("newer-notes".utf8))
        let restoredPath = try XCTUnwrap(outcomeA1.receipt.items[0].restoredPath)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: restoredPath)), Data("original-notes".utf8))

        // Idempotent second restore
        let outcomeA2 = try executor.restore(receiptID: receiptA.id)
        XCTAssertEqual(outcomeA2.alreadyRestoredCount, 1)
        XCTAssertEqual(outcomeA2.restoredCount, 0)
        XCTAssertEqual(outcomeA2.renamedCount, 0)

        // Case B: Replaced destination in Trash/Holding MUST be refused
        let tamperedFile = docs.appendingPathComponent("backup.dat")
        try Data("authentic-backup".utf8).write(to: tamperedFile)
        let receiptB = try executor.executeConfirmed(
            items: [makeTestCleanupItem(url: tamperedFile, approvedRoot: docs, category: .deviceBackupsAndSoftware, disposition: .hold30Days)],
            category: .deviceBackupsAndSoftware,
            title: "Batch B",
            context: context
        )
        let heldPath = try XCTUnwrap(receiptB.items[0].destinationPath)
        try FileManager.default.removeItem(atPath: heldPath)
        try Data("imposter-payload".utf8).write(to: URL(fileURLWithPath: heldPath))

        let outcomeB = try executor.restore(receiptID: receiptB.id)
        XCTAssertEqual(outcomeB.failedCount, 1)
        XCTAssertEqual(outcomeB.restoredCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tamperedFile.path))

        // Case C: Symlinked original parent directory MUST be refused
        let nestedFile = sub.appendingPathComponent("inside.dmg")
        try Data("dmg-content".utf8).write(to: nestedFile)
        let receiptC = try executor.executeConfirmed(
            items: [makeTestCleanupItem(url: nestedFile, approvedRoot: docs, category: .installers)],
            category: .installers,
            title: "Batch C",
            context: context
        )
        let escapeTarget = fixtureRoot.appendingPathComponent("EscapeTarget", isDirectory: true)
        try FileManager.default.createDirectory(at: escapeTarget, withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: sub)
        try FileManager.default.createSymbolicLink(at: sub, withDestinationURL: escapeTarget)

        let outcomeC = try executor.restore(receiptID: receiptC.id)
        XCTAssertEqual(outcomeC.failedCount, 1)
        XCTAssertEqual(outcomeC.restoredCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: escapeTarget.appendingPathComponent("inside.dmg").path))
    }

    func testWorkspaceStatePersistenceRoundTrip() throws {
        let store = FileWorkspaceStateStore(fileURL: fixtureRoot.appendingPathComponent("state.json"))
        let state = FileWorkspacePersistedState(
            savedQueries: [FileWorkspaceSavedQuery(name: "Large Videos", queryText: "videos over 100 MB")],
            pinnedFolders: [PinnedFolder(path: fixtureRoot.path, displayName: "Fixture")],
            customScopes: [FileScope.custom(url: fixtureRoot)],
            disabledScopeIDs: ["scope.music"],
            includeStorageAndJunk: false
        )
        try store.save(state)
        XCTAssertEqual(store.load(), state)
        XCTAssertFalse(store.load().includeStorageAndJunk)

        // Legacy persisted JSON without `includeStorageAndJunk` must decode cleanly and default to true.
        let legacyJSON = """
        {
          "customScopes": [],
          "disabledScopeIDs": ["scope.music"],
          "pinnedFolders": [],
          "savedQueries": []
        }
        """
        let legacyURL = fixtureRoot.appendingPathComponent("legacy-state.json")
        try Data(legacyJSON.utf8).write(to: legacyURL)
        let decodedLegacy = FileWorkspaceStateStore(fileURL: legacyURL).load()
        XCTAssertEqual(decodedLegacy.disabledScopeIDs, ["scope.music"])
        XCTAssertTrue(decodedLegacy.includeStorageAndJunk)

        // Exclusive custom fixture folder must persist includeStorageAndJunk == false across a fresh store/config.
        let exclusiveDir = fixtureRoot.appendingPathComponent("ExclusiveFixture", isDirectory: true)
        try FileManager.default.createDirectory(at: exclusiveDir, withIntermediateDirectories: true)
        let fixtureStore = FileWorkspaceStateStore.defaultStore(homeDirectory: fixtureRoot)
        var config = FileWorkspaceScopeConfiguration.restored(
            from: fixtureStore.load(),
            homeDirectory: fixtureRoot,
            includeSystemApplications: false
        )
        XCTAssertTrue(config.includeStorageAndJunk)
        config.registerCustomScope(url: exclusiveDir, exclusive: true)
        XCTAssertFalse(config.includeStorageAndJunk)
        try fixtureStore.save(config.persistedState())

        let reloadedStore = FileWorkspaceStateStore.defaultStore(homeDirectory: fixtureRoot)
        let reloaded = FileWorkspaceScopeConfiguration.restored(
            from: reloadedStore.load(),
            homeDirectory: fixtureRoot,
            includeSystemApplications: false
        )
        XCTAssertFalse(reloaded.includeStorageAndJunk)
        let enabledRoots = reloaded.scopes.filter(\.isEnabled).map(\.rootPath)
        XCTAssertEqual(enabledRoots, [FileWorkspacePaths.normalize(exclusiveDir.path)])
    }

    func testFailClosedWhenHiddenIndexUnavailable() throws {
        let docs = fixtureRoot.appendingPathComponent("Documents", isDirectory: true)
        let trashDir = fixtureRoot.appendingPathComponent("FixtureTrash", isDirectory: true)
        let holdingDir = fixtureRoot.appendingPathComponent("Holding", isDirectory: true)
        let receiptsDir = fixtureRoot.appendingPathComponent("Receipts", isDirectory: true)
        for dir in [docs, trashDir, holdingDir, receiptsDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let target = docs.appendingPathComponent("maybe-hidden.png")
        try Data(repeating: 0x22, count: 2048).write(to: target)
        let item = makeTestCleanupItem(url: target, approvedRoot: docs, category: .oldScreenshots)

        let failClosedContext = CleanupValidationContext(
            homeDirectory: fixtureRoot,
            approvedRoots: [docs.path],
            hiddenFilePaths: [],
            hiddenIndexUnavailable: true
        )
        let validation = CleanupSafetyValidator.validate(item: item, context: failClosedContext)
        XCTAssertEqual(validation.block, .hiddenIndexUnavailable)

        let executor = CleanupExecutor(
            trashMover: DirectoryTrashMover(trashDirectory: trashDir),
            holdingDirectory: holdingDir,
            receiptStore: CleanupReceiptStore(receiptsDirectory: receiptsDir)
        )
        let receipt = try executor.executeConfirmed(
            items: [item],
            category: .oldScreenshots,
            title: "Fail Closed Check",
            context: failClosedContext
        )
        XCTAssertEqual(receipt.items.first?.status, .blocked)
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
    }

    func testExpiredHoldingMovesToTrashOnSameReceiptAndRestores() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let movedAt = date(2026, 10, 1, calendar: cal)
        let after31Days = date(2026, 11, 1, calendar: cal)

        let docs = fixtureRoot.appendingPathComponent("Documents", isDirectory: true)
        let trashDir = fixtureRoot.appendingPathComponent("FixtureTrash", isDirectory: true)
        let holdingDir = fixtureRoot.appendingPathComponent("Holding", isDirectory: true)
        let receiptsDir = fixtureRoot.appendingPathComponent("Receipts", isDirectory: true)
        for dir in [docs, trashDir, holdingDir, receiptsDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let sensitive = docs.appendingPathComponent("device-backup.dat")
        try Data("precious-backup".utf8).write(to: sensitive)

        let executor = CleanupExecutor(
            trashMover: DirectoryTrashMover(trashDirectory: trashDir),
            holdingDirectory: holdingDir,
            receiptStore: CleanupReceiptStore(receiptsDirectory: receiptsDir)
        )
        let context = CleanupValidationContext(homeDirectory: fixtureRoot, approvedRoots: [docs.path])
        let receipt = try executor.executeConfirmed(
            items: [makeTestCleanupItem(url: sensitive, approvedRoot: docs, category: .deviceBackupsAndSoftware, disposition: .hold30Days)],
            category: .deviceBackupsAndSoftware,
            title: "Hold Backup",
            context: context,
            now: movedAt,
            calendar: cal
        )

        // Not expired yet at day 10
        let day10 = date(2026, 10, 11, calendar: cal)
        XCTAssertTrue(executor.expiredHoldingItems(in: [receipt], now: day10).isEmpty)

        // Expired at day 31
        let expired = executor.expiredHoldingItems(in: [receipt], now: after31Days)
        XCTAssertEqual(expired.count, 1)

        let itemID = try XCTUnwrap(receipt.items.first?.id)
        let updated = try executor.moveExpiredHoldingItemsToTrash(
            receiptID: receipt.id,
            itemIDs: [itemID],
            now: after31Days
        )
        XCTAssertEqual(updated.id, receipt.id)
        XCTAssertEqual(updated.items[0].disposition, .trash)
        XCTAssertNil(updated.items[0].holdUntil)
        let trashedPath = try XCTUnwrap(updated.items[0].destinationPath)
        XCTAssertTrue(FileWorkspacePaths.isPath(trashedPath, inside: trashDir.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashedPath))

        // Restore still works via the SAME receipt!
        let restored = try executor.restore(receiptID: receipt.id)
        XCTAssertEqual(restored.restoredCount, 1)
        XCTAssertEqual(try Data(contentsOf: sensitive), Data("precious-backup".utf8))
    }

    func testOrphanedAppDataEnforcesStrictBundleIDAgeAndNotInstalledNotRunning() async throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = date(2026, 12, 8, calendar: cal)
        let oldDate = date(2026, 9, 1, calendar: cal)
        let recentDate = date(2026, 11, 25, calendar: cal)

        let apps = fixtureRoot.appendingPathComponent("Applications", isDirectory: true)
        let appSupport = fixtureRoot.appendingPathComponent("Library/Application Support", isDirectory: true)
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)

        _ = try createFixtureApp(in: apps, name: "InstalledApp", bundleID: "com.example.installedapp")
        let nestedDir = apps.appendingPathComponent("Utilities", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        _ = try createFixtureApp(in: nestedDir, name: "NestedApp", bundleID: "com.example.nestedapp")

        // 1. Valid orphan (>30 days, strict bundle ID, not installed, not running)
        let validOrphan = appSupport.appendingPathComponent("com.oldvendor.retiredapp", isDirectory: true)
        let validFile = validOrphan.appendingPathComponent("data.db")
        try writeFixtureFile(validFile, size: 4096)
        try setModifiedDate(validFile, to: oldDate)
        try setModifiedDate(validOrphan, to: oldDate)

        // 2. Installed app's support dir (top-level + subfolder + external volume via resolver must NOT be flagged)
        let installedSupport = appSupport.appendingPathComponent("com.example.installedapp", isDirectory: true)
        let installedFile = installedSupport.appendingPathComponent("data.db")
        try writeFixtureFile(installedFile, size: 4096)
        try setModifiedDate(installedFile, to: oldDate)
        try setModifiedDate(installedSupport, to: oldDate)

        let nestedSupport = appSupport.appendingPathComponent("com.example.nestedapp", isDirectory: true)
        let nestedFile = nestedSupport.appendingPathComponent("data.db")
        try writeFixtureFile(nestedFile, size: 4096)
        try setModifiedDate(nestedFile, to: oldDate)
        try setModifiedDate(nestedSupport, to: oldDate)

        let customVolumeSupport = appSupport.appendingPathComponent("com.example.externalvolapp", isDirectory: true)
        let customVolumeFile = customVolumeSupport.appendingPathComponent("data.db")
        try writeFixtureFile(customVolumeFile, size: 4096)
        try setModifiedDate(customVolumeFile, to: oldDate)
        try setModifiedDate(customVolumeSupport, to: oldDate)

        // 3. Running app's support dir (must NOT be flagged)
        let runningSupport = appSupport.appendingPathComponent("com.example.runningorphan", isDirectory: true)
        let runningFile = runningSupport.appendingPathComponent("data.db")
        try writeFixtureFile(runningFile, size: 4096)
        try setModifiedDate(runningFile, to: oldDate)
        try setModifiedDate(runningSupport, to: oldDate)

        // 4. Recent (<30 days) orphan (must NOT be flagged)
        let recentOrphan = appSupport.appendingPathComponent("com.oldvendor.recentapp", isDirectory: true)
        let recentFile = recentOrphan.appendingPathComponent("data.db")
        try writeFixtureFile(recentFile, size: 4096)
        try setModifiedDate(recentFile, to: recentDate)
        try setModifiedDate(recentOrphan, to: recentDate)

        // 5. Ambiguous non-bundle-ID folder (must NOT be guessed)
        let genericFolder = appSupport.appendingPathComponent("MyCustomNotes", isDirectory: true)
        let genericFile = genericFolder.appendingPathComponent("note.txt")
        try writeFixtureFile(genericFile, size: 4096)
        try setModifiedDate(genericFile, to: oldDate)
        try setModifiedDate(genericFolder, to: oldDate)

        // 6. Apple folder (must NOT be flagged)
        let appleFolder = appSupport.appendingPathComponent("com.apple.systemdata", isDirectory: true)
        let appleFile = appleFolder.appendingPathComponent("meta.db")
        try writeFixtureFile(appleFile, size: 4096)
        try setModifiedDate(appleFile, to: oldDate)
        try setModifiedDate(appleFolder, to: oldDate)

        let scanResolver = InstalledAppResolver.scanning(
            directories: [apps],
            additionalBundleIDs: ["com.example.externalvolapp"],
            useLaunchServices: false
        )
        let env = CleanupEnvironment(
            homeDirectory: fixtureRoot,
            applicationsDirectories: [apps],
            runningApps: RunningAppSnapshot(bundleIdentifiers: ["com.example.runningorphan"]),
            installedAppResolver: scanResolver,
            includeStorageAndJunk: true
        )
        let report = try await CleanupAnalyzer.analyze(snapshot: .empty, environment: env, now: now, calendar: cal)
        let orphans = report.items(for: .orphanedAppData)
        XCTAssertEqual(orphans.map(\.displayName), ["com.oldvendor.retiredapp"])
        let orphanItem = try XCTUnwrap(orphans.first)
        XCTAssertEqual(orphanItem.disposition, .hold30Days)

        // Confirmation recheck: app reinstalled between scan and confirmation MUST block!
        let reinstalledContext = CleanupValidationContext(
            homeDirectory: fixtureRoot,
            approvedRoots: [appSupport.path],
            installedAppResolver: InstalledAppResolver(isReliable: true) { $0 == "com.oldvendor.retiredapp" },
            orphanedAppDataAgeDays: 30,
            validationNow: now
        )
        XCTAssertEqual(
            CleanupSafetyValidator.validate(item: orphanItem, context: reinstalledContext).block,
            .installedAppProtected("com.oldvendor.retiredapp")
        )

        // Confirmation recheck: orphan touched within 30 days before confirmation MUST block!
        let notInstalledContext = CleanupValidationContext(
            homeDirectory: fixtureRoot,
            approvedRoots: [appSupport.path],
            installedAppResolver: InstalledAppResolver(isReliable: true) { _ in false },
            orphanedAppDataAgeDays: 30,
            validationNow: now
        )
        XCTAssertNil(CleanupSafetyValidator.validate(item: orphanItem, context: notInstalledContext).block)
        try setModifiedDate(validFile, to: recentDate)
        XCTAssertEqual(
            CleanupSafetyValidator.validate(item: orphanItem, context: notInstalledContext).block,
            .modifiedSinceScan
        )

        // When installed-app signal is unavailable, leave orphan items out!
        let unavailableResolver = InstalledAppResolver(isReliable: false) { _ in false }
        let missingAppsEnv = CleanupEnvironment(
            homeDirectory: fixtureRoot,
            applicationsDirectories: [fixtureRoot.appendingPathComponent("NonExistentApps")],
            installedAppResolver: unavailableResolver,
            includeStorageAndJunk: true
        )
        let missingReport = try await CleanupAnalyzer.analyze(snapshot: .empty, environment: missingAppsEnv, now: now, calendar: cal)
        XCTAssertTrue(missingReport.items(for: .orphanedAppData).isEmpty)
    }

    func testLiveScopeAuthorizationBlocksRevokedFolderAndDisabledStorageAndJunk() throws {
        let docs = fixtureRoot.appendingPathComponent("Documents", isDirectory: true)
        let downloads = fixtureRoot.appendingPathComponent("Downloads", isDirectory: true)
        let exclusiveFixture = fixtureRoot.appendingPathComponent("ExclusiveFixture", isDirectory: true)
        let library = fixtureRoot.appendingPathComponent("Library", isDirectory: true)
        let trashDir = fixtureRoot.appendingPathComponent("FixtureTrash", isDirectory: true)
        let holdingDir = fixtureRoot.appendingPathComponent("Holding", isDirectory: true)
        let receiptsDir = fixtureRoot.appendingPathComponent("Receipts", isDirectory: true)
        for dir in [docs, downloads, exclusiveFixture, trashDir, holdingDir, receiptsDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let ordinaryFile = docs.appendingPathComponent("ordinary.txt")
        try Data("ordinary-doc".utf8).write(to: ordinaryFile)
        let forgottenDownload = downloads.appendingPathComponent("stale-download.zip")
        try Data("stale-zip".utf8).write(to: forgottenDownload)
        let fixtureInstaller = exclusiveFixture.appendingPathComponent("Install macOS Sequoia.app", isDirectory: true)
        try writeFixtureFile(fixtureInstaller.appendingPathComponent("Contents/Info.plist"), size: 512)
        let downloadsMacInstaller = downloads.appendingPathComponent("Install macOS Sonoma.app", isDirectory: true)
        try writeFixtureFile(downloadsMacInstaller.appendingPathComponent("Contents/Info.plist"), size: 512)

        let userCacheDir = library.appendingPathComponent("Caches/com.example.widget", isDirectory: true)
        try writeFixtureFile(userCacheDir.appendingPathComponent("cache.dat"), size: 2048)
        let chromeCacheDir = library.appendingPathComponent("Caches/Google/Chrome", isDirectory: true)
        try writeFixtureFile(chromeCacheDir.appendingPathComponent("data_0"), size: 4096)
        let logDir = library.appendingPathComponent("Logs/com.example.widget", isDirectory: true)
        try writeFixtureFile(logDir.appendingPathComponent("run.log"), size: 1024)

        let docsScope = FileScope(id: "scope.documents", kind: .documents, displayName: "Documents", rootPath: docs.path, isEnabled: true)
        let downloadsScope = FileScope(id: "scope.downloads", kind: .downloads, displayName: "Downloads", rootPath: downloads.path, isEnabled: true)
        let fixtureScope = FileScope.custom(url: exclusiveFixture)

        let ordinaryItem = makeTestCleanupItem(url: ordinaryFile, approvedRoot: docs, category: .manualTrash)
        let forgottenItem = makeTestCleanupItem(url: forgottenDownload, approvedRoot: downloads, category: .forgottenDownloads)
        let fixtureMacInstallerItem = makeTestCleanupItem(url: fixtureInstaller, approvedRoot: exclusiveFixture, category: .macOSInstallers, isDirectory: true)
        let downloadsMacInstallerItem = makeTestCleanupItem(url: downloadsMacInstaller, approvedRoot: downloads, category: .macOSInstallers, isDirectory: true)
        let userCacheItem = makeTestCleanupItem(url: userCacheDir, approvedRoot: library.appendingPathComponent("Caches"), category: .userCaches, isDirectory: true)
        let chromeCacheItem = makeTestCleanupItem(url: chromeCacheDir, approvedRoot: library.appendingPathComponent("Caches/Google"), category: .browserCaches, isDirectory: true)
        let logItem = makeTestCleanupItem(url: logDir, approvedRoot: library.appendingPathComponent("Logs"), category: .logs, isDirectory: true)

        // 1. Active configuration authorizes enabled scope items and Storage & Junk items.
        let activeScopes = [docsScope, downloadsScope, fixtureScope]
        let activePolicy = CleanupAuthorizedScopePolicy.forLiveConfiguration(
            homeDirectory: fixtureRoot,
            scopes: activeScopes,
            includeStorageAndJunk: true
        )
        let activeContext = CleanupValidationContext(
            homeDirectory: fixtureRoot,
            approvedRoots: activeScopes.filter(\.isEnabled).map(\.rootPath),
            authorizedScopePolicy: activePolicy
        )
        XCTAssertNil(CleanupSafetyValidator.validate(item: ordinaryItem, context: activeContext).block)
        XCTAssertNil(CleanupSafetyValidator.validate(item: userCacheItem, context: activeContext).block)
        XCTAssertNil(CleanupSafetyValidator.validate(item: chromeCacheItem, context: activeContext).block)
        XCTAssertNil(CleanupSafetyValidator.validate(item: logItem, context: activeContext).block)
        XCTAssertNil(CleanupSafetyValidator.validate(item: downloadsMacInstallerItem, context: activeContext).block)

        // 2. Revoking Documents and disabling Storage & Junk (e.g., exclusive fixture mode) MUST block stale items,
        //    even though each stale item still carries its original approvedRootPath.
        var revokedDocs = docsScope
        revokedDocs.isEnabled = false
        var revokedDownloads = downloadsScope
        revokedDownloads.isEnabled = false
        let exclusiveScopes = [revokedDocs, revokedDownloads, fixtureScope]
        let revokedPolicy = CleanupAuthorizedScopePolicy.forLiveConfiguration(
            homeDirectory: fixtureRoot,
            scopes: exclusiveScopes,
            includeStorageAndJunk: false
        )
        let revokedContext = CleanupValidationContext(
            homeDirectory: fixtureRoot,
            approvedRoots: exclusiveScopes.filter(\.isEnabled).map(\.rootPath),
            authorizedScopePolicy: revokedPolicy
        )

        XCTAssertEqual(CleanupSafetyValidator.validate(item: ordinaryItem, context: revokedContext).block, .unknownSource)
        XCTAssertEqual(CleanupSafetyValidator.validate(item: userCacheItem, context: revokedContext).block, .unknownSource)
        XCTAssertEqual(CleanupSafetyValidator.validate(item: chromeCacheItem, context: revokedContext).block, .unknownSource)
        XCTAssertEqual(CleanupSafetyValidator.validate(item: logItem, context: revokedContext).block, .unknownSource)
        XCTAssertEqual(CleanupSafetyValidator.validate(item: downloadsMacInstallerItem, context: revokedContext).block, .unknownSource)
        // macOS installer inside the enabled exclusive fixture scope remains authorized!
        XCTAssertNil(CleanupSafetyValidator.validate(item: fixtureMacInstallerItem, context: revokedContext).block)

        let executor = CleanupExecutor(
            trashMover: DirectoryTrashMover(trashDirectory: trashDir),
            holdingDirectory: holdingDir,
            receiptStore: CleanupReceiptStore(receiptsDirectory: receiptsDir)
        )
        let blockedReceipt = try executor.executeConfirmed(
            items: [ordinaryItem, userCacheItem, chromeCacheItem, logItem],
            category: .manualTrash,
            title: "Stale Review After Scope Revocation",
            context: revokedContext
        )
        XCTAssertEqual(blockedReceipt.movedCount, 0)
        XCTAssertTrue(blockedReceipt.items.allSatisfy { $0.status == .blocked })
        XCTAssertTrue(FileManager.default.fileExists(atPath: ordinaryFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: userCacheDir.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: chromeCacheDir.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: logDir.path))

        // 3. Category isolation: enabling Storage & Junk while Downloads scope is disabled must NOT authorize forgottenDownloads in Downloads.
        let junkOnlyPolicy = CleanupAuthorizedScopePolicy.forLiveConfiguration(
            homeDirectory: fixtureRoot,
            scopes: [revokedDocs, revokedDownloads, fixtureScope],
            includeStorageAndJunk: true
        )
        let junkOnlyContext = CleanupValidationContext(
            homeDirectory: fixtureRoot,
            approvedRoots: [fixtureScope.rootPath],
            authorizedScopePolicy: junkOnlyPolicy
        )
        XCTAssertEqual(CleanupSafetyValidator.validate(item: forgottenItem, context: junkOnlyContext).block, .unknownSource)
        XCTAssertNil(CleanupSafetyValidator.validate(item: userCacheItem, context: junkOnlyContext).block)

        // Executing a valid Storage & Junk item when Storage & Junk is enabled succeeds.
        let junkReceipt = try executor.executeConfirmed(
            items: [userCacheItem],
            category: .userCaches,
            title: "Valid User Cache",
            context: junkOnlyContext
        )
        XCTAssertEqual(junkReceipt.movedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: userCacheDir.path))
    }

    func testLiveScopeAuthorizationRetainsValidAppUninstallSupportAndBlocksRevokedAppScope() async throws {
        let apps = fixtureRoot.appendingPathComponent("Applications", isDirectory: true)
        let library = fixtureRoot.appendingPathComponent("Library", isDirectory: true)
        let trashDir = fixtureRoot.appendingPathComponent("FixtureTrash", isDirectory: true)
        let holdingDir = fixtureRoot.appendingPathComponent("Holding", isDirectory: true)
        let receiptsDir = fixtureRoot.appendingPathComponent("Receipts", isDirectory: true)
        for dir in [apps, trashDir, holdingDir, receiptsDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let appURL = try createFixtureApp(in: apps, name: "SketchBox", bundleID: "com.example.sketchbox")
        let supportDir = library.appendingPathComponent("Application Support/com.example.sketchbox", isDirectory: true)
        let prefPlist = library.appendingPathComponent("Preferences/com.example.sketchbox.plist")
        let appCacheDir = library.appendingPathComponent("Caches/com.example.sketchbox", isDirectory: true)
        let unrelatedCacheDir = library.appendingPathComponent("Caches/com.other.unrelated", isDirectory: true)
        try writeFixtureFile(supportDir.appendingPathComponent("settings.db"), size: 2048)
        try writeFixtureFile(prefPlist, size: 512)
        try writeFixtureFile(appCacheDir.appendingPathComponent("thumbs.bin"), size: 1024)
        try writeFixtureFile(unrelatedCacheDir.appendingPathComponent("keep.bin"), size: 1024)

        let appsScope = FileScope(id: "scope.user-apps", kind: .userApplications, displayName: "User Applications", rootPath: apps.path, isEnabled: true)
        let snapshot = try await DiskCatalogScanner.scan(scopes: [appsScope])
        let env = CleanupEnvironment(
            homeDirectory: fixtureRoot,
            applicationsDirectories: [apps],
            includeStorageAndJunk: false
        )
        let report = try await CleanupAnalyzer.analyze(snapshot: snapshot, environment: env)
        let plan = try XCTUnwrap(report.uninstallPlans.first { $0.bundleIdentifier == "com.example.sketchbox" })
        let unrelatedCacheItem = makeTestCleanupItem(
            url: unrelatedCacheDir,
            approvedRoot: library.appendingPathComponent("Caches"),
            category: .userCaches,
            isDirectory: true
        )

        // 1. With app scope disabled, BOTH the app bundle and all associated support items must be blocked.
        var disabledAppsScope = appsScope
        disabledAppsScope.isEnabled = false
        let revokedUninstallPolicy = CleanupAuthorizedScopePolicy.forLiveConfiguration(
            homeDirectory: fixtureRoot,
            scopes: [disabledAppsScope],
            includeStorageAndJunk: false,
            uninstallPlan: plan
        )
        let revokedUninstallContext = CleanupValidationContext(
            homeDirectory: fixtureRoot,
            approvedRoots: [],
            authorizedScopePolicy: revokedUninstallPolicy
        )
        for item in plan.allItems {
            XCTAssertEqual(CleanupSafetyValidator.validate(item: item, context: revokedUninstallContext).block, .unknownSource)
        }

        // 2. With app scope enabled and includeStorageAndJunk == false:
        //    - The app bundle AND its verified owned support items are authorized.
        //    - Unrelated ~/Library cache items remain blocked.
        let activeUninstallPolicy = CleanupAuthorizedScopePolicy.forLiveConfiguration(
            homeDirectory: fixtureRoot,
            scopes: [appsScope],
            includeStorageAndJunk: false,
            uninstallPlan: plan
        )
        let activeUninstallContext = CleanupValidationContext(
            homeDirectory: fixtureRoot,
            approvedRoots: [appsScope.rootPath],
            authorizedScopePolicy: activeUninstallPolicy
        )
        for item in plan.allItems {
            XCTAssertNil(CleanupSafetyValidator.validate(item: item, context: activeUninstallContext).block, "Expected \(item.displayName) to be authorized")
        }
        XCTAssertEqual(CleanupSafetyValidator.validate(item: unrelatedCacheItem, context: activeUninstallContext).block, .unknownSource)

        let executor = CleanupExecutor(
            trashMover: DirectoryTrashMover(trashDirectory: trashDir),
            holdingDirectory: holdingDir,
            receiptStore: CleanupReceiptStore(receiptsDirectory: receiptsDir)
        )
        let receipt = try executor.executeConfirmed(
            items: plan.allItems,
            category: .appUninstall,
            title: "Uninstall SketchBox",
            context: activeUninstallContext
        )
        XCTAssertEqual(receipt.movedCount, plan.allItems.count)
        XCTAssertFalse(FileManager.default.fileExists(atPath: appURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: supportDir.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: prefPlist.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: appCacheDir.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedCacheDir.path))
    }

    // MARK: - Helpers

    private func date(_ year: Int, _ month: Int, _ day: Int, calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func setModifiedDate(_ url: URL, to date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    private func writeFixtureFile(_ url: URL, size: Int) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x5A, count: size).write(to: url)
    }

    private func createFixtureApp(in directory: URL, name: String, bundleID: String) throws -> URL {
        let appURL = directory.appendingPathComponent("\(name).app", isDirectory: true)
        let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleName": name,
            "CFBundleDisplayName": name,
            "CFBundleShortVersionString": "1.0"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: contents.appendingPathComponent("Info.plist"))
        try Data(repeating: 0x7F, count: 4096).write(to: contents.appendingPathComponent("BinaryPlaceholder"))
        return appURL
    }

    private func makeTestCleanupItem(
        url: URL,
        approvedRoot: URL,
        category: CleanupCategory,
        disposition: CleanupDisposition = .trash,
        isDirectory: Bool = false
    ) -> CleanupItem {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let modified = (attrs?[.modificationDate] as? Date) ?? Date()
        let bytes = isDirectory
            ? FileWorkspaceProtection.directorySizeNoFollow(atPath: url.path)
            : ((attrs?[.size] as? NSNumber)?.int64Value ?? 0)
        return CleanupItem(
            id: "\(category.rawValue):\(url.path)",
            category: category,
            path: url.path,
            displayName: url.lastPathComponent,
            byteSize: bytes,
            modifiedAt: modified,
            reason: "Fixture item",
            disposition: disposition,
            isDirectory: isDirectory,
            approvedRootPath: approvedRoot.path
        )
    }

    private func setWhereFromXattr(url: URL, urls: [String]) {
        #if canImport(Darwin)
        guard let plistData = try? PropertyListSerialization.data(fromPropertyList: urls, format: .binary, options: 0) else {
            return
        }
        _ = plistData.withUnsafeBytes { raw in
            setxattr(url.path, WhereFromExtractor.xattrName, raw.baseAddress, plistData.count, 0, XATTR_NOFOLLOW)
        }
        #endif
    }

    private func setLastUsedXattr(url: URL, date: Date) {
        #if canImport(Darwin)
        var seconds = Int64(date.timeIntervalSince1970)
        let data = Data(bytes: &seconds, count: MemoryLayout<Int64>.size)
        _ = data.withUnsafeBytes { raw in
            setxattr(url.path, "com.apple.lastuseddate#PS", raw.baseAddress, data.count, 0, XATTR_NOFOLLOW)
        }
        #endif
    }

    private func restorePermissionsRecursively(at root: URL) {
        let fm = FileManager.default
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        if let enumerator = fm.enumerator(atPath: root.path) {
            for case let relative as String in enumerator {
                let full = root.appendingPathComponent(relative).path
                if !FileWorkspaceProtection.isSymbolicLink(atPath: full) {
                    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: full)
                }
            }
        }
    }
}

private final class LockAfterNthMoveTrashMover: TrashMoving, @unchecked Sendable {
    let inner: DirectoryTrashMover
    let directoryToLock: URL
    let lockOnMoveNumber: Int
    private let lock = NSLock()
    private var moves = 0

    init(inner: DirectoryTrashMover, directoryToLock: URL, lockOnMoveNumber: Int) {
        self.inner = inner
        self.directoryToLock = directoryToLock
        self.lockOnMoveNumber = lockOnMoveNumber
    }

    func moveToTrash(itemAt sourceURL: URL) throws -> URL {
        let moved = try inner.moveToTrash(itemAt: sourceURL)
        lock.lock()
        moves += 1
        let shouldLock = moves == lockOnMoveNumber
        lock.unlock()
        if shouldLock {
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directoryToLock.path)
        }
        return moved
    }
}
