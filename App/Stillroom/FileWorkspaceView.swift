import AppKit
import PhotoIndex
import SwiftUI

struct FileWorkspaceView: View {
    @Bindable var controller: FileWorkspaceController
    @State private var showSaveQueryPopover = false
    @State private var saveQueryName = ""

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 224, ideal: 248, max: 300)
        } detail: {
            VStack(spacing: 0) {
                if let banner = controller.statusMessage {
                    statusBanner(banner)
                }
                if !controller.parsedQuery.interpretations.isEmpty {
                    queryInterpretationBar
                }
                HStack(spacing: 0) {
                    mainDetail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if controller.inspectorVisible, showsInspector {
                        Divider()
                        FileWorkspaceInspectorView(controller: controller)
                            .frame(width: 300)
                    }
                }
                if controller.audioPlayer.playingPath != nil {
                    Divider()
                    audioPlayerBar
                }
            }
            .background(Palette.canvasColor)
            .toolbar { toolbarContent }
            .navigationTitle("Files & Clean Up")
        }
        .background {
            QuickLookHost(bridge: controller.quickLook)
                .frame(width: 0, height: 0)
        }
        .sheet(item: $controller.pendingConfirmation) { draft in
            CleanupConfirmationSheet(draft: draft) {
                controller.confirmPendingCleanup()
            } onCancel: {
                controller.pendingConfirmation = nil
            }
        }
        .sheet(item: $controller.pendingExpiredHoldingConfirmation) { draft in
            ExpiredHoldingTrashConfirmationSheet(draft: draft) {
                controller.confirmMoveExpiredHoldingToTrash()
            } onCancel: {
                controller.pendingExpiredHoldingConfirmation = nil
            }
        }
        .task {
            controller.startIfNeeded()
        }
        .onKeyPress(.space) {
            if controller.selectedEntry != nil {
                controller.quickLookSelected()
                return .handled
            }
            return .ignored
        }
    }

    private var showsInspector: Bool {
        switch controller.selectedSection {
        case .allFiles, .kind, .downloadsByHost, .downloadHost, .pinnedFolder, .savedQuery:
            return true
        case .home, .cleanup, .receipts:
            return false
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: Binding<FileWorkspaceSection?>(
            get: { controller.selectedSection },
            set: { if let value = $0 { controller.selectedSection = value } }
        )) {
            Section("Files") {
                sidebarRow("Home Overview", symbol: "house", tag: .home, trailing: Format.bytes(controller.catalog.totalBytes))
                sidebarRow("All Files", symbol: "doc.on.doc", tag: .allFiles, trailing: Format.count(controller.catalog.entries.count))
                sidebarRow("Downloaded From", symbol: "arrow.down.circle", tag: .downloadsByHost, trailing: Format.count(controller.catalog.downloadHostGroups.count))
            }

            Section("Kinds") {
                ForEach(controller.catalog.kindSummaries) { summary in
                    sidebarRow(
                        summary.kind.title,
                        symbol: summary.kind.symbolName,
                        tag: .kind(summary.kind),
                        trailing: summary.count > 0 ? Format.bytes(summary.totalBytes) : "0"
                    )
                }
            }

            Section("Pinned Folders") {
                if controller.pinnedFolders.isEmpty {
                    Button {
                        controller.chooseFolderToPin()
                    } label: {
                        Label("Pin Folder…", systemImage: "pin")
                            .foregroundStyle(Palette.secondaryColor)
                    }
                    .buttonStyle(.plain)
                } else {
                    ForEach(controller.pinnedFolders) { folder in
                        sidebarRow(folder.displayName, symbol: "pin.fill", tag: .pinnedFolder(folder.path), trailing: nil)
                            .contextMenu {
                                Button("Reveal in Finder") { controller.revealInFinder(folder.path) }
                                Button("Unpin") { controller.togglePinFolder(path: folder.path) }
                            }
                    }
                }
            }

            if !controller.savedQueries.isEmpty {
                Section("Saved Searches") {
                    ForEach(controller.savedQueries) { saved in
                        sidebarRow(saved.name, symbol: "magnifyingglass.circle", tag: .savedQuery(saved.id), trailing: nil)
                            .contextMenu {
                                Button("Remove Saved Search") { controller.deleteSavedQuery(saved.id) }
                            }
                    }
                }
            }

            Section("Clean Up") {
                ForEach(CleanupCategory.allCases.filter { !$0.isStorageJunkCategory && $0 != .appUninstall && $0 != .manualTrash }) { category in
                    let bytes = controller.cleanupReport.reclaimableBytes(for: category)
                    sidebarRow(
                        category.title,
                        symbol: category.symbolName,
                        tag: .cleanup(category),
                        trailing: bytes > 0 ? Format.bytes(bytes) : nil
                    )
                }
            }

            Section("Storage & Junk") {
                ForEach(CleanupCategory.allCases.filter(\.isStorageJunkCategory)) { category in
                    let bytes = controller.cleanupReport.reclaimableBytes(for: category)
                    sidebarRow(
                        category.title,
                        symbol: category.symbolName,
                        tag: .cleanup(category),
                        trailing: bytes > 0 ? Format.bytes(bytes) : nil
                    )
                }
                sidebarRow(
                    CleanupCategory.appUninstall.title,
                    symbol: CleanupCategory.appUninstall.symbolName,
                    tag: .cleanup(.appUninstall),
                    trailing: controller.cleanupReport.uninstallPlans.isEmpty ? nil : Format.count(controller.cleanupReport.uninstallPlans.count)
                )
            }

            Section("Safety & Undo") {
                sidebarRow(
                    "Receipts & Holding",
                    symbol: "arrow.uturn.backward.circle",
                    tag: .receipts,
                    trailing: controller.restorableReceiptItemCount > 0 ? Format.count(controller.restorableReceiptItemCount) : nil
                )
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Palette.sidebarColor)
    }

    private func sidebarRow(_ title: String, symbol: String, tag: FileWorkspaceSection, trailing: String?) -> some View {
        HStack {
            Label(title, systemImage: symbol)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let trailing {
                Text(trailing)
                    .font(StillroomFont.caption)
                    .foregroundStyle(Palette.secondaryColor)
            }
        }
        .tag(tag)
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Menu {
                Section("Scan Scopes") {
                    ForEach(controller.scopes) { scope in
                        Toggle(scope.displayName, isOn: Binding(
                            get: { scope.isEnabled },
                            set: { _ in controller.toggleScope(scope.id) }
                        ))
                    }
                    Toggle("Storage & Junk (~/Library)", isOn: Binding(
                        get: { controller.includeStorageAndJunk },
                        set: { value in
                            controller.includeStorageAndJunk = value
                            controller.rescan()
                        }
                    ))
                }
                Divider()
                Button("Add Folder…") { controller.addCustomFolderScope() }
                Button("Scan Single Folder / Fixture Only…") { controller.switchToSingleCustomFolder() }
                Button("Reset to Default Home Scopes") { controller.restoreDefaultScopes() }
            } label: {
                Label("Scopes", systemImage: "folder.badge.gearshape")
            }
            .help("Choose which folders or fixture directories to scan")
        }

        ToolbarItemGroup(placement: .primaryAction) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Palette.secondaryColor)
                TextField("Search files (e.g. videos over 50 MB, pdfs from last month)…", text: $controller.searchText)
                    .textFieldStyle(.plain)
                    .frame(minWidth: 220, idealWidth: 290)
                if !controller.searchText.isEmpty {
                    Button {
                        saveQueryName = controller.searchText
                        showSaveQueryPopover = true
                    } label: {
                        Image(systemName: "bookmark.fill")
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut("s", modifiers: [.command])
                    .help("Save this search (⌘S)")
                    .popover(isPresented: $showSaveQueryPopover) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Save Search")
                                .font(StillroomFont.section)
                            TextField("Name", text: $saveQueryName)
                                .frame(width: 220)
                            HStack {
                                Spacer()
                                Button("Cancel") { showSaveQueryPopover = false }
                                Button("Save") {
                                    controller.saveCurrentSearch(name: saveQueryName)
                                    showSaveQueryPopover = false
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                        .padding(14)
                    }

                    Button {
                        controller.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Palette.secondaryColor)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Palette.raisedColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Palette.borderColor, lineWidth: 1))

            Picker("Sort", selection: $controller.sort) {
                ForEach(FileWorkspaceSort.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.menu)
            .frame(width: 128)

            Button {
                controller.pinSelectedEntryFolder()
            } label: {
                Image(systemName: "pin")
            }
            .keyboardShortcut("t", modifiers: [.control, .command])
            .help("Pin selected folder (⌃⌘T)")

            Button {
                controller.rescan()
            } label: {
                if controller.isScanning {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .keyboardShortcut("r", modifiers: [.command])
            .help("Rescan selected scopes (⌘R)")

            if controller.lastUndoableReceiptID != nil {
                Button {
                    controller.undoLastCleanup()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .keyboardShortcut("z", modifiers: [.command])
                .help("Put Back last moved items (⌘Z)")
            }

            Button {
                controller.inspectorVisible.toggle()
            } label: {
                Image(systemName: "sidebar.right")
            }
            .keyboardShortcut("i", modifiers: [.command])
            .help("Toggle Inspector (⌘I)")
        }
    }

    // MARK: - Detail Views

    @ViewBuilder
    private var mainDetail: some View {
        switch controller.selectedSection {
        case .home:
            homeOverview
        case .allFiles, .kind, .pinnedFolder, .savedQuery:
            fileBrowserList(entries: controller.displayedEntries)
        case .downloadsByHost:
            downloadsGroupedView
        case .downloadHost:
            fileBrowserList(entries: controller.displayedEntries)
        case .cleanup(let category):
            if category == .duplicates {
                duplicatesCleanupView
            } else if category == .appUninstall {
                appUninstallerView
            } else {
                standardCleanupView(category: category)
            }
        case .receipts:
            receiptsAndHoldingView
        }
    }

    private var homeOverview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Your Mac Files")
                            .font(StillroomFont.title)
                        Text(homeSummarySentence)
                            .font(StillroomFont.control)
                            .foregroundStyle(Palette.secondaryColor)
                    }
                    Spacer()
                    if controller.isScanning {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(controller.scanProgressText)
                                .font(StillroomFont.caption)
                                .foregroundStyle(Palette.secondaryColor)
                        }
                    }
                }

                // Kind breakdown cards
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 12)], spacing: 12) {
                    ForEach(controller.catalog.kindSummaries) { summary in
                        Button {
                            controller.selectedSection = .kind(summary.kind)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Image(systemName: summary.kind.symbolName)
                                        .foregroundStyle(Palette.accentColor)
                                    Text(summary.kind.title)
                                        .font(StillroomFont.controlMedium)
                                    Spacer()
                                }
                                Text(Format.bytes(summary.totalBytes))
                                    .font(.system(size: 18, weight: .semibold))
                                Text(Format.countPhrase(summary.count, singular: "item", plural: "items"))
                                    .font(StillroomFont.caption)
                                    .foregroundStyle(Palette.secondaryColor)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Palette.raisedColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Palette.borderColor, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Clean Up summary
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Reclaimable Space")
                            .font(StillroomFont.section)
                        Spacer()
                        Text(Format.bytes(controller.cleanupReport.totalReclaimableBytes))
                            .font(StillroomFont.controlMedium)
                            .foregroundStyle(Palette.accentColor)
                    }
                    Text("Nothing is removed automatically. Every item requires explicit selection and confirmation, moves to Trash or 30-Day Holding, and writes a local Undo receipt.")
                        .font(StillroomFont.caption)
                        .foregroundStyle(Palette.secondaryColor)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10)], spacing: 10) {
                        ForEach(CleanupCategory.allCases.filter { $0 != .appUninstall && $0 != .manualTrash }) { category in
                            let items = controller.cleanupReport.items(for: category).filter(\.isEligible)
                            let bytes = controller.cleanupReport.reclaimableBytes(for: category)
                            Button {
                                controller.selectedSection = .cleanup(category)
                            } label: {
                                HStack {
                                    Image(systemName: category.symbolName)
                                        .frame(width: 22)
                                        .foregroundStyle(Palette.accentColor)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(category.title)
                                            .font(StillroomFont.controlMedium)
                                        Text("\(Format.count(items.count)) eligible · \(Format.bytes(bytes))")
                                            .font(StillroomFont.caption)
                                            .foregroundStyle(Palette.secondaryColor)
                                    }
                                    Spacer()
                                }
                                .padding(10)
                                .background(Palette.raisedColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Palette.borderColor, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if controller.catalog.skippedHiddenCount > 0 || controller.catalog.skippedProtectedCount > 0 {
                    Text("Protected during scan: \(controller.catalog.skippedHiddenCount) Hidden media item(s), \(controller.catalog.skippedProtectedCount) Photos library or package item(s), \(controller.catalog.skippedSymlinkCount) symlink(s).")
                        .font(StillroomFont.caption)
                        .foregroundStyle(Palette.secondaryColor)
                }
            }
            .padding(20)
        }
    }

    private var homeSummarySentence: String {
        let count = Format.countPhrase(controller.catalog.entries.count, singular: "file", plural: "files")
        let size = Format.bytes(controller.catalog.totalBytes)
        let reclaimable = Format.bytes(controller.cleanupReport.totalReclaimableBytes)
        return "\(count) totaling \(size) across enabled scopes. Up to \(reclaimable) reviewable in Clean Up."
    }

    private func fileBrowserList(entries: [DiskFileEntry]) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(Format.countPhrase(entries.count, singular: "item", plural: "items")) · \(Format.bytes(entries.reduce(0) { $0 + $1.byteSize }))")
                    .font(StillroomFont.caption)
                    .foregroundStyle(Palette.secondaryColor)
                Spacer()
                if let selected = controller.selectedEntry {
                    Button("Quick Look") { controller.quickLookSelected() }
                        .controlSize(.small)
                    Button("Reveal") { controller.revealInFinder(selected.path) }
                        .controlSize(.small)
                    if controller.canTrashUserFile(selected) {
                        Button("Move to Trash…") {
                            controller.prepareTrashConfirmation(for: selected)
                        }
                        .controlSize(.small)
                        .keyboardShortcut(.delete, modifiers: [.command])
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            Divider()

            if entries.isEmpty {
                ContentUnavailableView(
                    controller.isScanning ? "Scanning Files…" : "No Matching Files",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text(controller.isScanning ? controller.scanProgressText : "Adjust your search or scan scopes.")
                )
            } else {
                List(entries, selection: $controller.selectedEntryID) { entry in
                    FileEntryRow(
                        entry: entry,
                        isPlayingAudio: controller.audioPlayer.playingPath == entry.path && controller.audioPlayer.isPlaying,
                        onPlayAudio: { controller.audioPlayer.togglePlay(entry: entry) }
                    )
                    .tag(entry.id)
                    .contextMenu {
                        Button("Open") { controller.openEntry(entry) }
                        Button("Quick Look") {
                            controller.selectedEntryID = entry.id
                            controller.quickLookSelected()
                        }
                        if entry.kind == .music {
                            Button("Play / Pause Audio") { controller.audioPlayer.togglePlay(entry: entry) }
                        }
                        if entry.kind == .images || entry.fileExtension.lowercased() == "pdf" {
                            Button("Copy Text") {
                                controller.selectedEntryID = entry.id
                                controller.copyTextFromSelected()
                            }
                        }
                        Divider()
                        Button("Reveal in Finder") { controller.revealInFinder(entry.path) }
                        Button(controller.isFolderPinned(entry.parentDirectory) ? "Unpin Parent Folder" : "Pin Parent Folder") {
                            controller.togglePinFolder(path: entry.parentDirectory)
                        }
                        if controller.canTrashUserFile(entry) {
                            Divider()
                            Button("Move to Trash…", role: .destructive) {
                                controller.prepareTrashConfirmation(for: entry)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private var downloadsGroupedView: some View {
        let groups = controller.catalog.downloadHostGroups
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Downloaded From")
                    .font(StillroomFont.title)
                Text("Downloads grouped by safe origin host from macOS download metadata (`kMDItemWhereFroms`).")
                    .font(StillroomFont.caption)
                    .foregroundStyle(Palette.secondaryColor)

                if groups.isEmpty {
                    ContentUnavailableView("No Downloads Found", systemImage: "arrow.down.circle")
                } else {
                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Image(systemName: group.host.isEmpty ? "tray" : "globe")
                                    .foregroundStyle(Palette.accentColor)
                                Text(group.displayName)
                                    .font(StillroomFont.section)
                                Spacer()
                                Text("\(Format.countPhrase(group.count, singular: "file", plural: "files")) · \(Format.bytes(group.totalBytes))")
                                    .font(StillroomFont.caption)
                                    .foregroundStyle(Palette.secondaryColor)
                                Button("Show All") {
                                    controller.selectedSection = .downloadHost(group.id)
                                }
                                .controlSize(.small)
                            }
                            ForEach(group.entries.prefix(5)) { entry in
                                HStack {
                                    Text(entry.name).lineLimit(1)
                                    Spacer()
                                    Text(Format.bytes(entry.byteSize))
                                        .font(StillroomFont.caption)
                                        .foregroundStyle(Palette.secondaryColor)
                                    Button("Reveal") { controller.revealInFinder(entry.path) }
                                        .buttonStyle(.link)
                                        .font(StillroomFont.caption)
                                }
                                .padding(.vertical, 2)
                            }
                        }
                        .padding(12)
                        .background(Palette.raisedColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Palette.borderColor, lineWidth: 1))
                    }
                }
            }
            .padding(20)
        }
    }

    // MARK: - Clean Up Views

    private var duplicatesCleanupView: some View {
        let cohorts = controller.cleanupReport.duplicateCohorts
        let selected = controller.selectedItems(in: .duplicates)
        return VStack(spacing: 0) {
            cleanupHeader(
                category: .duplicates,
                eligibleCount: cohorts.flatMap(\.duplicates).filter(\.isEligible).count,
                reclaimableBytes: controller.cleanupReport.reclaimableBytes(for: .duplicates),
                selectedCount: selected.count,
                selectedBytes: selected.reduce(0) { $0 + $1.byteSize }
            )
            Divider()
            if cohorts.isEmpty {
                ContentUnavailableView(
                    "No Exact Duplicates Found",
                    systemImage: "checkmark.seal",
                    description: Text("No byte-identical files (50 KB+) were found in the selected scopes.")
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(cohorts) { cohort in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("\(Format.count(cohort.allItems.count)) byte-identical copies · \(Format.bytes(cohort.byteSize)) each")
                                        .font(StillroomFont.controlMedium)
                                    Spacer()
                                    Text("Reclaimable: \(Format.bytes(cohort.reclaimableBytes))")
                                        .font(StillroomFont.caption)
                                        .foregroundStyle(Palette.accentColor)
                                }
                                // Keeper row (protected)
                                HStack(spacing: 10) {
                                    Image(systemName: "shield.checkered")
                                        .foregroundStyle(.green)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(cohort.keeper.displayName)
                                            .font(StillroomFont.controlMedium)
                                        Text(cohort.keeper.path)
                                            .font(StillroomFont.path)
                                            .foregroundStyle(Palette.secondaryColor)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text("Keeper")
                                        .font(StillroomFont.caption)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.green.opacity(0.15), in: Capsule())
                                    Button("Reveal") { controller.revealInFinder(cohort.keeper.path) }
                                        .controlSize(.small)
                                }
                                .padding(.vertical, 4)

                                ForEach(cohort.duplicates) { dup in
                                    cleanupItemRow(dup)
                                }
                            }
                            .padding(12)
                            .background(Palette.raisedColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Palette.borderColor, lineWidth: 1))
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    private func standardCleanupView(category: CleanupCategory) -> some View {
        let items = controller.cleanupReport.items(for: category)
        let selected = controller.selectedItems(in: category)
        return VStack(spacing: 0) {
            cleanupHeader(
                category: category,
                eligibleCount: items.filter(\.isEligible).count,
                reclaimableBytes: controller.cleanupReport.reclaimableBytes(for: category),
                selectedCount: selected.count,
                selectedBytes: selected.reduce(0) { $0 + $1.byteSize }
            )
            Divider()
            if items.isEmpty {
                ContentUnavailableView(
                    "Nothing to Clean Up",
                    systemImage: "sparkles",
                    description: Text(category.subtitle)
                )
            } else {
                List(items) { item in
                    cleanupItemRow(item)
                }
                .listStyle(.inset)
            }
        }
    }

    private func cleanupHeader(
        category: CleanupCategory,
        eligibleCount: Int,
        reclaimableBytes: Int64,
        selectedCount: Int,
        selectedBytes: Int64
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(category.title)
                    .font(StillroomFont.title)
                Text("\(category.subtitle) · \(Format.count(eligibleCount)) eligible (\(Format.bytes(reclaimableBytes)))")
                    .font(StillroomFont.caption)
                    .foregroundStyle(Palette.secondaryColor)
            }
            Spacer()
            Button("Select Eligible") { controller.selectAllEligible(in: category) }
                .disabled(eligibleCount == 0)
            Button("Clear") { controller.clearSelection(in: category) }
                .disabled(selectedCount == 0)
            Button("Review & Move (\(selectedCount))…") {
                controller.prepareConfirmation(for: category)
            }
            .buttonStyle(.borderedProminent)
            .disabled(selectedCount == 0)
            .help(selectedCount > 0 ? "Review \(selectedCount) item(s) (\(Format.bytes(selectedBytes))) before moving" : "Select items to review")
        }
        .padding(16)
    }

    private func cleanupItemRow(_ item: CleanupItem) -> some View {
        let isSelected = controller.selectedCleanupItemIDs.contains(item.id)
        return HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { isSelected },
                set: { _ in controller.toggleSelection(for: item) }
            ))
            .labelsHidden()
            .disabled(!item.isEligible)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.displayName)
                        .font(StillroomFont.controlMedium)
                        .lineLimit(1)
                    if item.disposition == .hold30Days {
                        Text("30-Day Holding")
                            .font(StillroomFont.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                    }
                    if let block = item.safetyBlock {
                        Text(block.message)
                            .font(StillroomFont.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    }
                }
                Text("\(item.reason) · \(item.path)")
                    .font(StillroomFont.path)
                    .foregroundStyle(Palette.secondaryColor)
                    .lineLimit(1)
            }

            Spacer()
            Text(Format.bytes(item.byteSize))
                .font(StillroomFont.metadata)
                .monospacedDigit()
            Button("Reveal") { controller.revealInFinder(item.path) }
                .controlSize(.small)
        }
        .padding(.vertical, 3)
        .opacity(item.isEligible ? 1 : 0.6)
    }

    // MARK: - App Uninstaller View

    private var appUninstallerView: some View {
        let plans = controller.cleanupReport.uninstallPlans
        return HSplitView {
            List(plans, selection: $controller.selectedUninstallPlanID) { plan in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(plan.appName).font(StillroomFont.controlMedium)
                        Text(plan.bundleIdentifier)
                            .font(StillroomFont.caption)
                            .foregroundStyle(Palette.secondaryColor)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(Format.bytes(plan.totalBytes))
                            .font(StillroomFont.metadata)
                        if plan.safetyBlock != nil {
                            Text("Protected")
                                .font(StillroomFont.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }
                .tag(plan.id)
            }
            .frame(minWidth: 250, idealWidth: 280)

            if let planID = controller.selectedUninstallPlanID,
               let plan = plans.first(where: { $0.id == planID }) {
                AppUninstallDetailView(plan: plan) { selectedIDs in
                    controller.prepareUninstallConfirmation(for: plan, selectedItemIDs: selectedIDs)
                } onReveal: { path in
                    controller.revealInFinder(path)
                }
            } else {
                ContentUnavailableView(
                    "Select an App",
                    systemImage: "app.badge",
                    description: Text("Inspect an app bundle and its strictly owned support data before confirming uninstall.")
                )
            }
        }
    }

    // MARK: - Receipts & 30-Day Holding View

    private var receiptsAndHoldingView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Receipts & 30-Day Holding")
                    .font(StillroomFont.title)
                Text("Every confirmed cleanup writes a local receipt. Put Back restores items without ever overwriting files at the original path.")
                    .font(StillroomFont.caption)
                    .foregroundStyle(Palette.secondaryColor)

                let expired = controller.expiredHoldingEntries
                if !expired.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "clock.badge.exclamationmark")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(Format.countPhrase(expired.count, singular: "held item", plural: "held items")) passed the 30-day holding window")
                                .font(StillroomFont.controlMedium)
                            Text("Review and explicitly move them to macOS Trash (\(Format.bytes(expired.reduce(0) { $0 + $1.item.byteSize }))). Put Back stays available via the same receipt while in Trash.")
                                .font(StillroomFont.caption)
                                .foregroundStyle(Palette.secondaryColor)
                        }
                        Spacer()
                        Button("Review & Move to Trash…") {
                            controller.prepareExpiredHoldingTrashConfirmation()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(12)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.orange.opacity(0.35), lineWidth: 1))
                }

                if controller.receipts.isEmpty {
                    ContentUnavailableView(
                        "No Cleanup Receipts Yet",
                        systemImage: "arrow.uturn.backward.circle",
                        description: Text("Confirmed Trash and 30-Day Holding batches appear here with Put Back controls.")
                    )
                } else {
                    ForEach(controller.receipts) { receipt in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(receipt.title).font(StillroomFont.section)
                                    Text("\(Format.timestamp(receipt.createdAt)) · \(Format.count(receipt.movedCount)) moved (\(Format.bytes(receipt.movedBytes)))")
                                        .font(StillroomFont.caption)
                                        .foregroundStyle(Palette.secondaryColor)
                                }
                                Spacer()
                                if receipt.restorableCount > 0 {
                                    Button("Put Back All (\(receipt.restorableCount))") {
                                        controller.restoreReceipt(receipt.id)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }
                            }
                            Divider()
                            ForEach(receipt.items) { item in
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(item.displayName).font(StillroomFont.controlMedium)
                                            Text(item.status.rawValue.capitalized)
                                                .font(StillroomFont.caption)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(Palette.borderColor.opacity(0.45), in: Capsule())
                                            if let holdUntil = item.holdUntil, item.status == .moved {
                                                Text("Held until \(Format.longDay(holdUntil))")
                                                    .font(StillroomFont.caption)
                                                    .foregroundStyle(.orange)
                                            }
                                        }
                                        Text(item.originalPath)
                                            .font(StillroomFont.path)
                                            .foregroundStyle(Palette.secondaryColor)
                                            .lineLimit(1)
                                        if let note = item.note {
                                            Text(note)
                                                .font(StillroomFont.caption)
                                                .foregroundStyle(Palette.secondaryColor)
                                        }
                                    }
                                    Spacer()
                                    Text(Format.bytes(item.byteSize))
                                        .font(StillroomFont.caption)
                                    if item.canRestore {
                                        if item.disposition == .hold30Days,
                                           let holdUntil = item.holdUntil,
                                           holdUntil <= Date() {
                                            Button("Move to Trash…") {
                                                controller.prepareExpiredHoldingTrashConfirmation(receiptID: receipt.id, itemIDs: [item.id])
                                            }
                                            .controlSize(.small)
                                        }
                                        Button("Put Back") {
                                            controller.restoreReceipt(receipt.id, itemIDs: [item.id])
                                        }
                                        .controlSize(.small)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                        .padding(14)
                        .background(Palette.raisedColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Palette.borderColor, lineWidth: 1))
                    }
                }
            }
            .padding(20)
        }
    }

    // MARK: - Banners & Audio Bar

    private func statusBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Text(message)
                .font(StillroomFont.metadata)
            Spacer()
            if controller.lastUndoableReceiptID != nil {
                Button("Undo") { controller.undoLastCleanup() }
                    .controlSize(.small)
            }
            Button {
                controller.statusMessage = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Palette.accentColor.opacity(0.12))
    }

    private var queryInterpretationBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Text("Interpreted:")
                    .font(StillroomFont.caption)
                    .foregroundStyle(Palette.secondaryColor)
                ForEach(controller.parsedQuery.interpretations, id: \.self) { chip in
                    Text(chip)
                        .font(StillroomFont.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Palette.raisedColor, in: Capsule())
                        .overlay(Capsule().stroke(Palette.borderColor, lineWidth: 1))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
        .background(Palette.sidebarColor.opacity(0.6))
    }

    private var audioPlayerBar: some View {
        HStack(spacing: 12) {
            Button {
                if let path = controller.audioPlayer.playingPath,
                   let entry = controller.catalog.entries.first(where: { $0.path == path }) {
                    controller.audioPlayer.togglePlay(entry: entry)
                }
            } label: {
                Image(systemName: controller.audioPlayer.isPlaying ? "pause.fill" : "play.fill")
            }
            .buttonStyle(.plain)

            Text(controller.audioPlayer.playingTitle)
                .font(StillroomFont.controlMedium)
                .lineLimit(1)

            Slider(
                value: Binding(
                    get: { controller.audioPlayer.currentTime },
                    set: { controller.audioPlayer.seek(to: $0) }
                ),
                in: 0...max(controller.audioPlayer.duration, 1)
            )
            .frame(maxWidth: 260)

            Text("\(Format.duration(controller.audioPlayer.currentTime)) / \(Format.duration(controller.audioPlayer.duration))")
                .font(StillroomFont.caption)
                .monospacedDigit()
                .foregroundStyle(Palette.secondaryColor)

            Spacer()

            Button {
                controller.audioPlayer.stop()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(Palette.secondaryColor)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Palette.raisedColor)
    }
}

private struct FileEntryRow: View {
    let entry: DiskFileEntry
    let isPlayingAudio: Bool
    let onPlayAudio: () -> Void
    @State private var thumbnail: NSImage?

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: entry.kind.symbolName)
                        .foregroundStyle(Palette.secondaryColor)
                }
            }
            .frame(width: 30, height: 30)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(StillroomFont.controlMedium)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(entry.kind.title)
                    if let host = entry.whereFromHost {
                        Text("· from \(host)")
                    }
                    Text("· \(entry.relativePath)")
                        .lineLimit(1)
                }
                .font(StillroomFont.caption)
                .foregroundStyle(Palette.secondaryColor)
            }

            Spacer()

            if entry.kind == .music {
                Button(action: onPlayAudio) {
                    Image(systemName: isPlayingAudio ? "pause.circle.fill" : "play.circle")
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .trailing, spacing: 2) {
                Text(Format.bytes(entry.byteSize))
                    .font(StillroomFont.metadata)
                    .monospacedDigit()
                Text(Format.timestamp(entry.modifiedAt))
                    .font(StillroomFont.caption)
                    .foregroundStyle(Palette.secondaryColor)
            }
        }
        .padding(.vertical, 3)
        .task(id: entry.id) {
            thumbnail = await FileWorkspacePreviewLoader.loadPreview(for: entry, maxPixelSize: 80)
        }
    }
}

private struct FileWorkspaceInspectorView: View {
    @Bindable var controller: FileWorkspaceController
    @State private var previewImage: NSImage?

    var body: some View {
        ScrollView {
            if let entry = controller.selectedEntry {
                VStack(alignment: .leading, spacing: 14) {
                    Group {
                        if let previewImage {
                            Image(nsImage: previewImage)
                                .resizable()
                                .scaledToFit()
                        } else {
                            Image(systemName: entry.kind.symbolName)
                                .font(.system(size: 40))
                                .foregroundStyle(Palette.secondaryColor)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 170)
                    .background(Palette.raisedColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.name)
                            .font(StillroomFont.section)
                            .textSelection(.enabled)
                        Text(entry.kind.title)
                            .font(StillroomFont.caption)
                            .foregroundStyle(Palette.secondaryColor)
                    }

                    HStack(spacing: 8) {
                        Button("Open") { controller.openEntry(entry) }
                        Button("Quick Look") { controller.quickLookSelected() }
                        Button("Reveal") { controller.revealInFinder(entry.path) }
                    }
                    .controlSize(.small)

                    HStack(spacing: 8) {
                        if entry.kind == .music {
                            Button(controller.audioPlayer.playingPath == entry.path && controller.audioPlayer.isPlaying ? "Pause Audio" : "Play Audio") {
                                controller.audioPlayer.togglePlay(entry: entry)
                            }
                        }
                        if entry.kind == .images || entry.fileExtension.lowercased() == "pdf" {
                            Button("Copy Text") { controller.copyTextFromSelected() }
                                .keyboardShortcut("c", modifiers: [.shift, .command])
                        }
                        Button(controller.isFolderPinned(entry.parentDirectory) ? "Unpin Folder" : "Pin Folder") {
                            controller.togglePinFolder(path: entry.parentDirectory)
                        }
                        if controller.canTrashUserFile(entry) {
                            Button("Move to Trash…", role: .destructive) {
                                controller.prepareTrashConfirmation(for: entry)
                            }
                        }
                    }
                    .controlSize(.small)

                    Divider()

                    VStack(alignment: .leading, spacing: 8) {
                        metaRow("Size", Format.bytes(entry.byteSize))
                        metaRow("Modified", Format.timestamp(entry.modifiedAt))
                        if let created = entry.createdAt {
                            metaRow("Created", Format.timestamp(created))
                        }
                        if let lastUsed = entry.lastOpenedAt {
                            metaRow("Last Opened", Format.timestamp(lastUsed))
                        }
                        if let host = entry.whereFromHost {
                            metaRow("Downloaded From", host)
                        }
                        if let bundleID = entry.bundleIdentifier {
                            metaRow("Bundle ID", bundleID)
                        }
                        if let version = entry.bundleVersion {
                            metaRow("Version", version)
                        }
                        metaRow("Path", entry.path, monospaced: true)
                    }
                }
                .padding(14)
                .task(id: entry.id) {
                    previewImage = nil
                    previewImage = await FileWorkspacePreviewLoader.loadPreview(for: entry, maxPixelSize: 480)
                }
            } else {
                ContentUnavailableView(
                    "No File Selected",
                    systemImage: "info.circle",
                    description: Text("Select a file to inspect previews, dates, origin host, and Finder actions.")
                )
                .padding(20)
            }
        }
        .background(Palette.sidebarColor)
    }

    private func metaRow(_ label: String, _ value: String, monospaced: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(StillroomFont.caption)
                .foregroundStyle(Palette.secondaryColor)
            Text(value)
                .font(monospaced ? StillroomFont.path : StillroomFont.metadata)
                .textSelection(.enabled)
        }
    }
}

private struct AppUninstallDetailView: View {
    let plan: AppUninstallPlan
    let onReview: (Set<String>) -> Void
    let onReveal: (String) -> Void

    @State private var selectedIDs: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(plan.appName).font(StillroomFont.title)
                    Text("\(plan.bundleIdentifier)\(plan.bundleVersion.map { " · v\($0)" } ?? "") · Total \(Format.bytes(plan.totalBytes))")
                        .font(StillroomFont.caption)
                        .foregroundStyle(Palette.secondaryColor)
                }
                Spacer()
                Button("Select All Eligible") {
                    selectedIDs = Set(plan.allItems.filter(\.isEligible).map(\.id))
                }
                .disabled(plan.safetyBlock != nil)
                Button("Review Uninstall…") {
                    onReview(selectedIDs)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedIDs.isEmpty || plan.safetyBlock != nil)
            }
            .padding(16)

            if let block = plan.safetyBlock {
                HStack {
                    Image(systemName: "exclamationmark.shield.fill")
                        .foregroundStyle(.orange)
                    Text(block.message)
                        .font(StillroomFont.metadata)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }

            Divider()

            List(plan.allItems) { item in
                HStack(spacing: 10) {
                    Toggle("", isOn: Binding(
                        get: { selectedIDs.contains(item.id) },
                        set: { checked in
                            if checked { selectedIDs.insert(item.id) } else { selectedIDs.remove(item.id) }
                        }
                    ))
                    .labelsHidden()
                    .disabled(!item.isEligible)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(item.displayName).font(StillroomFont.controlMedium)
                            Text(item.disposition == .hold30Days ? "30-Day Holding" : "Trash")
                                .font(StillroomFont.caption)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(
                                    (item.disposition == .hold30Days ? Color.orange : Color.accentColor).opacity(0.16),
                                    in: Capsule()
                                )
                        }
                        Text("\(item.reason) · \(item.path)")
                            .font(StillroomFont.path)
                            .foregroundStyle(Palette.secondaryColor)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text(Format.bytes(item.byteSize))
                        .font(StillroomFont.metadata)
                    Button("Reveal") { onReveal(item.path) }
                        .controlSize(.small)
                }
            }
            .listStyle(.inset)
        }
        .onChange(of: plan.id) { _, _ in
            selectedIDs = []
        }
    }
}

struct CleanupConfirmationSheet: View {
    let draft: CleanupConfirmationDraft
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(draft.title)
                .font(StillroomFont.title)

            Text("Review the exact list below before confirming. Stillroom never permanently deletes or overwrites files. A local Undo receipt is saved for every moved item.")
                .font(StillroomFont.metadata)
                .foregroundStyle(Palette.secondaryColor)

            HStack(spacing: 16) {
                summaryPill("Items", Format.count(draft.allowedItems.count))
                summaryPill("Total Size", Format.bytes(draft.totalAllowedBytes))
                if !draft.trashItems.isEmpty {
                    summaryPill("To Trash", Format.count(draft.trashItems.count))
                }
                if !draft.holdingItems.isEmpty {
                    summaryPill("30-Day Holding", Format.count(draft.holdingItems.count))
                }
            }

            List {
                if !draft.allowedItems.isEmpty {
                    Section("Approved to Move (\(draft.allowedItems.count))") {
                        ForEach(draft.allowedItems) { item in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.displayName).font(StillroomFont.controlMedium)
                                    Text(item.path)
                                        .font(StillroomFont.path)
                                        .foregroundStyle(Palette.secondaryColor)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(item.disposition == .hold30Days ? "30-Day Holding" : "Trash")
                                    .font(StillroomFont.caption)
                                    .foregroundStyle(item.disposition == .hold30Days ? .orange : Palette.secondaryColor)
                                Text(Format.bytes(item.byteSize))
                                    .font(StillroomFont.metadata)
                                    .monospacedDigit()
                            }
                        }
                    }
                }

                if !draft.blockedValidations.isEmpty {
                    Section("Blocked by Live Safety Validation (\(draft.blockedValidations.count))") {
                        ForEach(draft.blockedValidations, id: \.item.id) { result in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(result.item.displayName).font(StillroomFont.controlMedium)
                                Text(result.block?.message ?? "Blocked")
                                    .font(StillroomFont.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 240, maxHeight: 340)

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(confirmButtonTitle, action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.allowedItems.isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 620)
    }

    private var confirmButtonTitle: String {
        if !draft.holdingItems.isEmpty && draft.trashItems.isEmpty {
            return "Move \(draft.allowedItems.count) to 30-Day Holding"
        }
        if !draft.holdingItems.isEmpty && !draft.trashItems.isEmpty {
            return "Move \(draft.allowedItems.count) to Trash & Holding"
        }
        return "Move \(draft.allowedItems.count) to Trash"
    }

    private func summaryPill(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(StillroomFont.caption)
                .foregroundStyle(Palette.secondaryColor)
            Text(value)
                .font(StillroomFont.section)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Palette.raisedColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Palette.borderColor, lineWidth: 1))
    }
}

struct ExpiredHoldingTrashConfirmationSheet: View {
    let draft: ExpiredHoldingConfirmationDraft
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Move Expired Held Items to Trash")
                .font(StillroomFont.title)

            Text("These items passed their 30-day Holding window. Moving them places them in macOS Trash (never permanently deleting) and updates the same local receipt so Put Back stays available while in Trash.")
                .font(StillroomFont.metadata)
                .foregroundStyle(Palette.secondaryColor)

            HStack(spacing: 16) {
                Text("Items: \(Format.count(draft.allItems.count))")
                    .font(StillroomFont.controlMedium)
                Text("Total Size: \(Format.bytes(draft.totalBytes))")
                    .font(StillroomFont.controlMedium)
            }

            List(draft.allItems) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.displayName).font(StillroomFont.controlMedium)
                        Text(item.originalPath)
                            .font(StillroomFont.path)
                            .foregroundStyle(Palette.secondaryColor)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text(Format.bytes(item.byteSize))
                        .font(StillroomFont.metadata)
                        .monospacedDigit()
                }
            }
            .frame(minHeight: 180, maxHeight: 280)

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Move \(draft.allItems.count) to Trash", action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.allItems.isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}
