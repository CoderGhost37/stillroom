#if canImport(Darwin)
import Darwin
#endif
import Foundation
import XCTest
@testable import PhotoIndex

final class MacHealthTests: XCTestCase {
    func testProcessIdentityVerificationRejectsPIDReuseAndMissingProcess() {
        let original = MacHealthProcessIdentity(
            pid: 4242,
            startTimeSeconds: 1_700_000_000,
            startTimeMicroseconds: 123_456,
            uid: 501,
            executablePath: "/usr/local/bin/worker"
        )

        XCTAssertEqual(MacHealthProcessPolicy.verifyIdentity(expected: original, live: original), .allowed)
        XCTAssertEqual(MacHealthProcessPolicy.verifyIdentity(expected: original, live: nil), .rejected(.processExited))

        let reusedStartTime = MacHealthProcessIdentity(
            pid: 4242,
            startTimeSeconds: 1_700_000_010,
            startTimeMicroseconds: 123_456,
            uid: 501,
            executablePath: "/usr/local/bin/worker"
        )
        XCTAssertEqual(MacHealthProcessPolicy.verifyIdentity(expected: original, live: reusedStartTime), .rejected(.identityMismatch))

        let reusedPath = MacHealthProcessIdentity(
            pid: 4242,
            startTimeSeconds: 1_700_000_000,
            startTimeMicroseconds: 123_456,
            uid: 501,
            executablePath: "/Applications/Other.app/Contents/MacOS/Other"
        )
        XCTAssertEqual(MacHealthProcessPolicy.verifyIdentity(expected: original, live: reusedPath), .rejected(.identityMismatch))

        let reusedUID = MacHealthProcessIdentity(
            pid: 4242,
            startTimeSeconds: 1_700_000_000,
            startTimeMicroseconds: 123_456,
            uid: 502,
            executablePath: "/usr/local/bin/worker"
        )
        XCTAssertEqual(MacHealthProcessPolicy.verifyIdentity(expected: original, live: reusedUID), .rejected(.identityMismatch))
    }

    func testProcessPolicyExcludesSystemOtherUserProtectedAndStillroomSelf() {
        let uid: UInt32 = 501
        let selfPID: Int32 = 9001

        let rootProc = makeProcess(pid: 100, uid: 0, name: "backupd", path: "/System/Library/CoreServices/backupd", ownership: .systemOrOtherUser)
        XCTAssertEqual(MacHealthProcessPolicy.eligibility(for: rootProc, currentUID: uid, selfPID: selfPID), .rejected(.systemOrOtherUser))

        let otherUser = makeProcess(pid: 200, uid: 502, name: "python3", path: "/usr/bin/python3", ownership: .systemOrOtherUser)
        XCTAssertEqual(MacHealthProcessPolicy.eligibility(for: otherUser, currentUID: uid, selfPID: selfPID), .rejected(.systemOrOtherUser))

        let launchd = makeProcess(pid: 1, uid: 0, name: "launchd", path: "/sbin/launchd", ownership: .systemOrOtherUser)
        XCTAssertEqual(MacHealthProcessPolicy.eligibility(for: launchd, currentUID: uid, selfPID: selfPID), .rejected(.invalidPID))

        let selfProc = makeProcess(pid: selfPID, uid: uid, name: "Stillroom", path: "/Applications/Stillroom.app/Contents/MacOS/Stillroom", ownership: .stillroomSelf)
        XCTAssertEqual(MacHealthProcessPolicy.eligibility(for: selfProc, currentUID: uid, selfPID: selfPID), .rejected(.stillroomSelf))

        let finder = makeProcess(pid: 555, uid: uid, name: "Finder", path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", ownership: .currentUser)
        XCTAssertEqual(MacHealthProcessPolicy.eligibility(for: finder, currentUID: uid, selfPID: selfPID), .rejected(.protectedProcess("Finder")))

        let userAgent = makeProcess(pid: 777, uid: uid, name: "ollama", path: "/opt/homebrew/bin/ollama", cpu: 45, ownership: .currentUser, isBackgroundThrottled: false)
        XCTAssertEqual(MacHealthProcessPolicy.balanceEligibility(for: userAgent, currentUID: uid, selfPID: selfPID), .allowed)

        let alreadyBalanced = makeProcess(pid: 778, uid: uid, name: "ollama", path: "/opt/homebrew/bin/ollama", cpu: 45, ownership: .currentUser, isBackgroundThrottled: true)
        XCTAssertEqual(MacHealthProcessPolicy.balanceEligibility(for: alreadyBalanced, currentUID: uid, selfPID: selfPID), .rejected(.alreadyBalanced))

        let frontmost = makeProcess(pid: 779, uid: uid, name: "Xcode", path: "/Applications/Xcode.app/Contents/MacOS/Xcode", cpu: 65, ownership: .currentUser, isFrontmost: true)
        let candidates = MacHealthProcessPolicy.recommendBalanceCandidates(
            from: [rootProc, otherUser, selfProc, finder, userAgent, alreadyBalanced, frontmost],
            currentUID: uid,
            selfPID: selfPID,
            cpuThreshold: 25.0
        )
        XCTAssertEqual(candidates.map(\.identity.pid), [777])
    }

    #if os(macOS)
    func testDisposableChildReversibleDarwinBackgroundPolicyAndVerifiedTermination() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer {
            if child.isRunning {
                kill(child.processIdentifier, SIGKILL)
                child.waitUntilExit()
            }
        }

        let pid = child.processIdentifier
        let initial = try XCTUnwrap(MacHealthProcessController.liveIdentityAndFlags(for: pid))
        XCTAssertEqual(initial.identity.pid, pid)
        XCTAssertEqual(initial.identity.uid, getuid())
        XCTAssertEqual(initial.flags & UInt32(PROC_FLAG_EXT_DARWINBG), 0)

        let staleIdentity = MacHealthProcessIdentity(
            pid: pid,
            startTimeSeconds: initial.identity.startTimeSeconds + 99,
            startTimeMicroseconds: initial.identity.startTimeMicroseconds,
            uid: initial.identity.uid,
            executablePath: initial.identity.executablePath
        )
        let staleEntry = MacHealthProcessEntry(
            identity: staleIdentity,
            name: "sleep",
            parentPID: getpid(),
            bundleIdentifier: nil,
            bundleName: nil,
            bundlePath: nil,
            cpuPercent: 30,
            memoryBytes: 1_048_576,
            threadCount: 1,
            isBackgroundThrottled: false,
            ownership: .currentUser,
            role: .background,
            isAIAgent: false,
            aiAgentLabel: nil,
            isFrontmost: false
        )
        XCTAssertEqual(
            MacHealthProcessController.applyBackgroundBalance(to: staleEntry),
            .rejected(.identityMismatch)
        )
        XCTAssertEqual(
            MacHealthProcessController.terminate(process: staleEntry, force: false),
            .rejected(.identityMismatch)
        )
        XCTAssertTrue(child.isRunning)

        let liveEntry = MacHealthProcessEntry(
            identity: initial.identity,
            name: "sleep",
            parentPID: getpid(),
            bundleIdentifier: nil,
            bundleName: nil,
            bundlePath: nil,
            cpuPercent: 30,
            memoryBytes: 1_048_576,
            threadCount: 1,
            isBackgroundThrottled: false,
            ownership: .currentUser,
            role: .background,
            isAIAgent: false,
            aiAgentLabel: nil,
            isFrontmost: false
        )

        let applied = MacHealthProcessController.applyBackgroundBalance(to: liveEntry)
        XCTAssertTrue(applied.isSuccess, "Expected PRIO_DARWIN_BG apply to succeed, got \(applied)")
        XCTAssertEqual(MacHealthProcessController.isExternallyBackgroundBalanced(initial.identity), true)

        let record = MacHealthBalanceRecord(
            identity: initial.identity,
            processName: "sleep",
            appliedAt: Date(),
            policySummary: MacHealthProcessController.balancePolicyDescription
        )
        let restored = MacHealthProcessController.restoreBackgroundBalance(for: record)
        XCTAssertTrue(restored.isSuccess, "Expected PRIO_DARWIN_BG restore to succeed, got \(restored)")
        XCTAssertEqual(MacHealthProcessController.isExternallyBackgroundBalanced(initial.identity), false)

        let terminated = MacHealthProcessController.terminate(process: liveEntry, force: false)
        XCTAssertTrue(terminated.isSuccess)
        child.waitUntilExit()
        XCTAssertFalse(child.isRunning)
        XCTAssertEqual(
            MacHealthProcessController.restoreBackgroundBalance(for: record),
            .rejected(.processExited)
        )
    }
    #endif

    func testParsersHandleRealFormatsAndUnavailableStatesHonestly() {
        XCTAssertEqual(MacHealthParsers.parseFileVaultStatus("FileVault is On.\n", exitCode: 0), .on)
        XCTAssertEqual(MacHealthParsers.parseFileVaultStatus("FileVault is Off.\n", exitCode: 0), .off)
        XCTAssertEqual(MacHealthParsers.parseFileVaultStatus("", exitCode: 1), .unavailable("exit 1"))

        XCTAssertEqual(MacHealthParsers.parseGatekeeperStatus("assessments enabled\n", exitCode: 0), .enabled)
        XCTAssertEqual(MacHealthParsers.parseGatekeeperStatus("assessments disabled\n", exitCode: 0), .disabled)

        XCTAssertEqual(MacHealthParsers.parseFirewallState("Firewall is enabled. (State = 1)", exitCode: 0), .enabled(blockAllIncoming: false))
        XCTAssertEqual(MacHealthParsers.parseFirewallState("Firewall is disabled. (State = 0)", exitCode: 0), .disabled)
        XCTAssertEqual(MacHealthParsers.parseFirewallStealthMode("Firewall stealth mode is on", exitCode: 0), .on)
        XCTAssertEqual(MacHealthParsers.parseFirewallStealthMode("Firewall stealth mode is off", exitCode: 0), .off)

        let diskOutput = """
           Device Node:               /dev/disk3s1s1
           File System Personality:   APFS
           Protocol:                  Apple Fabric
           SMART Status:              Verified
           Solid State:               Yes
        """
        let parsedDisk = MacHealthParsers.parseDiskutilInfo(diskOutput, exitCode: 0)
        XCTAssertEqual(parsedDisk.deviceNode, "/dev/disk3s1s1")
        XCTAssertEqual(parsedDisk.fileSystem, "APFS")
        XCTAssertEqual(parsedDisk.driveProtocol, "Apple Fabric")
        XCTAssertEqual(parsedDisk.isSolidState, true)
        XCTAssertEqual(parsedDisk.smartStatus, .verified)

        let unavailableDisk = MacHealthParsers.parseDiskutilInfo("", exitCode: 1)
        XCTAssertEqual(unavailableDisk.smartStatus, .unavailable("diskutil exited 1"))

        XCTAssertEqual(
            MacHealthParsers.parseTimeMachine(
                destinationOutput: "tmutil: No destinations configured.",
                destinationExit: 1,
                statusOutput: "Running = 0;",
                latestBackupOutput: "",
                latestBackupExit: 1
            ),
            .notConfigured
        )

        let floatBytes: [UInt8] = withUnsafeBytes(of: Float(72.5)) { Array($0) }
        XCTAssertEqual(MacHealthParsers.decodeSMCValue(dataType: "flt ", bytes: floatBytes) ?? -1, 72.5, accuracy: 0.01)
        // sp78: 45.5°C = 0x2D80
        XCTAssertEqual(MacHealthParsers.decodeSMCValue(dataType: "sp78", bytes: [0x2D, 0x80]) ?? -1, 45.5, accuracy: 0.01)
        // fpe2: 2400 RPM = 9600 = 0x2580
        XCTAssertEqual(MacHealthParsers.decodeSMCValue(dataType: "fpe2", bytes: [0x25, 0x80]) ?? -1, 2400.0, accuracy: 0.01)
    }

    func testProcessGroupingHelpersAndAIAgentDetection() {
        let cursorMain = makeProcess(
            pid: 1001,
            uid: 501,
            name: "Cursor",
            path: "/Applications/Cursor.app/Contents/MacOS/Cursor",
            cpu: 12.0,
            memory: 300_000_000,
            ownership: .currentUser,
            role: .app,
            bundleID: "com.todesktop.230313mzl4w4u92",
            bundleName: "Cursor",
            bundlePath: "/Applications/Cursor.app"
        )
        let cursorHelper = makeProcess(
            pid: 1002,
            uid: 501,
            name: "Cursor Helper (Renderer)",
            path: "/Applications/Cursor.app/Contents/Frameworks/Cursor Helper (Renderer).app/Contents/MacOS/Cursor Helper (Renderer)",
            cpu: 35.0,
            memory: 600_000_000,
            ownership: .currentUser,
            role: .helper,
            bundleID: nil,
            bundleName: "Cursor",
            bundlePath: "/Applications/Cursor.app"
        )
        let ollama = makeProcess(
            pid: 1003,
            uid: 501,
            name: "ollama",
            path: "/opt/homebrew/bin/ollama",
            cpu: 40.0,
            memory: 1_200_000_000,
            ownership: .currentUser,
            role: .background
        )

        let groups = MacHealthProcessClassifier.groupProcesses([cursorHelper, cursorMain, ollama])
        XCTAssertEqual(groups.count, 2)

        let cursorGroup = groups.first { $0.displayName == "Cursor" }
        XCTAssertEqual(cursorGroup?.primary.identity.pid, 1001)
        XCTAssertEqual(cursorGroup?.helpers.map(\.identity.pid), [1002])
        XCTAssertEqual(cursorGroup?.totalCPUPercent ?? 0, 47.0, accuracy: 0.01)
        XCTAssertEqual(cursorGroup?.totalMemoryBytes, 900_000_000)
        XCTAssertEqual(cursorGroup?.isAIAgentGroup, true)
        XCTAssertEqual(cursorGroup?.aiAgentLabel, "Cursor")

        let ollamaGroup = groups.first { $0.displayName == "ollama" }
        XCTAssertEqual(ollamaGroup?.isAIAgentGroup, true)
        XCTAssertEqual(ollamaGroup?.aiAgentLabel, "Ollama")
    }

    func testScoringReflectsRealRiskAndDoesNotPenalizeUnavailableSensors() {
        let healthy = makeSnapshot(
            cpuTotal: 18,
            memoryPressure: .normal,
            diskFreeBytes: 120_000_000_000,
            thermal: .nominal,
            sensors: [],
            fileVault: .on,
            gatekeeper: .enabled,
            firewall: .enabled(blockAllIncoming: false),
            timeMachine: .configured(destinationName: "Backup", latestBackup: Date(), isRunning: false, percentComplete: nil),
            panics7d: 0
        )
        let goodEval = MacHealthScoring.evaluate(healthy)
        XCTAssertEqual(goodEval.score, 100)
        XCTAssertEqual(goodEval.verdict, .good)
        XCTAssertTrue(goodEval.findings.isEmpty)

        let degraded = makeSnapshot(
            cpuTotal: 94,
            memoryPressure: .critical,
            diskFreeBytes: 8_000_000_000,
            thermal: .critical,
            sensors: [],
            fileVault: .off,
            gatekeeper: .disabled,
            firewall: .disabled,
            timeMachine: .notConfigured,
            panics7d: 1
        )
        let badEval = MacHealthScoring.evaluate(degraded)
        XCTAssertLessThan(badEval.score, 40)
        XCTAssertEqual(badEval.verdict, .critical)
        XCTAssertTrue(badEval.findings.contains(where: { $0.id == "security-gatekeeper-off" }))
        XCTAssertTrue(badEval.findings.contains(where: { $0.id == "stability-panics" }))
    }

    #if canImport(SQLite3)
    func testLocalSQLiteHistoryPersistsQueriesRangesAndPrunes() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("mac-health-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbPath = tempDir.appendingPathComponent("history.sqlite").path
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        do {
            let store = try MacHealthHistoryStore(path: dbPath)
            // 40 days old (should be pruned), 10 days old (month), 3 days old (week), 6 hours old (day), 15 min old (hour)
            let offsets: [(TimeInterval, Int)] = [
                (-40 * 86_400, 60),
                (-10 * 86_400, 75),
                (-3 * 86_400, 82),
                (-6 * 3_600, 88),
                (-900, 94)
            ]
            for (delta, score) in offsets {
                try store.record(MacHealthHistoryPoint(
                    timestamp: now.addingTimeInterval(delta),
                    score: score,
                    cpuPercent: 25,
                    memoryUsedPercent: 55,
                    swapUsedBytes: 0,
                    diskFreeBytes: 100_000_000_000,
                    peakTemperatureCelsius: 58,
                    thermalLevel: .nominal,
                    batteryPercent: 80,
                    networkRxBytesPerSecond: 10_000,
                    networkTxBytesPerSecond: 2_000,
                    sleepAssertionCount: 1
                ))
            }
            try store.recordCheckup(MacHealthAssessment(score: 94, verdict: .good, headline: "Healthy", findings: [], evaluatedAt: now))
            try store.pruneOlderThan(days: 31, now: now)
        }

        // Reopen from disk to prove persistence across app restarts.
        let reopened = try MacHealthHistoryStore(path: dbPath)
        XCTAssertEqual(try reopened.sampleCount(), 4)
        XCTAssertEqual(try reopened.lastCheckupDate(), now)
        XCTAssertEqual(try reopened.points(in: .hour, now: now).count, 1)
        XCTAssertEqual(try reopened.points(in: .day, now: now).count, 2)
        XCTAssertEqual(try reopened.points(in: .week, now: now).count, 3)
        XCTAssertEqual(try reopened.points(in: .month, now: now).count, 4)
    }

    func testHistoryStoreDefaultURLUsesProvidedHomeDirectory() {
        let qaHome = URL(fileURLWithPath: "/tmp/stillroom-qa-home", isDirectory: true)
        let url = MacHealthHistoryStore.defaultURL(home: qaHome)
        XCTAssertEqual(
            url.path,
            "/tmp/stillroom-qa-home/Library/Application Support/Stillroom/mac-health-history.sqlite"
        )
    }
    #endif

    func testSharedCleanupSummaryDeduplicatesOverlappingPathsAcrossCategories() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let overlappingPath = "/Users/tester/Downloads/OldInstaller.dmg"
        let keeperPath = "/Users/tester/Desktop/OldInstaller.dmg"
        let screenshotPath = "/Users/tester/Desktop/Screen Shot 2024-01-01.png"
        let blockedCachePath = "/Users/tester/Library/Caches/com.apple.Safari"
        let manualPath = "/Users/tester/Documents/ManualChoice.pdf"
        let appPath = "/Applications/SampleApp.app"

        let keeper = CleanupItem(
            id: "dup-keeper:\(keeperPath)",
            category: .duplicates,
            path: keeperPath,
            displayName: "OldInstaller.dmg",
            byteSize: 120_000_000,
            modifiedAt: now,
            reason: "Protected keeper copy",
            disposition: .trash,
            cohortID: "cohort-1",
            isKeeper: true,
            approvedRootPath: "/Users/tester/Desktop",
            safetyBlock: .duplicateKeeperProtected
        )
        let dupCopy = CleanupItem(
            id: "dup:\(overlappingPath)",
            category: .duplicates,
            path: overlappingPath,
            displayName: "OldInstaller.dmg",
            byteSize: 120_000_000,
            modifiedAt: now,
            reason: "Byte-identical copy",
            disposition: .trash,
            cohortID: "cohort-1",
            isKeeper: false,
            approvedRootPath: "/Users/tester/Downloads"
        )
        let installerItem = CleanupItem(
            id: "installer:\(overlappingPath)",
            category: .installers,
            path: overlappingPath,
            displayName: "OldInstaller.dmg",
            byteSize: 120_000_000,
            modifiedAt: now,
            reason: "Installer older than 14 days",
            disposition: .trash,
            approvedRootPath: "/Users/tester/Downloads"
        )
        let forgottenDownload = CleanupItem(
            id: "forgotten-download:\(overlappingPath)",
            category: .forgottenDownloads,
            path: overlappingPath,
            displayName: "OldInstaller.dmg",
            byteSize: 120_000_000,
            modifiedAt: now,
            reason: "Forgotten download",
            disposition: .trash,
            approvedRootPath: "/Users/tester/Downloads"
        )
        let oldScreenshot = CleanupItem(
            id: "old-screenshot:\(screenshotPath)",
            category: .oldScreenshots,
            path: screenshotPath,
            displayName: "Screen Shot 2024-01-01.png",
            byteSize: 40_000_000,
            modifiedAt: now,
            reason: "Screenshot older than 30 days",
            disposition: .trash,
            approvedRootPath: "/Users/tester/Desktop"
        )
        let blockedCache = CleanupItem(
            id: "browser-cache:\(blockedCachePath)",
            category: .browserCaches,
            path: blockedCachePath,
            displayName: "Safari Cache",
            byteSize: 25_000_000,
            modifiedAt: now,
            reason: "Browser disk cache",
            disposition: .trash,
            isDirectory: true,
            approvedRootPath: "/Users/tester/Library/Caches",
            safetyBlock: .activeAppRunning("Safari")
        )
        let manualItem = CleanupItem(
            id: "manual-trash:\(manualPath)",
            category: .manualTrash,
            path: manualPath,
            displayName: "ManualChoice.pdf",
            byteSize: 15_000_000,
            modifiedAt: now,
            reason: "Selected from Files view",
            disposition: .trash,
            approvedRootPath: "/Users/tester/Documents"
        )
        let appItem = CleanupItem(
            id: "app:\(appPath)",
            category: .appUninstall,
            path: appPath,
            displayName: "SampleApp.app",
            byteSize: 200_000_000,
            modifiedAt: now,
            reason: "Installed app",
            disposition: .trash,
            isDirectory: true,
            approvedRootPath: "/Applications"
        )

        let report = CleanupAnalysisReport(
            analyzedAt: now,
            duplicateCohorts: [
                DuplicateCohort(
                    id: "cohort-1",
                    sha256: "abc123",
                    byteSize: 120_000_000,
                    keeper: keeper,
                    duplicates: [dupCopy]
                )
            ],
            itemsByCategory: [
                .installers: [installerItem],
                .forgottenDownloads: [forgottenDownload],
                .oldScreenshots: [oldScreenshot],
                .browserCaches: [blockedCache],
                .manualTrash: [manualItem]
            ],
            uninstallPlans: [
                AppUninstallPlan(
                    id: "plan-sample",
                    appName: "SampleApp",
                    bundleIdentifier: "com.example.sample",
                    bundleVersion: "1.0",
                    appItem: appItem,
                    associatedItems: []
                )
            ]
        )

        XCTAssertEqual(report.reclaimableBytes(for: .duplicates), 120_000_000)
        XCTAssertEqual(report.reclaimableBytes(for: .installers), 120_000_000)
        XCTAssertEqual(report.reclaimableBytes(for: .forgottenDownloads), 120_000_000)
        XCTAssertEqual(report.reclaimableBytes(for: .oldScreenshots), 40_000_000)
        XCTAssertEqual(report.reclaimableBytes(for: .browserCaches), 0)
        XCTAssertEqual(report.uniqueReclaimableItemCount, 2)
        XCTAssertEqual(report.totalReclaimableBytes, 160_000_000)

        let summary = MacHealthCleanupSummaryBuilder.summarize(
            report: report,
            scannedScopeNames: ["Desktop", "Downloads"],
            includedStorageAndJunk: true,
            scannedFileCount: 42
        )

        XCTAssertFalse(summary.isEmpty)
        XCTAssertEqual(summary.uniqueActionableCount, report.uniqueReclaimableItemCount)
        XCTAssertEqual(summary.uniqueActionableBytes, report.totalReclaimableBytes)
        XCTAssertEqual(summary.overlappingPathCount, 1)
        XCTAssertEqual(summary.blockedItemCount, 1)
        XCTAssertEqual(summary.scannedFileCount, 42)
        XCTAssertEqual(summary.categories.count, 4)
        XCTAssertFalse(summary.categories.contains(where: { $0.category == .browserCaches }))
        XCTAssertFalse(summary.categories.contains(where: { $0.category == .appUninstall }))
        XCTAssertFalse(summary.categories.contains(where: { $0.category == .manualTrash }))
        XCTAssertEqual(summary.categories.last?.category, .oldScreenshots)
        XCTAssertEqual(summary.categories.last?.actionableBytes, 40_000_000)
        XCTAssertEqual(summary.categories.last?.actionableCount, 1)
    }

    func testSharedCleanupSummaryEmptyAndBlockedOnlyReportIsEmpty() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let blockedItem = CleanupItem(
            id: "unused-app:/Applications/Running.app",
            category: .unusedApps,
            path: "/Applications/Running.app",
            displayName: "Running.app",
            byteSize: 85_000_000,
            modifiedAt: now,
            reason: "Last used 8 months ago",
            disposition: .trash,
            isDirectory: true,
            approvedRootPath: "/Applications",
            safetyBlock: .activeAppRunning("Running")
        )
        let report = CleanupAnalysisReport(
            analyzedAt: now,
            duplicateCohorts: [],
            itemsByCategory: [.unusedApps: [blockedItem]],
            uninstallPlans: []
        )

        XCTAssertEqual(report.totalReclaimableBytes, 0)
        XCTAssertEqual(report.uniqueReclaimableItemCount, 0)

        let summary = MacHealthCleanupSummaryBuilder.summarize(
            report: report,
            scannedScopeNames: ["Applications"],
            includedStorageAndJunk: false,
            scannedFileCount: 10
        )

        XCTAssertTrue(summary.isEmpty)
        XCTAssertTrue(summary.categories.isEmpty)
        XCTAssertEqual(summary.uniqueActionableCount, 0)
        XCTAssertEqual(summary.uniqueActionableBytes, 0)
        XCTAssertEqual(summary.blockedItemCount, 1)
        XCTAssertEqual(summary.overlappingPathCount, 0)
    }

    func testCleanupCheckupStateRunningFlag() {
        XCTAssertFalse(MacHealthCleanupCheckupState.notRun.isRunning)
        XCTAssertTrue(MacHealthCleanupCheckupState.running(progress: "Scanning…").isRunning)
        XCTAssertFalse(MacHealthCleanupCheckupState.unavailable(reason: "No scopes").isRunning)
        XCTAssertFalse(MacHealthCleanupCheckupState.failed(reason: "I/O error").isRunning)
    }

    // MARK: - Helpers

    private func makeProcess(
        pid: Int32,
        uid: UInt32,
        name: String,
        path: String,
        cpu: Double = 0,
        memory: UInt64 = 10_000_000,
        ownership: MacHealthProcessOwnership,
        role: MacHealthProcessRole = .background,
        isBackgroundThrottled: Bool = false,
        isFrontmost: Bool = false,
        bundleID: String? = nil,
        bundleName: String? = nil,
        bundlePath: String? = nil
    ) -> MacHealthProcessEntry {
        let aiLabel = MacHealthProcessClassifier.detectAIAgent(name: name, bundleIdentifier: bundleID, executablePath: path)
        return MacHealthProcessEntry(
            identity: MacHealthProcessIdentity(
                pid: pid,
                startTimeSeconds: 1_700_000_000,
                startTimeMicroseconds: 100,
                uid: uid,
                executablePath: path
            ),
            name: name,
            parentPID: 1,
            bundleIdentifier: bundleID,
            bundleName: bundleName,
            bundlePath: bundlePath,
            cpuPercent: cpu,
            memoryBytes: memory,
            threadCount: 4,
            isBackgroundThrottled: isBackgroundThrottled,
            ownership: ownership,
            role: role,
            isAIAgent: aiLabel != nil,
            aiAgentLabel: aiLabel,
            isFrontmost: isFrontmost
        )
    }

    private func makeSnapshot(
        cpuTotal: Double,
        memoryPressure: MacHealthMemoryPressure,
        diskFreeBytes: Int64,
        thermal: MacHealthThermalLevel,
        sensors: [MacHealthTemperatureSensor],
        fileVault: MacHealthFileVaultState,
        gatekeeper: MacHealthGatekeeperState,
        firewall: MacHealthFirewallState,
        timeMachine: MacHealthTimeMachineStatus,
        panics7d: Int
    ) -> MacHealthSnapshot {
        MacHealthSnapshot(
            capturedAt: Date(),
            cpu: MacHealthCPUSnapshot(
                totalUsagePercent: cpuTotal,
                userUsagePercent: cpuTotal * 0.7,
                systemUsagePercent: cpuTotal * 0.3,
                idlePercent: max(0, 100 - cpuTotal),
                loadAverage1m: 1.5,
                loadAverage5m: 1.4,
                loadAverage15m: 1.3,
                logicalCores: 10,
                performanceCores: 4,
                efficiencyCores: 6,
                brandString: "Apple M4",
                architecture: "Apple Silicon (arm64)"
            ),
            memory: MacHealthMemorySnapshot(
                totalBytes: 16 * 1_073_741_824,
                usedBytes: 8 * 1_073_741_824,
                appBytes: 4 * 1_073_741_824,
                wiredBytes: 2 * 1_073_741_824,
                compressedBytes: 2 * 1_073_741_824,
                cachedBytes: 4 * 1_073_741_824,
                swapTotalBytes: 0,
                swapUsedBytes: 0,
                swapFreeBytes: 0,
                swapEncrypted: true,
                pressure: memoryPressure
            ),
            disk: MacHealthDiskSnapshot(
                volumeName: "Macintosh HD",
                mountPath: "/",
                totalBytes: 500_000_000_000,
                availableBytes: diskFreeBytes,
                availableImportantBytes: diskFreeBytes,
                fileSystem: "APFS",
                driveProtocol: "Apple Fabric",
                deviceNode: "/dev/disk3s1s1",
                isSolidState: true,
                smartStatus: .verified
            ),
            thermal: MacHealthThermalSnapshot(level: thermal, sensors: sensors, sensorNote: nil, fans: .fanless),
            battery: MacHealthBatterySnapshot(presence: .notPresent, lowPowerMode: false),
            network: MacHealthNetworkSnapshot(
                status: .connected,
                interfaceKind: "Wi-Fi",
                primaryInterface: "en0",
                ipAddresses: ["192.168.1.10"],
                rxBytesPerSecond: 1024,
                txBytesPerSecond: 512,
                totalRxBytes: 10_000,
                totalTxBytes: 5_000
            ),
            sleepAssertions: [],
            security: MacHealthSecuritySnapshot(fileVault: fileVault, gatekeeper: gatekeeper, firewall: firewall, stealthMode: .on),
            backupsAndUpdates: MacHealthBackupsUpdatesSnapshot(
                timeMachine: timeMachine,
                softwareUpdate: MacHealthSoftwareUpdateStatus(
                    osVersionString: "Version 15.0",
                    automaticDownload: true,
                    automaticMacOSInstall: true,
                    criticalSecurityInstall: true,
                    pendingUpdates: [],
                    lastSuccessfulCheck: Date(),
                    note: nil
                )
            ),
            stability: MacHealthStabilitySnapshot(
                uptimeSeconds: 86_400,
                crashes24h: 0,
                crashes7d: 0,
                panics7d: panics7d,
                hangs7d: 0,
                recentIncidents: []
            ),
            startup: MacHealthStartupSnapshot(items: [], loginItemsNote: ""),
            processes: []
        )
    }
}
