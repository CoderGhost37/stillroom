import AppKit
import Charts
import PhotoIndex
import SwiftUI

struct MacHealthCommands: Commands {
    @Bindable var controller: MacHealthController
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandMenu("Mac Health") {
            Button("Open Mac Health") {
                NSApplication.shared.activate(ignoringOtherApps: true)
                openWindow(id: "mac-health")
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])

            Button("Run Full Checkup") {
                NSApplication.shared.activate(ignoringOtherApps: true)
                openWindow(id: "mac-health")
                controller.runFullCheckup()
            }
            .disabled(controller.isRunningCheckup)

            Divider()

            Toggle("Menu Bar Vitals", isOn: $controller.menuBarEnabled)
            Toggle("Global Hotkey (⌃⌥⌘H)", isOn: $controller.globalHotkeyEnabled)

            if !controller.balancedRecords.isEmpty {
                Divider()
                Button("Restore \(controller.balancedRecords.count) Balanced Processes") {
                    controller.restoreAllBalanced()
                }
            }
        }
    }
}

struct MacHealthMenuBarLabel: View {
    var controller: MacHealthController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: controller.menuBarSymbol)
            Text(controller.menuBarCompactLabel)
                .monospacedDigit()
        }
        .onAppear {
            controller.onOpenWindowRequested = {
                NSApplication.shared.activate(ignoringOtherApps: true)
                openWindow(id: "mac-health")
            }
        }
    }
}

struct MacHealthMenuBarContent: View {
    @Bindable var controller: MacHealthController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let assessment = controller.assessment, let snapshot = controller.snapshot {
                HStack(alignment: .firstTextBaseline) {
                    Text("Mac Health")
                        .font(.headline)
                    Spacer()
                    Text("\(assessment.score)/100 · \(assessment.verdict.label)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(verdictColor(assessment.verdict))
                        .monospacedDigit()
                }

                Text(assessment.headline)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Divider()

                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    GridRow {
                        Text("CPU").foregroundStyle(.secondary)
                        Text(cpuSummary(snapshot.cpu)).monospacedDigit()
                    }
                    GridRow {
                        Text("Memory").foregroundStyle(.secondary)
                        Text("\(Int(snapshot.memory.usedPercent.rounded()))% · \(snapshot.memory.pressure.label)").monospacedDigit()
                    }
                    GridRow {
                        Text("Disk Free").foregroundStyle(.secondary)
                        Text(Format.bytes(snapshot.disk.availableImportantBytes)).monospacedDigit()
                    }
                    GridRow {
                        Text("Thermal").foregroundStyle(.secondary)
                        Text(thermalSummary(snapshot.thermal)).monospacedDigit()
                    }
                    if case .present(let battery) = snapshot.battery.presence {
                        GridRow {
                            Text("Battery").foregroundStyle(.secondary)
                            Text("\(battery.chargePercent)% · \(battery.isCharging ? "Charging" : (battery.isPluggedIn ? "Plugged In" : "On Battery"))").monospacedDigit()
                        }
                    }
                    GridRow {
                        Text("Network").foregroundStyle(.secondary)
                        Text(networkSummary(snapshot.network)).monospacedDigit()
                    }
                }
                .font(.caption)
            } else {
                Text("Measuring Mac vitals…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            Button("Open Mac Health") {
                openHealthWindow()
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])

            Button(controller.isRunningCheckup ? "Running Checkup…" : "Run Full Checkup") {
                openHealthWindow()
                controller.runFullCheckup()
            }
            .disabled(controller.isRunningCheckup)

            if !controller.balancedRecords.isEmpty {
                Button("Restore \(controller.balancedRecords.count) Balanced Processes") {
                    controller.restoreAllBalanced()
                }
            }

            Divider()

            Toggle("Global Hotkey (⌃⌥⌘H)", isOn: $controller.globalHotkeyEnabled)
            Toggle("Show Menu Bar Vitals", isOn: $controller.menuBarEnabled)
        }
        .padding(12)
        .frame(width: 280)
        .onAppear {
            controller.onOpenWindowRequested = {
                openHealthWindow()
            }
        }
    }

    private func openHealthWindow() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        openWindow(id: "mac-health")
    }
}

struct MacHealthWindowView: View {
    @Bindable var controller: MacHealthController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NavigationSplitView {
            List(MacHealthSection.allCases, selection: $controller.selectedSection) { section in
                Label(section.rawValue, systemImage: section.symbol)
                    .tag(section)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 205, max: 240)
        } detail: {
            VStack(spacing: 0) {
                headerBar
                Divider()
                if let status = controller.statusMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(Palette.accentColor)
                        Text(status)
                            .font(StillroomFont.metadata)
                            .foregroundStyle(Palette.inkColor)
                            .lineLimit(2)
                        Spacer()
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .background(Palette.raisedColor)
                    Divider()
                }

                ScrollView {
                    Group {
                        if let snapshot = controller.snapshot, let assessment = controller.assessment {
                            switch controller.selectedSection {
                            case .overview:
                                MacHealthOverviewSection(controller: controller, snapshot: snapshot, assessment: assessment)
                            case .thermal:
                                MacHealthThermalBatterySection(controller: controller, snapshot: snapshot)
                            case .processes:
                                MacHealthProcessesSection(controller: controller, snapshot: snapshot)
                            case .system:
                                MacHealthSystemSecuritySection(controller: controller, snapshot: snapshot)
                            case .history:
                                MacHealthHistorySection(controller: controller)
                            }
                        } else {
                            VStack(spacing: 12) {
                                ProgressView()
                                Text("Collecting real macOS vitals…")
                                    .font(StillroomFont.control)
                                    .foregroundStyle(Palette.secondaryColor)
                            }
                            .frame(maxWidth: .infinity, minHeight: 360)
                        }
                    }
                    .padding(20)
                }
                .background(Palette.canvasColor)
            }
        }
        .frame(minWidth: 920, minHeight: 620)
        .onAppear {
            controller.onOpenWindowRequested = {
                NSApplication.shared.activate(ignoringOtherApps: true)
                openWindow(id: "mac-health")
            }
            controller.setWindowVisible(true)
        }
        .onDisappear {
            controller.setWindowVisible(false)
        }
        .alert(
            controller.pendingConfirmation?.title ?? "",
            isPresented: Binding(
                get: { controller.pendingConfirmation != nil },
                set: { if !$0 { controller.pendingConfirmation = nil } }
            ),
            presenting: controller.pendingConfirmation
        ) { request in
            Button(request.actionLabel, role: request.isDestructive ? .destructive : nil) {
                controller.confirmPendingAction()
            }
            Button("Cancel", role: .cancel) {
                controller.pendingConfirmation = nil
            }
        } message: { request in
            Text(request.message)
        }
    }

    private var headerBar: some View {
        HStack(spacing: 16) {
            if let assessment = controller.assessment {
                ScoreRingBadge(score: assessment.score, verdict: assessment.verdict)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("Mac Health")
                            .font(StillroomFont.title)
                        Text(assessment.verdict.label)
                            .font(StillroomFont.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(verdictColor(assessment.verdict).opacity(0.16), in: Capsule())
                            .foregroundStyle(verdictColor(assessment.verdict))
                    }
                    Text(assessment.headline)
                        .font(StillroomFont.control)
                        .foregroundStyle(Palette.secondaryColor)
                        .lineLimit(2)
                }
            } else {
                Text("Mac Health")
                    .font(StillroomFont.title)
            }

            Spacer()

            if !controller.balancedRecords.isEmpty {
                Button("Restore \(controller.balancedRecords.count) Balanced") {
                    controller.restoreAllBalanced()
                }
                .buttonStyle(.bordered)
            }

            Button {
                controller.refreshNow(includeSlowProbes: false)
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .disabled(controller.isRefreshing || controller.isRunningCheckup)

            Button {
                controller.runFullCheckup()
            } label: {
                if controller.isRunningCheckup {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Checking…")
                    }
                } else {
                    Label("Run Checkup", systemImage: "stethoscope")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(controller.isRunningCheckup)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(Palette.sidebarColor)
    }
}

// MARK: - Overview Section

private struct MacHealthOverviewSection: View {
    @Bindable var controller: MacHealthController
    let snapshot: MacHealthSnapshot
    let assessment: MacHealthAssessment

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Live Vitals")
                    .font(StillroomFont.section)
                Spacer()
                if let lastCheckup = controller.lastCheckupAt {
                    Text("Last checkup: \(Format.timestamp(lastCheckup))")
                        .font(StillroomFont.caption)
                        .foregroundStyle(Palette.secondaryColor)
                }
            }

            LazyVGrid(columns: columns, spacing: 12) {
                VitalCard(
                    title: "CPU & Load",
                    symbol: "cpu",
                    primary: cpuSummary(snapshot.cpu),
                    secondary: String(format: "Load %.2f · %.2f · %.2f", snapshot.cpu.loadAverage1m, snapshot.cpu.loadAverage5m, snapshot.cpu.loadAverage15m),
                    detail: coreDetail(snapshot.cpu)
                )

                VitalCard(
                    title: "Memory & Swap",
                    symbol: "memorychip",
                    primary: "\(Format.bytes(Int64(snapshot.memory.usedBytes))) / \(Format.bytes(Int64(snapshot.memory.totalBytes)))",
                    secondary: "Pressure: \(snapshot.memory.pressure.label) · \(Int(snapshot.memory.usedPercent.rounded()))%",
                    detail: "Swap \(Format.bytes(Int64(snapshot.memory.swapUsedBytes))) used · Compressed \(Format.bytes(Int64(snapshot.memory.compressedBytes)))"
                )

                VitalCard(
                    title: "Disk & Drive",
                    symbol: "internaldrive",
                    primary: "\(Format.bytes(snapshot.disk.availableImportantBytes)) free",
                    secondary: "\(snapshot.disk.volumeName) · \(Int(snapshot.disk.usedPercent.rounded()))% used",
                    detail: "SMART: \(snapshot.disk.smartStatus.label)"
                )

                VitalCard(
                    title: "Heat & Sensors",
                    symbol: "thermometer.medium",
                    primary: thermalSummary(snapshot.thermal),
                    secondary: fanSummary(snapshot.thermal.fans),
                    detail: snapshot.thermal.sensors.isEmpty
                        ? (snapshot.thermal.sensorNote ?? "Sensors unavailable")
                        : "\(snapshot.thermal.sensors.count) active SMC sensors"
                )

                VitalCard(
                    title: "Battery & Power",
                    symbol: "battery.75percent",
                    primary: batteryPrimary(snapshot.battery),
                    secondary: batterySecondary(snapshot.battery),
                    detail: snapshot.battery.lowPowerMode ? "Low Power Mode enabled" : "Standard power mode"
                )

                VitalCard(
                    title: "Network & Sleep",
                    symbol: "network",
                    primary: networkSummary(snapshot.network),
                    secondary: "\(snapshot.network.interfaceKind) · \(snapshot.network.primaryInterface ?? "No active link")",
                    detail: "\(snapshot.sleepAssertions.count) active sleep \(snapshot.sleepAssertions.count == 1 ? "assertion" : "assertions")"
                )
            }

            if !snapshot.cpu.perCoreUsagePercent.isEmpty {
                HealthSurfaceCard(title: "Per-Core Utilization (\(snapshot.cpu.brandString))") {
                    HStack(alignment: .bottom, spacing: 6) {
                        ForEach(Array(snapshot.cpu.perCoreUsagePercent.enumerated()), id: \.offset) { index, pct in
                            VStack(spacing: 4) {
                                GeometryReader { geo in
                                    VStack {
                                        Spacer(minLength: 0)
                                        RoundedRectangle(cornerRadius: 3)
                                            .fill(pct > 80 ? Color.orange : Palette.accentColor)
                                            .frame(height: max(3, geo.size.height * CGFloat(pct / 100.0)))
                                    }
                                }
                                .frame(height: 44)
                                Text("\(index + 1)")
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(Palette.secondaryColor)
                            }
                        }
                    }
                }
            }

            if !controller.balancedRecords.isEmpty {
                HealthSurfaceCard(title: "Active Load-Balanced Processes (Reversible)") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Using Darwin background scheduling & I/O throttling (PRIO_DARWIN_BG). macOS scheduler manages core placement.")
                            .font(StillroomFont.caption)
                            .foregroundStyle(Palette.secondaryColor)
                        ForEach(controller.balancedRecords) { record in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(record.processName) (PID \(record.identity.pid))")
                                        .font(StillroomFont.controlMedium)
                                    Text("Applied \(Format.timestamp(record.appliedAt))")
                                        .font(StillroomFont.caption)
                                        .foregroundStyle(Palette.secondaryColor)
                                }
                                Spacer()
                                Button("Restore") {
                                    controller.restoreBalancedRecord(record)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }

            HealthSurfaceCard(title: "Checkup Findings (\(assessment.findings.count))") {
                if assessment.findings.isEmpty {
                    Label("No health issues detected in this snapshot.", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(StillroomFont.control)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(assessment.findings) { finding in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: severitySymbol(finding.severity))
                                    .foregroundStyle(severityColor(finding.severity))
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(finding.title)
                                            .font(StillroomFont.controlMedium)
                                        Text("-\(finding.deduction)")
                                            .font(StillroomFont.caption.monospacedDigit())
                                            .foregroundStyle(Palette.secondaryColor)
                                    }
                                    Text(finding.detail)
                                        .font(StillroomFont.metadata)
                                        .foregroundStyle(Palette.secondaryColor)
                                }
                                Spacer()
                                if let action = finding.action {
                                    Button(findingActionLabel(action)) {
                                        controller.triggerFindingAction(action)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                            if finding.id != assessment.findings.last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Thermal, Battery & Sleep Assertions Section

private struct MacHealthThermalBatterySection: View {
    @Bindable var controller: MacHealthController
    let snapshot: MacHealthSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HealthSurfaceCard(title: "Thermal State & Fans") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 16) {
                        LabeledMetric(label: "Thermal Pressure", value: snapshot.thermal.level.label)
                        if let peak = snapshot.thermal.peakCelsius {
                            LabeledMetric(label: "Peak Sensor", value: String(format: "%.1f°C", peak))
                        } else {
                            LabeledMetric(label: "Peak Sensor", value: "Unavailable")
                        }
                        LabeledMetric(label: "Fans", value: fanSummary(snapshot.thermal.fans))
                    }

                    switch snapshot.thermal.fans {
                    case .active(let fans):
                        Divider()
                        ForEach(fans) { fan in
                            HStack {
                                Text(fan.name).font(StillroomFont.controlMedium)
                                Spacer()
                                Text(String(format: "%.0f RPM", fan.currentRPM))
                                    .font(StillroomFont.control.monospacedDigit())
                                if let minRPM = fan.minRPM, let maxRPM = fan.maxRPM {
                                    Text(String(format: "(%.0f–%.0f)", minRPM, maxRPM))
                                        .font(StillroomFont.caption.monospacedDigit())
                                        .foregroundStyle(Palette.secondaryColor)
                                }
                            }
                        }
                    case .fanless:
                        Text("This Mac reports no internal fans (fanless cooling design).")
                            .font(StillroomFont.metadata)
                            .foregroundStyle(Palette.secondaryColor)
                    case .unavailable(let reason):
                        Text("Fan readings unavailable: \(reason)")
                            .font(StillroomFont.metadata)
                            .foregroundStyle(Palette.secondaryColor)
                    }
                }
            }

            HealthSurfaceCard(title: "Hardware Temperature Sensors") {
                if snapshot.thermal.sensors.isEmpty {
                    Text(snapshot.thermal.sensorNote ?? "No temperature sensors could be read unprivileged on this Mac.")
                        .font(StillroomFont.metadata)
                        .foregroundStyle(Palette.secondaryColor)
                } else {
                    let grouped = Dictionary(grouping: snapshot.thermal.sensors, by: \.group)
                    let orderedGroups = grouped.keys.sorted { $0.rawValue < $1.rawValue }
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(orderedGroups, id: \.self) { group in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(group.rawValue)
                                    .font(StillroomFont.caption.weight(.semibold))
                                    .foregroundStyle(Palette.secondaryColor)
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 10)], spacing: 8) {
                                    ForEach(grouped[group] ?? []) { sensor in
                                        HStack {
                                            Text(sensor.label)
                                                .font(StillroomFont.metadata)
                                            Spacer()
                                            Text(String(format: "%.1f°C", sensor.celsius))
                                                .font(StillroomFont.controlMedium.monospacedDigit())
                                                .foregroundStyle(sensor.celsius >= 90 ? .orange : Palette.inkColor)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(Palette.canvasColor, in: RoundedRectangle(cornerRadius: 6))
                                    }
                                }
                            }
                        }
                    }
                }
            }

            HealthSurfaceCard(title: "Battery & Power") {
                switch snapshot.battery.presence {
                case .present(let b):
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 20) {
                            LabeledMetric(label: "Charge", value: "\(b.chargePercent)%")
                            LabeledMetric(label: "State", value: b.isCharging ? "Charging" : (b.isPluggedIn ? "Plugged In" : "On Battery"))
                            if let health = b.healthPercent {
                                LabeledMetric(label: "Health", value: String(format: "%.0f%%", health))
                            }
                            if let cycles = b.cycleCount {
                                LabeledMetric(label: "Cycles", value: "\(cycles)")
                            }
                            if let watts = b.watts {
                                LabeledMetric(label: "Power", value: String(format: "%.1f W", watts))
                            }
                        }
                        HStack(spacing: 20) {
                            if let rawMax = b.rawMaxCapacityMah, let design = b.designCapacityMah {
                                LabeledMetric(label: "Capacity", value: "\(rawMax) / \(design) mAh")
                            }
                            if let temp = b.temperatureCelsius {
                                LabeledMetric(label: "Battery Temp", value: String(format: "%.1f°C", temp))
                            }
                            if let minutes = b.timeRemainingMinutes {
                                LabeledMetric(label: "Time Remaining", value: "\(minutes / 60)h \(minutes % 60)m")
                            }
                            LabeledMetric(label: "Low Power Mode", value: snapshot.battery.lowPowerMode ? "On" : "Off")
                        }
                    }
                case .notPresent:
                    Text("No internal battery detected (desktop Mac).")
                        .font(StillroomFont.metadata)
                        .foregroundStyle(Palette.secondaryColor)
                case .unavailable(let reason):
                    Text("Battery metrics unavailable: \(reason)")
                        .font(StillroomFont.metadata)
                        .foregroundStyle(Palette.secondaryColor)
                }
            }

            HealthSurfaceCard(title: "Active Sleep Assertions (\(snapshot.sleepAssertions.count))") {
                if snapshot.sleepAssertions.isEmpty {
                    Text("No active power assertions preventing display or system sleep.")
                        .font(StillroomFont.metadata)
                        .foregroundStyle(Palette.secondaryColor)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(snapshot.sleepAssertions) { assertion in
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(assertion.processName)
                                            .font(StillroomFont.controlMedium)
                                        Text("PID \(assertion.pid)")
                                            .font(StillroomFont.path)
                                            .foregroundStyle(Palette.secondaryColor)
                                        if assertion.preventsSystemSleep {
                                            TagPill(text: "Prevents Sleep", tint: .orange)
                                        }
                                        if assertion.preventsDisplaySleep {
                                            TagPill(text: "Prevents Display Sleep", tint: .blue)
                                        }
                                    }
                                    Text(assertion.assertionName.isEmpty ? assertion.assertionType : "\(assertion.assertionType): \(assertion.assertionName)")
                                        .font(StillroomFont.caption)
                                        .foregroundStyle(Palette.secondaryColor)
                                        .lineLimit(2)
                                }
                                Spacer()
                            }
                            if assertion.id != snapshot.sleepAssertions.last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Processes, Helpers, AI Agents & Load Balance Section

private struct MacHealthProcessesSection: View {
    @Bindable var controller: MacHealthController
    let snapshot: MacHealthSnapshot

    @State private var filter: MacHealthProcessFilter = .all
    @State private var groupedMode = true
    @State private var searchText = ""
    @State private var expandedGroups: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Picker("Filter", selection: $filter) {
                    ForEach(MacHealthProcessFilter.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Toggle("Group Apps", isOn: $groupedMode)
                    .toggleStyle(.checkbox)

                Spacer()

                TextField("Filter processes…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 190)
            }

            HStack(spacing: 10) {
                let aiCount = controller.aiAgentProcesses.count
                TagPill(text: "\(snapshot.processes.count) total", tint: .secondary)
                TagPill(text: "\(aiCount) AI \(aiCount == 1 ? "agent" : "agents")", tint: .purple)
                TagPill(text: "\(controller.balancedRecords.count) balanced", tint: .blue)
                Spacer()
                let candidates = controller.recommendedBalanceCandidates
                Button("Balance Busy Background (\(candidates.count))") {
                    controller.requestBalance(candidates)
                }
                .buttonStyle(.borderedProminent)
                .disabled(candidates.isEmpty)
            }

            Text("Load Balance applies reversible macOS Darwin background scheduling and I/O throttling (PRIO_DARWIN_BG) to selected current-user processes after re-verifying PID identity. System, root, other-user, and protected desktop processes are excluded.")
                .font(StillroomFont.caption)
                .foregroundStyle(Palette.secondaryColor)

            if groupedMode && filter != .helpers && filter != .balanced {
                VStack(spacing: 8) {
                    ForEach(filteredGroups.prefix(60)) { group in
                        ProcessGroupCard(
                            group: group,
                            isExpanded: expandedGroups.contains(group.id),
                            toggleExpand: {
                                if expandedGroups.contains(group.id) {
                                    expandedGroups.remove(group.id)
                                } else {
                                    expandedGroups.insert(group.id)
                                }
                            },
                            controller: controller
                        )
                    }
                }
            } else {
                VStack(spacing: 6) {
                    ForEach(filteredProcesses.prefix(80)) { entry in
                        ProcessRowView(entry: entry, controller: controller, indented: false)
                    }
                }
            }
        }
    }

    private var filteredProcesses: [MacHealthProcessEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return snapshot.processes.filter { entry in
            switch filter {
            case .all: break
            case .apps: if entry.role != .app { return false }
            case .helpers: if entry.role != .helper { return false }
            case .aiAgents: if !entry.isAIAgent { return false }
            case .busy: if entry.cpuPercent < 10.0 { return false }
            case .balanced: if !entry.isBackgroundThrottled { return false }
            }
            if !query.isEmpty {
                let match = entry.name.lowercased().contains(query)
                    || (entry.bundleIdentifier?.lowercased().contains(query) ?? false)
                    || (entry.aiAgentLabel?.lowercased().contains(query) ?? false)
                    || String(entry.identity.pid).contains(query)
                if !match { return false }
            }
            return true
        }
    }

    private var filteredGroups: [MacHealthProcessGroup] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return controller.processGroups.filter { group in
            switch filter {
            case .all: break
            case .apps: if group.primary.role != .app && group.helpers.isEmpty { return false }
            case .helpers: if group.helpers.isEmpty { return false }
            case .aiAgents: if !group.isAIAgentGroup { return false }
            case .busy: if group.totalCPUPercent < 10.0 { return false }
            case .balanced: if !group.allProcesses.contains(where: \.isBackgroundThrottled) { return false }
            }
            if !query.isEmpty {
                let match = group.displayName.lowercased().contains(query)
                    || (group.aiAgentLabel?.lowercased().contains(query) ?? false)
                    || group.allProcesses.contains(where: { $0.name.lowercased().contains(query) || String($0.identity.pid).contains(query) })
                if !match { return false }
            }
            return true
        }
    }
}

private struct ProcessGroupCard: View {
    let group: MacHealthProcessGroup
    let isExpanded: Bool
    let toggleExpand: () -> Void
    @Bindable var controller: MacHealthController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if !group.helpers.isEmpty {
                    Button(action: toggleExpand) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                            .frame(width: 14)
                    }
                    .buttonStyle(.plain)
                } else {
                    Spacer().frame(width: 14)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(group.displayName)
                            .font(StillroomFont.controlMedium)
                        if !group.helpers.isEmpty {
                            TagPill(text: "+\(group.helpers.count) \(group.helpers.count == 1 ? "helper" : "helpers")", tint: .secondary)
                        }
                        if let ai = group.aiAgentLabel {
                            TagPill(text: "AI · \(ai)", tint: .purple)
                        }
                        if group.allProcesses.contains(where: \.isBackgroundThrottled) {
                            TagPill(text: "Balanced", tint: .blue)
                        }
                    }
                    Text("PID \(group.primary.identity.pid) · \(group.primary.ownership == .currentUser ? "Your Process" : (group.primary.ownership == .stillroomSelf ? "Stillroom" : "System / Other User"))")
                        .font(StillroomFont.caption)
                        .foregroundStyle(Palette.secondaryColor)
                }

                Spacer()

                Text(String(format: "%.1f%% CPU", group.totalCPUPercent))
                    .font(StillroomFont.controlMedium.monospacedDigit())
                    .frame(width: 82, alignment: .trailing)

                Text(Format.bytes(Int64(group.totalMemoryBytes)))
                    .font(StillroomFont.metadata.monospacedDigit())
                    .foregroundStyle(Palette.secondaryColor)
                    .frame(width: 78, alignment: .trailing)

                ProcessActionButtons(entry: group.primary, groupEntries: group.allProcesses, controller: controller)
            }

            if isExpanded && !group.helpers.isEmpty {
                Divider()
                ForEach(group.helpers) { helper in
                    ProcessRowView(entry: helper, controller: controller, indented: true)
                }
            }
        }
        .padding(10)
        .background(Palette.raisedColor, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.borderColor, lineWidth: 1))
    }
}

private struct ProcessRowView: View {
    let entry: MacHealthProcessEntry
    @Bindable var controller: MacHealthController
    let indented: Bool

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.name)
                        .font(indented ? StillroomFont.metadata : StillroomFont.controlMedium)
                    Text("PID \(entry.identity.pid)")
                        .font(StillroomFont.path)
                        .foregroundStyle(Palette.secondaryColor)
                    if entry.role == .helper {
                        TagPill(text: "Helper", tint: .secondary)
                    }
                    if let ai = entry.aiAgentLabel {
                        TagPill(text: "AI · \(ai)", tint: .purple)
                    }
                    if entry.isBackgroundThrottled {
                        TagPill(text: "Balanced", tint: .blue)
                    }
                }
                if !entry.identity.executablePath.isEmpty {
                    Text(entry.identity.executablePath)
                        .font(StillroomFont.path)
                        .foregroundStyle(Palette.secondaryColor)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer()

            Text(String(format: "%.1f%%", entry.cpuPercent))
                .font(StillroomFont.metadata.monospacedDigit())
                .frame(width: 58, alignment: .trailing)

            Text(Format.bytes(Int64(entry.memoryBytes)))
                .font(StillroomFont.metadata.monospacedDigit())
                .foregroundStyle(Palette.secondaryColor)
                .frame(width: 76, alignment: .trailing)

            ProcessActionButtons(entry: entry, groupEntries: [entry], controller: controller)
        }
        .padding(.leading, indented ? 24 : 10)
        .padding(.trailing, 10)
        .padding(.vertical, indented ? 4 : 8)
        .background(indented ? Color.clear : Palette.raisedColor, in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct ProcessActionButtons: View {
    let entry: MacHealthProcessEntry
    let groupEntries: [MacHealthProcessEntry]
    @Bindable var controller: MacHealthController

    var body: some View {
        let eligibility = controller.processEligibility(entry)
        let matchingRecord = controller.balancedRecords.first { $0.identity == entry.identity }

        HStack(spacing: 6) {
            if let matchingRecord {
                Button("Restore") {
                    controller.restoreBalancedRecord(matchingRecord)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else if eligibility == .allowed {
                Button("Balance") {
                    controller.requestBalance(groupEntries)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(entry.isBackgroundThrottled)

                Menu {
                    Button("Quit \(entry.name)…") {
                        controller.requestQuit(entry, force: false)
                    }
                    Button("Force Quit \(entry.name)…", role: .destructive) {
                        controller.requestQuit(entry, force: true)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .frame(width: 24)
            } else {
                Text("Protected")
                    .font(StillroomFont.caption)
                    .foregroundStyle(Palette.secondaryColor)
                    .frame(width: 72, alignment: .trailing)
            }
        }
    }
}

// MARK: - System, Security, Backups, Updates, Stability & Startup Section

private struct MacHealthSystemSecuritySection: View {
    @Bindable var controller: MacHealthController
    let snapshot: MacHealthSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HealthSurfaceCard(title: "Security Posture") {
                VStack(alignment: .leading, spacing: 10) {
                    SecurityRow(label: "FileVault Disk Encryption", value: snapshot.security.fileVault.label, ok: snapshot.security.fileVault == .on)
                    Divider()
                    SecurityRow(label: "Gatekeeper App Verification", value: snapshot.security.gatekeeper.label, ok: snapshot.security.gatekeeper == .enabled)
                    Divider()
                    SecurityRow(
                        label: "Application Firewall",
                        value: "\(snapshot.security.firewall.label) · Stealth Mode: \(snapshot.security.stealthMode.label)",
                        ok: {
                            if case .enabled = snapshot.security.firewall { return true }
                            return false
                        }()
                    )
                    HStack {
                        Button("Privacy & Security Settings") {
                            controller.openSystemSettings("x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Button("Network Firewall Settings") {
                            controller.openSystemSettings("x-apple.systempreferences:com.apple.Network-Settings.extension")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }

            HealthSurfaceCard(title: "Backups & macOS Updates") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Time Machine")
                                .font(StillroomFont.controlMedium)
                            Text(timeMachineDetail(snapshot.backupsAndUpdates.timeMachine))
                                .font(StillroomFont.metadata)
                                .foregroundStyle(Palette.secondaryColor)
                        }
                        Spacer()
                        Button("Time Machine Settings") {
                            controller.openSystemSettings("x-apple.systempreferences:com.apple.Time-Machine-Settings.extension")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Divider()
                    let su = snapshot.backupsAndUpdates.softwareUpdate
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("macOS Software Updates (\(su.osVersionString))")
                                .font(StillroomFont.controlMedium)
                            Text("Auto-download: \(boolLabel(su.automaticDownload)) · Auto macOS install: \(boolLabel(su.automaticMacOSInstall)) · Security responses: \(boolLabel(su.criticalSecurityInstall))")
                                .font(StillroomFont.metadata)
                                .foregroundStyle(Palette.secondaryColor)
                            if !su.pendingUpdates.isEmpty {
                                Text("Pending: \(su.pendingUpdates.joined(separator: ", "))")
                                    .font(StillroomFont.caption)
                                    .foregroundStyle(.orange)
                            } else if let note = su.note {
                                Text(note)
                                    .font(StillroomFont.caption)
                                    .foregroundStyle(Palette.secondaryColor)
                            }
                        }
                        Spacer()
                        Button("Software Update") {
                            controller.openSystemSettings("x-apple.systempreferences:com.apple.Software-Update-Settings.extension")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }

            HealthSurfaceCard(title: "Stability & Diagnostic Reports") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 24) {
                        LabeledMetric(label: "Uptime", value: uptimeString(snapshot.stability.uptimeSeconds))
                        LabeledMetric(label: "Crashes (24h)", value: "\(snapshot.stability.crashes24h)")
                        LabeledMetric(label: "Crashes (7d)", value: "\(snapshot.stability.crashes7d)")
                        LabeledMetric(label: "Hangs (7d)", value: "\(snapshot.stability.hangs7d)")
                        LabeledMetric(label: "Kernel Panics (7d)", value: "\(snapshot.stability.panics7d)")
                    }
                    if !snapshot.stability.recentIncidents.isEmpty {
                        Divider()
                        ForEach(snapshot.stability.recentIncidents.prefix(8)) { incident in
                            HStack {
                                TagPill(
                                    text: incident.kind == .kernelPanic ? "Panic" : (incident.kind == .hang ? "Hang" : "Crash"),
                                    tint: incident.kind == .kernelPanic ? .red : .orange
                                )
                                Text(incident.processName)
                                    .font(StillroomFont.controlMedium)
                                Spacer()
                                Text(Format.timestamp(incident.occurredAt))
                                    .font(StillroomFont.caption)
                                    .foregroundStyle(Palette.secondaryColor)
                                Button("Reveal") {
                                    controller.revealInFinder(path: incident.filePath)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    } else {
                        Text("No crash, hang, or panic reports found in DiagnosticReports over the last 7 days.")
                            .font(StillroomFont.metadata)
                            .foregroundStyle(Palette.secondaryColor)
                    }
                }
            }

            HealthSurfaceCard(title: "Startup Items (\(snapshot.startup.enabledCount) enabled / \(snapshot.startup.items.count) total)") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(snapshot.startup.loginItemsNote)
                            .font(StillroomFont.caption)
                            .foregroundStyle(Palette.secondaryColor)
                        Spacer()
                        Button("Login Items Settings") {
                            controller.openSystemSettings("x-apple.systempreferences:com.apple.LoginItems-Settings.extension")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    if snapshot.startup.items.isEmpty {
                        Text("No third-party LaunchAgents or LaunchDaemons plists found.")
                            .font(StillroomFont.metadata)
                            .foregroundStyle(Palette.secondaryColor)
                    } else {
                        Divider()
                        ForEach(snapshot.startup.items.prefix(30)) { item in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(item.label)
                                            .font(StillroomFont.controlMedium)
                                        TagPill(text: item.scope.rawValue, tint: .secondary)
                                        if item.isDisabled {
                                            TagPill(text: "Disabled", tint: .orange)
                                        }
                                        if item.runAtLoad {
                                            TagPill(text: "RunAtLoad", tint: .blue)
                                        }
                                    }
                                    if let program = item.program {
                                        Text(program)
                                            .font(StillroomFont.path)
                                            .foregroundStyle(Palette.secondaryColor)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                                Spacer()
                                Button("Reveal") {
                                    controller.revealInFinder(path: item.plistPath)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            if item.id != snapshot.startup.items.prefix(30).last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Local Persisted History Section (Hour / Day / Week / Month)

private struct MacHealthHistorySection: View {
    @Bindable var controller: MacHealthController

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Picker("Range", selection: $controller.historyRange) {
                    ForEach(MacHealthHistoryRange.allCases) { range in
                        Text(range.title).tag(range)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 260)

                Picker("Metric", selection: $controller.historyMetric) {
                    ForEach(MacHealthHistoryMetric.allCases) { metric in
                        Text(metric.rawValue).tag(metric)
                    }
                }
                .frame(width: 170)

                Spacer()

                Text("Stored locally only")
                    .font(StillroomFont.caption)
                    .foregroundStyle(Palette.secondaryColor)
            }

            if let warning = controller.historyStoreWarning {
                Text(warning)
                    .font(StillroomFont.caption)
                    .foregroundStyle(.orange)
            }

            let series = chartSeries
            HealthSurfaceCard(title: "\(controller.historyMetric.rawValue) — Last \(controller.historyRange.title)") {
                if series.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("No recorded points yet for this metric and window.")
                            .font(StillroomFont.control)
                        Text("Samples are written locally every 30 seconds while Mac Health or Menu Bar Vitals are active, and immediately after each checkup.")
                            .font(StillroomFont.caption)
                            .foregroundStyle(Palette.secondaryColor)
                    }
                    .frame(maxWidth: .infinity, minHeight: 200, alignment: .leading)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        Chart(series) { point in
                            AreaMark(
                                x: .value("Time", point.timestamp),
                                y: .value(controller.historyMetric.rawValue, point.value)
                            )
                            .foregroundStyle(Palette.accentColor.opacity(0.16))
                            LineMark(
                                x: .value("Time", point.timestamp),
                                y: .value(controller.historyMetric.rawValue, point.value)
                            )
                            .foregroundStyle(Palette.accentColor)
                            .interpolationMethod(.catmullRom)
                        }
                        .frame(height: 240)

                        let values = series.map(\.value)
                        if let minVal = values.min(), let maxVal = values.max() {
                            let avgVal = values.reduce(0, +) / Double(values.count)
                            HStack(spacing: 24) {
                                LabeledMetric(label: "Samples", value: "\(series.count)")
                                LabeledMetric(label: "Min", value: formatMetricValue(minVal))
                                LabeledMetric(label: "Average", value: formatMetricValue(avgVal))
                                LabeledMetric(label: "Max", value: formatMetricValue(maxVal))
                            }
                        }
                    }
                }
            }
        }
        .onAppear {
            controller.reloadHistory()
        }
    }

    private struct ChartPoint: Identifiable {
        let id: Double
        let timestamp: Date
        let value: Double
    }

    private var chartSeries: [ChartPoint] {
        controller.historyPoints.compactMap { point in
            let val: Double?
            switch controller.historyMetric {
            case .score:
                val = Double(point.score)
            case .cpu:
                val = point.cpuPercent
            case .memory:
                val = point.memoryUsedPercent
            case .temperature:
                val = point.peakTemperatureCelsius
            case .network:
                if let rx = point.networkRxBytesPerSecond, let tx = point.networkTxBytesPerSecond {
                    val = (rx + tx) / 1024.0
                } else {
                    val = nil
                }
            }
            guard let val else { return nil }
            return ChartPoint(id: point.id, timestamp: point.timestamp, value: val)
        }
    }

    private func formatMetricValue(_ value: Double) -> String {
        switch controller.historyMetric {
        case .score: return String(format: "%.0f / 100", value)
        case .cpu, .memory: return String(format: "%.1f%%", value)
        case .temperature: return String(format: "%.1f°C", value)
        case .network: return String(format: "%.1f KB/s", value)
        }
    }
}

// MARK: - Reusable UI Components & Formatting Helpers

private struct ScoreRingBadge: View {
    let score: Int
    let verdict: MacHealthVerdict

    var body: some View {
        ZStack {
            Circle()
                .stroke(Palette.borderColor, lineWidth: 5)
            Circle()
                .trim(from: 0, to: CGFloat(score) / 100.0)
                .stroke(verdictColor(verdict), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(score)")
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .monospacedDigit()
        }
        .frame(width: 48, height: 48)
    }
}

private struct VitalCard: View {
    let title: String
    let symbol: String
    let primary: String
    let secondary: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .foregroundStyle(Palette.accentColor)
                Text(title)
                    .font(StillroomFont.caption.weight(.semibold))
                    .foregroundStyle(Palette.secondaryColor)
            }
            Text(primary)
                .font(.system(size: 16, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(secondary)
                .font(StillroomFont.metadata)
                .foregroundStyle(Palette.inkColor)
                .lineLimit(1)
            Text(detail)
                .font(StillroomFont.caption)
                .foregroundStyle(Palette.secondaryColor)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Palette.raisedColor, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.borderColor, lineWidth: 1))
    }
}

private struct HealthSurfaceCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(StillroomFont.section)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Palette.raisedColor, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.borderColor, lineWidth: 1))
    }
}

private struct LabeledMetric: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(StillroomFont.caption)
                .foregroundStyle(Palette.secondaryColor)
            Text(value)
                .font(StillroomFont.controlMedium.monospacedDigit())
        }
    }
}

private struct SecurityRow: View {
    let label: String
    let value: String
    let ok: Bool

    var body: some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? .green : .orange)
            Text(label)
                .font(StillroomFont.controlMedium)
            Spacer()
            Text(value)
                .font(StillroomFont.metadata)
                .foregroundStyle(Palette.secondaryColor)
        }
    }
}

private struct TagPill: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
            .foregroundStyle(tint)
    }
}

private func verdictColor(_ verdict: MacHealthVerdict) -> Color {
    switch verdict {
    case .good: return .green
    case .attention: return .orange
    case .critical: return .red
    }
}

private func severityColor(_ severity: MacHealthSeverity) -> Color {
    switch severity {
    case .info: return .blue
    case .warning: return .orange
    case .critical: return .red
    }
}

private func severitySymbol(_ severity: MacHealthSeverity) -> String {
    switch severity {
    case .info: return "info.circle.fill"
    case .warning: return "exclamationmark.triangle.fill"
    case .critical: return "xmark.octagon.fill"
    }
}

private func findingActionLabel(_ action: MacHealthFindingAction) -> String {
    switch action {
    case .openSystemSettings(_, let label): return label
    case .suggestBalanceBusyProcesses: return "Balance Load…"
    case .inspectSection: return "Inspect"
    }
}

private func cpuSummary(_ cpu: MacHealthCPUSnapshot) -> String {
    if let total = cpu.totalUsagePercent {
        return String(format: "%.0f%% active", total)
    }
    return String(format: "Load %.2f", cpu.loadAverage1m)
}

private func coreDetail(_ cpu: MacHealthCPUSnapshot) -> String {
    if let p = cpu.performanceCores, let e = cpu.efficiencyCores {
        return "\(cpu.logicalCores) cores (\(p)P + \(e)E) · \(cpu.architecture)"
    }
    return "\(cpu.logicalCores) logical cores · \(cpu.architecture)"
}

private func thermalSummary(_ thermal: MacHealthThermalSnapshot) -> String {
    if let peak = thermal.peakCelsius {
        return String(format: "%@ · %.0f°C peak", thermal.level.label, peak)
    }
    return thermal.level.label
}

private func fanSummary(_ fans: MacHealthFanReport) -> String {
    switch fans {
    case .active(let list):
        let maxRPM = list.map(\.currentRPM).max() ?? 0
        return String(format: "%d %@ · %.0f RPM", list.count, list.count == 1 ? "fan" : "fans", maxRPM)
    case .fanless:
        return "Fanless Mac"
    case .unavailable:
        return "Fans unavailable"
    }
}

private func batteryPrimary(_ battery: MacHealthBatterySnapshot) -> String {
    switch battery.presence {
    case .present(let b):
        return "\(b.chargePercent)% · \(b.isCharging ? "Charging" : (b.isPluggedIn ? "Plugged In" : "On Battery"))"
    case .notPresent:
        return "Desktop Mac"
    case .unavailable:
        return "Unavailable"
    }
}

private func batterySecondary(_ battery: MacHealthBatterySnapshot) -> String {
    switch battery.presence {
    case .present(let b):
        var parts: [String] = []
        if let health = b.healthPercent { parts.append(String(format: "%.0f%% health", health)) }
        if let cycles = b.cycleCount { parts.append("\(cycles) cycles") }
        if let watts = b.watts { parts.append(String(format: "%.1f W", watts)) }
        return parts.isEmpty ? "Internal battery" : parts.joined(separator: " · ")
    case .notPresent:
        return "No internal battery"
    case .unavailable(let reason):
        return reason
    }
}

private func networkSummary(_ net: MacHealthNetworkSnapshot) -> String {
    guard net.status == .connected else { return net.status.label }
    if let rx = net.rxBytesPerSecond, let tx = net.txBytesPerSecond {
        return "↓ \(formatRate(rx)) · ↑ \(formatRate(tx))"
    }
    return net.ipAddresses.first ?? "Connected"
}

private func formatRate(_ bytesPerSec: Double) -> String {
    if bytesPerSec >= 1_048_576 {
        return String(format: "%.1f MB/s", bytesPerSec / 1_048_576)
    }
    if bytesPerSec >= 1024 {
        return String(format: "%.0f KB/s", bytesPerSec / 1024)
    }
    return String(format: "%.0f B/s", bytesPerSec)
}

private func timeMachineDetail(_ tm: MacHealthTimeMachineStatus) -> String {
    switch tm {
    case .configured(let dest, let latest, let running, let pct):
        var parts: [String] = []
        if let dest { parts.append("Destination: \(dest)") }
        if running {
            if let pct { parts.append(String(format: "Backing up (%.0f%%)", pct * 100)) }
            else { parts.append("Backup in progress") }
        } else if let latest {
            parts.append("Latest: \(Format.timestamp(latest))")
        } else {
            parts.append("Latest backup not mounted")
        }
        return parts.joined(separator: " · ")
    case .notConfigured:
        return "No backup destination configured."
    case .unavailable(let reason):
        return "Unavailable: \(reason)"
    }
}

private func boolLabel(_ value: Bool?) -> String {
    guard let value else { return "Unknown" }
    return value ? "On" : "Off"
}

private func uptimeString(_ seconds: TimeInterval) -> String {
    let total = Int(max(0, seconds))
    let days = total / 86_400
    let hours = (total % 86_400) / 3600
    let minutes = (total % 3600) / 60
    if days > 0 { return "\(days)d \(hours)h" }
    if hours > 0 { return "\(hours)h \(minutes)m" }
    return "\(minutes)m"
}
