import Foundation
#if canImport(Darwin)
import Darwin
#endif
#if canImport(CoreServices)
import CoreServices
#endif

public struct DiskCatalogOptions: Sendable {
    public var hiddenFilePaths: Set<String>
    public var maxDepth: Int
    public var includeEmptyFiles: Bool

    public init(
        hiddenFilePaths: Set<String> = [],
        maxDepth: Int = 16,
        includeEmptyFiles: Bool = true
    ) {
        self.hiddenFilePaths = Set(hiddenFilePaths.flatMap { path in
            let normalized = FileWorkspacePaths.normalize(path)
            let canonical = FileWorkspacePaths.canonicalPath(path)
            return canonical.isEmpty ? [normalized] : [normalized, canonical]
        })
        self.maxDepth = maxDepth
        self.includeEmptyFiles = includeEmptyFiles
    }
}

public enum WhereFromExtractor {
    public static let xattrName = "com.apple.metadata:kMDItemWhereFroms"

    public static func readSafeHost(atPath path: String) -> String? {
        guard let rawURLs = readWhereFromURLs(atPath: path) else { return nil }
        for candidate in rawURLs {
            if let host = safeHost(fromRawURL: candidate) {
                return host
            }
        }
        return nil
    }

    public static func readWhereFromURLs(atPath path: String) -> [String]? {
        #if canImport(Darwin)
        let size = getxattr(path, xattrName, nil, 0, 0, XATTR_NOFOLLOW)
        if size > 0, size <= 128 * 1024 {
            var buffer = Data(count: size)
            let copied = buffer.withUnsafeMutableBytes { rawBuffer in
                getxattr(path, xattrName, rawBuffer.baseAddress, size, 0, XATTR_NOFOLLOW)
            }
            if copied > 0 {
                if copied < size {
                    buffer.removeSubrange(copied..<size)
                }
                if let decoded = decodeWhereFromPlist(buffer), !decoded.isEmpty {
                    return decoded
                }
            }
        }
        #endif
        #if canImport(CoreServices)
        let url = URL(fileURLWithPath: path) as CFURL
        if let item = MDItemCreateWithURL(kCFAllocatorDefault, url),
           let raw = MDItemCopyAttribute(item, kMDItemWhereFroms) as? [String],
           !raw.isEmpty {
            return raw
        }
        #endif
        return nil
    }

    public static func decodeWhereFromPlist(_ data: Data) -> [String]? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let urls = plist as? [String] else {
            return nil
        }
        return urls
    }

    public static func safeHost(fromRawURL raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2048 else { return nil }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              var host = components.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }
        if host.hasPrefix("www."), host.count > 4 {
            host = String(host.dropFirst(4))
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty,
              host != "localhost",
              !host.hasSuffix(".local"),
              !isIPAddress(host),
              host.contains("."),
              host.allSatisfy({ ch in
                  (ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") || ch == "-" || ch == "."
              }),
              !host.contains(".."),
              !host.hasPrefix("-"),
              !host.hasSuffix("-") else {
            return nil
        }
        return host
    }

    private static func isIPAddress(_ host: String) -> Bool {
        if host.contains(":") { return true }
        let parts = host.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            if let value = Int(part), value >= 0, value <= 255 { return true }
            return false
        }
    }
}

public enum FileWorkspaceProtection {
    public static let photosLibraryExtensions: Set<String> = [
        "photoslibrary", "photolibrary", "migratedphotolibrary", "aplibrary"
    ]

    public static let skippedPackageExtensions: Set<String> = [
        "app", "bundle", "framework", "kext", "plugin", "xpc", "appex",
        "xcodeproj", "xcworkspace", "playground", "pkg", "mpkg",
        "rtfd", "pages", "numbers", "key", "fcpbundle", "logicx",
        "musiclibrary", "tvlibrary", "vmwarevm", "sparsebundle", "sparseimage",
        "photoslibrary", "photolibrary", "migratedphotolibrary", "aplibrary"
    ]

    public static let osProtectedPrefixes: [String] = [
        "/System",
        "/usr",
        "/bin",
        "/sbin",
        "/private/var/db",
        "/Library/Apple"
    ]

    public static let stillroomBundleIdentifiers: Set<String> = [
        "com.stillroom.library"
    ]

    public static func isPhotosLibraryComponent(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return photosLibraryExtensions.contains(ext)
    }

    public static func isInsidePhotosLibrary(path: String) -> Bool {
        let components = (FileWorkspacePaths.normalize(path) as NSString).pathComponents
        return components.contains(where: isPhotosLibraryComponent)
    }

    public static func isOpaquePackageName(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return skippedPackageExtensions.contains(ext)
    }

    public static func isSymbolicLink(atPath path: String) -> Bool {
        #if canImport(Darwin)
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFLNK
        #else
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let type = attrs[.type] as? FileAttributeType else {
            return false
        }
        return type == .typeSymbolicLink
        #endif
    }

    public static func isOSProtectedPath(_ path: String, bundleIdentifier: String? = nil) -> Bool {
        let normalized = FileWorkspacePaths.normalize(path)
        let canonical = FileWorkspacePaths.canonicalPath(path)
        for prefix in osProtectedPrefixes {
            if FileWorkspacePaths.isPath(normalized, inside: prefix) ||
                FileWorkspacePaths.isPath(canonical, inside: prefix) {
                return true
            }
        }
        if let bundleID = bundleIdentifier?.lowercased(), bundleID.hasPrefix("com.apple.") {
            return true
        }
        return false
    }

    public static func isStillroomProtected(path: String, bundleIdentifier: String? = nil, homeDirectory: URL) -> Bool {
        if let bundleID = bundleIdentifier?.lowercased(), stillroomBundleIdentifiers.contains(bundleID) {
            return true
        }
        let stillroomSupport = FileWorkspacePaths.normalize(IndexLocation.directory(home: homeDirectory).path)
        let normalized = FileWorkspacePaths.normalize(path)
        if FileWorkspacePaths.isPath(normalized, inside: stillroomSupport) {
            return true
        }
        let name = (normalized as NSString).lastPathComponent.lowercased()
        if name == "stillroom.app" {
            return true
        }
        return false
    }

    public static func isHiddenMedia(path: String, hiddenPaths: Set<String>) -> Bool {
        guard !hiddenPaths.isEmpty else { return false }
        let normalized = FileWorkspacePaths.normalize(path)
        if hiddenPaths.contains(normalized) { return true }
        let canonical = FileWorkspacePaths.canonicalPath(path)
        return !canonical.isEmpty && hiddenPaths.contains(canonical)
    }

    /// True if `path` itself is hidden OR if any Stillroom Hidden media path is a descendant inside `path`.
    public static func containsHiddenMedia(path: String, hiddenPaths: Set<String>) -> Bool {
        guard !hiddenPaths.isEmpty else { return false }
        if isHiddenMedia(path: path, hiddenPaths: hiddenPaths) { return true }
        let normalized = FileWorkspacePaths.normalize(path)
        let canonical = FileWorkspacePaths.canonicalPath(path)
        for hidden in hiddenPaths {
            if FileWorkspacePaths.isPath(hidden, inside: normalized) {
                return true
            }
            if !canonical.isEmpty && FileWorkspacePaths.isPath(hidden, inside: canonical) {
                return true
            }
        }
        return false
    }

    public static func readBundleMetadata(atAppPath path: String) -> (bundleID: String?, version: String?, displayName: String?) {
        let plistPath = (path as NSString).appendingPathComponent("Contents/Info.plist")
        guard !isSymbolicLink(atPath: plistPath),
              let data = FileManager.default.contents(atPath: plistPath),
              let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return (nil, nil, nil)
        }
        let bundleID = dict["CFBundleIdentifier"] as? String
        let version = (dict["CFBundleShortVersionString"] as? String) ?? (dict["CFBundleVersion"] as? String)
        let name = (dict["CFBundleDisplayName"] as? String) ?? (dict["CFBundleName"] as? String)
        return (bundleID, version, name)
    }

    /// Reads actual macOS last-use metadata (`kMDItemLastUsedDate` via Spotlight MDItem or
    /// `com.apple.lastuseddate#PS` extended attribute). Returns `nil` when no real last-use
    /// timestamp exists rather than guessing from filesystem access time.
    public static func readLastOpenedDate(atPath path: String) -> Date? {
        guard !isSymbolicLink(atPath: path) else { return nil }
        #if canImport(Darwin)
        let xattrName = "com.apple.lastuseddate#PS"
        let size = getxattr(path, xattrName, nil, 0, 0, XATTR_NOFOLLOW)
        if size >= 8 {
            var buffer = Data(count: size)
            let copied = buffer.withUnsafeMutableBytes { rawBuffer in
                getxattr(path, xattrName, rawBuffer.baseAddress, size, 0, XATTR_NOFOLLOW)
            }
            if copied >= 8 {
                let seconds: Int64 = buffer.withUnsafeBytes { raw in
                    raw.loadUnaligned(as: Int64.self)
                }
                if seconds > 0 {
                    return Date(timeIntervalSince1970: TimeInterval(seconds))
                }
            }
        }
        #endif
        #if canImport(CoreServices)
        let url = URL(fileURLWithPath: path) as CFURL
        if let item = MDItemCreateWithURL(kCFAllocatorDefault, url),
           let names = MDItemCopyAttributeNames(item) as? [String],
           names.contains(kMDItemLastUsedDate as String),
           let date = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date {
            return date
        }
        #endif
        return nil
    }

    public static func directorySizeNoFollow(atPath rootPath: String) -> Int64 {
        let fileManager = FileManager.default
        guard !isSymbolicLink(atPath: rootPath) else { return 0 }
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: rootPath, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            let attrs = try? fileManager.attributesOfItem(atPath: rootPath)
            return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        }
        var total: Int64 = 0
        var stack = [rootPath]
        while let current = stack.popLast() {
            if Task.isCancelled { break }
            guard let names = try? fileManager.contentsOfDirectory(atPath: current) else { continue }
            for name in names {
                let child = (current as NSString).appendingPathComponent(name)
                if isSymbolicLink(atPath: child) { continue }
                var childIsDir: ObjCBool = false
                guard fileManager.fileExists(atPath: child, isDirectory: &childIsDir) else { continue }
                if childIsDir.boolValue {
                    stack.append(child)
                } else {
                    let attrs = try? fileManager.attributesOfItem(atPath: child)
                    total += (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                }
            }
        }
        return total
    }
}

public enum DiskCatalogScanner {
    public struct Progress: Sendable {
        public var scannedFiles: Int
        public var currentScope: String

        public init(scannedFiles: Int, currentScope: String) {
            self.scannedFiles = scannedFiles
            self.currentScope = currentScope
        }
    }

    public static func scan(
        scopes: [FileScope],
        options: DiskCatalogOptions = DiskCatalogOptions(),
        now: Date = Date(),
        onProgress: (@Sendable (Progress) -> Void)? = nil
    ) async throws -> DiskCatalogSnapshot {
        let enabledScopes = scopes.filter(\.isEnabled)
        var allEntries: [DiskFileEntry] = []
        var seenPaths: Set<String> = []
        var skippedHidden = 0
        var skippedProtected = 0
        var skippedSymlinks = 0
        let fileManager = FileManager.default

        for scope in enabledScopes {
            try Task.checkCancellation()
            let root = FileWorkspacePaths.normalize(scope.rootPath)
            guard !root.isEmpty else { continue }
            if FileWorkspaceProtection.isSymbolicLink(atPath: root) {
                skippedSymlinks += 1
                continue
            }
            if FileWorkspaceProtection.isInsidePhotosLibrary(path: root) {
                skippedProtected += 1
                continue
            }
            var rootIsDir: ObjCBool = false
            guard fileManager.fileExists(atPath: root, isDirectory: &rootIsDir), rootIsDir.boolValue else {
                continue
            }

            var stack: [(path: String, depth: Int)] = [(root, 0)]
            while let current = stack.popLast() {
                try Task.checkCancellation()
                guard let names = try? fileManager.contentsOfDirectory(atPath: current.path) else { continue }
                for name in names {
                    if name.hasPrefix(".") { continue }
                    let childPath = FileWorkspacePaths.normalize((current.path as NSString).appendingPathComponent(name))

                    if FileWorkspaceProtection.isSymbolicLink(atPath: childPath) {
                        skippedSymlinks += 1
                        continue
                    }
                    if FileWorkspaceProtection.isPhotosLibraryComponent(name) ||
                        FileWorkspaceProtection.isInsidePhotosLibrary(path: childPath) {
                        skippedProtected += 1
                        continue
                    }
                    if FileWorkspaceProtection.isHiddenMedia(path: childPath, hiddenPaths: options.hiddenFilePaths) {
                        skippedHidden += 1
                        continue
                    }

                    var isDir: ObjCBool = false
                    guard fileManager.fileExists(atPath: childPath, isDirectory: &isDir) else { continue }

                    let ext = (name as NSString).pathExtension.lowercased()
                    if isDir.boolValue {
                        if ext == "app" {
                            guard seenPaths.insert(childPath).inserted else { continue }
                            let entry = makeAppEntry(
                                path: childPath,
                                rootPath: root,
                                name: name,
                                scope: scope,
                                fileManager: fileManager
                            )
                            allEntries.append(entry)
                            if allEntries.count % 50 == 0 {
                                onProgress?(Progress(scannedFiles: allEntries.count, currentScope: scope.displayName))
                            }
                            continue
                        }

                        if FileWorkspaceProtection.isOpaquePackageName(name) {
                            let kind = DiskFileKind.classify(fileName: name, isAppBundle: false)
                            if kind == .documents || kind == .installers {
                                guard seenPaths.insert(childPath).inserted else { continue }
                                let entry = makePackageEntry(
                                    path: childPath,
                                    rootPath: root,
                                    name: name,
                                    ext: ext,
                                    kind: kind,
                                    scope: scope,
                                    fileManager: fileManager
                                )
                                allEntries.append(entry)
                            } else {
                                skippedProtected += 1
                            }
                            continue
                        }

                        if current.depth < options.maxDepth {
                            stack.append((childPath, current.depth + 1))
                        }
                        continue
                    }

                    guard seenPaths.insert(childPath).inserted else { continue }
                    let attrs = try? fileManager.attributesOfItem(atPath: childPath)
                    let byteSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                    if !options.includeEmptyFiles, byteSize == 0 { continue }
                    let modifiedAt = (attrs?[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
                    let createdAt = attrs?[.creationDate] as? Date
                    let lastOpenedAt = FileWorkspaceProtection.readLastOpenedDate(atPath: childPath)
                    let kind = DiskFileKind.classify(fileName: name, isAppBundle: false)
                    let relative = FileCatalog.relativePath(file: childPath, root: root) ?? name
                    let parentDir = FileWorkspacePaths.normalize((childPath as NSString).deletingLastPathComponent)
                    let isScreenshot = kind == .images && looksLikeScreenshot(path: childPath, name: name)
                    let whereFromHost: String? = (scope.kind == .downloads || kind == .installers || kind == .archives || kind == .documents || kind == .images || kind == .videos)
                        ? WhereFromExtractor.readSafeHost(atPath: childPath)
                        : nil

                    let entry = DiskFileEntry(
                        id: childPath,
                        scopeID: scope.id,
                        scopeKind: scope.kind,
                        path: childPath,
                        relativePath: relative,
                        name: name,
                        fileExtension: ext,
                        parentDirectory: parentDir,
                        kind: kind,
                        byteSize: byteSize,
                        createdAt: createdAt,
                        modifiedAt: modifiedAt,
                        lastOpenedAt: lastOpenedAt,
                        isPackage: false,
                        isAppBundle: false,
                        isScreenshot: isScreenshot,
                        whereFromHost: whereFromHost,
                        bundleIdentifier: nil,
                        bundleVersion: nil,
                        isOSProtected: FileWorkspaceProtection.isOSProtectedPath(childPath)
                    )
                    allEntries.append(entry)
                    if allEntries.count % 100 == 0 {
                        onProgress?(Progress(scannedFiles: allEntries.count, currentScope: scope.displayName))
                    }
                }
            }
            onProgress?(Progress(scannedFiles: allEntries.count, currentScope: scope.displayName))
        }

        allEntries.sort { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt > rhs.modifiedAt }
            return lhs.path < rhs.path
        }

        return DiskCatalogSnapshot(
            scannedAt: now,
            scopes: scopes,
            entries: allEntries,
            skippedHiddenCount: skippedHidden,
            skippedProtectedCount: skippedProtected,
            skippedSymlinkCount: skippedSymlinks
        )
    }

    private static func makeAppEntry(
        path: String,
        rootPath: String,
        name: String,
        scope: FileScope,
        fileManager: FileManager
    ) -> DiskFileEntry {
        let attrs = try? fileManager.attributesOfItem(atPath: path)
        let modifiedAt = (attrs?[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
        let createdAt = attrs?[.creationDate] as? Date
        let lastOpenedAt = FileWorkspaceProtection.readLastOpenedDate(atPath: path)
        let bundle = FileWorkspaceProtection.readBundleMetadata(atAppPath: path)
        let byteSize = FileWorkspaceProtection.directorySizeNoFollow(atPath: path)
        let relative = FileCatalog.relativePath(file: path, root: rootPath) ?? name
        let parentDir = FileWorkspacePaths.normalize((path as NSString).deletingLastPathComponent)
        let osProtected = FileWorkspaceProtection.isOSProtectedPath(path, bundleIdentifier: bundle.bundleID)
        return DiskFileEntry(
            id: path,
            scopeID: scope.id,
            scopeKind: scope.kind,
            path: path,
            relativePath: relative,
            name: name,
            fileExtension: "app",
            parentDirectory: parentDir,
            kind: .apps,
            byteSize: byteSize,
            createdAt: createdAt,
            modifiedAt: modifiedAt,
            lastOpenedAt: lastOpenedAt,
            isPackage: true,
            isAppBundle: true,
            isScreenshot: false,
            whereFromHost: nil,
            bundleIdentifier: bundle.bundleID,
            bundleVersion: bundle.version,
            isOSProtected: osProtected
        )
    }

    private static func makePackageEntry(
        path: String,
        rootPath: String,
        name: String,
        ext: String,
        kind: DiskFileKind,
        scope: FileScope,
        fileManager: FileManager
    ) -> DiskFileEntry {
        let attrs = try? fileManager.attributesOfItem(atPath: path)
        let modifiedAt = (attrs?[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
        let createdAt = attrs?[.creationDate] as? Date
        let lastOpenedAt = FileWorkspaceProtection.readLastOpenedDate(atPath: path)
        let byteSize = FileWorkspaceProtection.directorySizeNoFollow(atPath: path)
        let relative = FileCatalog.relativePath(file: path, root: rootPath) ?? name
        let parentDir = FileWorkspacePaths.normalize((path as NSString).deletingLastPathComponent)
        return DiskFileEntry(
            id: path,
            scopeID: scope.id,
            scopeKind: scope.kind,
            path: path,
            relativePath: relative,
            name: name,
            fileExtension: ext,
            parentDirectory: parentDir,
            kind: kind,
            byteSize: byteSize,
            createdAt: createdAt,
            modifiedAt: modifiedAt,
            lastOpenedAt: lastOpenedAt,
            isPackage: true,
            isAppBundle: false,
            isScreenshot: false,
            whereFromHost: WhereFromExtractor.readSafeHost(atPath: path),
            bundleIdentifier: nil,
            bundleVersion: nil,
            isOSProtected: FileWorkspaceProtection.isOSProtectedPath(path)
        )
    }

    private static func looksLikeScreenshot(path: String, name: String) -> Bool {
        let lower = name.lowercased()
        if lower.contains("screenshot") || lower.contains("screen shot") || lower.contains("screen_shot") {
            return true
        }
        #if canImport(Darwin)
        let attr = "com.apple.metadata:kMDItemIsScreenCapture"
        if getxattr(path, attr, nil, 0, 0, XATTR_NOFOLLOW) > 0 {
            return true
        }
        #endif
        return false
    }
}

public enum FileWorkspaceSearch {
    public static func parse(
        _ rawText: String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> FileWorkspaceQuery {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return FileWorkspaceQuery(rawText: "")
        }

        var working = trimmed
        var kinds: Set<DiskFileKind> = []
        var extensions: Set<String> = []
        var host: String?
        var minBytes: Int64?
        var minBytesExclusive = false
        var maxBytes: Int64?
        var maxBytesExclusive = false
        var modifiedAfter: Date?
        var modifiedBefore: Date?
        var screenshotsOnly = false
        var downloadsOnly = false
        var interpretations: [String] = []

        /// Extracts regex matches and removes ONLY matches whose handler returns true.
        /// Malformed or out-of-range tokens stay in `working` as literal terms rather than matching everything.
        func extract(_ pattern: String, handler: ([String]) -> Bool) {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return }
            let ns = working as NSString
            let matches = regex.matches(in: working, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { return }
            var acceptedRanges: [NSRange] = []
            for match in matches {
                var groups: [String] = []
                for index in 0..<match.numberOfRanges {
                    let range = match.range(at: index)
                    if range.location != NSNotFound {
                        groups.append(ns.substring(with: range))
                    } else {
                        groups.append("")
                    }
                }
                if handler(groups) {
                    acceptedRanges.append(match.range)
                }
            }
            for range in acceptedRanges.reversed() {
                working = (working as NSString).replacingCharacters(in: range, with: " ")
            }
        }

        // Size filters: strict (over/larger than/>) vs inclusive (at least/>=)
        extract(#"(over|larger than|bigger than|greater than|above|at least|>=|>)\s*(\d+(?:\.\d+)?)\s*(tb|gb|mb|kb|b)\b"#) { groups in
            let op = groups[1].lowercased()
            guard let value = Double(groups[2]), let parsed = bytes(value: value, unit: groups[3]) else {
                return false
            }
            let isExclusive = (op != ">=" && op != "at least")
            if let existing = minBytes {
                if parsed > existing || (parsed == existing && isExclusive) {
                    minBytes = parsed
                    minBytesExclusive = isExclusive
                }
            } else {
                minBytes = parsed
                minBytesExclusive = isExclusive
            }
            let symbol = isExclusive ? ">" : "≥"
            interpretations.append("Size \(symbol) \(groups[2]) \(groups[3].uppercased())")
            return true
        }
        extract(#"(under|smaller than|less than|below|at most|<=|<)\s*(\d+(?:\.\d+)?)\s*(tb|gb|mb|kb|b)\b"#) { groups in
            let op = groups[1].lowercased()
            guard let value = Double(groups[2]), let parsed = bytes(value: value, unit: groups[3]) else {
                return false
            }
            let isExclusive = (op != "<=" && op != "at most")
            if let existing = maxBytes {
                if parsed < existing || (parsed == existing && isExclusive) {
                    maxBytes = parsed
                    maxBytesExclusive = isExclusive
                }
            } else {
                maxBytes = parsed
                maxBytesExclusive = isExclusive
            }
            let symbol = isExclusive ? "<" : "≤"
            interpretations.append("Size \(symbol) \(groups[2]) \(groups[3].uppercased())")
            return true
        }

        // Relative age filters: "older than 30 days", "last 7 days", "past 2 months"
        extract(#"older than\s+(\d+)\s+(day|days|week|weeks|month|months|year|years)\b"#) { groups in
            guard let count = Int(groups[1]),
                  let cutoff = subtractDuration(count: count, unit: groups[2], from: now, calendar: calendar) else {
                return false
            }
            modifiedBefore = cutoff
            interpretations.append("Older than \(count) \(groups[2].lowercased())")
            return true
        }
        extract(#"(?:last|past)\s+(\d+)\s+(day|days|week|weeks|month|months|year|years)\b"#) { groups in
            guard let count = Int(groups[1]),
                  let cutoff = subtractDuration(count: count, unit: groups[2], from: now, calendar: calendar) else {
                return false
            }
            modifiedAfter = cutoff
            interpretations.append("Last \(count) \(groups[2].lowercased())")
            return true
        }
        extract(#"\b(today|yesterday|this week|last week|this month|last month|this year)\b"#) { groups in
            let phrase = groups[1].lowercased()
            let startOfToday = calendar.startOfDay(for: now)
            switch phrase {
            case "today":
                modifiedAfter = startOfToday
                interpretations.append("Modified today")
                return true
            case "yesterday":
                if let start = calendar.date(byAdding: .day, value: -1, to: startOfToday) {
                    modifiedAfter = start
                    modifiedBefore = startOfToday
                    interpretations.append("Modified yesterday")
                    return true
                }
            case "this week":
                if let start = calendar.date(byAdding: .day, value: -7, to: now) {
                    modifiedAfter = start
                    interpretations.append("Modified this week")
                    return true
                }
            case "last week":
                if let start = calendar.date(byAdding: .day, value: -14, to: now),
                   let end = calendar.date(byAdding: .day, value: -7, to: now) {
                    modifiedAfter = start
                    modifiedBefore = end
                    interpretations.append("Modified last week")
                    return true
                }
            case "this month":
                if let start = calendar.date(byAdding: .day, value: -30, to: now) {
                    modifiedAfter = start
                    interpretations.append("Modified this month")
                    return true
                }
            case "last month":
                if let start = calendar.date(byAdding: .month, value: -1, to: startOfToday) {
                    modifiedAfter = start
                    interpretations.append("Modified last month")
                    return true
                }
            case "this year":
                let year = calendar.component(.year, from: now)
                if let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) {
                    modifiedAfter = start
                    interpretations.append("Modified in \(year)")
                    return true
                }
            default:
                break
            }
            return false
        }

        // ISO date: 2026-03-15 (valid calendar date only; invalid dates like 2026-99-99 remain literal)
        extract(#"\b(\d{4})-(\d{2})-(\d{2})\b"#) { groups in
            guard let year = Int(groups[1]), (1900...2100).contains(year),
                  let month = Int(groups[2]), (1...12).contains(month),
                  let day = Int(groups[3]), (1...31).contains(day) else {
                return false
            }
            let components = DateComponents(year: year, month: month, day: day)
            guard let start = calendar.date(from: components),
                  calendar.component(.year, from: start) == year,
                  calendar.component(.month, from: start) == month,
                  calendar.component(.day, from: start) == day,
                  let end = calendar.date(byAdding: .day, value: 1, to: start) else {
                return false
            }
            modifiedAfter = start
            modifiedBefore = end
            interpretations.append("Date \(groups[0])")
            return true
        }

        // Structured tokens: kind:video, ext:pdf, host:github.com, from:github.com
        extract(#"\bkind:([^\s]+)"#) { groups in
            guard let kind = matchKindToken(groups[1].lowercased()) else { return false }
            kinds.insert(kind)
            interpretations.append("Kind: \(kind.title)")
            return true
        }
        extract(#"\bext:([^\s]+)"#) { groups in
            let rawExt = groups[1].lowercased()
            let ext = rawExt.hasPrefix(".") ? String(rawExt.dropFirst()) : rawExt
            guard !ext.isEmpty, ext.allSatisfy({ ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") }) else {
                return false
            }
            extensions.insert(ext)
            interpretations.append("Extension: .\(ext)")
            return true
        }
        extract(#"\b(?:host|from):([^\s]+)"#) { groups in
            let candidate = groups[1].lowercased()
            guard let safe = WhereFromExtractor.safeHost(fromRawURL: "https://\(candidate)") else {
                return false
            }
            host = safe
            interpretations.append("From: \(safe)")
            return true
        }

        // Month + Year: "March 2026"
        extract(#"\b(?:in\s+|from\s+|during\s+)?(january|february|march|april|may|june|july|august|september|october|november|december)\s+(19\d{2}|20\d{2}|2100)\b"#) { groups in
            guard let month = monthNumber(groups[1].lowercased()), let year = Int(groups[2]),
                  let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
                  let end = calendar.date(byAdding: .month, value: 1, to: start) else {
                return false
            }
            modifiedAfter = start
            modifiedBefore = end
            interpretations.append("\(groups[1].capitalized) \(year)")
            return true
        }

        // Conversational month without year: "in March", "from March", "during October" -> most recent occurrence <= now
        extract(#"\b(?:in|from|during)\s+(january|february|march|april|may|june|july|august|september|october|november|december)\b"#) { groups in
            guard modifiedAfter == nil && modifiedBefore == nil,
                  let month = monthNumber(groups[1].lowercased()) else {
                return false
            }
            let currentYear = calendar.component(.year, from: now)
            let currentMonth = calendar.component(.month, from: now)
            let targetYear = month <= currentMonth ? currentYear : (currentYear - 1)
            guard let start = calendar.date(from: DateComponents(year: targetYear, month: month, day: 1)),
                  let end = calendar.date(byAdding: .month, value: 1, to: start) else {
                return false
            }
            modifiedAfter = start
            modifiedBefore = end
            interpretations.append("\(groups[1].capitalized) \(targetYear)")
            return true
        }

        // Standalone year: 1900..2100
        extract(#"\b(19\d{2}|20\d{2}|2100)\b"#) { groups in
            guard modifiedAfter == nil && modifiedBefore == nil,
                  let year = Int(groups[1]),
                  let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
                  let end = calendar.date(byAdding: .year, value: 1, to: start) else {
                return false
            }
            modifiedAfter = start
            modifiedBefore = end
            interpretations.append("Year \(year)")
            return true
        }

        let stopWords: Set<String> = ["in", "on", "of", "the", "a", "an", "from", "with", "that", "my", "files", "file", "i", "me"]
        let conversationalActionWords: Set<String> = ["signed", "sent", "received", "downloaded", "saved", "made", "created", "opened", "wrote", "got"]
        let documentHintNouns: Set<String> = ["contract", "contracts", "invoice", "invoices", "receipt", "receipts", "resume", "agreement", "proposal", "report", "tax", "statement"]

        let rawWords = working
            .components(separatedBy: CharacterSet.whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: CharacterSet.punctuationCharacters.subtracting(CharacterSet(charactersIn: ".-_:"))) }
            .filter { !$0.isEmpty }

        var terms: [String] = []
        var deferredActionWords: [String] = []
        for word in rawWords {
            let lower = word.lowercased()
            if lower == "screenshot" || lower == "screenshots" {
                screenshotsOnly = true
                kinds.insert(.images)
                interpretations.append("Screenshots")
                continue
            }
            if lower == "download" || lower == "downloads" {
                downloadsOnly = true
                interpretations.append("Downloads")
                continue
            }
            if lower == "pdf" || lower == "pdfs" {
                extensions.insert("pdf")
                interpretations.append("PDFs")
                continue
            }
            if let kind = matchKindToken(lower) {
                kinds.insert(kind)
                interpretations.append("Kind: \(kind.title)")
                continue
            }
            if stopWords.contains(lower) {
                continue
            }
            if conversationalActionWords.contains(lower) {
                deferredActionWords.append(lower)
                continue
            }
            if documentHintNouns.contains(lower), kinds.isEmpty && extensions.isEmpty {
                kinds.insert(.documents)
                interpretations.append("Kind: \(DiskFileKind.documents.title)")
            }
            terms.append(lower)
        }

        // Preserve conversational action words if they were the only substantive words in the query.
        if terms.isEmpty && kinds.isEmpty && extensions.isEmpty && modifiedAfter == nil && modifiedBefore == nil && minBytes == nil && maxBytes == nil {
            terms.append(contentsOf: deferredActionWords)
        }

        if !terms.isEmpty {
            interpretations.append("Matches \"\(terms.joined(separator: " "))\"")
        }

        var uniqueInterpretations: [String] = []
        var seenInterpretations: Set<String> = []
        for entry in interpretations where seenInterpretations.insert(entry).inserted {
            uniqueInterpretations.append(entry)
        }

        return FileWorkspaceQuery(
            rawText: trimmed,
            textTerms: terms,
            kinds: kinds,
            extensions: extensions,
            whereFromHost: host,
            minBytes: minBytes,
            minBytesExclusive: minBytesExclusive,
            maxBytes: maxBytes,
            maxBytesExclusive: maxBytesExclusive,
            modifiedAfter: modifiedAfter,
            modifiedBefore: modifiedBefore,
            screenshotsOnly: screenshotsOnly,
            downloadsOnly: downloadsOnly,
            scopeID: nil,
            interpretations: uniqueInterpretations
        )
    }

    public static func filter(
        entries: [DiskFileEntry],
        query: FileWorkspaceQuery,
        sort: FileWorkspaceSort = .newestFirst
    ) -> [DiskFileEntry] {
        let filtered = entries.filter { entry in
            if let scopeID = query.scopeID, entry.scopeID != scopeID { return false }
            if !query.kinds.isEmpty, !query.kinds.contains(entry.kind) { return false }
            if !query.extensions.isEmpty, !query.extensions.contains(entry.fileExtension.lowercased()) { return false }
            if query.screenshotsOnly, !entry.isScreenshot { return false }
            if query.downloadsOnly, entry.scopeKind != .downloads && entry.whereFromHost == nil { return false }
            if let host = query.whereFromHost {
                guard let entryHost = entry.whereFromHost?.lowercased(), entryHost.contains(host.lowercased()) else {
                    return false
                }
            }
            if let minBytes = query.minBytes {
                if query.minBytesExclusive {
                    if entry.byteSize <= minBytes { return false }
                } else {
                    if entry.byteSize < minBytes { return false }
                }
            }
            if let maxBytes = query.maxBytes {
                if query.maxBytesExclusive {
                    if entry.byteSize >= maxBytes { return false }
                } else {
                    if entry.byteSize > maxBytes { return false }
                }
            }
            if let after = query.modifiedAfter, entry.modifiedAt < after { return false }
            if let before = query.modifiedBefore, entry.modifiedAt >= before { return false }
            if !query.textTerms.isEmpty {
                let haystack = [
                    entry.name,
                    entry.relativePath,
                    entry.fileExtension,
                    entry.whereFromHost ?? "",
                    entry.bundleIdentifier ?? ""
                ].joined(separator: " ").lowercased()
                for term in query.textTerms where !haystack.contains(term) {
                    return false
                }
            }
            return true
        }
        return sorted(filtered, by: sort)
    }

    public static func sorted(_ entries: [DiskFileEntry], by sort: FileWorkspaceSort) -> [DiskFileEntry] {
        switch sort {
        case .largestFirst:
            return entries.sorted {
                if $0.byteSize != $1.byteSize { return $0.byteSize > $1.byteSize }
                return $0.path < $1.path
            }
        case .newestFirst:
            return entries.sorted {
                if $0.modifiedAt != $1.modifiedAt { return $0.modifiedAt > $1.modifiedAt }
                return $0.path < $1.path
            }
        case .oldestFirst:
            return entries.sorted {
                if $0.modifiedAt != $1.modifiedAt { return $0.modifiedAt < $1.modifiedAt }
                return $0.path < $1.path
            }
        case .nameAscending:
            return entries.sorted {
                let cmp = $0.name.localizedCaseInsensitiveCompare($1.name)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return $0.path < $1.path
            }
        }
    }

    private static func bytes(value: Double, unit: String) -> Int64? {
        guard value.isFinite, value >= 0 else { return nil }
        let multiplier: Double
        switch unit.lowercased() {
        case "b": multiplier = 1
        case "kb": multiplier = 1_000
        case "mb": multiplier = 1_000_000
        case "gb": multiplier = 1_000_000_000
        case "tb": multiplier = 1_000_000_000_000
        default: return nil
        }
        let product = (value * multiplier).rounded()
        guard product.isFinite, product >= 0, product <= Double(Int64.max / 2) else {
            return nil
        }
        return Int64(product)
    }

    private static func subtractDuration(count: Int, unit: String, from now: Date, calendar: Calendar) -> Date? {
        guard count > 0, count <= 10_000 else { return nil }
        switch unit.lowercased() {
        case "day", "days":
            return calendar.date(byAdding: .day, value: -count, to: now)
        case "week", "weeks":
            let (days, overflow) = count.multipliedReportingOverflow(by: 7)
            guard !overflow else { return nil }
            return calendar.date(byAdding: .day, value: -days, to: now)
        case "month", "months":
            return calendar.date(byAdding: .month, value: -count, to: now)
        case "year", "years":
            guard count <= 200 else { return nil }
            return calendar.date(byAdding: .year, value: -count, to: now)
        default:
            return nil
        }
    }

    private static func matchKindToken(_ token: String) -> DiskFileKind? {
        switch token {
        case "image", "images", "photo", "photos", "picture", "pictures": return .images
        case "video", "videos", "movie", "movies": return .videos
        case "music", "audio", "song", "songs": return .music
        case "document", "documents", "doc", "docs": return .documents
        case "archive", "archives", "zip", "zips": return .archives
        case "app", "apps", "application", "applications": return .apps
        case "installer", "installers", "dmg", "pkg": return .installers
        default: return nil
        }
    }

    private static func monthNumber(_ name: String) -> Int? {
        switch name {
        case "january": return 1
        case "february": return 2
        case "march": return 3
        case "april": return 4
        case "may": return 5
        case "june": return 6
        case "july": return 7
        case "august": return 8
        case "september": return 9
        case "october": return 10
        case "november": return 11
        case "december": return 12
        default: return nil
        }
    }
}
