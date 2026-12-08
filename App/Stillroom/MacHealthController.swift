import AppKit
import Carbon.HIToolbox
import Foundation
import Observation
import PhotoIndex

enum MacHealthSection: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case thermal = "Thermal & Battery"
    case processes = "Processes & AI"
    case system = "System & Security"
    case history = "History"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.67percent"
        case .thermal: return "thermometer.medium"
        case .processes: return "cpu"
        case .system: return "checkmark.shield"
        case .history: return "chart.xyaxis.line"
        }
    }
}

enum MacHealthProcessFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case apps = "Apps"
    case helpers = "Helpers"
    case aiAgents = "AI Agents"
    case busy = "Busy"
    case balanced = "Balanced"

    var id: String { rawValue }
}

enum MacHealthHistoryMetric: String, CaseIterable, Identifiable {
    case score = "Health Score"
    case cpu = "CPU %"
    case memory = "Memory %"
    case temperature = "Peak Temp °C"
    case network = "Network KB/s"

    var id: String { rawValue }
}

enum MacHealthConfirmationRequest: Identifiable {
    case balance([MacHealthProcessEntry])
    case quit(MacHealthProcessEntry)
    case forceQuit(MacHealthProcessEntry)

    var id: String {
        switch self {
        case .balance(let list):
            return "balance:\(list.map { String($0.identity.pid) }.joined(separator: ","))"
        case .quit(let entry):
            return "quit:\(entry.identity.pid)"
        case .forceQuit(let entry):
            return "forceQuit:\(entry.identity.pid)"
        }
    }

    var title: String {
        switch self {
        case .balance(let list):
            if list.count == 1, let first = list.first {
                return "Balance \(first.name)?"
            }
            return "Balance \(list.count) Background Processes?"
        case .quit(let entry):
            return "Quit \(entry.name)?"
        case .forceQuit(let entry):
            return "Force Quit \(entry.name)?"
        }
    }

    var actionLabel: String {
        switch self {
        case .balance: return "Apply Background Policy"
        case .quit: return "Quit"
        case .forceQuit: return "Force Quit"
        }
    }

    var isDestructive: Bool {
        if case .forceQuit = self { return true }
        return false
    }

    var message: String {
        switch self {
        case .balance(let list):
            let summary = list.prefix(5).map { "\($0.name) (PID \($0.identity.pid))" }.joined(separator: ", ")
            let more = list.count > 5 ? " and \(list.count - 5) more" : ""
            return "Stillroom will apply macOS Darwin background scheduling and I/O throttling (PRIO_DARWIN_BG) to \(summary)\(more). Process identity is verified before applying, macOS still controls core placement, and you can restore normal priority anytime."
        case .quit(let entry):
            return "Send a graceful quit request to \(entry.name) (PID \(entry.identity.pid)). Process identity is re-verified immediately before sending the signal. Unsaved work in that process may prompt or close."
        case .forceQuit(let entry):
            return "Immediately terminate \(entry.name) (PID \(entry.identity.pid)) with SIGKILL. Process identity is re-verified immediately before terminating. Any unsaved data in that process will be lost."
        }
    }
}

@MainActor
@Observable
final class MacHealthController {
    private(set) var snapshot: MacHealthSnapshot?
    private(set) var assessment: MacHealthAssessment?
    private(set) var historyPoints: [MacHealthHistoryPoint] = []
    private(set) var isRefreshing = false
    private(set) var isRunningCheckup = false
    private(set) var lastCheckupAt: Date?
    private(set) var balancedRecords: [MacHealthBalanceRecord] = []
    private(set) var statusMessage: String?
    private(set) var historyStoreWarning: String?

    var selectedSection: MacHealthSection = .overview
    var historyRange: MacHealthHistoryRange = .hour {
        didSet { reloadHistory() }
    }
    var historyMetric: MacHealthHistoryMetric = .score
    var pendingConfirmation: MacHealthConfirmationRequest?

    var menuBarEnabled: Bool {
        didSet {
            UserDefaults.standard.set(menuBarEnabled, forKey: Self.menuBarKey)
            updatePollingSchedule()
        }
    }

    var globalHotkeyEnabled: Bool {
        didSet {
            UserDefaults.standard.set(globalHotkeyEnabled, forKey: Self.hotkeyKey)
            updateGlobalHotkey()
        }
    }

    @ObservationIgnored var onOpenWindowRequested: (() -> Void)?

    @ObservationIgnored private let probe = MacHealthSystemProbe()
    @ObservationIgnored private let historyStore: MacHealthHistoryStore?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var isWindowVisible = false
    @ObservationIgnored private var lastHistoryWriteAt: Date?
    @ObservationIgnored private var didPruneHistory = false
    @ObservationIgnored private let hotkeyRegistrar = MacHealthGlobalHotkey()

    private static let menuBarKey = "macHealthMenuBarEnabled"
    private static let hotkeyKey = "macHealthGlobalHotkeyEnabled"
    private static let balanceLedgerKey = "macHealthBalanceLedgerV1"

    init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.menuBarKey) == nil {
            defaults.set(true, forKey: Self.menuBarKey)
        }
        if defaults.object(forKey: Self.hotkeyKey) == nil {
            defaults.set(true, forKey: Self.hotkeyKey)
        }
        self.menuBarEnabled = defaults.bool(forKey: Self.menuBarKey)
        self.globalHotkeyEnabled = defaults.bool(forKey: Self.hotkeyKey)

        do {
            let url = MacHealthHistoryStore.defaultURL()
            let store = try MacHealthHistoryStore(path: url.path)
            self.historyStore = store
            self.lastCheckupAt = try? store.lastCheckupDate()
        } catch {
            self.historyStore = try? MacHealthHistoryStore.inMemory()
            self.historyStoreWarning = "Local history file could not be opened; using in-memory history for this session."
        }

        self.balancedRecords = Self.loadBalanceLedger()
        reconcileBalanceLedger()
        reloadHistory()
        updateGlobalHotkey()
        updatePollingSchedule()
    }

    var menuBarCompactLabel: String {
        guard let assessment else { return "Health" }
        if let cpu = snapshot?.cpu.totalUsagePercent {
            return "\(assessment.score) · \(Int(cpu.rounded()))%"
        }
        return "\(assessment.score)"
    }

    var menuBarSymbol: String {
        guard let assessment else { return "heart.text.square" }
        switch assessment.verdict {
        case .good: return "checkmark.shield"
        case .attention: return "exclamationmark.triangle"
        case .critical: return "exclamationmark.octagon"
        }
    }

    var processGroups: [MacHealthProcessGroup] {
        guard let snapshot else { return [] }
        return MacHealthProcessClassifier.groupProcesses(snapshot.processes)
    }

    var aiAgentProcesses: [MacHealthProcessEntry] {
        (snapshot?.processes ?? []).filter(\.isAIAgent)
    }

    var recommendedBalanceCandidates: [MacHealthProcessEntry] {
        guard let snapshot else { return [] }
        return MacHealthProcessPolicy.recommendBalanceCandidates(
            from: snapshot.processes,
            currentUID: getuid(),
            selfPID: getpid(),
            cpuThreshold: 25.0
        )
    }

    func setWindowVisible(_ visible: Bool) {
        isWindowVisible = visible
        if visible {
            refreshNow(includeSlowProbes: snapshot == nil, ensureCPUDelta: snapshot == nil)
        }
        updatePollingSchedule()
    }

    func runFullCheckup() {
        guard !isRunningCheckup else { return }
        isRunningCheckup = true
        statusMessage = "Running full Mac Health checkup…"
        let metadata = collectRunningAppMetadata()
        let probe = self.probe

        Task {
            let captured = await Task.detached(priority: .userInitiated) {
                probe.captureSnapshot(includeSlowProbes: true, ensureCPUDelta: true, appMetadata: metadata)
            }.value

            let evaluated = MacHealthScoring.evaluate(captured)
            self.snapshot = captured
            self.assessment = evaluated
            self.lastCheckupAt = evaluated.evaluatedAt
            self.isRunningCheckup = false
            self.statusMessage = "Checkup finished: \(evaluated.score)/100 (\(evaluated.verdict.label))."

            self.persistSample(snapshot: captured, assessment: evaluated, forceWrite: true)
            try? self.historyStore?.recordCheckup(evaluated)
            self.reconcileBalanceLedger()
            self.reloadHistory()
        }
    }

    func refreshNow(includeSlowProbes: Bool = false, ensureCPUDelta: Bool = false) {
        guard !isRefreshing, !isRunningCheckup else { return }
        isRefreshing = true
        let metadata = collectRunningAppMetadata()
        let probe = self.probe

        Task {
            let captured = await Task.detached(priority: .utility) {
                probe.captureSnapshot(includeSlowProbes: includeSlowProbes, ensureCPUDelta: ensureCPUDelta, appMetadata: metadata)
            }.value

            let evaluated = MacHealthScoring.evaluate(captured)
            self.snapshot = captured
            self.assessment = evaluated
            self.isRefreshing = false

            self.persistSample(snapshot: captured, assessment: evaluated, forceWrite: false)
            self.reconcileBalanceLedger()
            if self.isWindowVisible && self.selectedSection == .history {
                self.reloadHistory()
            }
        }
    }

    func reloadHistory() {
        guard let historyStore else {
            historyPoints = []
            return
        }
        historyPoints = (try? historyStore.points(in: historyRange, now: Date())) ?? []
    }

    func requestBalance(_ entries: [MacHealthProcessEntry]) {
        let uid = getuid()
        let selfPID = getpid()
        let eligible = entries.filter { entry in
            MacHealthProcessPolicy.balanceEligibility(for: entry, currentUID: uid, selfPID: selfPID) == .allowed
        }
        guard !eligible.isEmpty else {
            statusMessage = "No eligible current-user background processes to balance."
            return
        }
        pendingConfirmation = .balance(eligible)
    }

    func requestBalance(pids: [Int32]) {
        guard let snapshot else { return }
        let set = Set(pids)
        let matches = snapshot.processes.filter { set.contains($0.identity.pid) }
        requestBalance(matches)
    }

    func requestQuit(_ entry: MacHealthProcessEntry, force: Bool) {
        let check = MacHealthProcessPolicy.eligibility(for: entry, currentUID: getuid(), selfPID: getpid())
        if case .rejected(let rejection) = check {
            statusMessage = rejection.explanation
            return
        }
        pendingConfirmation = force ? .forceQuit(entry) : .quit(entry)
    }

    func confirmPendingAction() {
        guard let request = pendingConfirmation else { return }
        pendingConfirmation = nil

        switch request {
        case .balance(let entries):
            var succeededCount = 0
            var firstError: String?
            for entry in entries {
                let outcome = MacHealthProcessController.applyBackgroundBalance(to: entry)
                switch outcome {
                case .succeeded:
                    succeededCount += 1
                    let record = MacHealthBalanceRecord(
                        identity: entry.identity,
                        processName: entry.name,
                        appliedAt: Date(),
                        policySummary: MacHealthProcessController.balancePolicyDescription
                    )
                    if !balancedRecords.contains(where: { $0.identity == record.identity }) {
                        balancedRecords.append(record)
                    }
                case .rejected(let rejection):
                    if firstError == nil { firstError = "\(entry.name): \(rejection.explanation)" }
                }
            }
            saveBalanceLedger()
            if succeededCount > 0 {
                statusMessage = "Applied background policy to \(succeededCount) \(succeededCount == 1 ? "process" : "processes")."
            } else if let firstError {
                statusMessage = firstError
            }
            refreshNow()

        case .quit(let entry):
            let outcome = executeTermination(entry: entry, force: false)
            handleActionOutcome(outcome)
            refreshNow()

        case .forceQuit(let entry):
            let outcome = executeTermination(entry: entry, force: true)
            handleActionOutcome(outcome)
            refreshNow()
        }
    }

    func restoreBalancedRecord(_ record: MacHealthBalanceRecord) {
        let outcome = MacHealthProcessController.restoreBackgroundBalance(for: record)
        switch outcome {
        case .succeeded(let detail):
            balancedRecords.removeAll { $0.identity == record.identity }
            saveBalanceLedger()
            statusMessage = detail
        case .rejected(.processExited), .rejected(.identityMismatch):
            balancedRecords.removeAll { $0.identity == record.identity }
            saveBalanceLedger()
            statusMessage = "\(record.processName) is no longer running under its original PID; removed from balanced list."
        case .rejected(let rejection):
            statusMessage = rejection.explanation
        }
        refreshNow()
    }

    func restoreAllBalanced() {
        guard !balancedRecords.isEmpty else { return }
        let snapshotRecords = balancedRecords
        var restored = 0
        var clearedExited = 0
        var remaining: [MacHealthBalanceRecord] = []
        var firstFailure: String?

        for record in snapshotRecords {
            let outcome = MacHealthProcessController.restoreBackgroundBalance(for: record)
            switch outcome {
            case .succeeded:
                restored += 1
            case .rejected(.processExited), .rejected(.identityMismatch):
                clearedExited += 1
            case .rejected(let rejection):
                remaining.append(record)
                if firstFailure == nil { firstFailure = "\(record.processName): \(rejection.explanation)" }
            }
        }

        balancedRecords = remaining
        saveBalanceLedger()

        if restored > 0 {
            statusMessage = "Restored normal priority for \(restored) \(restored == 1 ? "process" : "processes")."
        } else if clearedExited > 0 {
            statusMessage = "Cleared \(clearedExited) exited \(clearedExited == 1 ? "process" : "processes") from the balanced list."
        } else if let firstFailure {
            statusMessage = firstFailure
        }
        refreshNow()
    }

    func openSystemSettings(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }

    func revealInFinder(path: String) {
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func triggerFindingAction(_ action: MacHealthFindingAction) {
        switch action {
        case .openSystemSettings(let urlString, _):
            openSystemSettings(urlString)
        case .suggestBalanceBusyProcesses(let pids):
            requestBalance(pids: pids)
        case .inspectSection(let key):
            switch key {
            case "thermal": selectedSection = .thermal
            case "processes": selectedSection = .processes
            case "system": selectedSection = .system
            case "history": selectedSection = .history
            default: selectedSection = .overview
            }
        }
    }

    func processEligibility(_ entry: MacHealthProcessEntry) -> MacHealthPolicyDecision {
        MacHealthProcessPolicy.eligibility(for: entry, currentUID: getuid(), selfPID: getpid())
    }

    // MARK: - Internal Helpers

    private func executeTermination(entry: MacHealthProcessEntry, force: Bool) -> MacHealthProcessActionOutcome {
        MacHealthProcessController.terminate(
            process: entry,
            force: force,
            appTerminator: { pid, isForce in
                guard let app = NSRunningApplication(processIdentifier: pid),
                      app.activationPolicy == .regular else {
                    return false
                }
                return isForce ? app.forceTerminate() : app.terminate()
            }
        )
    }

    private func handleActionOutcome(_ outcome: MacHealthProcessActionOutcome) {
        switch outcome {
        case .succeeded(let detail):
            statusMessage = detail
        case .rejected(let rejection):
            statusMessage = rejection.explanation
        }
    }

    private func updatePollingSchedule() {
        pollTask?.cancel()
        pollTask = nil

        guard isWindowVisible || menuBarEnabled else { return }

        pollTask = Task { [weak self] in
            guard let self else { return }
            if self.snapshot == nil {
                self.refreshNow(includeSlowProbes: true, ensureCPUDelta: true)
            }
            while !Task.isCancelled {
                let intervalSeconds: UInt64 = self.isWindowVisible ? 3 : 10
                try? await Task.sleep(nanoseconds: intervalSeconds * 1_000_000_000)
                if Task.isCancelled { break }
                self.refreshNow(includeSlowProbes: false, ensureCPUDelta: false)
            }
        }
    }

    private func updateGlobalHotkey() {
        if globalHotkeyEnabled {
            hotkeyRegistrar.register { [weak self] in
                Task { @MainActor [weak self] in
                    self?.onOpenWindowRequested?()
                }
            }
        } else {
            hotkeyRegistrar.unregister()
        }
    }

    private func collectRunningAppMetadata() -> [Int32: MacHealthAppMetadata] {
        let apps = NSWorkspace.shared.runningApplications
        var result: [Int32: MacHealthAppMetadata] = [:]
        result.reserveCapacity(apps.count)
        for app in apps {
            result[app.processIdentifier] = MacHealthAppMetadata(
                pid: app.processIdentifier,
                localizedName: app.localizedName,
                bundleIdentifier: app.bundleIdentifier,
                bundlePath: app.bundleURL?.path,
                isRegularApp: app.activationPolicy == .regular,
                isFrontmost: app.isActive
            )
        }
        return result
    }

    private func persistSample(snapshot: MacHealthSnapshot, assessment: MacHealthAssessment, forceWrite: Bool) {
        guard let historyStore else { return }
        if !forceWrite, let last = lastHistoryWriteAt, snapshot.capturedAt.timeIntervalSince(last) < 30 {
            return
        }
        let batteryPct: Int? = {
            if case .present(let details) = snapshot.battery.presence { return details.chargePercent }
            return nil
        }()
        let point = MacHealthHistoryPoint(
            timestamp: snapshot.capturedAt,
            score: assessment.score,
            cpuPercent: snapshot.cpu.totalUsagePercent,
            memoryUsedPercent: snapshot.memory.usedPercent,
            swapUsedBytes: snapshot.memory.swapUsedBytes,
            diskFreeBytes: snapshot.disk.availableImportantBytes,
            peakTemperatureCelsius: snapshot.thermal.peakCelsius,
            thermalLevel: snapshot.thermal.level,
            batteryPercent: batteryPct,
            networkRxBytesPerSecond: snapshot.network.rxBytesPerSecond,
            networkTxBytesPerSecond: snapshot.network.txBytesPerSecond,
            sleepAssertionCount: snapshot.sleepAssertions.count
        )
        try? historyStore.record(point)
        lastHistoryWriteAt = snapshot.capturedAt

        if !didPruneHistory {
            didPruneHistory = true
            try? historyStore.pruneOlderThan(days: 31, now: snapshot.capturedAt)
        }
    }

    private func reconcileBalanceLedger() {
        guard !balancedRecords.isEmpty else { return }
        let beforeCount = balancedRecords.count
        balancedRecords.removeAll { record in
            // Drop records for processes that exited, were reused by a new PID, or are no longer externally backgrounded.
            MacHealthProcessController.isExternallyBackgroundBalanced(record.identity) != true
        }
        if balancedRecords.count != beforeCount {
            saveBalanceLedger()
        }
    }

    private func saveBalanceLedger() {
        if let encoded = try? JSONEncoder().encode(balancedRecords) {
            UserDefaults.standard.set(encoded, forKey: Self.balanceLedgerKey)
        }
    }

    private static func loadBalanceLedger() -> [MacHealthBalanceRecord] {
        guard let data = UserDefaults.standard.data(forKey: balanceLedgerKey),
              let decoded = try? JSONDecoder().decode([MacHealthBalanceRecord].self, from: data) else {
            return []
        }
        return decoded
    }
}

/// Registers an unprivileged Carbon system-wide hotkey (Control-Option-Command-H) with no Accessibility prompt required.
private final class MacHealthGlobalHotkey {
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var callback: (() -> Void)?

    func register(onPress: @escaping () -> Void) {
        unregister()
        callback = onPress

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let handlerStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData in
                guard let userData else { return noErr }
                let instance = Unmanaged<MacHealthGlobalHotkey>.fromOpaque(userData).takeUnretainedValue()
                instance.callback?()
                return noErr
            },
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )
        guard handlerStatus == noErr else { return }

        let hotKeyID = EventHotKeyID(signature: 0x53524D48, id: 1) // 'SRMH'
        let modifiers = UInt32(controlKey | optionKey | cmdKey)
        let status = RegisterEventHotKey(
            UInt32(kVK_ANSI_H),
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if status != noErr {
            unregister()
        }
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
        callback = nil
    }

    deinit {
        unregister()
    }
}
