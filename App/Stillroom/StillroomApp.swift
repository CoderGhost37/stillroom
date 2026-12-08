import SwiftUI

@main
struct StillroomApp: App {
    @NSApplicationDelegateAdaptor(StillroomApplicationDelegate.self) private var applicationDelegate
    @State private var model: AppModel
    @State private var screenshotActions: ScreenshotActionsController
    @State private var macHealth: MacHealthController
    @State private var fileWorkspace: FileWorkspaceController
    @State private var fileQuickSearch = FileWorkspaceQuickSearchPanelController()
    @State private var macHealthQuickPanel = MacHealthQuickPanelController()

    init() {
        let appModel = AppModel()
        let workspace = FileWorkspaceController()
        let health = MacHealthController()
        health.bindFileWorkspace(workspace)
        _model = State(initialValue: appModel)
        _fileWorkspace = State(initialValue: workspace)
        _macHealth = State(initialValue: health)
        _screenshotActions = State(initialValue: ScreenshotActionsController { url in
            appModel.screenshotSaved(url)
        })
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .frame(minWidth: 900, minHeight: 600)
                .background {
                    MacHealthSceneBridge(
                        controller: macHealth,
                        fileWorkspace: fileWorkspace,
                        quickPanel: macHealthQuickPanel
                    )
                }
                .task {
                    if ScreenshotSession.isEnabled {
                        await ScreenshotSession.run(model: model)
                    }
                }
        }
        .defaultSize(width: 1440, height: 900)
        .commands {
            LibraryCommands(model: model, screenshotActions: screenshotActions)
        }

        MenuBarExtra("Stillroom Screenshots", systemImage: "camera.viewfinder", isInserted: $screenshotActions.isEnabled) {
            Button("Take Screenshot…") { screenshotActions.takeScreenshot() }
            Button("Scrolling Capture…") { screenshotActions.scrollingCapture() }
            Button("Show Screenshot Actions") { screenshotActions.showRecent() }
            if !screenshotActions.captures.isEmpty {
                Menu("Recent Screenshots") {
                    ForEach(screenshotActions.captures) { capture in
                        Button(capture.url.lastPathComponent) {
                            screenshotActions.select(capture)
                        }
                    }
                }
            }
            if let message = screenshotActions.message {
                Text(message)
            }
            Divider()
            Toggle("Screenshot Actions", isOn: $screenshotActions.isEnabled)
            Button("Quit Stillroom") { NSApplication.shared.terminate(nil) }
        }

        Window("Mac Health", id: "mac-health") {
            MacHealthWindowView(
                controller: macHealth,
                fileWorkspace: fileWorkspace,
                quickPanel: macHealthQuickPanel
            )
        }
        .defaultSize(width: 1080, height: 720)
        .commands {
            MacHealthCommands(
                controller: macHealth,
                fileWorkspace: fileWorkspace,
                quickPanel: macHealthQuickPanel
            )
        }

        MenuBarExtra(isInserted: $macHealth.menuBarEnabled) {
            MacHealthMenuBarContent(
                controller: macHealth,
                fileWorkspace: fileWorkspace,
                quickPanel: macHealthQuickPanel
            )
        } label: {
            MacHealthMenuBarLabel(
                controller: macHealth,
                fileWorkspace: fileWorkspace,
                quickPanel: macHealthQuickPanel
            )
        }
        .menuBarExtraStyle(.window)

        Window("Files & Clean Up", id: FileWorkspaceScene.windowID) {
            FileWorkspaceView(controller: fileWorkspace)
                .frame(minWidth: 960, minHeight: 620)
        }
        .defaultSize(width: 1240, height: 780)
        .commands {
            FileWorkspaceCommands(controller: fileWorkspace, quickSearch: fileQuickSearch)
        }

        MenuBarExtra("Stillroom File Search", systemImage: "doc.text.magnifyingglass", isInserted: $fileWorkspace.menuBarQuickSearchEnabled) {
            FileWorkspaceMenuBarContent(controller: fileWorkspace, quickSearch: fileQuickSearch)
        }
    }
}

@MainActor
enum LibraryMenuSync {
    static func refreshSaveSearchMenu() {
        guard let mainMenu = NSApp.mainMenu else { return }
        for item in mainMenu.items {
            guard let submenu = item.submenu else { continue }
            if submenu.items.contains(where: { $0.title == "Save Search" }) {
                submenu.delegate?.menuNeedsUpdate?(submenu)
                submenu.update()
                return
            }
        }
    }
}

private struct FocusedLibraryModelKey: FocusedValueKey {
    typealias Value = AppModel
}

extension FocusedValues {
    var focusedLibraryModel: AppModel? {
        get { self[FocusedLibraryModelKey.self] }
        set { self[FocusedLibraryModelKey.self] = newValue }
    }
}

private struct LibraryCommands: Commands {
    @Bindable var model: AppModel
    @Bindable var screenshotActions: ScreenshotActionsController
    @FocusedValue(\.focusedLibraryModel) private var focusedLibraryModel

    var body: some Commands {
        let activeModel = focusedLibraryModel ?? model
        let canSaveSearch = activeModel.canSaveCurrentSearch
            && !(NSApp.keyWindow?.delegate is ScreenshotEditorWindowController)
        let inspectorVisible = activeModel.inspectorVisible
        let screenshotsEnabled = screenshotActions.isEnabled

        CommandGroup(replacing: .newItem) {
            Button("Add Folder…") {
                activeModel.addFolder()
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            Button("Import from iPhone…") {
                activeModel.openImport()
            }
            .keyboardShortcut("i", modifiers: [.command, .shift])
            Button("Convert…") {
                activeModel.openConvert()
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            Button("PDF…") {
                activeModel.openPDF()
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save Search") {
                activeModel.saveCurrentSearch(fromKeyboardShortcut: true)
            }
            .keyboardShortcut("s", modifiers: [.command])
            .disabled(!canSaveSearch)
        }
        CommandGroup(after: .appSettings) {
            Toggle("Screenshot Actions", isOn: $screenshotActions.isEnabled)
                .help("Show Copy, Annotate, and Save a Copy after native macOS screenshots")
        }
        CommandMenu("Screenshots") {
            Toggle("Enable Screenshot Actions", isOn: $screenshotActions.isEnabled)
            Button("Take Screenshot…") { screenshotActions.takeScreenshot() }
            Button("Scrolling Capture…") { screenshotActions.scrollingCapture() }
                .disabled(!screenshotsEnabled)
            Button("Open Screenshot…") { screenshotActions.openScreenshot() }
                .disabled(!screenshotsEnabled)
            Button("Show Screenshot Actions") { screenshotActions.showRecent() }
                .disabled(!screenshotsEnabled)
        }
        CommandGroup(after: .sidebar) {
            Button("Find") {
                activeModel.find()
            }
            .keyboardShortcut("f", modifiers: [.command])
            Toggle("Text in Videos", isOn: $model.recognizeVideoText)
        }
        CommandGroup(after: .toolbar) {
            Menu("Sort") {
                Button("Newest First") { activeModel.sort = .newest }
                Button("Oldest First") { activeModel.sort = .oldest }
            }
            Button("Rescan Library") {
                activeModel.rescan()
            }
            .keyboardShortcut("r", modifiers: [.command])
            Button("Shuffle a Memory") {
                activeModel.shuffleMemory()
            }
            Divider()
            Button("Zoom In") {
                activeModel.adjustZoom(by: 20)
            }
            .keyboardShortcut("+", modifiers: [.command])
            Button("Zoom Out") {
                activeModel.adjustZoom(by: -20)
            }
            .keyboardShortcut("-", modifiers: [.command])
            Button(inspectorVisible ? "Hide Inspector" : "Show Inspector") {
                activeModel.inspectorVisible.toggle()
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
        }
    }
}

@MainActor
final class StillroomApplicationDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let hasEdits = sender.windows.contains {
            ($0.delegate as? ScreenshotEditorWindowController)?.hasUnsavedChanges == true
        }
        if hasEdits {
            let alert = NSAlert()
            alert.messageText = "Quit with unsaved screenshot edits?"
            alert.informativeText = "Save a copy from each editor to keep your edits. Your original screenshots are unchanged."
            alert.addButton(withTitle: "Keep Editing")
            alert.addButton(withTitle: "Quit and Discard Edits")
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
        let captures = sender.windows.compactMap { $0.windowController as? ScrollingCaptureWindowController }
        guard !captures.isEmpty else { return .terminateNow }
        Task {
            for capture in captures { await capture.prepareToQuit() }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
