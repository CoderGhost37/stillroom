import Foundation
#if canImport(Darwin)
import Darwin
#endif

public enum DiskFileKind: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case images
    case videos
    case music
    case documents
    case archives
    case apps
    case installers
    case other

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .images: return "Images"
        case .videos: return "Videos"
        case .music: return "Music & Audio"
        case .documents: return "Documents"
        case .archives: return "Archives"
        case .apps: return "Apps"
        case .installers: return "Installers"
        case .other: return "Other"
        }
    }

    public var symbolName: String {
        switch self {
        case .images: return "photo"
        case .videos: return "film"
        case .music: return "music.note"
        case .documents: return "doc.text"
        case .archives: return "archivebox"
        case .apps: return "app.badge"
        case .installers: return "shippingbox"
        case .other: return "doc"
        }
    }

    public static func classify(fileName: String, isAppBundle: Bool = false) -> DiskFileKind {
        if isAppBundle { return .apps }
        let ext = (fileName as NSString).pathExtension.lowercased()
        if imageExtensions.contains(ext) { return .images }
        if videoExtensions.contains(ext) { return .videos }
        if musicExtensions.contains(ext) { return .music }
        if documentExtensions.contains(ext) { return .documents }
        if archiveExtensions.contains(ext) { return .archives }
        if installerExtensions.contains(ext) { return .installers }
        if ext == "app" { return .apps }
        return .other
    }

    public static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "gif", "tif", "tiff", "webp",
        "bmp", "dng", "raw", "cr2", "cr3", "nef", "arw", "svg", "avif", "ico", "psd"
    ]

    public static let videoExtensions: Set<String> = [
        "mov", "mp4", "m4v", "avi", "mkv", "webm", "wmv", "flv", "ts", "mpg", "mpeg"
    ]

    public static let musicExtensions: Set<String> = [
        "mp3", "m4a", "aac", "wav", "aiff", "aif", "flac", "ogg", "opus", "wma", "alac", "caf"
    ]

    public static let documentExtensions: Set<String> = [
        "pdf", "doc", "docx", "pages", "rtf", "rtfd", "txt", "md", "markdown",
        "xls", "xlsx", "numbers", "csv", "tsv", "ppt", "pptx", "key",
        "epub", "odt", "ods", "odp", "json", "xml", "yaml", "yml", "html", "htm"
    ]

    public static let archiveExtensions: Set<String> = [
        "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "zst", "lz4"
    ]

    public static let installerExtensions: Set<String> = [
        "dmg", "pkg", "mpkg", "iso", "xip"
    ]
}

public enum FileScopeKind: String, Codable, Hashable, Sendable {
    case desktop
    case documents
    case downloads
    case pictures
    case movies
    case music
    case applications
    case userApplications
    case customFolder
}

public struct FileScope: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var kind: FileScopeKind
    public var displayName: String
    public var rootPath: String
    public var isEnabled: Bool
    public var isCustom: Bool

    public init(
        id: String,
        kind: FileScopeKind,
        displayName: String,
        rootPath: String,
        isEnabled: Bool = true,
        isCustom: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.displayName = displayName
        self.rootPath = FileWorkspacePaths.normalize(rootPath)
        self.isEnabled = isEnabled
        self.isCustom = isCustom
    }

    public var symbolName: String {
        switch kind {
        case .desktop: return "menubar.dock.rectangle"
        case .documents: return "doc.on.doc"
        case .downloads: return "arrow.down.circle"
        case .pictures: return "photo.on.rectangle"
        case .movies: return "film"
        case .music: return "music.note"
        case .applications, .userApplications: return "square.grid.2x2"
        case .customFolder: return "folder"
        }
    }

    public static func defaultUserScopes(
        homeDirectory: URL,
        applicationsDirectory: URL = URL(fileURLWithPath: "/Applications", isDirectory: true),
        includeSystemApplications: Bool = true
    ) -> [FileScope] {
        let home = FileWorkspacePaths.normalize(homeDirectory.path)
        func sub(_ name: String) -> String {
            (home as NSString).appendingPathComponent(name)
        }
        var scopes: [FileScope] = [
            FileScope(id: "scope.desktop", kind: .desktop, displayName: "Desktop", rootPath: sub("Desktop")),
            FileScope(id: "scope.documents", kind: .documents, displayName: "Documents", rootPath: sub("Documents")),
            FileScope(id: "scope.downloads", kind: .downloads, displayName: "Downloads", rootPath: sub("Downloads")),
            FileScope(id: "scope.pictures", kind: .pictures, displayName: "Pictures", rootPath: sub("Pictures")),
            FileScope(id: "scope.movies", kind: .movies, displayName: "Movies", rootPath: sub("Movies")),
            FileScope(id: "scope.music", kind: .music, displayName: "Music", rootPath: sub("Music")),
            FileScope(id: "scope.user-apps", kind: .userApplications, displayName: "User Applications", rootPath: sub("Applications"))
        ]
        if includeSystemApplications {
            scopes.append(
                FileScope(
                    id: "scope.applications",
                    kind: .applications,
                    displayName: "Applications",
                    rootPath: FileWorkspacePaths.normalize(applicationsDirectory.path)
                )
            )
        }
        return scopes
    }

    public static func custom(url: URL, displayName: String? = nil) -> FileScope {
        let normalized = FileWorkspacePaths.normalize(url.path)
        let title = displayName ?? ((normalized as NSString).lastPathComponent.isEmpty ? normalized : (normalized as NSString).lastPathComponent)
        return FileScope(
            id: "custom.\(SHA256Digest.hex(Data(normalized.utf8)).prefix(12))",
            kind: .customFolder,
            displayName: title,
            rootPath: normalized,
            isEnabled: true,
            isCustom: true
        )
    }
}

public struct DiskFileEntry: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var scopeID: String
    public var scopeKind: FileScopeKind
    public var path: String
    public var relativePath: String
    public var name: String
    public var fileExtension: String
    public var parentDirectory: String
    public var kind: DiskFileKind
    public var byteSize: Int64
    public var createdAt: Date?
    public var modifiedAt: Date
    public var lastOpenedAt: Date?
    public var isPackage: Bool
    public var isAppBundle: Bool
    public var isScreenshot: Bool
    public var whereFromHost: String?
    public var bundleIdentifier: String?
    public var bundleVersion: String?
    public var isOSProtected: Bool

    public init(
        id: String,
        scopeID: String,
        scopeKind: FileScopeKind,
        path: String,
        relativePath: String,
        name: String,
        fileExtension: String,
        parentDirectory: String,
        kind: DiskFileKind,
        byteSize: Int64,
        createdAt: Date?,
        modifiedAt: Date,
        lastOpenedAt: Date?,
        isPackage: Bool = false,
        isAppBundle: Bool = false,
        isScreenshot: Bool = false,
        whereFromHost: String? = nil,
        bundleIdentifier: String? = nil,
        bundleVersion: String? = nil,
        isOSProtected: Bool = false
    ) {
        self.id = id
        self.scopeID = scopeID
        self.scopeKind = scopeKind
        self.path = path
        self.relativePath = relativePath
        self.name = name
        self.fileExtension = fileExtension
        self.parentDirectory = parentDirectory
        self.kind = kind
        self.byteSize = byteSize
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.lastOpenedAt = lastOpenedAt
        self.isPackage = isPackage
        self.isAppBundle = isAppBundle
        self.isScreenshot = isScreenshot
        self.whereFromHost = whereFromHost
        self.bundleIdentifier = bundleIdentifier
        self.bundleVersion = bundleVersion
        self.isOSProtected = isOSProtected
    }

    public var url: URL {
        URL(fileURLWithPath: path, isDirectory: isPackage || isAppBundle)
    }

    public var effectiveActivityDate: Date {
        [lastOpenedAt, modifiedAt, createdAt].compactMap { $0 }.max() ?? modifiedAt
    }
}

public struct DiskKindSummary: Identifiable, Equatable, Sendable {
    public var kind: DiskFileKind
    public var count: Int
    public var totalBytes: Int64

    public var id: DiskFileKind { kind }

    public init(kind: DiskFileKind, count: Int, totalBytes: Int64) {
        self.kind = kind
        self.count = count
        self.totalBytes = totalBytes
    }
}

public struct DownloadHostGroup: Identifiable, Equatable, Sendable {
    public var id: String
    public var host: String
    public var displayName: String
    public var entries: [DiskFileEntry]
    public var totalBytes: Int64

    public init(id: String, host: String, displayName: String, entries: [DiskFileEntry], totalBytes: Int64) {
        self.id = id
        self.host = host
        self.displayName = displayName
        self.entries = entries
        self.totalBytes = totalBytes
    }

    public var count: Int { entries.count }
}

public struct DiskCatalogSnapshot: Equatable, Sendable {
    public var scannedAt: Date
    public var scopes: [FileScope]
    public var entries: [DiskFileEntry]
    public var skippedHiddenCount: Int
    public var skippedProtectedCount: Int
    public var skippedSymlinkCount: Int

    public init(
        scannedAt: Date,
        scopes: [FileScope],
        entries: [DiskFileEntry],
        skippedHiddenCount: Int = 0,
        skippedProtectedCount: Int = 0,
        skippedSymlinkCount: Int = 0
    ) {
        self.scannedAt = scannedAt
        self.scopes = scopes
        self.entries = entries
        self.skippedHiddenCount = skippedHiddenCount
        self.skippedProtectedCount = skippedProtectedCount
        self.skippedSymlinkCount = skippedSymlinkCount
    }

    public static let empty = DiskCatalogSnapshot(scannedAt: Date(timeIntervalSince1970: 0), scopes: [], entries: [])

    public var totalBytes: Int64 {
        entries.reduce(0) { $0 + $1.byteSize }
    }

    public var kindSummaries: [DiskKindSummary] {
        var counts: [DiskFileKind: Int] = [:]
        var bytes: [DiskFileKind: Int64] = [:]
        for entry in entries {
            counts[entry.kind, default: 0] += 1
            bytes[entry.kind, default: 0] += entry.byteSize
        }
        return DiskFileKind.allCases.map { kind in
            DiskKindSummary(kind: kind, count: counts[kind, default: 0], totalBytes: bytes[kind, default: 0])
        }
    }

    public var downloadHostGroups: [DownloadHostGroup] {
        let downloadEntries = entries.filter { $0.scopeKind == .downloads || $0.whereFromHost != nil }
        var grouped: [String: [DiskFileEntry]] = [:]
        for entry in downloadEntries {
            let key = entry.whereFromHost ?? ""
            grouped[key, default: []].append(entry)
        }
        return grouped.map { host, items in
            let sorted = items.sorted {
                if $0.modifiedAt != $1.modifiedAt { return $0.modifiedAt > $1.modifiedAt }
                return $0.path < $1.path
            }
            let total = sorted.reduce(Int64(0)) { $0 + $1.byteSize }
            let display = host.isEmpty ? "Direct or Unknown" : host
            let id = host.isEmpty ? "__direct__" : host
            return DownloadHostGroup(id: id, host: host, displayName: display, entries: sorted, totalBytes: total)
        }.sorted { lhs, rhs in
            if lhs.host.isEmpty != rhs.host.isEmpty { return !lhs.host.isEmpty }
            if lhs.totalBytes != rhs.totalBytes { return lhs.totalBytes > rhs.totalBytes }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
    }
}

public enum FileWorkspaceSort: String, CaseIterable, Codable, Hashable, Sendable {
    case largestFirst
    case newestFirst
    case oldestFirst
    case nameAscending

    public var title: String {
        switch self {
        case .largestFirst: return "Largest First"
        case .newestFirst: return "Newest First"
        case .oldestFirst: return "Oldest First"
        case .nameAscending: return "Name (A–Z)"
        }
    }
}

public struct FileWorkspaceQuery: Codable, Equatable, Hashable, Sendable {
    public var rawText: String
    public var textTerms: [String]
    public var kinds: Set<DiskFileKind>
    public var extensions: Set<String>
    public var whereFromHost: String?
    public var minBytes: Int64?
    public var minBytesExclusive: Bool
    public var maxBytes: Int64?
    public var maxBytesExclusive: Bool
    public var modifiedAfter: Date?
    public var modifiedBefore: Date?
    public var screenshotsOnly: Bool
    public var downloadsOnly: Bool
    public var scopeID: String?
    public var interpretations: [String]

    public init(
        rawText: String = "",
        textTerms: [String] = [],
        kinds: Set<DiskFileKind> = [],
        extensions: Set<String> = [],
        whereFromHost: String? = nil,
        minBytes: Int64? = nil,
        minBytesExclusive: Bool = false,
        maxBytes: Int64? = nil,
        maxBytesExclusive: Bool = false,
        modifiedAfter: Date? = nil,
        modifiedBefore: Date? = nil,
        screenshotsOnly: Bool = false,
        downloadsOnly: Bool = false,
        scopeID: String? = nil,
        interpretations: [String] = []
    ) {
        self.rawText = rawText
        self.textTerms = textTerms
        self.kinds = kinds
        self.extensions = extensions
        self.whereFromHost = whereFromHost
        self.minBytes = minBytes
        self.minBytesExclusive = minBytesExclusive
        self.maxBytes = maxBytes
        self.maxBytesExclusive = maxBytesExclusive
        self.modifiedAfter = modifiedAfter
        self.modifiedBefore = modifiedBefore
        self.screenshotsOnly = screenshotsOnly
        self.downloadsOnly = downloadsOnly
        self.scopeID = scopeID
        self.interpretations = interpretations
    }

    public var isEmpty: Bool {
        textTerms.isEmpty
            && kinds.isEmpty
            && extensions.isEmpty
            && whereFromHost == nil
            && minBytes == nil
            && maxBytes == nil
            && modifiedAfter == nil
            && modifiedBefore == nil
            && !screenshotsOnly
            && !downloadsOnly
            && scopeID == nil
    }
}

public struct FileWorkspaceSavedQuery: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var queryText: String
    public var kindFilter: DiskFileKind?
    public var scopeID: String?
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        name: String,
        queryText: String,
        kindFilter: DiskFileKind? = nil,
        scopeID: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.queryText = queryText
        self.kindFilter = kindFilter
        self.scopeID = scopeID
        self.createdAt = Date(timeIntervalSince1970: createdAt.timeIntervalSince1970.rounded(.towardZero))
    }
}

public struct PinnedFolder: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var path: String
    public var displayName: String
    public var pinnedAt: Date

    public init(path: String, displayName: String? = nil, pinnedAt: Date = Date()) {
        let normalized = FileWorkspacePaths.normalize(path)
        self.id = normalized
        self.path = normalized
        let fallback = (normalized as NSString).lastPathComponent
        self.displayName = displayName ?? (fallback.isEmpty ? normalized : fallback)
        self.pinnedAt = Date(timeIntervalSince1970: pinnedAt.timeIntervalSince1970.rounded(.towardZero))
    }
}

public enum CleanupCategory: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case duplicates
    case oldScreenshots
    case installers
    case bigOldVideos
    case forgottenDownloads
    case unusedApps
    case userCaches
    case browserCaches
    case developerCaches
    case logs
    case deviceBackupsAndSoftware
    case macOSInstallers
    case mailDownloads
    case orphanedAppData
    case appUninstall
    case manualTrash

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .duplicates: return "Exact Duplicates"
        case .oldScreenshots: return "Old Screenshots"
        case .installers: return "Installers"
        case .bigOldVideos: return "Big Old Videos"
        case .forgottenDownloads: return "Forgotten Downloads"
        case .unusedApps: return "Unused Apps"
        case .userCaches: return "User Caches"
        case .browserCaches: return "Browser Caches"
        case .developerCaches: return "Developer Caches"
        case .logs: return "App & System Logs"
        case .deviceBackupsAndSoftware: return "Device Backups & Software"
        case .macOSInstallers: return "macOS Installers"
        case .mailDownloads: return "Mail Downloads"
        case .orphanedAppData: return "Leftover App Data"
        case .appUninstall: return "App Uninstaller"
        case .manualTrash: return "Selected Files"
        }
    }

    public var subtitle: String {
        switch self {
        case .duplicates: return "Byte-confirmed copies (50 KB+) with one keeper protected in each group"
        case .oldScreenshots: return "Screenshots older than 30 days"
        case .installers: return "Disk images and installer packages (.dmg, .pkg, .iso) older than 2 weeks"
        case .bigOldVideos: return "Videos over 100 MB not used in 6 months"
        case .forgottenDownloads: return "Downloads untouched (modified and used) for 3 months"
        case .unusedApps: return "Non-Apple apps not used in 6 months"
        case .userCaches: return "Reconstructible user application caches"
        case .browserCaches: return "Web browser disk caches only (never bookmarks or passwords)"
        case .developerCaches: return "Xcode DerivedData, package caches, and build caches"
        case .logs: return "Local user logs and diagnostic reports"
        case .deviceBackupsAndSoftware: return "iPhone/iPad backups and firmware updates (30-day holding)"
        case .macOSInstallers: return "macOS Install Assistant apps and packages"
        case .mailDownloads: return "Cached Mail attachment downloads"
        case .orphanedAppData: return "Verified bundle-ID folders from uninstalled apps untouched for 30+ days"
        case .appUninstall: return "Remove an app and its verified owned support files"
        case .manualTrash: return "Explicitly selected user files reviewed before moving to Trash"
        }
    }

    public var symbolName: String {
        switch self {
        case .duplicates: return "square.on.square"
        case .oldScreenshots: return "rectangle.dashed"
        case .installers: return "shippingbox"
        case .bigOldVideos: return "film.stack"
        case .forgottenDownloads: return "arrow.down.circle"
        case .unusedApps: return "app.dashed"
        case .userCaches: return "internaldrive"
        case .browserCaches: return "globe"
        case .developerCaches: return "hammer"
        case .logs: return "doc.plaintext"
        case .deviceBackupsAndSoftware: return "iphone.gen3"
        case .macOSInstallers: return "laptopcomputer.and.arrow.down"
        case .mailDownloads: return "envelope.open"
        case .orphanedAppData: return "folder.badge.questionmark"
        case .appUninstall: return "trash.square"
        case .manualTrash: return "trash"
        }
    }

    public var isStorageJunkCategory: Bool {
        switch self {
        case .userCaches, .browserCaches, .developerCaches, .logs,
             .deviceBackupsAndSoftware, .macOSInstallers, .mailDownloads, .orphanedAppData:
            return true
        case .duplicates, .oldScreenshots, .installers, .bigOldVideos,
             .forgottenDownloads, .unusedApps, .appUninstall, .manualTrash:
            return false
        }
    }

    public var defaultDisposition: CleanupDisposition {
        switch self {
        case .deviceBackupsAndSoftware, .orphanedAppData:
            return .hold30Days
        default:
            return .trash
        }
    }
}

public enum CleanupDisposition: String, Codable, Hashable, Sendable {
    case trash
    case hold30Days

    public var title: String {
        switch self {
        case .trash: return "Move to Trash"
        case .hold30Days: return "Move to 30-Day Holding"
        }
    }
}

public enum CleanupSafetyBlock: Equatable, Hashable, Codable, Sendable {
    case missing
    case symlink
    case photosLibrary
    case hiddenMedia
    case hiddenIndexUnavailable
    case osProtected
    case stillroomOwned
    case activeAppRunning(String)
    case installedAppProtected(String)
    case permissionDenied
    case unknownSource
    case duplicateKeeperProtected
    case duplicateCohortIncomplete
    case modifiedSinceScan

    public var message: String {
        switch self {
        case .missing: return "File no longer exists at this path."
        case .symlink: return "Symbolic links are never followed or removed."
        case .photosLibrary: return "Photos library packages are protected."
        case .hiddenMedia: return "Protected by Stillroom's Hidden album."
        case .hiddenIndexUnavailable: return "Stillroom's Hidden album index could not be read. Cleanup is paused to protect Hidden media."
        case .osProtected: return "Protected macOS or Apple system item."
        case .stillroomOwned: return "Protected Stillroom application data."
        case .activeAppRunning(let name): return "\(name) is currently running. Quit it before cleaning."
        case .installedAppProtected(let bundleID): return "App \(bundleID) is currently installed on this Mac."
        case .permissionDenied: return "Insufficient permissions to move this item."
        case .unknownSource: return "Item is outside approved scan locations."
        case .duplicateKeeperProtected: return "Protected keeper copy for this duplicate cohort."
        case .duplicateCohortIncomplete: return "Keeper copy is missing or changed; cohort skipped."
        case .modifiedSinceScan: return "Item changed on disk since the last scan. Rescan to review."
        }
    }
}

public struct CleanupItem: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var category: CleanupCategory
    public var path: String
    public var displayName: String
    public var byteSize: Int64
    public var modifiedAt: Date
    public var reason: String
    public var disposition: CleanupDisposition
    public var ownerBundleIdentifier: String?
    public var ownerAppName: String?
    public var cohortID: String?
    public var isKeeper: Bool
    public var isDirectory: Bool
    public var approvedRootPath: String
    public var safetyBlock: CleanupSafetyBlock?
    public var fileSystemDevice: UInt64?
    public var fileSystemInode: UInt64?

    public init(
        id: String,
        category: CleanupCategory,
        path: String,
        displayName: String,
        byteSize: Int64,
        modifiedAt: Date,
        reason: String,
        disposition: CleanupDisposition,
        ownerBundleIdentifier: String? = nil,
        ownerAppName: String? = nil,
        cohortID: String? = nil,
        isKeeper: Bool = false,
        isDirectory: Bool = false,
        approvedRootPath: String,
        safetyBlock: CleanupSafetyBlock? = nil,
        fileSystemDevice: UInt64? = nil,
        fileSystemInode: UInt64? = nil
    ) {
        self.id = id
        self.category = category
        let normalizedPath = FileWorkspacePaths.normalize(path)
        self.path = normalizedPath
        self.displayName = displayName
        self.byteSize = byteSize
        self.modifiedAt = modifiedAt
        self.reason = reason
        self.disposition = disposition
        self.ownerBundleIdentifier = ownerBundleIdentifier
        self.ownerAppName = ownerAppName
        self.cohortID = cohortID
        self.isKeeper = isKeeper
        self.isDirectory = isDirectory
        self.approvedRootPath = FileWorkspacePaths.normalize(approvedRootPath)
        self.safetyBlock = safetyBlock
        if let fileSystemDevice, let fileSystemInode {
            self.fileSystemDevice = fileSystemDevice
            self.fileSystemInode = fileSystemInode
        } else if let identity = FileWorkspacePaths.fileIdentity(atPath: normalizedPath) {
            self.fileSystemDevice = identity.device
            self.fileSystemInode = identity.inode
        } else {
            self.fileSystemDevice = fileSystemDevice
            self.fileSystemInode = fileSystemInode
        }
    }

    public var isEligible: Bool {
        !isKeeper && safetyBlock == nil
    }
}

public struct DuplicateCohort: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var sha256: String
    public var byteSize: Int64
    public var keeper: CleanupItem
    public var duplicates: [CleanupItem]

    public init(id: String, sha256: String, byteSize: Int64, keeper: CleanupItem, duplicates: [CleanupItem]) {
        self.id = id
        self.sha256 = sha256
        self.byteSize = byteSize
        self.keeper = keeper
        self.duplicates = duplicates
    }

    public var reclaimableBytes: Int64 {
        duplicates.filter(\.isEligible).reduce(0) { $0 + $1.byteSize }
    }

    public var allItems: [CleanupItem] {
        [keeper] + duplicates
    }
}

public struct AppUninstallPlan: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var appName: String
    public var bundleIdentifier: String
    public var bundleVersion: String?
    public var appItem: CleanupItem
    public var associatedItems: [CleanupItem]
    public var safetyBlock: CleanupSafetyBlock?

    public init(
        id: String,
        appName: String,
        bundleIdentifier: String,
        bundleVersion: String?,
        appItem: CleanupItem,
        associatedItems: [CleanupItem],
        safetyBlock: CleanupSafetyBlock? = nil
    ) {
        self.id = id
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.bundleVersion = bundleVersion
        self.appItem = appItem
        self.associatedItems = associatedItems
        self.safetyBlock = safetyBlock
    }

    public var allItems: [CleanupItem] {
        [appItem] + associatedItems
    }

    public var totalBytes: Int64 {
        allItems.reduce(0) { $0 + $1.byteSize }
    }

    public var holdingBytes: Int64 {
        allItems.filter { $0.disposition == .hold30Days }.reduce(0) { $0 + $1.byteSize }
    }

    public var trashBytes: Int64 {
        allItems.filter { $0.disposition == .trash }.reduce(0) { $0 + $1.byteSize }
    }
}

public struct CleanupAnalysisReport: Equatable, Sendable {
    public var analyzedAt: Date
    public var duplicateCohorts: [DuplicateCohort]
    public var itemsByCategory: [CleanupCategory: [CleanupItem]]
    public var uninstallPlans: [AppUninstallPlan]

    public init(
        analyzedAt: Date,
        duplicateCohorts: [DuplicateCohort],
        itemsByCategory: [CleanupCategory: [CleanupItem]],
        uninstallPlans: [AppUninstallPlan]
    ) {
        self.analyzedAt = analyzedAt
        self.duplicateCohorts = duplicateCohorts
        self.itemsByCategory = itemsByCategory
        self.uninstallPlans = uninstallPlans
    }

    public static let empty = CleanupAnalysisReport(
        analyzedAt: Date(timeIntervalSince1970: 0),
        duplicateCohorts: [],
        itemsByCategory: [:],
        uninstallPlans: []
    )

    public func items(for category: CleanupCategory) -> [CleanupItem] {
        if category == .duplicates {
            return duplicateCohorts.flatMap(\.duplicates)
        }
        return itemsByCategory[category] ?? []
    }

    public static var actionableCategories: [CleanupCategory] {
        CleanupCategory.allCases.filter { $0 != .appUninstall && $0 != .manualTrash }
    }

    public func uniqueEligibleBytesByPath(for category: CleanupCategory) -> [String: Int64] {
        var bytesByPath: [String: Int64] = [:]
        for item in items(for: category) where item.isEligible {
            let normalizedPath = FileWorkspacePaths.normalize(item.path)
            guard !normalizedPath.isEmpty else { continue }
            let size = max(0, item.byteSize)
            bytesByPath[normalizedPath] = max(bytesByPath[normalizedPath] ?? 0, size)
        }
        return bytesByPath
    }

    public func uniqueEligibleBytesByPath() -> [String: Int64] {
        var bytesByPath: [String: Int64] = [:]
        for category in Self.actionableCategories {
            for (path, size) in uniqueEligibleBytesByPath(for: category) {
                bytesByPath[path] = max(bytesByPath[path] ?? 0, size)
            }
        }
        return bytesByPath
    }

    public func reclaimableBytes(for category: CleanupCategory) -> Int64 {
        uniqueEligibleBytesByPath(for: category).values.reduce(0, +)
    }

    public var uniqueReclaimableItemCount: Int {
        uniqueEligibleBytesByPath().count
    }

    public var totalReclaimableBytes: Int64 {
        uniqueEligibleBytesByPath().values.reduce(0, +)
    }
}

public enum CleanupReceiptItemStatus: String, Codable, Hashable, Sendable {
    case pending
    case moved
    case restored
    case restoredRenamed
    case blocked
    case failed
}

public struct CleanupReceiptItem: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var category: CleanupCategory
    public var displayName: String
    public var originalPath: String
    public var destinationPath: String?
    public var restoredPath: String?
    public var byteSize: Int64
    public var disposition: CleanupDisposition
    public var holdUntil: Date?
    public var status: CleanupReceiptItemStatus
    public var note: String?
    public var destinationDevice: UInt64?
    public var destinationInode: UInt64?
    public var destinationIsDirectory: Bool?
    public var destinationByteSize: Int64?
    public var destinationSHA256: String?

    public init(
        id: String = UUID().uuidString,
        category: CleanupCategory,
        displayName: String,
        originalPath: String,
        destinationPath: String?,
        restoredPath: String? = nil,
        byteSize: Int64,
        disposition: CleanupDisposition,
        holdUntil: Date? = nil,
        status: CleanupReceiptItemStatus,
        note: String? = nil,
        destinationDevice: UInt64? = nil,
        destinationInode: UInt64? = nil,
        destinationIsDirectory: Bool? = nil,
        destinationByteSize: Int64? = nil,
        destinationSHA256: String? = nil
    ) {
        self.id = id
        self.category = category
        self.displayName = displayName
        self.originalPath = FileWorkspacePaths.normalize(originalPath)
        self.destinationPath = destinationPath.map(FileWorkspacePaths.normalize)
        self.restoredPath = restoredPath.map(FileWorkspacePaths.normalize)
        self.byteSize = byteSize
        self.disposition = disposition
        self.holdUntil = holdUntil
        self.status = status
        self.note = note
        self.destinationDevice = destinationDevice
        self.destinationInode = destinationInode
        self.destinationIsDirectory = destinationIsDirectory
        self.destinationByteSize = destinationByteSize
        self.destinationSHA256 = destinationSHA256
    }

    public var canRestore: Bool {
        status == .moved && destinationPath != nil
    }
}

public struct CleanupReceipt: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var createdAt: Date
    public var category: CleanupCategory
    public var title: String
    public var items: [CleanupReceiptItem]

    public init(
        id: String = UUID().uuidString,
        createdAt: Date = Date(),
        category: CleanupCategory,
        title: String,
        items: [CleanupReceiptItem]
    ) {
        self.id = id
        self.createdAt = createdAt
        self.category = category
        self.title = title
        self.items = items
    }

    public var movedCount: Int {
        items.filter { $0.status == .moved || $0.status == .restored || $0.status == .restoredRenamed }.count
    }

    public var restorableCount: Int {
        items.filter(\.canRestore).count
    }

    public var movedBytes: Int64 {
        items
            .filter { $0.status == .moved || $0.status == .restored || $0.status == .restoredRenamed }
            .reduce(0) { $0 + $1.byteSize }
    }
}

public enum HiddenMediaLoadResult: Equatable, Sendable {
    /// No Stillroom library database exists yet (new install or clean fixture).
    case absent
    /// Existing Stillroom library database opened and read cleanly.
    case loaded(Set<String>)
    /// An existing Stillroom library database failed to open or read; callers must fail closed.
    case unreadable(String)
}

public enum FileWorkspacePaths {
    public static func normalize(_ path: String) -> String {
        guard !path.isEmpty else { return "" }
        var standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        if standardized.count > 1, standardized.hasSuffix("/") {
            standardized.removeLast()
        }
        return standardized
    }

    public static func isPath(_ path: String, inside root: String) -> Bool {
        let candidate = normalize(path)
        let base = normalize(root)
        guard !candidate.isEmpty, !base.isEmpty else { return false }
        if base == "/" { return candidate.hasPrefix("/") }
        return candidate == base || candidate.hasPrefix(base + "/")
    }

    public static func canonicalPath(_ path: String) -> String {
        let normalized = normalize(path)
        guard !normalized.isEmpty else { return "" }
        return normalize(URL(fileURLWithPath: normalized).resolvingSymlinksInPath().path)
    }

    public static func receiptsDirectory(home: URL) -> URL {
        IndexLocation.directory(home: home).appendingPathComponent("CleanupReceipts", isDirectory: true)
    }

    public static func holdingDirectory(home: URL) -> URL {
        IndexLocation.directory(home: home).appendingPathComponent("Holding", isDirectory: true)
    }

    public static func stateFileURL(home: URL) -> URL {
        IndexLocation.directory(home: home).appendingPathComponent("file-workspace-state.json")
    }

    public struct FileIdentity: Equatable, Sendable {
        public var device: UInt64
        public var inode: UInt64
        public var isDirectory: Bool
        public var isSymbolicLink: Bool
        public var byteSize: Int64
        public var modifiedAt: Date

        public init(
            device: UInt64,
            inode: UInt64,
            isDirectory: Bool,
            isSymbolicLink: Bool,
            byteSize: Int64,
            modifiedAt: Date
        ) {
            self.device = device
            self.inode = inode
            self.isDirectory = isDirectory
            self.isSymbolicLink = isSymbolicLink
            self.byteSize = byteSize
            self.modifiedAt = modifiedAt
        }
    }

    public static func fileIdentity(atPath path: String) -> FileIdentity? {
        #if canImport(Darwin)
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        let mode = info.st_mode & S_IFMT
        let seconds = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000.0
        return FileIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino),
            isDirectory: mode == S_IFDIR,
            isSymbolicLink: mode == S_IFLNK,
            byteSize: Int64(info.st_size),
            modifiedAt: Date(timeIntervalSince1970: seconds)
        )
        #else
        return nil
        #endif
    }

    /// Expands macOS top-level compatibility symlinks (`/var`, `/tmp`, `/etc` -> `/private/...`)
    /// without resolving any user-level symlinks deeper in the path.
    public static func expandingMacOSSystemPrefix(_ path: String) -> String {
        let normalized = normalize(path)
        for prefix in ["/var", "/tmp", "/etc"] {
            if normalized == prefix {
                return "/private" + prefix
            }
            if normalized.hasPrefix(prefix + "/") {
                return "/private" + normalized
            }
        }
        return normalized
    }
}
