import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

public protocol TrashMoving: Sendable {
    /// Moves `sourceURL` to Trash without permanently deleting or overwriting. Returns the resulting Trash URL.
    func moveToTrash(itemAt sourceURL: URL) throws -> URL
}

public struct SystemTrashMover: TrashMoving {
    public init() {}

    public func moveToTrash(itemAt sourceURL: URL) throws -> URL {
        #if os(macOS)
        var resulting: NSURL?
        try FileManager.default.trashItem(at: sourceURL, resultingItemURL: &resulting)
        guard let finalURL = resulting as URL? else {
            throw CleanupExecutionError.missingTrashResult(sourceURL.path)
        }
        return finalURL
        #else
        throw CleanupExecutionError.trashUnavailableOnPlatform
        #endif
    }
}

/// Fixture-safe Trash implementation that moves items into a dedicated directory without overwriting.
public struct DirectoryTrashMover: TrashMoving {
    public let trashDirectory: URL

    public init(trashDirectory: URL) {
        self.trashDirectory = trashDirectory
    }

    public func moveToTrash(itemAt sourceURL: URL) throws -> URL {
        try FileManager.default.createDirectory(at: trashDirectory, withIntermediateDirectories: true)
        let destination = FileWorkspaceUniqueNaming.allocate(
            in: trashDirectory,
            preferredName: sourceURL.lastPathComponent
        )
        try FileManager.default.moveItem(at: sourceURL, to: destination)
        return destination
    }
}

public enum CleanupExecutionError: Error, Equatable, LocalizedError {
    case missingTrashResult(String)
    case trashUnavailableOnPlatform
    case destinationOccupied(String)
    case missingSourceForRestore(String)
    case receiptNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .missingTrashResult(let path):
            return "macOS did not return a Trash location for \(path)."
        case .trashUnavailableOnPlatform:
            return "System Trash is only available on macOS."
        case .destinationOccupied(let path):
            return "Destination already exists and will not be overwritten: \(path)."
        case .missingSourceForRestore(let path):
            return "Moved item is no longer available to restore: \(path)."
        case .receiptNotFound(let id):
            return "Cleanup receipt \(id) was not found."
        }
    }
}

public enum FileWorkspaceUniqueNaming {
    /// Returns a collision-free URL inside `directory` without ever overwriting an existing entry.
    public static func allocate(in directory: URL, preferredName: String, suffixLabel: String? = nil) -> URL {
        let fileManager = FileManager.default
        let nsName = preferredName as NSString
        let ext = nsName.pathExtension
        let stem = ext.isEmpty ? preferredName : nsName.deletingPathExtension

        func candidateURL(name: String) -> URL {
            directory.appendingPathComponent(name)
        }

        if suffixLabel == nil {
            let direct = candidateURL(name: preferredName)
            if !fileManager.fileExists(atPath: direct.path) &&
                !FileWorkspaceProtection.isSymbolicLink(atPath: direct.path) {
                return direct
            }
        }

        var attempt = 1
        while true {
            let name: String
            if let suffixLabel {
                let tag = attempt == 1 ? " (\(suffixLabel))" : " (\(suffixLabel) \(attempt))"
                name = ext.isEmpty ? "\(stem)\(tag)" : "\(stem)\(tag).\(ext)"
            } else {
                let index = attempt + 1
                name = ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
            }
            let url = candidateURL(name: name)
            if !fileManager.fileExists(atPath: url.path) &&
                !FileWorkspaceProtection.isSymbolicLink(atPath: url.path) {
                return url
            }
            attempt += 1
        }
    }
}

public struct CleanupAuthorizedScopePolicy: Equatable, Sendable {
    /// Directory roots where strict descendants (`path != root && isPath(path, inside: root)`) are authorized for a given category.
    public var allowedRootsByCategory: [CleanupCategory: [String]]
    /// Exact normalized item paths authorized for a given category (for example, explicit cache targets or verified uninstall support items).
    public var allowedExactPathsByCategory: [CleanupCategory: Set<String>]

    public init(
        allowedRootsByCategory: [CleanupCategory: [String]] = [:],
        allowedExactPathsByCategory: [CleanupCategory: Set<String>] = [:]
    ) {
        self.allowedRootsByCategory = allowedRootsByCategory.mapValues {
            Array(Set($0.map(FileWorkspacePaths.normalize).filter { !$0.isEmpty })).sorted()
        }
        self.allowedExactPathsByCategory = allowedExactPathsByCategory.mapValues {
            Set($0.map(FileWorkspacePaths.normalize).filter { !$0.isEmpty })
        }
    }

    public func isAuthorized(path: String, category: CleanupCategory) -> Bool {
        let normalized = FileWorkspacePaths.normalize(path)
        guard !normalized.isEmpty else { return false }
        if let exactPaths = allowedExactPathsByCategory[category],
           exactPaths.contains(normalized) {
            return true
        }
        if let roots = allowedRootsByCategory[category],
           roots.contains(where: { FileWorkspacePaths.isPath(normalized, inside: $0) && normalized != $0 }) {
            return true
        }
        return false
    }

    /// Derives per-category authorization strictly from the current live scope configuration
    /// (currently enabled `FileScope`s, current `includeStorageAndJunk`, and — for an App Uninstaller review —
    /// an uninstall plan whose app bundle is inside a currently enabled scope).
    /// Never trusts `item.approvedRootPath` from potentially stale cleanup candidates.
    public static func forLiveConfiguration(
        homeDirectory: URL,
        scopes: [FileScope],
        includeStorageAndJunk: Bool,
        uninstallPlan: AppUninstallPlan? = nil
    ) -> CleanupAuthorizedScopePolicy {
        let normalizedHome = URL(fileURLWithPath: FileWorkspacePaths.normalize(homeDirectory.path), isDirectory: true)
        let enabledScopeRoots = Array(
            Set(scopes.filter(\.isEnabled).map { FileWorkspacePaths.normalize($0.rootPath) }.filter { !$0.isEmpty })
        )

        var rootsByCategory: [CleanupCategory: [String]] = [:]
        var exactByCategory: [CleanupCategory: Set<String>] = [:]

        for category in [
            CleanupCategory.manualTrash,
            .duplicates,
            .oldScreenshots,
            .installers,
            .bigOldVideos,
            .forgottenDownloads,
            .unusedApps
        ] {
            rootsByCategory[category] = enabledScopeRoots
        }

        // macOS installers can come from enabled catalog scopes (e.g. fixture folders)
        // and, when Storage & Junk is enabled, from Applications + ~/Downloads.
        var macOSInstallerRoots = enabledScopeRoots
        if includeStorageAndJunk {
            let enabledAppDirs = scopes
                .filter { $0.isEnabled && ($0.kind == .applications || $0.kind == .userApplications) }
                .map { FileWorkspacePaths.normalize($0.rootPath) }
            if enabledAppDirs.isEmpty {
                macOSInstallerRoots.append("/Applications")
                macOSInstallerRoots.append(normalizedHome.appendingPathComponent("Applications", isDirectory: true).path)
            } else {
                macOSInstallerRoots.append(contentsOf: enabledAppDirs)
            }
            macOSInstallerRoots.append(normalizedHome.appendingPathComponent("Downloads", isDirectory: true).path)
        }
        rootsByCategory[.macOSInstallers] = macOSInstallerRoots

        if includeStorageAndJunk {
            let library = normalizedHome.appendingPathComponent("Library", isDirectory: true)
            let cachesRoot = library.appendingPathComponent("Caches", isDirectory: true).path
            let logsRoot = library.appendingPathComponent("Logs", isDirectory: true).path

            let browserTargets = [
                "Library/Caches/com.apple.Safari",
                "Library/Containers/com.apple.Safari/Data/Library/Caches",
                "Library/Caches/Google/Chrome",
                "Library/Caches/BraveSoftware/Brave-Browser",
                "Library/Caches/Microsoft Edge",
                "Library/Caches/company.thebrowser.Browser",
                "Library/Caches/Firefox",
                "Library/Caches/ai.perplexity.comet"
            ].map { FileWorkspacePaths.normalize(normalizedHome.appendingPathComponent($0).path) }
            exactByCategory[.browserCaches] = Set(browserTargets)

            rootsByCategory[.developerCaches] = [
                library.appendingPathComponent("Developer/Xcode/DerivedData", isDirectory: true).path
            ]
            let developerExactTargets = [
                "Library/Developer/Xcode/UserData/Previews",
                "Library/Caches/com.apple.dt.Xcode",
                "Library/Caches/org.swift.swiftpm",
                "Library/Caches/CocoaPods",
                "Library/Caches/Homebrew",
                "Library/Caches/pip",
                "Library/Caches/Yarn",
                ".npm/_cacache"
            ].map { FileWorkspacePaths.normalize(normalizedHome.appendingPathComponent($0).path) }
            exactByCategory[.developerCaches] = Set(developerExactTargets)

            rootsByCategory[.userCaches] = [cachesRoot]
            rootsByCategory[.logs] = [logsRoot]
            rootsByCategory[.deviceBackupsAndSoftware] = [
                library.appendingPathComponent("Application Support/MobileSync/Backup", isDirectory: true).path,
                library.appendingPathComponent("iTunes/iPhone Software Updates", isDirectory: true).path,
                library.appendingPathComponent("iTunes/iPad Software Updates", isDirectory: true).path
            ]
            rootsByCategory[.mailDownloads] = [
                library.appendingPathComponent("Containers/com.apple.mail/Data/Library/Mail Downloads", isDirectory: true).path,
                library.appendingPathComponent("Mail Downloads", isDirectory: true).path
            ]
            rootsByCategory[.orphanedAppData] = [
                library.appendingPathComponent("Application Support", isDirectory: true).path,
                library.appendingPathComponent("Saved Application State", isDirectory: true).path,
                library.appendingPathComponent("HTTPStorages", isDirectory: true).path
            ]
        }

        // App Uninstaller: app bundle must reside inside a currently enabled scope.
        // Its verified owned Library support items are authorized only while that app's scope remains enabled.
        rootsByCategory[.appUninstall] = enabledScopeRoots
        if let plan = uninstallPlan, plan.appItem.category == .appUninstall {
            let appPath = FileWorkspacePaths.normalize(plan.appItem.path)
            let appAuthorized = enabledScopeRoots.contains { root in
                FileWorkspacePaths.isPath(appPath, inside: root) && appPath != root
            }
            if appAuthorized {
                let library = normalizedHome.appendingPathComponent("Library", isDirectory: true)
                let ownedSupportRoots = Set([
                    "Application Support",
                    "Preferences",
                    "Containers",
                    "Caches",
                    "Saved Application State",
                    "HTTPStorages",
                    "WebKit",
                    "Logs"
                ].map { FileWorkspacePaths.normalize(library.appendingPathComponent($0, isDirectory: true).path) })

                let expectedBundleID = plan.appItem.ownerBundleIdentifier?.lowercased()
                var authorizedSupportPaths: Set<String> = []
                for associated in plan.associatedItems where associated.category == .appUninstall {
                    if let expectedBundleID, !expectedBundleID.isEmpty,
                       associated.ownerBundleIdentifier?.lowercased() != expectedBundleID {
                        continue
                    }
                    let itemPath = FileWorkspacePaths.normalize(associated.path)
                    let parentPath = FileWorkspacePaths.normalize((itemPath as NSString).deletingLastPathComponent)
                    let declaredRoot = FileWorkspacePaths.normalize(associated.approvedRootPath)
                    if ownedSupportRoots.contains(parentPath),
                       parentPath == declaredRoot,
                       itemPath != parentPath {
                        authorizedSupportPaths.insert(itemPath)
                    }
                }
                if !authorizedSupportPaths.isEmpty {
                    exactByCategory[.appUninstall] = authorizedSupportPaths
                }
            }
        }

        return CleanupAuthorizedScopePolicy(
            allowedRootsByCategory: rootsByCategory,
            allowedExactPathsByCategory: exactByCategory
        )
    }
}

public struct CleanupValidationContext: Sendable {
    public var homeDirectory: URL
    public var approvedRoots: [String]
    public var authorizedScopePolicy: CleanupAuthorizedScopePolicy?
    public var hiddenFilePaths: Set<String>
    public var hiddenIndexUnavailable: Bool
    public var runningApps: RunningAppSnapshot
    public var installedAppResolver: InstalledAppResolver?
    public var orphanedAppDataAgeDays: Int
    public var validationNow: Date
    public var duplicateKeepersByCohortID: [String: CleanupItem]
    public var selectedItemPaths: Set<String>
    public var verifyModificationDrift: Bool

    public init(
        homeDirectory: URL,
        approvedRoots: [String],
        authorizedScopePolicy: CleanupAuthorizedScopePolicy? = nil,
        hiddenFilePaths: Set<String> = [],
        hiddenIndexUnavailable: Bool = false,
        runningApps: RunningAppSnapshot = .empty,
        installedAppResolver: InstalledAppResolver? = nil,
        orphanedAppDataAgeDays: Int = 30,
        validationNow: Date = Date(),
        duplicateKeepersByCohortID: [String: CleanupItem] = [:],
        selectedItemPaths: Set<String> = [],
        verifyModificationDrift: Bool = true
    ) {
        self.homeDirectory = URL(fileURLWithPath: FileWorkspacePaths.normalize(homeDirectory.path), isDirectory: true)
        self.approvedRoots = approvedRoots.map(FileWorkspacePaths.normalize).filter { !$0.isEmpty }
        self.authorizedScopePolicy = authorizedScopePolicy
        self.hiddenFilePaths = Set(hiddenFilePaths.flatMap { path in
            let normalized = FileWorkspacePaths.normalize(path)
            let canonical = FileWorkspacePaths.canonicalPath(path)
            return canonical.isEmpty ? [normalized] : [normalized, canonical]
        })
        self.hiddenIndexUnavailable = hiddenIndexUnavailable
        self.runningApps = runningApps
        self.installedAppResolver = installedAppResolver
        self.orphanedAppDataAgeDays = orphanedAppDataAgeDays
        self.validationNow = validationNow
        self.duplicateKeepersByCohortID = duplicateKeepersByCohortID
        self.selectedItemPaths = Set(selectedItemPaths.map(FileWorkspacePaths.normalize))
        self.verifyModificationDrift = verifyModificationDrift
    }
}

public struct CleanupValidationResult: Equatable, Sendable {
    public var item: CleanupItem
    public var block: CleanupSafetyBlock?

    public var isAllowed: Bool { block == nil }

    public init(item: CleanupItem, block: CleanupSafetyBlock?) {
        self.item = item
        self.block = block
    }
}

public enum CleanupSafetyValidator {
    /// Performs live, per-item re-validation right before confirmation/execution.
    public static func validate(
        item: CleanupItem,
        context: CleanupValidationContext
    ) -> CleanupValidationResult {
        if context.hiddenIndexUnavailable {
            return CleanupValidationResult(item: item, block: .hiddenIndexUnavailable)
        }

        if item.isKeeper {
            return CleanupValidationResult(item: item, block: .duplicateKeeperProtected)
        }

        let path = FileWorkspacePaths.normalize(item.path)
        let approvedRoot = FileWorkspacePaths.normalize(item.approvedRootPath)
        let homePath = FileWorkspacePaths.normalize(context.homeDirectory.path)

        let isAuthorizedByContext: Bool
        if let scopePolicy = context.authorizedScopePolicy {
            isAuthorizedByContext = scopePolicy.isAuthorized(path: path, category: item.category)
        } else {
            isAuthorizedByContext = context.approvedRoots.contains(where: {
                FileWorkspacePaths.isPath(path, inside: $0) && path != $0
            })
        }

        guard !path.isEmpty,
              FileWorkspacePaths.isPath(path, inside: approvedRoot),
              path != approvedRoot,
              isAuthorizedByContext else {
            return CleanupValidationResult(item: item, block: .unknownSource)
        }

        // Prevent cleaning home directory root itself
        if path == homePath || path == "/" {
            return CleanupValidationResult(item: item, block: .osProtected)
        }

        if FileWorkspaceProtection.isSymbolicLink(atPath: path) {
            return CleanupValidationResult(item: item, block: .symlink)
        }

        if hasSymlinkAncestor(path: path, stopAtRoot: approvedRoot) {
            return CleanupValidationResult(item: item, block: .symlink)
        }

        let fileManager = FileManager.default
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDir) else {
            return CleanupValidationResult(item: item, block: .missing)
        }

        if FileWorkspaceProtection.isInsidePhotosLibrary(path: path) {
            return CleanupValidationResult(item: item, block: .photosLibrary)
        }

        if FileWorkspaceProtection.containsHiddenMedia(path: path, hiddenPaths: context.hiddenFilePaths) {
            return CleanupValidationResult(item: item, block: .hiddenMedia)
        }

        let liveBundleID: String?
        if isDir.boolValue && path.lowercased().hasSuffix(".app") {
            liveBundleID = FileWorkspaceProtection.readBundleMetadata(atAppPath: path).bundleID ?? item.ownerBundleIdentifier
        } else {
            liveBundleID = item.ownerBundleIdentifier
        }

        if FileWorkspaceProtection.isOSProtectedPath(path, bundleIdentifier: liveBundleID) {
            return CleanupValidationResult(item: item, block: .osProtected)
        }

        if FileWorkspaceProtection.isStillroomProtected(
            path: path,
            bundleIdentifier: liveBundleID,
            homeDirectory: context.homeDirectory
        ) {
            return CleanupValidationResult(item: item, block: .stillroomOwned)
        }

        if let runningName = context.runningApps.runningAppName(
            forBundleID: liveBundleID,
            path: isDir.boolValue && path.lowercased().hasSuffix(".app") ? path : nil,
            appName: item.ownerAppName
        ) {
            return CleanupValidationResult(item: item, block: .activeAppRunning(runningName))
        }

        let parentDir = (path as NSString).deletingLastPathComponent
        if !fileManager.isDeletableFile(atPath: path) || !fileManager.isWritableFile(atPath: parentDir) {
            return CleanupValidationResult(item: item, block: .permissionDenied)
        }

        if context.verifyModificationDrift {
            if let liveIdentity = FileWorkspacePaths.fileIdentity(atPath: path) {
                if liveIdentity.isSymbolicLink {
                    return CleanupValidationResult(item: item, block: .symlink)
                }
                if liveIdentity.isDirectory != item.isDirectory {
                    return CleanupValidationResult(item: item, block: .modifiedSinceScan)
                }
                if let expectedDevice = item.fileSystemDevice, liveIdentity.device != expectedDevice {
                    return CleanupValidationResult(item: item, block: .modifiedSinceScan)
                }
                if let expectedInode = item.fileSystemInode, liveIdentity.inode != expectedInode {
                    return CleanupValidationResult(item: item, block: .modifiedSinceScan)
                }
                if !ModificationTime.unchanged(stored: item.modifiedAt, current: liveIdentity.modifiedAt) {
                    return CleanupValidationResult(item: item, block: .modifiedSinceScan)
                }
                let liveSize = liveIdentity.isDirectory
                    ? FileWorkspaceProtection.directorySizeNoFollow(atPath: path)
                    : liveIdentity.byteSize
                if liveSize != item.byteSize {
                    return CleanupValidationResult(item: item, block: .modifiedSinceScan)
                }
            } else if let attrs = try? fileManager.attributesOfItem(atPath: path) {
                let currentSize = isDir.boolValue
                    ? FileWorkspaceProtection.directorySizeNoFollow(atPath: path)
                    : ((attrs[.size] as? NSNumber)?.int64Value ?? -1)
                let currentModified = attrs[.modificationDate] as? Date
                if currentSize != item.byteSize {
                    return CleanupValidationResult(item: item, block: .modifiedSinceScan)
                }
                if let currentModified, !ModificationTime.unchanged(stored: item.modifiedAt, current: currentModified) {
                    return CleanupValidationResult(item: item, block: .modifiedSinceScan)
                }
            }
        }

        if item.category == .orphanedAppData {
            guard let bundleID = item.ownerBundleIdentifier, !bundleID.isEmpty else {
                return CleanupValidationResult(item: item, block: .unknownSource)
            }
            let resolver = context.installedAppResolver ?? InstalledAppResolver.scanning(
                directories: [
                    URL(fileURLWithPath: "/Applications", isDirectory: true),
                    context.homeDirectory.appendingPathComponent("Applications", isDirectory: true)
                ],
                useLaunchServices: true
            )
            guard resolver.isReliable else {
                return CleanupValidationResult(item: item, block: .unknownSource)
            }
            if resolver.isBundleInstalled(bundleID) {
                return CleanupValidationResult(item: item, block: .installedAppProtected(bundleID))
            }
            if let cutoff = Calendar.current.date(byAdding: .day, value: -context.orphanedAppDataAgeDays, to: context.validationNow) {
                guard let latest = CleanupAnalyzer.latestActivityDateNoFollow(atPath: path),
                      latest <= cutoff else {
                    return CleanupValidationResult(item: item, block: .modifiedSinceScan)
                }
            }
        }

        if item.category == .duplicates {
            guard let cohortID = item.cohortID,
                  let keeper = context.duplicateKeepersByCohortID[cohortID] else {
                return CleanupValidationResult(item: item, block: .duplicateCohortIncomplete)
            }
            let keeperPath = FileWorkspacePaths.normalize(keeper.path)
            if keeperPath == path || context.selectedItemPaths.contains(keeperPath) {
                return CleanupValidationResult(item: item, block: .duplicateKeeperProtected)
            }
            if FileWorkspaceProtection.isSymbolicLink(atPath: keeperPath) ||
                !fileManager.fileExists(atPath: keeperPath) ||
                !CleanupAnalyzer.byteForByteEqual(pathA: keeperPath, pathB: path, expectedSize: item.byteSize) {
                return CleanupValidationResult(item: item, block: .duplicateCohortIncomplete)
            }
        }

        return CleanupValidationResult(item: item, block: nil)
    }

    public static func validateAll(
        items: [CleanupItem],
        context: CleanupValidationContext
    ) -> [CleanupValidationResult] {
        items.map { validate(item: $0, context: context) }
    }

    private static func hasSymlinkAncestor(path: String, stopAtRoot root: String) -> Bool {
        var cursor = (FileWorkspacePaths.normalize(path) as NSString).deletingLastPathComponent
        let stop = FileWorkspacePaths.normalize(root)
        while cursor.count >= stop.count && FileWorkspacePaths.isPath(cursor, inside: stop) {
            if FileWorkspaceProtection.isSymbolicLink(atPath: cursor) {
                return true
            }
            if cursor == stop { break }
            let next = (cursor as NSString).deletingLastPathComponent
            if next == cursor { break }
            cursor = next
        }
        return false
    }
}

public struct CleanupReceiptStore: Sendable {
    public let receiptsDirectory: URL

    public init(receiptsDirectory: URL) {
        self.receiptsDirectory = receiptsDirectory
    }

    public static func defaultStore(homeDirectory: URL) -> CleanupReceiptStore {
        CleanupReceiptStore(receiptsDirectory: FileWorkspacePaths.receiptsDirectory(home: homeDirectory))
    }

    public func save(_ receipt: CleanupReceipt) throws {
        try FileManager.default.createDirectory(at: receiptsDirectory, withIntermediateDirectories: true)
        let targetURL = receiptsDirectory.appendingPathComponent("\(receipt.id).json")
        let tempURL = receiptsDirectory.appendingPathComponent(".\(receipt.id).\(UUID().uuidString).tmp")

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(receipt)

        try data.write(to: tempURL, options: .atomic)
        try FileWorkspaceAtomicFile.replace(targetURL: targetURL, with: tempURL)
    }

    public func load(id: String) throws -> CleanupReceipt? {
        let url = receiptsDirectory.appendingPathComponent("\(id).json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(CleanupReceipt.self, from: data)
    }

    public func loadAll() throws -> [CleanupReceipt] {
        guard FileManager.default.fileExists(atPath: receiptsDirectory.path) else { return [] }
        let names = try FileManager.default.contentsOfDirectory(atPath: receiptsDirectory.path)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var receipts: [CleanupReceipt] = []
        for name in names where name.hasSuffix(".json") && !name.hasPrefix(".") {
            let url = receiptsDirectory.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url),
                  let receipt = try? decoder.decode(CleanupReceipt.self, from: data) else {
                continue
            }
            receipts.append(receipt)
        }
        receipts.sort { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id < rhs.id
        }
        return receipts
    }
}

public enum RestoreConflictPolicy: Sendable {
    /// Never overwrites: restores alongside existing file with a unique "(Restored)" name.
    case allocateUniqueName
    /// Never overwrites: leaves item in Trash/Holding if original path is occupied.
    case skip
}

public struct RestoreOutcome: Equatable, Sendable {
    public var receipt: CleanupReceipt
    public var restoredCount: Int
    public var renamedCount: Int
    public var alreadyRestoredCount: Int
    public var skippedCount: Int
    public var failedCount: Int

    public init(
        receipt: CleanupReceipt,
        restoredCount: Int,
        renamedCount: Int,
        alreadyRestoredCount: Int,
        skippedCount: Int,
        failedCount: Int
    ) {
        self.receipt = receipt
        self.restoredCount = restoredCount
        self.renamedCount = renamedCount
        self.alreadyRestoredCount = alreadyRestoredCount
        self.skippedCount = skippedCount
        self.failedCount = failedCount
    }
}

public struct CleanupExecutor: Sendable {
    public static let holdingRetentionDays = 30

    public let trashMover: any TrashMoving
    public let holdingDirectory: URL
    public let receiptStore: CleanupReceiptStore

    public init(
        trashMover: any TrashMoving = SystemTrashMover(),
        holdingDirectory: URL,
        receiptStore: CleanupReceiptStore
    ) {
        self.trashMover = trashMover
        self.holdingDirectory = holdingDirectory
        self.receiptStore = receiptStore
    }

    public static func production(homeDirectory: URL) -> CleanupExecutor {
        CleanupExecutor(
            trashMover: SystemTrashMover(),
            holdingDirectory: FileWorkspacePaths.holdingDirectory(home: homeDirectory),
            receiptStore: CleanupReceiptStore.defaultStore(homeDirectory: homeDirectory)
        )
    }

    /// Executes an explicitly user-confirmed cleanup batch.
    /// Persists a pending receipt BEFORE moving the first file (failing cleanly if receipts cannot be written),
    /// checkpoints every successful move, and rolls back a move if its receipt checkpoint cannot be recorded.
    /// Every item is re-validated against live disk, hidden-media, OS, permission, and active-app rules right before moving.
    /// Never permanently deletes and never overwrites.
    public func executeConfirmed(
        items: [CleanupItem],
        category: CleanupCategory,
        title: String,
        context: CleanupValidationContext,
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> CleanupReceipt {
        let batchID = UUID().uuidString.lowercased()
        let holdUntil = calendar.date(byAdding: .day, value: Self.holdingRetentionDays, to: now)
        let batchHoldingDir = holdingDirectory.appendingPathComponent(batchID, isDirectory: true)

        var receipt = CleanupReceipt(
            id: batchID,
            createdAt: now,
            category: category,
            title: title,
            items: items.map { item in
                CleanupReceiptItem(
                    category: item.category,
                    displayName: item.displayName,
                    originalPath: item.path,
                    destinationPath: nil,
                    byteSize: item.byteSize,
                    disposition: item.disposition,
                    holdUntil: nil,
                    status: .pending,
                    note: "Pending execution"
                )
            }
        )
        // Durable gate: fail before touching or moving any file if the receipt directory is unwritable.
        try receiptStore.save(receipt)

        var enrichedContext = context
        enrichedContext.selectedItemPaths.formUnion(items.map { FileWorkspacePaths.normalize($0.path) })

        for index in items.indices {
            let item = items[index]
            let validation = CleanupSafetyValidator.validate(item: item, context: enrichedContext)
            if let block = validation.block {
                receipt.items[index].status = .blocked
                receipt.items[index].note = block.message
                try receiptStore.save(receipt)
                continue
            }

            let sourceURL = URL(fileURLWithPath: item.path, isDirectory: item.isDirectory)
            var movedURL: URL?
            var appliedHoldUntil: Date?
            var moveNote = ""
            do {
                switch item.disposition {
                case .trash:
                    let trashedURL = try trashMover.moveToTrash(itemAt: sourceURL)
                    movedURL = trashedURL
                    moveNote = "Moved to Trash"
                case .hold30Days:
                    try FileManager.default.createDirectory(at: batchHoldingDir, withIntermediateDirectories: true)
                    let targetURL = FileWorkspaceUniqueNaming.allocate(
                        in: batchHoldingDir,
                        preferredName: sourceURL.lastPathComponent
                    )
                    try FileManager.default.moveItem(at: sourceURL, to: targetURL)
                    movedURL = targetURL
                    appliedHoldUntil = holdUntil
                    moveNote = "Moved to 30-day Holding Vault"
                }
            } catch {
                receipt.items[index].status = .failed
                receipt.items[index].note = error.localizedDescription
                try receiptStore.save(receipt)
                continue
            }

            guard let destinationURL = movedURL else { continue }
            let destinationPath = FileWorkspacePaths.normalize(destinationURL.path)
            let destIdentity = FileWorkspacePaths.fileIdentity(atPath: destinationPath)
            let destIsDir = destIdentity?.isDirectory ?? item.isDirectory
            let destSize = destIsDir
                ? FileWorkspaceProtection.directorySizeNoFollow(atPath: destinationPath)
                : (destIdentity?.byteSize ?? item.byteSize)
            let destHash: String? = (!destIsDir && destSize <= 50_000_000)
                ? (try? SHA256FileHasher().hash(ofFileAt: destinationURL))
                : nil

            receipt.items[index].destinationPath = destinationPath
            receipt.items[index].holdUntil = appliedHoldUntil
            receipt.items[index].status = .moved
            receipt.items[index].note = moveNote
            receipt.items[index].destinationDevice = destIdentity?.device
            receipt.items[index].destinationInode = destIdentity?.inode
            receipt.items[index].destinationIsDirectory = destIsDir
            receipt.items[index].destinationByteSize = destSize
            receipt.items[index].destinationSHA256 = destHash

            do {
                try receiptStore.save(receipt)
            } catch let saveError {
                // Roll back the move immediately if its receipt checkpoint cannot be persisted.
                let fm = FileManager.default
                let originalOccupied = fm.fileExists(atPath: sourceURL.path) ||
                    FileWorkspaceProtection.isSymbolicLink(atPath: sourceURL.path)
                if !originalOccupied, fm.fileExists(atPath: destinationPath) {
                    try? fm.moveItem(at: destinationURL, to: sourceURL)
                }
                throw saveError
            }
        }

        return receipt
    }

    /// Idempotent, safe no-overwrite Put Back / Restore from Trash or 30-Day Holding Vault.
    /// Refuses replaced/modified destinations and symlinked original parent directories.
    public func restore(
        receiptID: String,
        itemIDs: Set<String>? = nil,
        conflictPolicy: RestoreConflictPolicy = .allocateUniqueName
    ) throws -> RestoreOutcome {
        guard var receipt = try receiptStore.load(id: receiptID) else {
            throw CleanupExecutionError.receiptNotFound(receiptID)
        }

        var restoredCount = 0
        var renamedCount = 0
        var alreadyRestoredCount = 0
        var skippedCount = 0
        var failedCount = 0
        let fileManager = FileManager.default

        for index in receipt.items.indices {
            var entry = receipt.items[index]
            if let itemIDs, !itemIDs.contains(entry.id) { continue }

            if entry.status == .restored || entry.status == .restoredRenamed {
                alreadyRestoredCount += 1
                continue
            }

            guard entry.status == .moved, let movedPath = entry.destinationPath else {
                skippedCount += 1
                continue
            }

            if FileWorkspaceProtection.isSymbolicLink(atPath: movedPath) || !fileManager.fileExists(atPath: movedPath) {
                entry.note = "Item is no longer present at its Trash or Holding path."
                receipt.items[index] = entry
                failedCount += 1
                continue
            }

            if !destinationMatchesReceipt(entry: entry, movedPath: movedPath) {
                entry.note = "Refused to restore: item at Trash or Holding destination was modified or replaced."
                receipt.items[index] = entry
                failedCount += 1
                continue
            }

            let originalURL = URL(fileURLWithPath: entry.originalPath)
            let parentURL = originalURL.deletingLastPathComponent()

            if hasSymlinkedAncestorDirectory(parentPath: parentURL.path) {
                entry.note = "Refused to restore: original parent directory path contains a symbolic link."
                receipt.items[index] = entry
                failedCount += 1
                continue
            }

            do {
                if !fileManager.fileExists(atPath: parentURL.path) {
                    try fileManager.createDirectory(at: parentURL, withIntermediateDirectories: true)
                }

                // Re-check after directory creation in case of race or symlinked target directory.
                if hasSymlinkedAncestorDirectory(parentPath: parentURL.path) {
                    entry.note = "Refused to restore: original parent directory path contains a symbolic link."
                    receipt.items[index] = entry
                    failedCount += 1
                    continue
                }

                let occupied = fileManager.fileExists(atPath: originalURL.path) ||
                    FileWorkspaceProtection.isSymbolicLink(atPath: originalURL.path)

                if !occupied {
                    try fileManager.moveItem(at: URL(fileURLWithPath: movedPath), to: originalURL)
                    entry.status = .restored
                    entry.restoredPath = originalURL.path
                    entry.note = "Restored to original location"
                    restoredCount += 1
                } else {
                    switch conflictPolicy {
                    case .skip:
                        entry.note = "Original path is already occupied; skipped to avoid overwriting."
                        skippedCount += 1
                    case .allocateUniqueName:
                        let safeURL = FileWorkspaceUniqueNaming.allocate(
                            in: parentURL,
                            preferredName: originalURL.lastPathComponent,
                            suffixLabel: "Restored"
                        )
                        try fileManager.moveItem(at: URL(fileURLWithPath: movedPath), to: safeURL)
                        entry.status = .restoredRenamed
                        entry.restoredPath = safeURL.path
                        entry.note = "Original path was occupied; restored as \(safeURL.lastPathComponent) without overwriting."
                        renamedCount += 1
                    }
                }
            } catch {
                entry.note = "Restore failed: \(error.localizedDescription)"
                failedCount += 1
            }

            receipt.items[index] = entry
        }

        try receiptStore.save(receipt)
        return RestoreOutcome(
            receipt: receipt,
            restoredCount: restoredCount,
            renamedCount: renamedCount,
            alreadyRestoredCount: alreadyRestoredCount,
            skippedCount: skippedCount,
            failedCount: failedCount
        )
    }

    private func destinationMatchesReceipt(entry: CleanupReceiptItem, movedPath: String) -> Bool {
        guard let live = FileWorkspacePaths.fileIdentity(atPath: movedPath) else {
            return false
        }
        if live.isSymbolicLink { return false }
        if let expectedIsDir = entry.destinationIsDirectory, live.isDirectory != expectedIsDir {
            return false
        }
        if let expectedDevice = entry.destinationDevice, live.device != expectedDevice {
            return false
        }
        if let expectedInode = entry.destinationInode, live.inode != expectedInode {
            return false
        }
        if let expectedSize = entry.destinationByteSize {
            let liveSize = live.isDirectory
                ? FileWorkspaceProtection.directorySizeNoFollow(atPath: movedPath)
                : live.byteSize
            if liveSize != expectedSize {
                return false
            }
        }
        if let expectedHash = entry.destinationSHA256, !live.isDirectory {
            guard let liveHash = try? SHA256FileHasher().hash(ofFileAt: URL(fileURLWithPath: movedPath)),
                  liveHash == expectedHash else {
                return false
            }
        }
        return true
    }

    private func hasSymlinkedAncestorDirectory(parentPath: String) -> Bool {
        let expanded = FileWorkspacePaths.expandingMacOSSystemPrefix(parentPath)
        guard !expanded.isEmpty else { return true }
        let components = (expanded as NSString).pathComponents
        var cursor = ""
        for component in components {
            if component == "/" {
                cursor = "/"
                continue
            }
            cursor = cursor == "/" ? "/\(component)" : "\(cursor)/\(component)"
            if FileWorkspaceProtection.isSymbolicLink(atPath: cursor) {
                return true
            }
        }
        return false
    }

    /// Moves expired 30-day holding items to Trash only when explicitly confirmed by the user.
    public func expiredHoldingItems(in receipts: [CleanupReceipt], now: Date = Date()) -> [(receipt: CleanupReceipt, item: CleanupReceiptItem)] {
        var expired: [(CleanupReceipt, CleanupReceiptItem)] = []
        for receipt in receipts {
            for item in receipt.items where item.status == .moved && item.disposition == .hold30Days {
                if let holdUntil = item.holdUntil, holdUntil <= now,
                   let path = item.destinationPath,
                   FileManager.default.fileExists(atPath: path) {
                    expired.append((receipt, item))
                }
            }
        }
        return expired
    }

    /// Moves explicitly confirmed expired 30-day holding items into Trash while updating the SAME receipt
    /// so Put Back remains available while items stay in Trash. Verifies holding integrity before moving
    /// and rolls back the Trash move if the receipt checkpoint cannot be recorded.
    public func moveExpiredHoldingItemsToTrash(
        receiptID: String,
        itemIDs: Set<String>,
        now: Date = Date()
    ) throws -> CleanupReceipt {
        guard var receipt = try receiptStore.load(id: receiptID) else {
            throw CleanupExecutionError.receiptNotFound(receiptID)
        }
        // Durable pre-check: ensure receipt can be written before moving any held item.
        try receiptStore.save(receipt)

        let fm = FileManager.default
        for index in receipt.items.indices {
            var entry = receipt.items[index]
            guard itemIDs.contains(entry.id) else { continue }
            guard entry.status == .moved,
                  entry.disposition == .hold30Days,
                  let holdUntil = entry.holdUntil,
                  holdUntil <= now,
                  let heldPath = entry.destinationPath else {
                continue
            }

            if FileWorkspaceProtection.isSymbolicLink(atPath: heldPath) || !fm.fileExists(atPath: heldPath) {
                entry.note = "Held item is no longer present in Holding Vault."
                receipt.items[index] = entry
                try receiptStore.save(receipt)
                continue
            }

            if !destinationMatchesReceipt(entry: entry, movedPath: heldPath) {
                entry.note = "Refused to move to Trash: held item was modified or replaced."
                receipt.items[index] = entry
                try receiptStore.save(receipt)
                continue
            }

            let heldURL = URL(fileURLWithPath: heldPath, isDirectory: entry.destinationIsDirectory ?? false)
            let trashedURL = try trashMover.moveToTrash(itemAt: heldURL)
            let trashedPath = FileWorkspacePaths.normalize(trashedURL.path)
            let trashIdentity = FileWorkspacePaths.fileIdentity(atPath: trashedPath)
            let trashIsDir = trashIdentity?.isDirectory ?? (entry.destinationIsDirectory ?? false)
            let trashSize = trashIsDir
                ? FileWorkspaceProtection.directorySizeNoFollow(atPath: trashedPath)
                : (trashIdentity?.byteSize ?? entry.byteSize)
            let trashHash: String? = (!trashIsDir && trashSize <= 50_000_000)
                ? (try? SHA256FileHasher().hash(ofFileAt: trashedURL))
                : nil

            entry.disposition = .trash
            entry.destinationPath = trashedPath
            entry.holdUntil = nil
            entry.destinationDevice = trashIdentity?.device
            entry.destinationInode = trashIdentity?.inode
            entry.destinationIsDirectory = trashIsDir
            entry.destinationByteSize = trashSize
            entry.destinationSHA256 = trashHash
            entry.note = "Moved from 30-day Holding to Trash; Put Back remains available while in Trash."
            receipt.items[index] = entry

            do {
                try receiptStore.save(receipt)
            } catch let saveError {
                let heldOccupied = fm.fileExists(atPath: heldURL.path) ||
                    FileWorkspaceProtection.isSymbolicLink(atPath: heldURL.path)
                if !heldOccupied, fm.fileExists(atPath: trashedPath) {
                    try? fm.moveItem(at: trashedURL, to: heldURL)
                }
                throw saveError
            }
        }

        return receipt
    }
}

public struct FileWorkspacePersistedState: Codable, Equatable, Sendable {
    public var savedQueries: [FileWorkspaceSavedQuery]
    public var pinnedFolders: [PinnedFolder]
    public var customScopes: [FileScope]
    public var disabledScopeIDs: [String]
    public var includeStorageAndJunk: Bool

    public init(
        savedQueries: [FileWorkspaceSavedQuery] = [],
        pinnedFolders: [PinnedFolder] = [],
        customScopes: [FileScope] = [],
        disabledScopeIDs: [String] = [],
        includeStorageAndJunk: Bool = true
    ) {
        self.savedQueries = savedQueries
        self.pinnedFolders = pinnedFolders
        self.customScopes = customScopes
        self.disabledScopeIDs = disabledScopeIDs
        self.includeStorageAndJunk = includeStorageAndJunk
    }

    private enum CodingKeys: String, CodingKey {
        case savedQueries
        case pinnedFolders
        case customScopes
        case disabledScopeIDs
        case includeStorageAndJunk
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.savedQueries = try container.decodeIfPresent([FileWorkspaceSavedQuery].self, forKey: .savedQueries) ?? []
        self.pinnedFolders = try container.decodeIfPresent([PinnedFolder].self, forKey: .pinnedFolders) ?? []
        self.customScopes = try container.decodeIfPresent([FileScope].self, forKey: .customScopes) ?? []
        self.disabledScopeIDs = try container.decodeIfPresent([String].self, forKey: .disabledScopeIDs) ?? []
        self.includeStorageAndJunk = try container.decodeIfPresent(Bool.self, forKey: .includeStorageAndJunk) ?? true
    }

    public static let empty = FileWorkspacePersistedState()
}

public struct FileWorkspaceScopeConfiguration: Equatable, Sendable {
    public var scopes: [FileScope]
    public var includeStorageAndJunk: Bool

    public init(scopes: [FileScope], includeStorageAndJunk: Bool) {
        self.scopes = scopes
        self.includeStorageAndJunk = includeStorageAndJunk
    }

    public static func restored(
        from persisted: FileWorkspacePersistedState,
        homeDirectory: URL,
        applicationsDirectory: URL = URL(fileURLWithPath: "/Applications", isDirectory: true),
        includeSystemApplications: Bool = true
    ) -> FileWorkspaceScopeConfiguration {
        let disabled = Set(persisted.disabledScopeIDs)
        var built = FileScope.defaultUserScopes(
            homeDirectory: homeDirectory,
            applicationsDirectory: applicationsDirectory,
            includeSystemApplications: includeSystemApplications
        )
        for index in built.indices {
            if disabled.contains(built[index].id) {
                built[index].isEnabled = false
            }
        }
        for custom in persisted.customScopes {
            if !built.contains(where: { $0.rootPath == custom.rootPath }) {
                var item = custom
                item.isEnabled = !disabled.contains(custom.id)
                built.append(item)
            }
        }
        return FileWorkspaceScopeConfiguration(
            scopes: built,
            includeStorageAndJunk: persisted.includeStorageAndJunk
        )
    }

    public mutating func registerCustomScope(url: URL, exclusive: Bool) {
        let custom = FileScope.custom(url: url)
        if exclusive {
            for index in scopes.indices {
                scopes[index].isEnabled = false
            }
            includeStorageAndJunk = false
        }
        if let existing = scopes.firstIndex(where: { $0.rootPath == custom.rootPath }) {
            scopes[existing].isEnabled = true
        } else {
            scopes.append(custom)
        }
    }

    public func persistedState(
        savedQueries: [FileWorkspaceSavedQuery] = [],
        pinnedFolders: [PinnedFolder] = []
    ) -> FileWorkspacePersistedState {
        FileWorkspacePersistedState(
            savedQueries: savedQueries,
            pinnedFolders: pinnedFolders,
            customScopes: scopes.filter(\.isCustom),
            disabledScopeIDs: scopes.filter { !$0.isEnabled }.map(\.id),
            includeStorageAndJunk: includeStorageAndJunk
        )
    }
}

public struct FileWorkspaceStateStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func defaultStore(homeDirectory: URL) -> FileWorkspaceStateStore {
        FileWorkspaceStateStore(fileURL: FileWorkspacePaths.stateFileURL(home: homeDirectory))
    }

    public func load() -> FileWorkspacePersistedState {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL) else {
            return .empty
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(FileWorkspacePersistedState.self, from: data)) ?? .empty
    }

    public func save(_ state: FileWorkspacePersistedState) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let tempURL = directory.appendingPathComponent(".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(state)
        try data.write(to: tempURL, options: .atomic)
        try FileWorkspaceAtomicFile.replace(targetURL: fileURL, with: tempURL)
    }
}

private enum FileWorkspaceAtomicFile {
    static func replace(targetURL: URL, with tempURL: URL) throws {
        let fileManager = FileManager.default
        #if os(macOS)
        if fileManager.fileExists(atPath: targetURL.path) {
            _ = try fileManager.replaceItemAt(targetURL, withItemAt: tempURL)
        } else {
            try fileManager.moveItem(at: tempURL, to: targetURL)
        }
        #else
        if rename(tempURL.path, targetURL.path) != 0 {
            let code = errno
            try? fileManager.removeItem(at: tempURL)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        #endif
    }
}
