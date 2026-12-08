import Foundation
#if canImport(CoreServices)
import CoreServices
#endif

public struct InstalledAppResolver: Sendable {
    public let isReliable: Bool
    private let check: @Sendable (String) -> Bool

    public init(isReliable: Bool, check: @escaping @Sendable (String) -> Bool) {
        self.isReliable = isReliable
        self.check = check
    }

    public func isBundleInstalled(_ bundleIdentifier: String) -> Bool {
        let normalized = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return false }
        return check(normalized)
    }

    /// Scans `directories` (including nested folders up to depth 4, without following symlinks)
    /// and optionally queries macOS LaunchServices for registered apps anywhere on disk or custom volumes.
    public static func scanning(
        directories: [URL],
        additionalBundleIDs: Set<String> = [],
        useLaunchServices: Bool = true
    ) -> InstalledAppResolver {
        let fm = FileManager.default
        var discovered = Set(additionalBundleIDs.map { $0.lowercased() })
        var readableDirCount = 0

        for rootURL in directories {
            let rootPath = FileWorkspacePaths.normalize(rootURL.path)
            var isDir: ObjCBool = false
            guard !FileWorkspaceProtection.isSymbolicLink(atPath: rootPath),
                  fm.fileExists(atPath: rootPath, isDirectory: &isDir),
                  isDir.boolValue,
                  (try? fm.contentsOfDirectory(atPath: rootPath)) != nil else {
                continue
            }
            readableDirCount += 1
            var stack: [(path: String, depth: Int)] = [(rootPath, 0)]
            while let current = stack.popLast() {
                guard let names = try? fm.contentsOfDirectory(atPath: current.path) else { continue }
                for name in names where !name.hasPrefix(".") {
                    let child = (current.path as NSString).appendingPathComponent(name)
                    if FileWorkspaceProtection.isSymbolicLink(atPath: child) { continue }
                    var childIsDir: ObjCBool = false
                    guard fm.fileExists(atPath: child, isDirectory: &childIsDir), childIsDir.boolValue else { continue }
                    if name.lowercased().hasSuffix(".app") {
                        if let bid = FileWorkspaceProtection.readBundleMetadata(atAppPath: child).bundleID?.lowercased(), !bid.isEmpty {
                            discovered.insert(bid)
                        }
                    } else if current.depth < 4 && !FileWorkspaceProtection.isOpaquePackageName(name) {
                        stack.append((child, current.depth + 1))
                    }
                }
            }
        }

        let captured = discovered
        #if canImport(CoreServices)
        let lsEnabled = useLaunchServices
        #else
        let lsEnabled = false
        #endif
        let reliable = readableDirCount > 0 || !captured.isEmpty || lsEnabled

        return InstalledAppResolver(isReliable: reliable) { bundleID in
            if captured.contains(bundleID) { return true }
            #if canImport(CoreServices)
            if lsEnabled {
                if let unmanaged = LSCopyApplicationURLsForBundleIdentifier(bundleID as CFString, nil) {
                    let urls = (unmanaged.takeRetainedValue() as? [URL]) ?? []
                    for url in urls {
                        let path = FileWorkspacePaths.normalize(url.path)
                        if path.contains("/.Trash/") || path.contains("/Stillroom/Holding/") { continue }
                        if FileManager.default.fileExists(atPath: path) {
                            return true
                        }
                    }
                }
            }
            #endif
            return false
        }
    }
}

public struct CleanupThresholds: Equatable, Sendable {
    public var duplicateMinBytes: Int64
    public var oldScreenshotAgeDays: Int
    public var installerAgeDays: Int
    public var bigVideoMinBytes: Int64
    public var bigVideoMinAgeMonths: Int
    public var forgottenDownloadAgeMonths: Int
    public var unusedAppAgeMonths: Int
    public var orphanedAppDataAgeDays: Int
    /// When true, unused apps and big old videos require actual macOS last-use metadata
    /// (`kMDItemLastUsedDate` / `com.apple.lastuseddate#PS`) instead of guessing from mtime.
    public var requireActualLastUsedForApps: Bool
    public var requireActualLastUsedForVideos: Bool

    public init(
        duplicateMinBytes: Int64 = 50_000,
        oldScreenshotAgeDays: Int = 30,
        installerAgeDays: Int = 14,
        bigVideoMinBytes: Int64 = 100_000_000,
        bigVideoMinAgeMonths: Int = 6,
        forgottenDownloadAgeMonths: Int = 3,
        unusedAppAgeMonths: Int = 6,
        orphanedAppDataAgeDays: Int = 30,
        requireActualLastUsedForApps: Bool = true,
        requireActualLastUsedForVideos: Bool = true
    ) {
        self.duplicateMinBytes = duplicateMinBytes
        self.oldScreenshotAgeDays = oldScreenshotAgeDays
        self.installerAgeDays = installerAgeDays
        self.bigVideoMinBytes = bigVideoMinBytes
        self.bigVideoMinAgeMonths = bigVideoMinAgeMonths
        self.forgottenDownloadAgeMonths = forgottenDownloadAgeMonths
        self.unusedAppAgeMonths = unusedAppAgeMonths
        self.orphanedAppDataAgeDays = orphanedAppDataAgeDays
        self.requireActualLastUsedForApps = requireActualLastUsedForApps
        self.requireActualLastUsedForVideos = requireActualLastUsedForVideos
    }

    public static let standard = CleanupThresholds()
}

public struct RunningAppSnapshot: Equatable, Sendable {
    public var bundleIdentifiers: Set<String>
    public var executablePaths: Set<String>
    public var appNamesByBundleID: [String: String]
    public var appNames: Set<String>

    public init(
        bundleIdentifiers: Set<String> = [],
        executablePaths: Set<String> = [],
        appNamesByBundleID: [String: String] = [:],
        appNames: Set<String> = []
    ) {
        self.bundleIdentifiers = Set(bundleIdentifiers.map { $0.lowercased() })
        self.executablePaths = Set(executablePaths.map(FileWorkspacePaths.normalize))
        var mapped: [String: String] = [:]
        var names = Set(appNames.map { $0.lowercased() })
        for (key, value) in appNamesByBundleID {
            mapped[key.lowercased()] = value
            names.insert(value.lowercased())
        }
        self.appNamesByBundleID = mapped
        self.appNames = names
    }

    public static let empty = RunningAppSnapshot()

    public func runningAppName(forBundleID bundleID: String?, path: String? = nil, appName: String? = nil) -> String? {
        if let bundleID = bundleID?.lowercased(), !bundleID.isEmpty, bundleIdentifiers.contains(bundleID) {
            return appNamesByBundleID[bundleID] ?? bundleID
        }
        if let path {
            let normalized = FileWorkspacePaths.normalize(path)
            if executablePaths.contains(where: { FileWorkspacePaths.isPath($0, inside: normalized) || $0 == normalized }) {
                return (normalized as NSString).lastPathComponent
            }
        }
        if let appName = appName?.trimmingCharacters(in: .whitespacesAndNewlines),
           appName.count >= 3,
           appNames.contains(appName.lowercased()) {
            return appName
        }
        return nil
    }
}

public struct CleanupEnvironment: Sendable {
    public var homeDirectory: URL
    public var applicationsDirectories: [URL]
    public var hiddenFilePaths: Set<String>
    public var runningApps: RunningAppSnapshot
    public var installedAppResolver: InstalledAppResolver?
    public var thresholds: CleanupThresholds
    public var includeStorageAndJunk: Bool

    public init(
        homeDirectory: URL,
        applicationsDirectories: [URL]? = nil,
        hiddenFilePaths: Set<String> = [],
        runningApps: RunningAppSnapshot = .empty,
        installedAppResolver: InstalledAppResolver? = nil,
        thresholds: CleanupThresholds = .standard,
        includeStorageAndJunk: Bool = true
    ) {
        self.homeDirectory = URL(fileURLWithPath: FileWorkspacePaths.normalize(homeDirectory.path), isDirectory: true)
        if let applicationsDirectories {
            self.applicationsDirectories = applicationsDirectories
        } else {
            self.applicationsDirectories = [
                URL(fileURLWithPath: "/Applications", isDirectory: true),
                self.homeDirectory.appendingPathComponent("Applications", isDirectory: true)
            ]
        }
        self.hiddenFilePaths = Set(hiddenFilePaths.flatMap { path in
            let normalized = FileWorkspacePaths.normalize(path)
            let canonical = FileWorkspacePaths.canonicalPath(path)
            return canonical.isEmpty ? [normalized] : [normalized, canonical]
        })
        self.runningApps = runningApps
        self.installedAppResolver = installedAppResolver
        self.thresholds = thresholds
        self.includeStorageAndJunk = includeStorageAndJunk
    }
}

public enum CleanupAnalyzer {
    public static func analyze(
        snapshot: DiskCatalogSnapshot,
        environment: CleanupEnvironment,
        now: Date = Date(),
        calendar: Calendar = .current
    ) async throws -> CleanupAnalysisReport {
        try Task.checkCancellation()
        let scopesByID = Dictionary(uniqueKeysWithValues: snapshot.scopes.map { ($0.id, $0) })

        let duplicates = try await findByteConfirmedDuplicates(
            entries: snapshot.entries,
            scopesByID: scopesByID,
            environment: environment
        )
        try Task.checkCancellation()

        var byCategory: [CleanupCategory: [CleanupItem]] = [:]
        byCategory[.oldScreenshots] = findOldScreenshots(
            entries: snapshot.entries,
            scopesByID: scopesByID,
            environment: environment,
            now: now,
            calendar: calendar
        )
        byCategory[.installers] = findInstallers(
            entries: snapshot.entries,
            scopesByID: scopesByID,
            environment: environment,
            now: now,
            calendar: calendar
        )
        byCategory[.bigOldVideos] = findBigOldVideos(
            entries: snapshot.entries,
            scopesByID: scopesByID,
            environment: environment,
            now: now,
            calendar: calendar
        )
        byCategory[.forgottenDownloads] = findForgottenDownloads(
            entries: snapshot.entries,
            scopesByID: scopesByID,
            environment: environment,
            now: now,
            calendar: calendar
        )
        byCategory[.unusedApps] = findUnusedApps(
            entries: snapshot.entries,
            scopesByID: scopesByID,
            environment: environment,
            now: now,
            calendar: calendar
        )

        if environment.includeStorageAndJunk {
            try Task.checkCancellation()
            let junk = scanStorageAndJunk(
                environment: environment,
                catalogEntries: snapshot.entries,
                now: now,
                calendar: calendar
            )
            for (category, items) in junk {
                byCategory[category] = items
            }
        }

        // Also include macOS installers found in catalog scopes (e.g., fixture custom folders or Downloads)
        let catalogMacOSInstallers = findCatalogMacOSInstallers(
            entries: snapshot.entries,
            scopesByID: scopesByID,
            environment: environment
        )
        if !catalogMacOSInstallers.isEmpty {
            var merged = byCategory[.macOSInstallers] ?? []
            let existingPaths = Set(merged.map(\.path))
            for item in catalogMacOSInstallers where !existingPaths.contains(item.path) {
                merged.append(item)
            }
            merged.sort { $0.byteSize > $1.byteSize }
            byCategory[.macOSInstallers] = merged
        }

        try Task.checkCancellation()
        let uninstallPlans = buildUninstallPlans(
            entries: snapshot.entries,
            scopesByID: scopesByID,
            environment: environment
        )

        return CleanupAnalysisReport(
            analyzedAt: now,
            duplicateCohorts: duplicates,
            itemsByCategory: byCategory,
            uninstallPlans: uninstallPlans
        )
    }

    // MARK: - Byte-Confirmed Duplicates

    public static func findByteConfirmedDuplicates(
        entries: [DiskFileEntry],
        scopesByID: [String: FileScope],
        environment: CleanupEnvironment
    ) async throws -> [DuplicateCohort] {
        var bySize: [Int64: [DiskFileEntry]] = [:]
        let minDuplicateBytes = max(1, environment.thresholds.duplicateMinBytes)
        for entry in entries {
            guard !entry.isPackage, !entry.isAppBundle, entry.byteSize >= minDuplicateBytes else { continue }
            guard !FileWorkspaceProtection.isHiddenMedia(path: entry.path, hiddenPaths: environment.hiddenFilePaths) else { continue }
            guard !FileWorkspaceProtection.isInsidePhotosLibrary(path: entry.path) else { continue }
            guard !FileWorkspaceProtection.isOSProtectedPath(entry.path) else { continue }
            guard !FileWorkspaceProtection.isStillroomProtected(path: entry.path, homeDirectory: environment.homeDirectory) else { continue }
            guard !FileWorkspaceProtection.isSymbolicLink(atPath: entry.path) else { continue }
            bySize[entry.byteSize, default: []].append(entry)
        }

        let hasher = SHA256FileHasher()
        var cohorts: [DuplicateCohort] = []

        for (size, candidates) in bySize where candidates.count >= 2 {
            try Task.checkCancellation()
            var byHash: [String: [DiskFileEntry]] = [:]
            for candidate in candidates {
                try Task.checkCancellation()
                guard let digest = try? hasher.hash(ofFileAt: URL(fileURLWithPath: candidate.path)) else { continue }
                byHash[digest, default: []].append(candidate)
            }

            for (digest, hashedGroup) in byHash where hashedGroup.count >= 2 {
                try Task.checkCancellation()
                let ordered = hashedGroup.sorted(by: isPreferredKeeper)
                var remaining = ordered
                while remaining.count >= 2 {
                    let keeperEntry = remaining.removeFirst()
                    var verifiedDuplicates: [DiskFileEntry] = []
                    var unmatched: [DiskFileEntry] = []

                    for other in remaining {
                        try Task.checkCancellation()
                        if byteForByteEqual(pathA: keeperEntry.path, pathB: other.path, expectedSize: size) {
                            verifiedDuplicates.append(other)
                        } else {
                            unmatched.append(other)
                        }
                    }

                    if !verifiedDuplicates.isEmpty {
                        let cohortID = "dup:\(digest.prefix(16)):\(SHA256Digest.hex(Data(keeperEntry.path.utf8)).prefix(8))"
                        let keeperRoot = scopesByID[keeperEntry.scopeID]?.rootPath ?? keeperEntry.parentDirectory
                        let keeperItem = CleanupItem(
                            id: "dup-keeper:\(keeperEntry.path)",
                            category: .duplicates,
                            path: keeperEntry.path,
                            displayName: keeperEntry.name,
                            byteSize: keeperEntry.byteSize,
                            modifiedAt: keeperEntry.modifiedAt,
                            reason: "Protected keeper copy in this duplicate group",
                            disposition: .trash,
                            cohortID: cohortID,
                            isKeeper: true,
                            isDirectory: false,
                            approvedRootPath: keeperRoot,
                            safetyBlock: .duplicateKeeperProtected
                        )
                        let duplicateItems = verifiedDuplicates.map { entry in
                            let root = scopesByID[entry.scopeID]?.rootPath ?? entry.parentDirectory
                            return CleanupItem(
                                id: "dup:\(entry.path)",
                                category: .duplicates,
                                path: entry.path,
                                displayName: entry.name,
                                byteSize: entry.byteSize,
                                modifiedAt: entry.modifiedAt,
                                reason: "Byte-identical copy of \(keeperEntry.name)",
                                disposition: .trash,
                                cohortID: cohortID,
                                isKeeper: false,
                                isDirectory: false,
                                approvedRootPath: root,
                                safetyBlock: nil
                            )
                        }
                        cohorts.append(DuplicateCohort(
                            id: cohortID,
                            sha256: digest,
                            byteSize: size,
                            keeper: keeperItem,
                            duplicates: duplicateItems
                        ))
                    }
                    remaining = unmatched
                }
            }
        }

        cohorts.sort { lhs, rhs in
            if lhs.reclaimableBytes != rhs.reclaimableBytes {
                return lhs.reclaimableBytes > rhs.reclaimableBytes
            }
            return lhs.keeper.path < rhs.keeper.path
        }
        return cohorts
    }

    public static func byteForByteEqual(pathA: String, pathB: String, expectedSize: Int64) -> Bool {
        guard !FileWorkspaceProtection.isSymbolicLink(atPath: pathA),
              !FileWorkspaceProtection.isSymbolicLink(atPath: pathB) else {
            return false
        }
        guard let handleA = try? FileHandle(forReadingFrom: URL(fileURLWithPath: pathA)),
              let handleB = try? FileHandle(forReadingFrom: URL(fileURLWithPath: pathB)) else {
            return false
        }
        defer {
            try? handleA.close()
            try? handleB.close()
        }
        var totalRead: Int64 = 0
        let chunkSize = 64 * 1024
        do {
            while true {
                let rawA = try handleA.read(upToCount: chunkSize)
                let rawB = try handleB.read(upToCount: chunkSize)
                let chunkA = rawA ?? Data()
                let chunkB = rawB ?? Data()
                if chunkA != chunkB { return false }
                if chunkA.isEmpty && chunkB.isEmpty { break }
                totalRead += Int64(chunkA.count)
            }
        } catch {
            return false
        }
        return totalRead == expectedSize
    }

    private static func isPreferredKeeper(_ lhs: DiskFileEntry, _ rhs: DiskFileEntry) -> Bool {
        let lhsCopyPenalty = duplicateCopyPenalty(name: lhs.name)
        let rhsCopyPenalty = duplicateCopyPenalty(name: rhs.name)
        if lhsCopyPenalty != rhsCopyPenalty { return lhsCopyPenalty < rhsCopyPenalty }

        let lhsDownloadPenalty = lhs.scopeKind == .downloads ? 1 : 0
        let rhsDownloadPenalty = rhs.scopeKind == .downloads ? 1 : 0
        if lhsDownloadPenalty != rhsDownloadPenalty { return lhsDownloadPenalty < rhsDownloadPenalty }

        let lhsDate = lhs.createdAt ?? lhs.modifiedAt
        let rhsDate = rhs.createdAt ?? rhs.modifiedAt
        if lhsDate != rhsDate { return lhsDate < rhsDate }

        if lhs.path.count != rhs.path.count { return lhs.path.count < rhs.path.count }
        return lhs.path < rhs.path
    }

    private static func duplicateCopyPenalty(name: String) -> Int {
        let stem = (name as NSString).deletingPathExtension.lowercased()
        if stem.hasSuffix(" copy") || stem.contains(" copy ") || stem.contains("duplicate") {
            return 2
        }
        if stem.range(of: #"\s*\(\d+\)$"#, options: .regularExpression) != nil {
            return 2
        }
        if stem.range(of: #"\s+\d+$"#, options: .regularExpression) != nil {
            return 1
        }
        return 0
    }

    // MARK: - Per-Source User File Categories

    private static func findOldScreenshots(
        entries: [DiskFileEntry],
        scopesByID: [String: FileScope],
        environment: CleanupEnvironment,
        now: Date,
        calendar: Calendar
    ) -> [CleanupItem] {
        guard let cutoff = calendar.date(byAdding: .day, value: -environment.thresholds.oldScreenshotAgeDays, to: now) else {
            return []
        }
        return entries.compactMap { entry in
            guard entry.isScreenshot, entry.modifiedAt <= cutoff else { return nil }
            if let lastUsed = entry.lastOpenedAt, lastUsed > cutoff { return nil }
            guard isSafeCandidate(entry, environment: environment) else { return nil }
            let days = max(environment.thresholds.oldScreenshotAgeDays, calendar.dateComponents([.day], from: entry.modifiedAt, to: now).day ?? 0)
            let root = scopesByID[entry.scopeID]?.rootPath ?? entry.parentDirectory
            return CleanupItem(
                id: "old-screenshot:\(entry.path)",
                category: .oldScreenshots,
                path: entry.path,
                displayName: entry.name,
                byteSize: entry.byteSize,
                modifiedAt: entry.modifiedAt,
                reason: "Screenshot from \(days) days ago",
                disposition: .trash,
                isDirectory: false,
                approvedRootPath: root
            )
        }.sorted { $0.byteSize > $1.byteSize }
    }

    private static func findInstallers(
        entries: [DiskFileEntry],
        scopesByID: [String: FileScope],
        environment: CleanupEnvironment,
        now: Date,
        calendar: Calendar
    ) -> [CleanupItem] {
        guard let cutoff = calendar.date(byAdding: .day, value: -environment.thresholds.installerAgeDays, to: now) else {
            return []
        }
        return entries.compactMap { entry in
            guard entry.kind == .installers, !isMacOSInstallerName(entry.name) else { return nil }
            guard entry.modifiedAt <= cutoff else { return nil }
            if let lastUsed = entry.lastOpenedAt, lastUsed > cutoff { return nil }
            guard isSafeCandidate(entry, environment: environment) else { return nil }
            let days = max(environment.thresholds.installerAgeDays, calendar.dateComponents([.day], from: entry.modifiedAt, to: now).day ?? 0)
            let root = scopesByID[entry.scopeID]?.rootPath ?? entry.parentDirectory
            return CleanupItem(
                id: "installer:\(entry.path)",
                category: .installers,
                path: entry.path,
                displayName: entry.name,
                byteSize: entry.byteSize,
                modifiedAt: entry.modifiedAt,
                reason: "Installer (.\(entry.fileExtension.uppercased())) from \(days) days ago",
                disposition: .trash,
                isDirectory: entry.isPackage,
                approvedRootPath: root
            )
        }.sorted { $0.byteSize > $1.byteSize }
    }

    private static func findBigOldVideos(
        entries: [DiskFileEntry],
        scopesByID: [String: FileScope],
        environment: CleanupEnvironment,
        now: Date,
        calendar: Calendar
    ) -> [CleanupItem] {
        guard let cutoff = calendar.date(byAdding: .month, value: -environment.thresholds.bigVideoMinAgeMonths, to: now) else {
            return []
        }
        return entries.compactMap { entry in
            guard entry.kind == .videos,
                  entry.byteSize >= environment.thresholds.bigVideoMinBytes else {
                return nil
            }
            let referenceDate: Date
            let reasonPrefix: String
            if let lastUsed = entry.lastOpenedAt {
                guard lastUsed <= cutoff else { return nil }
                referenceDate = lastUsed
                reasonPrefix = "Last used"
            } else {
                guard !environment.thresholds.requireActualLastUsedForVideos,
                      entry.modifiedAt <= cutoff else {
                    return nil
                }
                referenceDate = entry.modifiedAt
                reasonPrefix = "Last modified (no launch metadata)"
            }
            guard isSafeCandidate(entry, environment: environment) else { return nil }
            let months = max(environment.thresholds.bigVideoMinAgeMonths, calendar.dateComponents([.month], from: referenceDate, to: now).month ?? 0)
            let root = scopesByID[entry.scopeID]?.rootPath ?? entry.parentDirectory
            return CleanupItem(
                id: "big-video:\(entry.path)",
                category: .bigOldVideos,
                path: entry.path,
                displayName: entry.name,
                byteSize: entry.byteSize,
                modifiedAt: entry.modifiedAt,
                reason: "\(reasonPrefix) \(months) months ago",
                disposition: .trash,
                isDirectory: false,
                approvedRootPath: root
            )
        }.sorted { $0.byteSize > $1.byteSize }
    }

    private static func findForgottenDownloads(
        entries: [DiskFileEntry],
        scopesByID: [String: FileScope],
        environment: CleanupEnvironment,
        now: Date,
        calendar: Calendar
    ) -> [CleanupItem] {
        guard let cutoff = calendar.date(byAdding: .month, value: -environment.thresholds.forgottenDownloadAgeMonths, to: now) else {
            return []
        }
        return entries.compactMap { entry in
            guard entry.scopeKind == .downloads,
                  !entry.isAppBundle else {
                return nil
            }
            // Brello rule: 3 calendar months since BOTH last use and modification.
            guard entry.modifiedAt <= cutoff else { return nil }
            if let lastUsed = entry.lastOpenedAt, lastUsed > cutoff { return nil }
            guard isSafeCandidate(entry, environment: environment) else { return nil }
            let referenceDate = max(entry.modifiedAt, entry.lastOpenedAt ?? entry.modifiedAt)
            let months = max(environment.thresholds.forgottenDownloadAgeMonths, calendar.dateComponents([.month], from: referenceDate, to: now).month ?? 0)
            let origin = entry.whereFromHost.map { " from \($0)" } ?? ""
            let root = scopesByID[entry.scopeID]?.rootPath ?? entry.parentDirectory
            return CleanupItem(
                id: "forgotten-download:\(entry.path)",
                category: .forgottenDownloads,
                path: entry.path,
                displayName: entry.name,
                byteSize: entry.byteSize,
                modifiedAt: entry.modifiedAt,
                reason: "Downloaded\(origin); unmodified and unused for \(months) months",
                disposition: .trash,
                isDirectory: entry.isPackage,
                approvedRootPath: root
            )
        }.sorted { $0.byteSize > $1.byteSize }
    }

    private static func findUnusedApps(
        entries: [DiskFileEntry],
        scopesByID: [String: FileScope],
        environment: CleanupEnvironment,
        now: Date,
        calendar: Calendar
    ) -> [CleanupItem] {
        guard let cutoff = calendar.date(byAdding: .month, value: -environment.thresholds.unusedAppAgeMonths, to: now) else {
            return []
        }
        return entries.compactMap { entry in
            guard entry.isAppBundle, !isMacOSInstallerName(entry.name) else { return nil }
            guard !FileWorkspaceProtection.isOSProtectedPath(entry.path, bundleIdentifier: entry.bundleIdentifier) else {
                return nil
            }
            guard !FileWorkspaceProtection.isStillroomProtected(
                path: entry.path,
                bundleIdentifier: entry.bundleIdentifier,
                homeDirectory: environment.homeDirectory
            ) else {
                return nil
            }
            let referenceDate: Date
            let reason: String
            if let lastUsed = entry.lastOpenedAt {
                guard lastUsed <= cutoff else { return nil }
                referenceDate = lastUsed
                let months = max(environment.thresholds.unusedAppAgeMonths, calendar.dateComponents([.month], from: referenceDate, to: now).month ?? 0)
                reason = "Last used \(months) months ago"
            } else {
                guard !environment.thresholds.requireActualLastUsedForApps,
                      entry.modifiedAt <= cutoff else {
                    return nil
                }
                referenceDate = entry.modifiedAt
                let months = max(environment.thresholds.unusedAppAgeMonths, calendar.dateComponents([.month], from: referenceDate, to: now).month ?? 0)
                reason = "No launch metadata; last modified \(months) months ago"
            }

            let runningName = environment.runningApps.runningAppName(forBundleID: entry.bundleIdentifier, path: entry.path)
            let block: CleanupSafetyBlock? = runningName.map { .activeAppRunning($0) }
            let root = scopesByID[entry.scopeID]?.rootPath ?? entry.parentDirectory
            return CleanupItem(
                id: "unused-app:\(entry.path)",
                category: .unusedApps,
                path: entry.path,
                displayName: entry.name,
                byteSize: entry.byteSize,
                modifiedAt: entry.modifiedAt,
                reason: reason,
                disposition: .trash,
                ownerBundleIdentifier: entry.bundleIdentifier,
                ownerAppName: (entry.name as NSString).deletingPathExtension,
                isDirectory: true,
                approvedRootPath: root,
                safetyBlock: block
            )
        }.sorted { $0.byteSize > $1.byteSize }
    }

    private static func findCatalogMacOSInstallers(
        entries: [DiskFileEntry],
        scopesByID: [String: FileScope],
        environment: CleanupEnvironment
    ) -> [CleanupItem] {
        entries.compactMap { entry in
            guard isMacOSInstallerName(entry.name) else { return nil }
            guard !FileWorkspaceProtection.isSymbolicLink(atPath: entry.path) else { return nil }
            let root = scopesByID[entry.scopeID]?.rootPath ?? entry.parentDirectory
            let runningName = environment.runningApps.runningAppName(forBundleID: entry.bundleIdentifier, path: entry.path)
            return CleanupItem(
                id: "macos-installer:\(entry.path)",
                category: .macOSInstallers,
                path: entry.path,
                displayName: entry.name,
                byteSize: entry.byteSize,
                modifiedAt: entry.modifiedAt,
                reason: "macOS installer package or app",
                disposition: .trash,
                ownerBundleIdentifier: entry.bundleIdentifier,
                ownerAppName: entry.name,
                isDirectory: entry.isPackage || entry.isAppBundle,
                approvedRootPath: root,
                safetyBlock: runningName.map { .activeAppRunning($0) }
            )
        }
    }

    // MARK: - Storage & Junk Scanners

    public static func scanStorageAndJunk(
        environment: CleanupEnvironment,
        catalogEntries: [DiskFileEntry] = [],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [CleanupCategory: [CleanupItem]] {
        let home = environment.homeDirectory
        let library = home.appendingPathComponent("Library", isDirectory: true)
        let cachesRoot = library.appendingPathComponent("Caches", isDirectory: true)
        let logsRoot = library.appendingPathComponent("Logs", isDirectory: true)

        var result: [CleanupCategory: [CleanupItem]] = [:]

        // 1. Browser caches (explicit cache-only locations, never profiles/bookmarks/passwords)
        let browserSpecs: [(name: String, bundleID: String, relativePath: String)] = [
            ("Safari Cache", "com.apple.Safari", "Library/Caches/com.apple.Safari"),
            ("Safari Container Cache", "com.apple.Safari", "Library/Containers/com.apple.Safari/Data/Library/Caches"),
            ("Google Chrome Cache", "com.google.Chrome", "Library/Caches/Google/Chrome"),
            ("Brave Browser Cache", "com.brave.Browser", "Library/Caches/BraveSoftware/Brave-Browser"),
            ("Microsoft Edge Cache", "com.microsoft.edgemac", "Library/Caches/Microsoft Edge"),
            ("Arc Browser Cache", "company.thebrowser.Browser", "Library/Caches/company.thebrowser.Browser"),
            ("Firefox Cache", "org.mozilla.firefox", "Library/Caches/Firefox"),
            ("Comet Browser Cache", "ai.perplexity.comet", "Library/Caches/ai.perplexity.comet")
        ]
        var browserClaimedCacheNames: Set<String> = [
            "com.apple.safari", "google", "bravesoftware", "microsoft edge",
            "company.thebrowser.browser", "firefox", "ai.perplexity.comet"
        ]
        var browserItems: [CleanupItem] = []
        for spec in browserSpecs {
            let target = home.appendingPathComponent(spec.relativePath)
            guard let item = makeDirectJunkItem(
                url: target,
                approvedRoot: target.deletingLastPathComponent(),
                category: .browserCaches,
                displayName: spec.name,
                reason: "Browser disk cache only; bookmarks and logins are untouched",
                disposition: .trash,
                ownerBundleID: spec.bundleID,
                ownerAppName: spec.name.replacingOccurrences(of: " Cache", with: ""),
                environment: environment
            ) else { continue }
            browserItems.append(item)
        }
        result[.browserCaches] = browserItems.sorted { $0.byteSize > $1.byteSize }

        // 2. Developer caches
        let developerSpecs: [(name: String, bundleID: String?, relativePath: String, enumerateChildren: Bool)] = [
            ("Xcode DerivedData", "com.apple.dt.Xcode", "Library/Developer/Xcode/DerivedData", true),
            ("Xcode Previews Cache", "com.apple.dt.Xcode", "Library/Developer/Xcode/UserData/Previews", false),
            ("Xcode Cache", "com.apple.dt.Xcode", "Library/Caches/com.apple.dt.Xcode", false),
            ("SwiftPM Cache", nil, "Library/Caches/org.swift.swiftpm", false),
            ("CocoaPods Cache", nil, "Library/Caches/CocoaPods", false),
            ("Homebrew Cache", nil, "Library/Caches/Homebrew", false),
            ("pip Cache", nil, "Library/Caches/pip", false),
            ("Yarn Cache", nil, "Library/Caches/Yarn", false),
            ("npm Cache", nil, ".npm/_cacache", false)
        ]
        browserClaimedCacheNames.formUnion(["com.apple.dt.xcode", "org.swift.swiftpm", "cocoapods", "homebrew", "pip", "yarn"])

        var devItems: [CleanupItem] = []
        for spec in developerSpecs {
            let target = home.appendingPathComponent(spec.relativePath)
            if spec.enumerateChildren {
                devItems.append(contentsOf: enumerateChildrenJunkItems(
                    in: target,
                    category: .developerCaches,
                    reasonPrefix: spec.name,
                    disposition: .trash,
                    ownerBundleID: spec.bundleID,
                    ownerAppName: spec.bundleID == "com.apple.dt.Xcode" ? "Xcode" : nil,
                    environment: environment
                ))
            } else if let item = makeDirectJunkItem(
                url: target,
                approvedRoot: target.deletingLastPathComponent(),
                category: .developerCaches,
                displayName: spec.name,
                reason: "Reconstructible developer build or package cache",
                disposition: .trash,
                ownerBundleID: spec.bundleID,
                ownerAppName: spec.bundleID == "com.apple.dt.Xcode" ? "Xcode" : nil,
                environment: environment
            ) {
                devItems.append(item)
            }
        }
        result[.developerCaches] = devItems.sorted { $0.byteSize > $1.byteSize }

        // 3. User caches (excluding Apple/system caches, Stillroom, and browser/developer caches above)
        let protectedCacheNames: Set<String> = [
            "cloudkit", "geoservices", "familycircle", "passkit", "biome", "com.stillroom.library"
        ]
        var userCacheItems: [CleanupItem] = []
        for childURL in directChildren(of: cachesRoot) {
            let name = childURL.lastPathComponent
            let lower = name.lowercased()
            if lower.hasPrefix("com.apple.") || protectedCacheNames.contains(lower) || browserClaimedCacheNames.contains(lower) {
                continue
            }
            let inferredBundleID = name.contains(".") ? name : nil
            guard let item = makeDirectJunkItem(
                url: childURL,
                approvedRoot: cachesRoot,
                category: .userCaches,
                displayName: name,
                reason: "Reconstructible user application cache",
                disposition: .trash,
                ownerBundleID: inferredBundleID,
                ownerAppName: name,
                environment: environment
            ) else { continue }
            userCacheItems.append(item)
        }
        result[.userCaches] = userCacheItems.sorted { $0.byteSize > $1.byteSize }

        // 4. Logs
        var logItems: [CleanupItem] = []
        for childURL in directChildren(of: logsRoot) {
            let name = childURL.lastPathComponent
            if name.lowercased().contains("stillroom") { continue }
            let inferredBundleID = name.contains(".") ? name : nil
            guard let item = makeDirectJunkItem(
                url: childURL,
                approvedRoot: logsRoot,
                category: .logs,
                displayName: name,
                reason: "Local application log data",
                disposition: .trash,
                ownerBundleID: inferredBundleID,
                ownerAppName: name,
                environment: environment
            ) else { continue }
            logItems.append(item)
        }
        result[.logs] = logItems.sorted { $0.byteSize > $1.byteSize }

        // 5. Device backups & software (30-day holding vault)
        var deviceItems: [CleanupItem] = []
        let backupRoot = library.appendingPathComponent("Application Support/MobileSync/Backup", isDirectory: true)
        deviceItems.append(contentsOf: enumerateChildrenJunkItems(
            in: backupRoot,
            category: .deviceBackupsAndSoftware,
            reasonPrefix: "iOS/iPadOS backup (held for 30 days before permanent removal)",
            disposition: .hold30Days,
            ownerBundleID: nil,
            ownerAppName: nil,
            environment: environment
        ))
        let iphoneUpdatesRoot = library.appendingPathComponent("iTunes/iPhone Software Updates", isDirectory: true)
        deviceItems.append(contentsOf: enumerateChildrenJunkItems(
            in: iphoneUpdatesRoot,
            category: .deviceBackupsAndSoftware,
            reasonPrefix: "Cached iPhone software update (held for 30 days)",
            disposition: .hold30Days,
            ownerBundleID: nil,
            ownerAppName: nil,
            environment: environment
        ))
        let ipadUpdatesRoot = library.appendingPathComponent("iTunes/iPad Software Updates", isDirectory: true)
        deviceItems.append(contentsOf: enumerateChildrenJunkItems(
            in: ipadUpdatesRoot,
            category: .deviceBackupsAndSoftware,
            reasonPrefix: "Cached iPad software update (held for 30 days)",
            disposition: .hold30Days,
            ownerBundleID: nil,
            ownerAppName: nil,
            environment: environment
        ))
        result[.deviceBackupsAndSoftware] = deviceItems.sorted { $0.byteSize > $1.byteSize }

        // 6. macOS installers in standard Applications and Downloads roots
        var macOSInstallerItems: [CleanupItem] = []
        var searchRoots = environment.applicationsDirectories
        searchRoots.append(home.appendingPathComponent("Downloads", isDirectory: true))
        var seenInstallerPaths: Set<String> = []
        for root in searchRoots {
            for childURL in directChildren(of: root) {
                let name = childURL.lastPathComponent
                let normalized = FileWorkspacePaths.normalize(childURL.path)
                guard isMacOSInstallerName(name), seenInstallerPaths.insert(normalized).inserted else { continue }
                guard let item = makeDirectJunkItem(
                    url: childURL,
                    approvedRoot: root,
                    category: .macOSInstallers,
                    displayName: name,
                    reason: "macOS installer application or package",
                    disposition: .trash,
                    ownerBundleID: nil,
                    ownerAppName: name,
                    environment: environment
                ) else { continue }
                macOSInstallerItems.append(item)
            }
        }
        result[.macOSInstallers] = macOSInstallerItems.sorted { $0.byteSize > $1.byteSize }

        // 7. Mail downloads
        var mailItems: [CleanupItem] = []
        let mailRoots = [
            library.appendingPathComponent("Containers/com.apple.mail/Data/Library/Mail Downloads", isDirectory: true),
            library.appendingPathComponent("Mail Downloads", isDirectory: true)
        ]
        for mailRoot in mailRoots {
            mailItems.append(contentsOf: enumerateChildrenJunkItems(
                in: mailRoot,
                category: .mailDownloads,
                reasonPrefix: "Cached Apple Mail attachment download",
                disposition: .trash,
                ownerBundleID: "com.apple.mail",
                ownerAppName: "Mail",
                environment: environment
            ))
        }
        result[.mailDownloads] = mailItems.sorted { $0.byteSize > $1.byteSize }

        // 8. Strictly identified orphaned app data from already-uninstalled apps (> 30 days, not installed, not running)
        result[.orphanedAppData] = scanOrphanedAppData(
            environment: environment,
            catalogEntries: catalogEntries,
            now: now,
            calendar: calendar
        )

        return result
    }

    private static func scanOrphanedAppData(
        environment: CleanupEnvironment,
        catalogEntries: [DiskFileEntry],
        now: Date,
        calendar: Calendar
    ) -> [CleanupItem] {
        // Require a reliable installed-app signal (LaunchServices / NSWorkspace + app directories);
        // if unavailable, leave orphan items out rather than risking misclassification.
        let catalogBundleIDs = Set(
            catalogEntries.filter(\.isAppBundle).compactMap { $0.bundleIdentifier?.lowercased() }
        )
        let resolver = environment.installedAppResolver ?? InstalledAppResolver.scanning(
            directories: environment.applicationsDirectories,
            additionalBundleIDs: catalogBundleIDs,
            useLaunchServices: true
        )
        guard resolver.isReliable else { return [] }
        guard let cutoff = calendar.date(byAdding: .day, value: -environment.thresholds.orphanedAppDataAgeDays, to: now) else {
            return []
        }

        let library = environment.homeDirectory.appendingPathComponent("Library", isDirectory: true)
        let roots: [(url: URL, stripSuffix: String?, disposition: CleanupDisposition, label: String)] = [
            (library.appendingPathComponent("Application Support", isDirectory: true), nil, .hold30Days, "Orphaned Application Support (30-day holding)"),
            (library.appendingPathComponent("Saved Application State", isDirectory: true), ".savedState", .trash, "Orphaned Saved Window State"),
            (library.appendingPathComponent("HTTPStorages", isDirectory: true), nil, .trash, "Orphaned HTTP Storage Cache")
        ]

        var items: [CleanupItem] = []
        for spec in roots {
            for childURL in directChildren(of: spec.url) {
                let name = childURL.lastPathComponent
                let candidateBundleID: String
                if let suffix = spec.stripSuffix {
                    guard name.hasSuffix(suffix) else { continue }
                    candidateBundleID = String(name.dropLast(suffix.count))
                } else {
                    candidateBundleID = name
                }
                let lowerBundleID = candidateBundleID.lowercased()
                guard isStrictThirdPartyBundleID(lowerBundleID) else { continue }
                guard !catalogBundleIDs.contains(lowerBundleID) else { continue }
                guard !resolver.isBundleInstalled(lowerBundleID) else { continue }
                guard environment.runningApps.runningAppName(forBundleID: lowerBundleID, path: nil) == nil else { continue }

                let childPath = FileWorkspacePaths.normalize(childURL.path)
                guard !FileWorkspaceProtection.isSymbolicLink(atPath: childPath),
                      !FileWorkspaceProtection.containsHiddenMedia(path: childPath, hiddenPaths: environment.hiddenFilePaths),
                      !FileWorkspaceProtection.isStillroomProtected(path: childPath, bundleIdentifier: lowerBundleID, homeDirectory: environment.homeDirectory) else {
                    continue
                }

                // Enforce > 30-day age across the directory itself AND every file inside it (plus any last-used timestamp).
                guard let latestActivity = latestActivityDateNoFollow(atPath: childPath),
                      latestActivity <= cutoff else {
                    continue
                }

                guard let item = makeDirectJunkItem(
                    url: childURL,
                    approvedRoot: spec.url,
                    category: .orphanedAppData,
                    displayName: name,
                    reason: "\(spec.label) · uninstalled app (\(candidateBundleID)), untouched 30+ days",
                    disposition: spec.disposition,
                    ownerBundleID: candidateBundleID,
                    ownerAppName: nil,
                    environment: environment
                ) else { continue }
                items.append(item)
            }
        }
        return items.sorted { $0.byteSize > $1.byteSize }
    }

    private static func isStrictThirdPartyBundleID(_ value: String) -> Bool {
        guard !value.hasPrefix("com.apple."),
              !value.hasPrefix("com.stillroom."),
              !value.hasPrefix("group."),
              !value.hasPrefix("system.") else {
            return false
        }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3 else { return false }
        let knownTLDs: Set<String> = ["com", "org", "net", "io", "ai", "app", "co", "dev", "me", "us", "uk", "de", "fr", "jp", "pl", "ch", "nl", "se", "ca", "au"]
        guard let first = parts.first, knownTLDs.contains(String(first)) else { return false }
        return parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { ch in
                (ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") || ch == "-" || ch == "_"
            }
        }
    }

    public static func latestActivityDateNoFollow(atPath rootPath: String) -> Date? {
        let fm = FileManager.default
        guard !FileWorkspaceProtection.isSymbolicLink(atPath: rootPath) else { return nil }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: rootPath, isDirectory: &isDir) else { return nil }
        var latest = (try? fm.attributesOfItem(atPath: rootPath)[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
        if let lastUsed = FileWorkspaceProtection.readLastOpenedDate(atPath: rootPath), lastUsed > latest {
            latest = lastUsed
        }
        guard isDir.boolValue else { return latest }
        var stack = [rootPath]
        while let current = stack.popLast() {
            guard let names = try? fm.contentsOfDirectory(atPath: current) else { continue }
            for name in names {
                let child = (current as NSString).appendingPathComponent(name)
                if FileWorkspaceProtection.isSymbolicLink(atPath: child) { continue }
                if let mtime = try? fm.attributesOfItem(atPath: child)[.modificationDate] as? Date, mtime > latest {
                    latest = mtime
                }
                if let lastUsed = FileWorkspaceProtection.readLastOpenedDate(atPath: child), lastUsed > latest {
                    latest = lastUsed
                }
                var childDir: ObjCBool = false
                if fm.fileExists(atPath: child, isDirectory: &childDir), childDir.boolValue {
                    stack.append(child)
                }
            }
        }
        return latest
    }

    // MARK: - App Uninstaller (Strictly Owned Support Data)

    public static func buildUninstallPlans(
        entries: [DiskFileEntry],
        scopesByID: [String: FileScope],
        environment: CleanupEnvironment
    ) -> [AppUninstallPlan] {
        var plans: [AppUninstallPlan] = []
        var seenPaths: Set<String> = []

        for entry in entries where entry.isAppBundle {
            guard seenPaths.insert(entry.path).inserted else { continue }
            guard let plan = makeUninstallPlan(
                appPath: entry.path,
                approvedRootPath: scopesByID[entry.scopeID]?.rootPath ?? entry.parentDirectory,
                environment: environment
            ) else { continue }
            plans.append(plan)
        }

        plans.sort { lhs, rhs in
            if lhs.totalBytes != rhs.totalBytes { return lhs.totalBytes > rhs.totalBytes }
            return lhs.appName.localizedCaseInsensitiveCompare(rhs.appName) == .orderedAscending
        }
        return plans
    }

    public static func makeUninstallPlan(
        appPath: String,
        approvedRootPath: String,
        environment: CleanupEnvironment
    ) -> AppUninstallPlan? {
        let normalizedAppPath = FileWorkspacePaths.normalize(appPath)
        guard !FileWorkspaceProtection.isSymbolicLink(atPath: normalizedAppPath) else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: normalizedAppPath, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }

        let metadata = FileWorkspaceProtection.readBundleMetadata(atAppPath: normalizedAppPath)
        let fallbackName = ((normalizedAppPath as NSString).lastPathComponent as NSString).deletingPathExtension
        let appName = metadata.displayName ?? fallbackName
        let bundleID = metadata.bundleID ?? ""
        let attrs = try? FileManager.default.attributesOfItem(atPath: normalizedAppPath)
        let modifiedAt = (attrs?[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
        let appBytes = FileWorkspaceProtection.directorySizeNoFollow(atPath: normalizedAppPath)

        var safetyBlock: CleanupSafetyBlock?
        if FileWorkspaceProtection.isOSProtectedPath(normalizedAppPath, bundleIdentifier: bundleID.isEmpty ? nil : bundleID) {
            safetyBlock = .osProtected
        } else if FileWorkspaceProtection.isStillroomProtected(
            path: normalizedAppPath,
            bundleIdentifier: bundleID.isEmpty ? nil : bundleID,
            homeDirectory: environment.homeDirectory
        ) {
            safetyBlock = .stillroomOwned
        } else if let running = environment.runningApps.runningAppName(
            forBundleID: bundleID.isEmpty ? nil : bundleID,
            path: normalizedAppPath
        ) {
            safetyBlock = .activeAppRunning(running)
        }

        let appItem = CleanupItem(
            id: "uninstall-app:\(normalizedAppPath)",
            category: .appUninstall,
            path: normalizedAppPath,
            displayName: (normalizedAppPath as NSString).lastPathComponent,
            byteSize: appBytes,
            modifiedAt: modifiedAt,
            reason: "Application bundle",
            disposition: .trash,
            ownerBundleIdentifier: bundleID.isEmpty ? nil : bundleID,
            ownerAppName: appName,
            isDirectory: true,
            approvedRootPath: approvedRootPath,
            safetyBlock: safetyBlock
        )

        var associated: [CleanupItem] = []
        if !bundleID.isEmpty, safetyBlock != .osProtected, safetyBlock != .stillroomOwned {
            associated = discoverOwnedSupportItems(
                bundleID: bundleID,
                appName: appName,
                environment: environment,
                inheritedBlock: safetyBlock
            )
        }

        return AppUninstallPlan(
            id: "plan:\(normalizedAppPath)",
            appName: appName,
            bundleIdentifier: bundleID.isEmpty ? "unknown" : bundleID,
            bundleVersion: metadata.version,
            appItem: appItem,
            associatedItems: associated,
            safetyBlock: safetyBlock
        )
    }

    private static func discoverOwnedSupportItems(
        bundleID: String,
        appName: String,
        environment: CleanupEnvironment,
        inheritedBlock: CleanupSafetyBlock?
    ) -> [CleanupItem] {
        let library = environment.homeDirectory.appendingPathComponent("Library", isDirectory: true)
        let candidates: [(root: URL, name: String, disposition: CleanupDisposition, label: String)] = [
            // Sensitive owned support data -> 30-day holding vault
            (library.appendingPathComponent("Application Support", isDirectory: true), bundleID, .hold30Days, "Application Support (30-day holding)"),
            (library.appendingPathComponent("Preferences", isDirectory: true), "\(bundleID).plist", .hold30Days, "Preferences plist (30-day holding)"),
            (library.appendingPathComponent("Containers", isDirectory: true), bundleID, .hold30Days, "App Container (30-day holding)"),
            // Reconstructible data -> Trash
            (library.appendingPathComponent("Caches", isDirectory: true), bundleID, .trash, "Application Cache"),
            (library.appendingPathComponent("Saved Application State", isDirectory: true), "\(bundleID).savedState", .trash, "Saved Window State"),
            (library.appendingPathComponent("HTTPStorages", isDirectory: true), bundleID, .trash, "HTTP Storage Cache"),
            (library.appendingPathComponent("WebKit", isDirectory: true), bundleID, .trash, "WebKit Cache"),
            (library.appendingPathComponent("Logs", isDirectory: true), bundleID, .trash, "Application Logs")
        ]

        var items: [CleanupItem] = []
        var seen: Set<String> = []
        let fileManager = FileManager.default

        func addIfOwned(root: URL, childName: String, disposition: CleanupDisposition, label: String) {
            guard !childName.isEmpty, !childName.contains("/"), childName != ".", childName != ".." else { return }
            let target = root.appendingPathComponent(childName)
            let normalized = FileWorkspacePaths.normalize(target.path)
            guard seen.insert(normalized).inserted else { return }
            guard !FileWorkspaceProtection.isSymbolicLink(atPath: normalized) else { return }
            guard !FileWorkspaceProtection.isInsidePhotosLibrary(path: normalized) else { return }
            guard !FileWorkspaceProtection.containsHiddenMedia(path: normalized, hiddenPaths: environment.hiddenFilePaths) else { return }
            guard !FileWorkspaceProtection.isStillroomProtected(path: normalized, bundleIdentifier: bundleID, homeDirectory: environment.homeDirectory) else { return }
            guard !FileWorkspaceProtection.isOSProtectedPath(normalized, bundleIdentifier: bundleID) else { return }
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: normalized, isDirectory: &isDir) else { return }
            let attrs = try? fileManager.attributesOfItem(atPath: normalized)
            let modified = (attrs?[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
            let bytes = isDir.boolValue
                ? FileWorkspaceProtection.directorySizeNoFollow(atPath: normalized)
                : ((attrs?[.size] as? NSNumber)?.int64Value ?? 0)
            items.append(CleanupItem(
                id: "uninstall-support:\(normalized)",
                category: .appUninstall,
                path: normalized,
                displayName: childName,
                byteSize: bytes,
                modifiedAt: modified,
                reason: label,
                disposition: disposition,
                ownerBundleIdentifier: bundleID,
                ownerAppName: appName,
                isDirectory: isDir.boolValue,
                approvedRootPath: root.path,
                safetyBlock: inheritedBlock
            ))
        }

        for candidate in candidates {
            addIfOwned(root: candidate.root, childName: candidate.name, disposition: candidate.disposition, label: candidate.label)
        }

        // Exact non-generic app name in Application Support and Logs only when clearly distinct
        let trimmedName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let blockedGenericNames: Set<String> = [
            "apple", "system", "library", "default", "common", "shared", "stillroom", "mobilesync", "icloud", "cloudkit"
        ]
        if trimmedName.count >= 4,
           trimmedName.lowercased() != bundleID.lowercased(),
           !blockedGenericNames.contains(trimmedName.lowercased()) {
            addIfOwned(
                root: library.appendingPathComponent("Application Support", isDirectory: true),
                childName: trimmedName,
                disposition: .hold30Days,
                label: "Application Support (30-day holding)"
            )
            addIfOwned(
                root: library.appendingPathComponent("Logs", isDirectory: true),
                childName: trimmedName,
                disposition: .trash,
                label: "Application Logs"
            )
        }

        return items.sorted { $0.byteSize > $1.byteSize }
    }

    // MARK: - Helpers

    private static func isSafeCandidate(_ entry: DiskFileEntry, environment: CleanupEnvironment) -> Bool {
        if FileWorkspaceProtection.isHiddenMedia(path: entry.path, hiddenPaths: environment.hiddenFilePaths) { return false }
        if FileWorkspaceProtection.isInsidePhotosLibrary(path: entry.path) { return false }
        if FileWorkspaceProtection.isOSProtectedPath(entry.path, bundleIdentifier: entry.bundleIdentifier) { return false }
        if FileWorkspaceProtection.isStillroomProtected(
            path: entry.path,
            bundleIdentifier: entry.bundleIdentifier,
            homeDirectory: environment.homeDirectory
        ) { return false }
        if FileWorkspaceProtection.isSymbolicLink(atPath: entry.path) { return false }
        return true
    }

    private static func isMacOSInstallerName(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower.hasPrefix("install macos") && lower.hasSuffix(".app") { return true }
        if lower.hasPrefix("installassistant") && lower.hasSuffix(".pkg") { return true }
        return false
    }

    private static func directChildren(of directory: URL) -> [URL] {
        let path = FileWorkspacePaths.normalize(directory.path)
        guard !FileWorkspaceProtection.isSymbolicLink(atPath: path) else { return [] }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return [] }
        return names
            .filter { !$0.hasPrefix(".") }
            .sorted()
            .map { directory.appendingPathComponent($0) }
    }

    private static func enumerateChildrenJunkItems(
        in directory: URL,
        category: CleanupCategory,
        reasonPrefix: String,
        disposition: CleanupDisposition,
        ownerBundleID: String?,
        ownerAppName: String?,
        environment: CleanupEnvironment
    ) -> [CleanupItem] {
        directChildren(of: directory).compactMap { childURL in
            makeDirectJunkItem(
                url: childURL,
                approvedRoot: directory,
                category: category,
                displayName: childURL.lastPathComponent,
                reason: reasonPrefix,
                disposition: disposition,
                ownerBundleID: ownerBundleID,
                ownerAppName: ownerAppName,
                environment: environment
            )
        }
    }

    private static func makeDirectJunkItem(
        url: URL,
        approvedRoot: URL,
        category: CleanupCategory,
        displayName: String,
        reason: String,
        disposition: CleanupDisposition,
        ownerBundleID: String?,
        ownerAppName: String?,
        environment: CleanupEnvironment
    ) -> CleanupItem? {
        let path = FileWorkspacePaths.normalize(url.path)
        guard !FileWorkspaceProtection.isSymbolicLink(atPath: path) else { return nil }
        guard !FileWorkspaceProtection.isInsidePhotosLibrary(path: path) else { return nil }
        guard !FileWorkspaceProtection.containsHiddenMedia(path: path, hiddenPaths: environment.hiddenFilePaths) else { return nil }
        guard !FileWorkspaceProtection.isStillroomProtected(path: path, bundleIdentifier: ownerBundleID, homeDirectory: environment.homeDirectory) else {
            return nil
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return nil }
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let modifiedAt = (attrs?[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
        let bytes = isDir.boolValue
            ? FileWorkspaceProtection.directorySizeNoFollow(atPath: path)
            : ((attrs?[.size] as? NSNumber)?.int64Value ?? 0)
        guard bytes > 0 else { return nil }

        let running = environment.runningApps.runningAppName(forBundleID: ownerBundleID, path: nil, appName: ownerAppName)
        let safetyBlock: CleanupSafetyBlock? = running.map { .activeAppRunning($0) }

        return CleanupItem(
            id: "\(category.rawValue):\(path)",
            category: category,
            path: path,
            displayName: displayName,
            byteSize: bytes,
            modifiedAt: modifiedAt,
            reason: reason,
            disposition: disposition,
            ownerBundleIdentifier: ownerBundleID,
            ownerAppName: ownerAppName,
            isDirectory: isDir.boolValue,
            approvedRootPath: approvedRoot.path,
            safetyBlock: safetyBlock
        )
    }
}
