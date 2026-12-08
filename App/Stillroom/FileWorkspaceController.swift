import AppKit
import AVFoundation
import Foundation
import PDFKit
import PhotoIndex
import QuickLookThumbnailing
#if canImport(QuickLookUI)
import QuickLookUI
#endif
import SwiftUI
import Vision

extension Notification.Name {
    static let stillroomHiddenMediaDidChange = Notification.Name("Stillroom.hiddenMediaDidChange")
    static let stillroomFileWorkspaceScopesDidChange = Notification.Name("Stillroom.fileWorkspaceScopesDidChange")
}

enum FileWorkspaceScene {
    static let windowID = "stillroom.file-workspace"
}

enum FileWorkspaceSection: Hashable {
    case home
    case allFiles
    case kind(DiskFileKind)
    case downloadsByHost
    case downloadHost(String)
    case pinnedFolder(String)
    case savedQuery(String)
    case cleanup(CleanupCategory)
    case receipts
}

struct ExpiredHoldingConfirmationDraft: Identifiable {
    let id = UUID()
    var itemsByReceiptID: [String: [CleanupReceiptItem]]

    var allItems: [CleanupReceiptItem] {
        itemsByReceiptID.values.flatMap { $0 }
    }

    var totalBytes: Int64 {
        allItems.reduce(0) { $0 + $1.byteSize }
    }
}

struct CleanupConfirmationDraft: Identifiable {
    let id = UUID()
    var category: CleanupCategory
    var title: String
    var requestedItems: [CleanupItem]
    var validations: [CleanupValidationResult]
    var duplicateKeepersByCohortID: [String: CleanupItem]
    var uninstallPlan: AppUninstallPlan? = nil
    var scopeConfigurationGeneration: UInt64 = 0

    var allowedItems: [CleanupItem] {
        validations.filter(\.isAllowed).map(\.item)
    }

    var blockedValidations: [CleanupValidationResult] {
        validations.filter { !$0.isAllowed }
    }

    var trashItems: [CleanupItem] {
        allowedItems.filter { $0.disposition == .trash }
    }

    var holdingItems: [CleanupItem] {
        allowedItems.filter { $0.disposition == .hold30Days }
    }

    var totalAllowedBytes: Int64 {
        allowedItems.reduce(0) { $0 + $1.byteSize }
    }
}

@MainActor
@Observable
final class FileWorkspaceAudioPlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var playingPath: String?
    private(set) var playingTitle: String = ""
    private(set) var isPlaying = false
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0

    private var player: AVAudioPlayer?
    private var timer: Timer?

    func togglePlay(entry: DiskFileEntry) {
        if playingPath == entry.path, let player {
            if player.isPlaying {
                player.pause()
                isPlaying = false
                stopTimer()
            } else {
                player.play()
                isPlaying = true
                startTimer()
            }
            return
        }
        play(entry: entry)
    }

    func play(entry: DiskFileEntry) {
        stop()
        let url = URL(fileURLWithPath: entry.path)
        guard let nextPlayer = try? AVAudioPlayer(contentsOf: url) else { return }
        nextPlayer.delegate = self
        nextPlayer.prepareToPlay()
        guard nextPlayer.play() else { return }
        player = nextPlayer
        playingPath = entry.path
        playingTitle = entry.name
        duration = nextPlayer.duration
        currentTime = 0
        isPlaying = true
        startTimer()
    }

    func seek(to time: TimeInterval) {
        guard let player else { return }
        let clamped = min(max(0, time), max(0, player.duration))
        player.currentTime = clamped
        currentTime = clamped
    }

    func stop() {
        stopTimer()
        player?.stop()
        player = nil
        playingPath = nil
        playingTitle = ""
        isPlaying = false
        currentTime = 0
        duration = 0
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let player = self.player else { return }
                self.currentTime = player.currentTime
                self.isPlaying = player.isPlaying
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            self?.isPlaying = false
            self?.currentTime = 0
            self?.stopTimer()
        }
    }
}

enum FileWorkspacePreviewLoader {
    static func loadPreview(for entry: DiskFileEntry, maxPixelSize: CGFloat = 520) async -> NSImage? {
        let url = URL(fileURLWithPath: entry.path, isDirectory: entry.isPackage || entry.isAppBundle)
        switch entry.kind {
        case .apps:
            return await MainActor.run { NSWorkspace.shared.icon(forFile: entry.path) }
        case .documents where entry.fileExtension.lowercased() == "pdf":
            if let pageImage = renderPDFFirstPage(url: url, maxDimension: maxPixelSize) {
                return pageImage
            }
        case .videos:
            if let frame = await renderVideoFrame(url: url, maxDimension: maxPixelSize) {
                return frame
            }
        case .images:
            if let thumb = await quickLookThumbnail(url: url, maxDimension: maxPixelSize) {
                return thumb
            }
            if let image = NSImage(contentsOf: url) {
                return image
            }
        default:
            if let thumb = await quickLookThumbnail(url: url, maxDimension: maxPixelSize) {
                return thumb
            }
        }
        return await MainActor.run { NSWorkspace.shared.icon(forFile: entry.path) }
    }

    static func extractText(from entry: DiskFileEntry) async -> String? {
        let url = URL(fileURLWithPath: entry.path)
        if entry.fileExtension.lowercased() == "pdf" {
            if let doc = PDFDocument(url: url), let text = doc.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return text
            }
            return nil
        }
        if entry.kind == .images {
            guard let cgImage = loadCGImage(url: url) else { return nil }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
                let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                return joined.isEmpty ? nil : joined
            } catch {
                return nil
            }
        }
        if entry.kind == .documents,
           ["txt", "md", "markdown", "json", "csv", "tsv", "yaml", "yml", "xml"].contains(entry.fileExtension.lowercased()),
           entry.byteSize <= 2_000_000,
           let content = try? String(contentsOf: url, encoding: .utf8) {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    private static func renderPDFFirstPage(url: URL, maxDimension: CGFloat) -> NSImage? {
        guard let doc = PDFDocument(url: url), let page = doc.page(at: 0) else { return nil }
        return page.thumbnail(of: NSSize(width: maxDimension, height: maxDimension), for: .cropBox)
    }

    private static func renderVideoFrame(url: URL, maxDimension: CGFloat) async -> NSImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxDimension, height: maxDimension)
        let time = CMTime(seconds: 0.5, preferredTimescale: 600)
        return await withCheckedContinuation { continuation in
            generator.generateCGImageAsynchronously(for: time) { cgImage, _, _ in
                if let cgImage {
                    continuation.resume(returning: NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func quickLookThumbnail(url: URL, maxDimension: CGFloat) async -> NSImage? {
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: maxDimension, height: maxDimension),
            scale: 2,
            representationTypes: .thumbnail
        )
        return await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
                continuation.resume(returning: rep?.nsImage)
            }
        }
    }

    private static func loadCGImage(url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

private final class NotificationObserverToken: @unchecked Sendable {
    private let token: NSObjectProtocol
    init(_ token: NSObjectProtocol) { self.token = token }
    deinit { NotificationCenter.default.removeObserver(token) }
}

@MainActor
@Observable
final class FileWorkspaceController {
    let homeDirectory: URL
    private let stateStore: FileWorkspaceStateStore
    private let executor: CleanupExecutor

    var selectedSection: FileWorkspaceSection = .home
    private(set) var scopes: [FileScope] = []
    private(set) var includeStorageAndJunk = true
    private(set) var scopeConfigurationGeneration: UInt64 = 0
    var catalog: DiskCatalogSnapshot = .empty
    var cleanupReport: CleanupAnalysisReport = .empty
    var receipts: [CleanupReceipt] = []
    var savedQueries: [FileWorkspaceSavedQuery] = []
    var pinnedFolders: [PinnedFolder] = []

    var searchText = "" {
        didSet {
            parsedQuery = FileWorkspaceSearch.parse(searchText)
        }
    }
    private(set) var parsedQuery = FileWorkspaceQuery()
    var sort: FileWorkspaceSort = .largestFirst
    var selectedEntryID: String?
    var inspectorVisible = true
    var menuBarQuickSearchEnabled: Bool = UserDefaults.standard.object(forKey: "Stillroom.fileWorkspace.menuBarQuickSearch") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(menuBarQuickSearchEnabled, forKey: "Stillroom.fileWorkspace.menuBarQuickSearch")
        }
    }

    /// Explicit opt-in selection per cleanup workflow. Always starts empty.
    var selectedCleanupItemIDs: Set<String> = []
    var selectedUninstallPlanID: String?
    var pendingConfirmation: CleanupConfirmationDraft?
    var pendingExpiredHoldingConfirmation: ExpiredHoldingConfirmationDraft?

    private(set) var isScanning = false
    private(set) var scanProgressText = ""
    var statusMessage: String?
    private(set) var lastUndoableReceiptID: String?

    let quickLook = QuickLookBridge()
    let audioPlayer = FileWorkspaceAudioPlayer()

    private var scanTask: Task<Void, Never>?
    private var activeScanGeneration: UInt64 = 0
    private var didBootstrap = false
    private var hiddenObserver: NotificationObserverToken?

    init(homeDirectory: URL = StillroomPreferences.home) {
        self.homeDirectory = homeDirectory
        self.stateStore = FileWorkspaceStateStore.defaultStore(homeDirectory: homeDirectory)
        self.executor = CleanupExecutor.production(homeDirectory: homeDirectory)
        loadPersistedState()
        loadReceipts()
        let token = NotificationCenter.default.addObserver(
            forName: .stillroomHiddenMediaDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let isHidden = (notification.userInfo?["hidden"] as? Bool) ?? true
            let paths = (notification.userInfo?["paths"] as? [String]) ?? []
            Task { @MainActor [weak self] in
                self?.handleHiddenMediaDidChange(hidden: isHidden, affectedPaths: paths)
            }
        }
        hiddenObserver = NotificationObserverToken(token)
    }

    func handleHiddenMediaDidChange(hidden: Bool, affectedPaths: [String]) {
        if hidden {
            let normalizedSet = Set(affectedPaths.flatMap { path -> [String] in
                let normalized = FileWorkspacePaths.normalize(path)
                let canonical = FileWorkspacePaths.canonicalPath(path)
                return canonical.isEmpty ? [normalized] : [normalized, canonical]
            })
            let clearAllConservatively = normalizedSet.isEmpty

            if clearAllConservatively {
                catalog = .empty
                cleanupReport = .empty
                selectedEntryID = nil
                selectedCleanupItemIDs = []
                pendingConfirmation = nil
                audioPlayer.stop()
                dismissQuickLookIfVisible()
            } else {
                catalog.entries.removeAll { entry in
                    FileWorkspaceProtection.containsHiddenMedia(path: entry.path, hiddenPaths: normalizedSet)
                }
                cleanupReport.duplicateCohorts.removeAll { cohort in
                    cohort.allItems.contains { item in
                        FileWorkspaceProtection.containsHiddenMedia(path: item.path, hiddenPaths: normalizedSet)
                    }
                }
                for (category, items) in cleanupReport.itemsByCategory {
                    cleanupReport.itemsByCategory[category] = items.filter { item in
                        !FileWorkspaceProtection.containsHiddenMedia(path: item.path, hiddenPaths: normalizedSet)
                    }
                }
                cleanupReport.uninstallPlans = cleanupReport.uninstallPlans.compactMap { plan in
                    if FileWorkspaceProtection.containsHiddenMedia(path: plan.appItem.path, hiddenPaths: normalizedSet) {
                        return nil
                    }
                    var updated = plan
                    updated.associatedItems.removeAll { item in
                        FileWorkspaceProtection.containsHiddenMedia(path: item.path, hiddenPaths: normalizedSet)
                    }
                    return updated
                }

                if let selectedID = selectedEntryID,
                   FileWorkspaceProtection.containsHiddenMedia(path: selectedID, hiddenPaths: normalizedSet) {
                    selectedEntryID = nil
                    dismissQuickLookIfVisible()
                }
                if let playing = audioPlayer.playingPath,
                   FileWorkspaceProtection.containsHiddenMedia(path: playing, hiddenPaths: normalizedSet) {
                    audioPlayer.stop()
                }

                // Clear any pending cleanup selection or open confirmation referencing a hidden path or ancestor.
                let validItemIDs = Set(
                    cleanupReport.duplicateCohorts.flatMap(\.duplicates).map(\.id)
                        + cleanupReport.itemsByCategory.values.flatMap { $0.map(\.id) }
                        + cleanupReport.uninstallPlans.flatMap { $0.allItems.map(\.id) }
                )
                selectedCleanupItemIDs.formIntersection(validItemIDs)
                if let draft = pendingConfirmation,
                   draft.requestedItems.contains(where: { FileWorkspaceProtection.containsHiddenMedia(path: $0.path, hiddenPaths: normalizedSet) }) {
                    pendingConfirmation = nil
                    statusMessage = "Pending cleanup was cancelled because a selected item was moved to Hidden."
                }
            }
        }
        if didBootstrap {
            rescan()
        }
    }

    private func dismissQuickLookIfVisible() {
        #if canImport(QuickLookUI)
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.orderOut(nil)
        }
        #endif
    }

    func startIfNeeded() {
        guard !didBootstrap else { return }
        didBootstrap = true
        rescan()
    }

    func rescan() {
        scanTask?.cancel()
        activeScanGeneration &+= 1
        let scanGeneration = activeScanGeneration
        let scopeGeneration = scopeConfigurationGeneration
        isScanning = true
        scanProgressText = "Preparing scan…"
        let currentScopes = scopes
        let includeJunk = includeStorageAndJunk
        let home = homeDirectory

        scanTask = Task { [weak self] in
            guard let self else { return }
            let hiddenState = self.loadHiddenMediaState()
            guard !Task.isCancelled,
                  self.activeScanGeneration == scanGeneration,
                  self.scopeConfigurationGeneration == scopeGeneration else {
                return
            }
            let hiddenPaths: Set<String>
            switch hiddenState {
            case .absent:
                hiddenPaths = []
            case .loaded(let paths):
                hiddenPaths = paths
            case .unreadable(let reason):
                // Fail closed when an existing Stillroom index cannot be opened or read.
                self.catalog = .empty
                self.cleanupReport = .empty
                self.selectedEntryID = nil
                self.selectedCleanupItemIDs = []
                self.selectedUninstallPlanID = nil
                self.pendingConfirmation = nil
                self.audioPlayer.stop()
                self.dismissQuickLookIfVisible()
                self.isScanning = false
                self.scanProgressText = ""
                self.statusMessage = "Files & Clean Up paused: Stillroom's Hidden album index could not be read (\(reason))."
                return
            }
            let runningApps = self.captureRunningApps()
            do {
                let scanJob = Task.detached(priority: .utility) {
                    try await DiskCatalogScanner.scan(
                        scopes: currentScopes,
                        options: DiskCatalogOptions(hiddenFilePaths: hiddenPaths)
                    ) { progress in
                        Task { @MainActor [weak self] in
                            guard let self,
                                  self.activeScanGeneration == scanGeneration,
                                  self.scopeConfigurationGeneration == scopeGeneration else {
                                return
                            }
                            self.scanProgressText = "Scanning \(progress.currentScope) (\(progress.scannedFiles) files)…"
                        }
                    }
                }
                let snapshot = try await withTaskCancellationHandler {
                    try await scanJob.value
                } onCancel: {
                    scanJob.cancel()
                }
                try Task.checkCancellation()
                guard self.activeScanGeneration == scanGeneration,
                      self.scopeConfigurationGeneration == scopeGeneration else {
                    return
                }

                self.scanProgressText = "Analyzing Clean Up categories…"
                let appDirs = currentScopes
                    .filter { $0.isEnabled && ($0.kind == .applications || $0.kind == .userApplications) }
                    .map { URL(fileURLWithPath: $0.rootPath, isDirectory: true) }
                let installedResolver = self.captureInstalledAppResolver()
                let environment = CleanupEnvironment(
                    homeDirectory: home,
                    applicationsDirectories: appDirs.isEmpty ? nil : appDirs,
                    hiddenFilePaths: hiddenPaths,
                    runningApps: runningApps,
                    installedAppResolver: installedResolver,
                    thresholds: .standard,
                    includeStorageAndJunk: includeJunk
                )
                let analyzeJob = Task.detached(priority: .utility) {
                    try await CleanupAnalyzer.analyze(snapshot: snapshot, environment: environment)
                }
                let report = try await withTaskCancellationHandler {
                    try await analyzeJob.value
                } onCancel: {
                    analyzeJob.cancel()
                }
                try Task.checkCancellation()
                guard self.activeScanGeneration == scanGeneration,
                      self.scopeConfigurationGeneration == scopeGeneration else {
                    return
                }

                self.catalog = snapshot
                self.cleanupReport = report
                self.selectedCleanupItemIDs = []
                self.isScanning = false
                self.scanProgressText = ""
                if self.selectedUninstallPlanID == nil
                    || !report.uninstallPlans.contains(where: { $0.id == self.selectedUninstallPlanID }) {
                    self.selectedUninstallPlanID = report.uninstallPlans.first?.id
                }
            } catch is CancellationError {
                if self.activeScanGeneration == scanGeneration {
                    self.isScanning = false
                    self.scanProgressText = ""
                }
            } catch {
                if self.activeScanGeneration == scanGeneration {
                    self.isScanning = false
                    self.scanProgressText = ""
                    self.statusMessage = "Scan stopped: \(error.localizedDescription)"
                }
            }
        }
    }

    func applyExternalScanResult(
        catalog snapshot: DiskCatalogSnapshot,
        report: CleanupAnalysisReport,
        expectedScopeGeneration: UInt64
    ) {
        guard !isScanning,
              pendingConfirmation == nil,
              selectedCleanupItemIDs.isEmpty,
              scopeConfigurationGeneration == expectedScopeGeneration else {
            return
        }
        catalog = snapshot
        cleanupReport = report
        if selectedUninstallPlanID == nil
            || !report.uninstallPlans.contains(where: { $0.id == selectedUninstallPlanID }) {
            selectedUninstallPlanID = report.uninstallPlans.first?.id
        }
    }

    // MARK: - Filtered File Views

    var displayedEntries: [DiskFileEntry] {
        var base: [DiskFileEntry]
        switch selectedSection {
        case .home, .allFiles:
            base = catalog.entries
        case .kind(let kind):
            base = catalog.entries.filter { $0.kind == kind }
        case .downloadsByHost:
            base = catalog.entries.filter { $0.scopeKind == .downloads || $0.whereFromHost != nil }
        case .downloadHost(let hostKey):
            base = catalog.entries.filter {
                let isDownload = $0.scopeKind == .downloads || $0.whereFromHost != nil
                guard isDownload else { return false }
                if hostKey == "__direct__" { return $0.whereFromHost == nil }
                return $0.whereFromHost == hostKey
            }
        case .pinnedFolder(let folderPath):
            base = catalog.entries.filter { FileWorkspacePaths.isPath($0.path, inside: folderPath) }
        case .savedQuery(let id):
            if let saved = savedQueries.first(where: { $0.id == id }) {
                var query = FileWorkspaceSearch.parse(saved.queryText)
                if let kind = saved.kindFilter { query.kinds.insert(kind) }
                query.scopeID = saved.scopeID
                base = FileWorkspaceSearch.filter(entries: catalog.entries, query: query, sort: sort)
            } else {
                base = []
            }
        case .cleanup, .receipts:
            base = []
        }

        if !parsedQuery.isEmpty {
            return FileWorkspaceSearch.filter(entries: base, query: parsedQuery, sort: sort)
        }
        return FileWorkspaceSearch.sorted(base, by: sort)
    }

    var selectedEntry: DiskFileEntry? {
        guard let selectedEntryID else { return nil }
        return catalog.entries.first { $0.id == selectedEntryID }
    }

    func quickSearchMatches(queryText: String, limit: Int = 25) -> (query: FileWorkspaceQuery, entries: [DiskFileEntry]) {
        let query = FileWorkspaceSearch.parse(queryText)
        let matches = query.isEmpty
            ? Array(FileWorkspaceSearch.sorted(catalog.entries, by: .newestFirst).prefix(limit))
            : Array(FileWorkspaceSearch.filter(entries: catalog.entries, query: query, sort: .newestFirst).prefix(limit))
        return (query, matches)
    }

    // MARK: - Scopes & Fixture Selection

    func toggleScope(_ scopeID: String) {
        guard let index = scopes.firstIndex(where: { $0.id == scopeID }) else { return }
        scopes[index].isEnabled.toggle()
        invalidateForScopeChange()
        persistState()
        rescan()
    }

    func setIncludeStorageAndJunk(_ enabled: Bool) {
        guard includeStorageAndJunk != enabled else { return }
        includeStorageAndJunk = enabled
        invalidateForScopeChange()
        persistState()
        rescan()
    }

    func addCustomFolderScope() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Folder"
        panel.message = "Choose a folder or fixture directory to include in Files & Clean Up."
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor [weak self] in
                self?.registerCustomScope(url: url, exclusive: false)
            }
        }
    }

    func switchToSingleCustomFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Scan Folder Only"
        panel.message = "Focus Files & Clean Up exclusively on this folder (useful for fixtures or external folders)."
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor [weak self] in
                self?.registerCustomScope(url: url, exclusive: true)
            }
        }
    }

    func registerCustomScope(url: URL, exclusive: Bool) {
        var config = FileWorkspaceScopeConfiguration(scopes: scopes, includeStorageAndJunk: includeStorageAndJunk)
        config.registerCustomScope(url: url, exclusive: exclusive)
        scopes = config.scopes
        includeStorageAndJunk = config.includeStorageAndJunk
        invalidateForScopeChange()
        persistState()
        rescan()
    }

    func removeCustomScope(_ scopeID: String) {
        guard let index = scopes.firstIndex(where: { $0.id == scopeID && $0.isCustom }) else { return }
        scopes.remove(at: index)
        invalidateForScopeChange()
        persistState()
        rescan()
    }

    func restoreDefaultScopes() {
        for index in scopes.indices {
            scopes[index].isEnabled = !scopes[index].isCustom
        }
        includeStorageAndJunk = true
        invalidateForScopeChange()
        persistState()
        rescan()
    }

    private func invalidateForScopeChange() {
        scopeConfigurationGeneration &+= 1
        activeScanGeneration &+= 1
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
        scanProgressText = ""

        let hadPendingConfirmation = pendingConfirmation != nil
        pendingConfirmation = nil
        selectedCleanupItemIDs = []
        selectedEntryID = nil
        selectedUninstallPlanID = nil
        catalog = .empty
        cleanupReport = .empty
        audioPlayer.stop()
        dismissQuickLookIfVisible()

        if hadPendingConfirmation {
            statusMessage = "Pending cleanup was cancelled because scan scopes changed."
        }

        NotificationCenter.default.post(name: .stillroomFileWorkspaceScopesDidChange, object: self)
    }

    // MARK: - Pin Folders & Saved Searches

    func pinSelectedEntryFolder() {
        if let entry = selectedEntry {
            togglePinFolder(path: entry.parentDirectory)
            return
        }
        if case .pinnedFolder(let path) = selectedSection {
            togglePinFolder(path: path)
            return
        }
        chooseFolderToPin()
    }

    func chooseFolderToPin() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Pin Folder"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor [weak self] in
                self?.togglePinFolder(path: url.path)
            }
        }
    }

    func togglePinFolder(path: String) {
        let normalized = FileWorkspacePaths.normalize(path)
        if let index = pinnedFolders.firstIndex(where: { $0.path == normalized }) {
            let removed = pinnedFolders.remove(at: index)
            if case .pinnedFolder(let current) = selectedSection, current == removed.path {
                selectedSection = .home
            }
            statusMessage = "Unpinned \(removed.displayName)."
        } else {
            let folder = PinnedFolder(path: normalized)
            pinnedFolders.append(folder)
            statusMessage = "Pinned \(folder.displayName)."
        }
        persistState()
    }

    func isFolderPinned(_ path: String) -> Bool {
        let normalized = FileWorkspacePaths.normalize(path)
        return pinnedFolders.contains { $0.path == normalized }
    }

    func saveCurrentSearch(name: String? = nil) {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let kindFilter: DiskFileKind?
        if case .kind(let kind) = selectedSection {
            kindFilter = kind
        } else {
            kindFilter = nil
        }
        let title = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = FileWorkspaceSavedQuery(
            name: (title?.isEmpty == false ? title! : trimmed),
            queryText: trimmed,
            kindFilter: kindFilter
        )
        savedQueries.insert(saved, at: 0)
        persistState()
        statusMessage = "Saved query \"\(saved.name)\"."
    }

    func deleteSavedQuery(_ id: String) {
        savedQueries.removeAll { $0.id == id }
        if case .savedQuery(let current) = selectedSection, current == id {
            selectedSection = .allFiles
        }
        persistState()
    }

    // MARK: - File Actions & Inspector Shortcuts

    func openEntry(_ entry: DiskFileEntry) {
        NSWorkspace.shared.open(URL(fileURLWithPath: entry.path))
    }

    func revealInFinder(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func quickLookSelected() {
        guard let entry = selectedEntry else { return }
        quickLook.present([URL(fileURLWithPath: entry.path)])
    }

    func copyTextFromSelected() {
        guard let entry = selectedEntry else { return }
        statusMessage = "Reading text from \(entry.name)…"
        Task { [weak self] in
            let text = await FileWorkspacePreviewLoader.extractText(from: entry)
            guard let self else { return }
            if let text, !text.isEmpty {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                self.statusMessage = "Copied text from \(entry.name)."
            } else {
                self.statusMessage = "No readable text found in \(entry.name)."
            }
        }
    }

    // MARK: - Explicit Opt-In Clean Up Confirmation & Undo

    func toggleSelection(for item: CleanupItem) {
        guard item.isEligible else { return }
        if selectedCleanupItemIDs.contains(item.id) {
            selectedCleanupItemIDs.remove(item.id)
        } else {
            selectedCleanupItemIDs.insert(item.id)
        }
    }

    func selectAllEligible(in category: CleanupCategory) {
        for item in cleanupReport.items(for: category) where item.isEligible {
            selectedCleanupItemIDs.insert(item.id)
        }
    }

    func clearSelection(in category: CleanupCategory) {
        let ids = Set(cleanupReport.items(for: category).map(\.id))
        selectedCleanupItemIDs.subtract(ids)
    }

    func selectedItems(in category: CleanupCategory) -> [CleanupItem] {
        cleanupReport.items(for: category).filter { selectedCleanupItemIDs.contains($0.id) && $0.isEligible }
    }

    func canTrashUserFile(_ entry: DiskFileEntry) -> Bool {
        guard !entry.isAppBundle, !entry.isOSProtected else { return false }
        guard let scope = scopes.first(where: { $0.id == entry.scopeID && $0.isEnabled }) else {
            return false
        }
        return FileWorkspacePaths.isPath(entry.path, inside: scope.rootPath)
    }

    func prepareTrashConfirmation(for entry: DiskFileEntry) {
        guard canTrashUserFile(entry),
              let scope = scopes.first(where: { $0.id == entry.scopeID && $0.isEnabled }) else {
            statusMessage = "Only eligible user files inside an enabled scan scope can be moved to Trash here."
            return
        }
        let item = CleanupItem(
            id: "manual-trash:\(entry.path)",
            category: .manualTrash,
            path: entry.path,
            displayName: entry.name,
            byteSize: entry.byteSize,
            modifiedAt: entry.modifiedAt,
            reason: "Selected from Files view",
            disposition: .trash,
            ownerBundleIdentifier: entry.bundleIdentifier,
            ownerAppName: nil,
            isDirectory: entry.isPackage,
            approvedRootPath: scope.rootPath
        )
        let context = makeLiveValidationContext(selectedItems: [item], duplicateKeepersByCohortID: [:])
        let validations = CleanupSafetyValidator.validateAll(items: [item], context: context)
        pendingConfirmation = CleanupConfirmationDraft(
            category: .manualTrash,
            title: "Move \(entry.name) to Trash",
            requestedItems: [item],
            validations: validations,
            duplicateKeepersByCohortID: [:],
            uninstallPlan: nil,
            scopeConfigurationGeneration: scopeConfigurationGeneration
        )
    }

    func prepareConfirmation(for category: CleanupCategory) {
        let chosen = selectedItems(in: category)
        guard !chosen.isEmpty else { return }
        let keepers = Dictionary(uniqueKeysWithValues: cleanupReport.duplicateCohorts.map { ($0.id, $0.keeper) })
        let context = makeLiveValidationContext(
            selectedItems: chosen,
            duplicateKeepersByCohortID: keepers
        )
        let validations = CleanupSafetyValidator.validateAll(items: chosen, context: context)
        pendingConfirmation = CleanupConfirmationDraft(
            category: category,
            title: "Clean Up \(category.title)",
            requestedItems: chosen,
            validations: validations,
            duplicateKeepersByCohortID: keepers,
            uninstallPlan: nil,
            scopeConfigurationGeneration: scopeConfigurationGeneration
        )
    }

    func prepareUninstallConfirmation(for plan: AppUninstallPlan, selectedItemIDs: Set<String>) {
        let chosen = plan.allItems.filter { selectedItemIDs.contains($0.id) && $0.isEligible }
        guard !chosen.isEmpty else { return }
        let context = makeLiveValidationContext(
            selectedItems: chosen,
            duplicateKeepersByCohortID: [:],
            uninstallPlan: plan
        )
        let validations = CleanupSafetyValidator.validateAll(items: chosen, context: context)
        pendingConfirmation = CleanupConfirmationDraft(
            category: .appUninstall,
            title: "Uninstall \(plan.appName)",
            requestedItems: chosen,
            validations: validations,
            duplicateKeepersByCohortID: [:],
            uninstallPlan: plan,
            scopeConfigurationGeneration: scopeConfigurationGeneration
        )
    }

    func confirmPendingCleanup() {
        guard let draft = pendingConfirmation else { return }
        pendingConfirmation = nil
        guard draft.scopeConfigurationGeneration == scopeConfigurationGeneration else {
            statusMessage = "Pending cleanup was cancelled because scan scopes changed. Review updated results before confirming."
            return
        }
        let context = makeLiveValidationContext(
            selectedItems: draft.allowedItems,
            duplicateKeepersByCohortID: draft.duplicateKeepersByCohortID,
            uninstallPlan: draft.uninstallPlan
        )
        do {
            let receipt = try executor.executeConfirmed(
                items: draft.allowedItems,
                category: draft.category,
                title: draft.title,
                context: context
            )
            loadReceipts()
            lastUndoableReceiptID = receipt.restorableCount > 0 ? receipt.id : nil
            let moved = receipt.movedCount
            let blocked = receipt.items.filter { $0.status == .blocked }.count
            let bytes = Format.bytes(receipt.movedBytes)
            if blocked > 0 {
                statusMessage = "Moved \(moved) item(s) (\(bytes)); \(blocked) skipped by live safety checks."
            } else {
                statusMessage = "Moved \(moved) item(s) (\(bytes)). Reversible from Receipts & Holding."
            }
            selectedCleanupItemIDs = []
            rescan()
        } catch {
            statusMessage = "Cleanup failed: \(error.localizedDescription)"
        }
    }

    func restoreReceipt(_ receiptID: String, itemIDs: Set<String>? = nil) {
        do {
            let outcome = try executor.restore(
                receiptID: receiptID,
                itemIDs: itemIDs,
                conflictPolicy: .allocateUniqueName
            )
            loadReceipts()
            let totalRestored = outcome.restoredCount + outcome.renamedCount
            if outcome.renamedCount > 0 {
                statusMessage = "Restored \(totalRestored) item(s) (\(outcome.renamedCount) renamed to avoid overwriting)."
            } else if totalRestored > 0 {
                statusMessage = "Put back \(totalRestored) item(s) to original location."
            } else if outcome.failedCount > 0 {
                statusMessage = "Could not restore \(outcome.failedCount) item(s) (missing from Trash or Holding)."
            } else {
                statusMessage = "Items were already restored."
            }
            if lastUndoableReceiptID == receiptID, outcome.receipt.restorableCount == 0 {
                lastUndoableReceiptID = nil
            }
            rescan()
        } catch {
            statusMessage = "Restore failed: \(error.localizedDescription)"
        }
    }

    func undoLastCleanup() {
        guard let receiptID = lastUndoableReceiptID else { return }
        restoreReceipt(receiptID)
    }

    var restorableReceiptItemCount: Int {
        receipts.reduce(0) { $0 + $1.restorableCount }
    }

    var expiredHoldingEntries: [(receipt: CleanupReceipt, item: CleanupReceiptItem)] {
        executor.expiredHoldingItems(in: receipts)
    }

    func prepareExpiredHoldingTrashConfirmation(receiptID: String? = nil, itemIDs: Set<String>? = nil) {
        let expired = expiredHoldingEntries.filter { pair in
            if let receiptID, pair.receipt.id != receiptID { return false }
            if let itemIDs, !itemIDs.contains(pair.item.id) { return false }
            return true
        }
        guard !expired.isEmpty else { return }
        var grouped: [String: [CleanupReceiptItem]] = [:]
        for pair in expired {
            grouped[pair.receipt.id, default: []].append(pair.item)
        }
        pendingExpiredHoldingConfirmation = ExpiredHoldingConfirmationDraft(itemsByReceiptID: grouped)
    }

    func confirmMoveExpiredHoldingToTrash() {
        guard let draft = pendingExpiredHoldingConfirmation else { return }
        pendingExpiredHoldingConfirmation = nil
        var movedCount = 0
        do {
            for (receiptID, items) in draft.itemsByReceiptID {
                let updated = try executor.moveExpiredHoldingItemsToTrash(
                    receiptID: receiptID,
                    itemIDs: Set(items.map(\.id))
                )
                movedCount += updated.items.filter { items.map(\.id).contains($0.id) && $0.disposition == .trash }.count
            }
            loadReceipts()
            statusMessage = "Moved \(movedCount) expired held item(s) to Trash. Put Back remains available while in Trash."
        } catch {
            loadReceipts()
            statusMessage = "Moving expired held items failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Live Safety & Persistence

    private func makeLiveValidationContext(
        selectedItems: [CleanupItem],
        duplicateKeepersByCohortID: [String: CleanupItem],
        uninstallPlan: AppUninstallPlan? = nil
    ) -> CleanupValidationContext {
        let enabledRoots = scopes.filter(\.isEnabled).map(\.rootPath)
        let scopePolicy = CleanupAuthorizedScopePolicy.forLiveConfiguration(
            homeDirectory: homeDirectory,
            scopes: scopes,
            includeStorageAndJunk: includeStorageAndJunk,
            uninstallPlan: uninstallPlan
        )
        let hiddenState = loadHiddenMediaState()
        let hiddenPaths: Set<String>
        let hiddenUnavailable: Bool
        switch hiddenState {
        case .absent:
            hiddenPaths = []
            hiddenUnavailable = false
        case .loaded(let paths):
            hiddenPaths = paths
            hiddenUnavailable = false
        case .unreadable:
            hiddenPaths = []
            hiddenUnavailable = true
        }
        return CleanupValidationContext(
            homeDirectory: homeDirectory,
            approvedRoots: Array(Set(enabledRoots)),
            authorizedScopePolicy: scopePolicy,
            hiddenFilePaths: hiddenPaths,
            hiddenIndexUnavailable: hiddenUnavailable,
            runningApps: captureRunningApps(),
            installedAppResolver: captureInstalledAppResolver(),
            duplicateKeepersByCohortID: duplicateKeepersByCohortID,
            selectedItemPaths: Set(selectedItems.map(\.path)),
            verifyModificationDrift: true
        )
    }

    private func captureInstalledAppResolver() -> InstalledAppResolver {
        let appDirs = scopes
            .filter { $0.isEnabled && ($0.kind == .applications || $0.kind == .userApplications) }
            .map { URL(fileURLWithPath: $0.rootPath, isDirectory: true) }
        let directoryResolver = InstalledAppResolver.scanning(
            directories: appDirs.isEmpty
                ? [URL(fileURLWithPath: "/Applications", isDirectory: true), homeDirectory.appendingPathComponent("Applications", isDirectory: true)]
                : appDirs,
            useLaunchServices: true
        )
        return InstalledAppResolver(isReliable: true) { bundleID in
            if directoryResolver.isBundleInstalled(bundleID) { return true }
            let urls = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID)
            for url in urls {
                let path = FileWorkspacePaths.normalize(url.path)
                if path.contains("/.Trash/") || path.contains("/Stillroom/Holding/") { continue }
                if FileManager.default.fileExists(atPath: path) {
                    return true
                }
            }
            return false
        }
    }

    private func loadHiddenMediaState() -> HiddenMediaLoadResult {
        HiddenMediaIndexReader.loadHiddenPaths(homeDirectory: homeDirectory)
    }

    private func captureRunningApps() -> RunningAppSnapshot {
        var bundleIDs: Set<String> = []
        var execPaths: Set<String> = []
        var namesByBundleID: [String: String] = [:]
        var names: Set<String> = []

        for app in NSWorkspace.shared.runningApplications {
            if let bid = app.bundleIdentifier, !bid.isEmpty {
                bundleIDs.insert(bid)
                if let name = app.localizedName, !name.isEmpty {
                    namesByBundleID[bid] = name
                }
            }
            if let name = app.localizedName, !name.isEmpty {
                names.insert(name)
            }
            if let url = app.bundleURL {
                execPaths.insert(url.path)
            }
            if let execURL = app.executableURL {
                execPaths.insert(execURL.path)
            }
        }
        return RunningAppSnapshot(
            bundleIdentifiers: bundleIDs,
            executablePaths: execPaths,
            appNamesByBundleID: namesByBundleID,
            appNames: names
        )
    }

    private func loadPersistedState() {
        let persisted = stateStore.load()
        let restored = FileWorkspaceScopeConfiguration.restored(from: persisted, homeDirectory: homeDirectory)
        scopes = restored.scopes
        includeStorageAndJunk = restored.includeStorageAndJunk
        savedQueries = persisted.savedQueries
        pinnedFolders = persisted.pinnedFolders
    }

    private func persistState() {
        let config = FileWorkspaceScopeConfiguration(scopes: scopes, includeStorageAndJunk: includeStorageAndJunk)
        let state = config.persistedState(savedQueries: savedQueries, pinnedFolders: pinnedFolders)
        try? stateStore.save(state)
    }

    private func loadReceipts() {
        receipts = (try? CleanupReceiptStore.defaultStore(homeDirectory: homeDirectory).loadAll()) ?? []
    }
}
