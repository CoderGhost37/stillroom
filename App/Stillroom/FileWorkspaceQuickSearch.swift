import AppKit
import PhotoIndex
import SwiftUI

@MainActor
final class FileWorkspaceQuickSearchPanelController: NSObject {
    private var panel: NSPanel?

    func toggle(controller: FileWorkspaceController, openWorkspace: @escaping () -> Void) {
        if let panel, panel.isVisible {
            panel.orderOut(nil)
            return
        }
        show(controller: controller, openWorkspace: openWorkspace)
    }

    func show(controller: FileWorkspaceController, openWorkspace: @escaping () -> Void) {
        controller.startIfNeeded()
        if panel == nil {
            let newPanel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 580, height: 420),
                styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            newPanel.isFloatingPanel = true
            newPanel.level = .floating
            newPanel.titleVisibility = .hidden
            newPanel.titlebarAppearsTransparent = true
            newPanel.isMovableByWindowBackground = true
            newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            newPanel.center()
            panel = newPanel
        }
        guard let panel else { return }
        let content = FileWorkspaceQuickSearchView(
            controller: controller,
            onDismiss: { [weak panel] in panel?.orderOut(nil) },
            onOpenWorkspace: { [weak panel] queryText in
                controller.searchText = queryText
                controller.selectedSection = .allFiles
                panel?.orderOut(nil)
                openWorkspace()
            }
        )
        panel.contentView = NSHostingView(rootView: content)
        NSApplication.shared.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }
}

private struct FileWorkspaceQuickSearchView: View {
    @Bindable var controller: FileWorkspaceController
    let onDismiss: () -> Void
    let onOpenWorkspace: (String) -> Void

    @State private var queryText = ""
    @FocusState private var focused: Bool

    var body: some View {
        let result = controller.quickSearchMatches(queryText: queryText, limit: 20)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16))
                    .foregroundStyle(Palette.accentColor)
                TextField("Quick search files (e.g. pdfs from last week, videos over 50 MB)…", text: $queryText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($focused)
                    .onSubmit {
                        if let first = result.entries.first {
                            controller.openEntry(first)
                            onDismiss()
                        }
                    }
                if !queryText.isEmpty {
                    Button {
                        queryText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Palette.secondaryColor)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(14)

            if !result.query.interpretations.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(result.query.interpretations, id: \.self) { chip in
                            Text(chip)
                                .font(StillroomFont.caption)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Palette.raisedColor, in: Capsule())
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                }
            }

            Divider()

            if result.entries.isEmpty {
                ContentUnavailableView(
                    controller.isScanning ? "Scanning Files…" : "No Matching Files",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("Try a filename, kind, size, or date.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(result.entries) { entry in
                    HStack(spacing: 10) {
                        Image(systemName: entry.kind.symbolName)
                            .foregroundStyle(Palette.accentColor)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.name)
                                .font(StillroomFont.controlMedium)
                                .lineLimit(1)
                            Text(entry.relativePath)
                                .font(StillroomFont.caption)
                                .foregroundStyle(Palette.secondaryColor)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text(Format.bytes(entry.byteSize))
                            .font(StillroomFont.caption)
                            .foregroundStyle(Palette.secondaryColor)
                        Button("Reveal") {
                            controller.revealInFinder(entry.path)
                            onDismiss()
                        }
                        .controlSize(.small)
                        Button("Open") {
                            controller.openEntry(entry)
                            onDismiss()
                        }
                        .controlSize(.small)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }

            Divider()

            HStack {
                Text("\(Format.count(controller.catalog.entries.count)) files indexed")
                    .font(StillroomFont.caption)
                    .foregroundStyle(Palette.secondaryColor)
                Spacer()
                Button("Open in Files & Clean Up") {
                    onOpenWorkspace(queryText)
                }
                .controlSize(.small)
                Button("Close", action: onDismiss)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .background(Palette.canvasColor)
        .onAppear { focused = true }
    }
}

struct FileWorkspaceCommands: Commands {
    @Bindable var controller: FileWorkspaceController
    let quickSearch: FileWorkspaceQuickSearchPanelController
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandMenu("Files & Clean Up") {
            Button("Open Files & Clean Up…") {
                openWindow(id: FileWorkspaceScene.windowID)
            }
            .keyboardShortcut("k", modifiers: [.command, .shift])

            Button("Quick File Search…") {
                quickSearch.toggle(controller: controller) {
                    openWindow(id: FileWorkspaceScene.windowID)
                }
            }
            .keyboardShortcut("f", modifiers: [.command, .option])

            Divider()

            Button("Rescan Disk Catalog") {
                controller.rescan()
            }

            Toggle("Quick File Search in Menu Bar", isOn: $controller.menuBarQuickSearchEnabled)
        }
    }
}

struct FileWorkspaceMenuBarContent: View {
    @Bindable var controller: FileWorkspaceController
    let quickSearch: FileWorkspaceQuickSearchPanelController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Quick File Search…") {
            quickSearch.show(controller: controller) {
                openWindow(id: FileWorkspaceScene.windowID)
            }
        }
        Button("Open Files & Clean Up…") {
            openWindow(id: FileWorkspaceScene.windowID)
        }
        if !controller.pinnedFolders.isEmpty {
            Divider()
            Menu("Pinned Folders") {
                ForEach(controller.pinnedFolders) { folder in
                    Button(folder.displayName) {
                        controller.selectedSection = .pinnedFolder(folder.path)
                        openWindow(id: FileWorkspaceScene.windowID)
                    }
                }
            }
        }
        if !controller.savedQueries.isEmpty {
            Menu("Saved File Searches") {
                ForEach(controller.savedQueries) { saved in
                    Button(saved.name) {
                        controller.selectedSection = .savedQuery(saved.id)
                        openWindow(id: FileWorkspaceScene.windowID)
                    }
                }
            }
        }
        Divider()
        Toggle("Quick File Search in Menu Bar", isOn: $controller.menuBarQuickSearchEnabled)
    }
}
