import Foundation

public enum MacHealthParsers {
    public static func parseFileVaultStatus(_ output: String, exitCode: Int32) -> MacHealthFileVaultState {
        let lower = output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("filevault is on") {
            return .on
        }
        if lower.contains("encryption in progress") {
            return .inProgress("Encrypting")
        }
        if lower.contains("decryption in progress") {
            return .inProgress("Decrypting")
        }
        if lower.contains("filevault is off") {
            return .off
        }
        let reason = lower.isEmpty ? "exit \(exitCode)" : output.trimmingCharacters(in: .whitespacesAndNewlines)
        return .unavailable(reason)
    }

    public static func parseGatekeeperStatus(_ output: String, exitCode: Int32) -> MacHealthGatekeeperState {
        let lower = output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("assessments enabled") {
            return .enabled
        }
        if lower.contains("assessments disabled") {
            return .disabled
        }
        let reason = lower.isEmpty ? "exit \(exitCode)" : output.trimmingCharacters(in: .whitespacesAndNewlines)
        return .unavailable(reason)
    }

    public static func parseFirewallState(_ output: String, exitCode: Int32) -> MacHealthFirewallState {
        let lower = output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("state = 2") || lower.contains("block all incoming") {
            return .enabled(blockAllIncoming: true)
        }
        if lower.contains("state = 1") || lower.contains("firewall is enabled") {
            return .enabled(blockAllIncoming: false)
        }
        if lower.contains("state = 0") || lower.contains("firewall is disabled") {
            return .disabled
        }
        let reason = lower.isEmpty ? "exit \(exitCode)" : output.trimmingCharacters(in: .whitespacesAndNewlines)
        return .unavailable(reason)
    }

    public static func parseFirewallStealthMode(_ output: String, exitCode: Int32) -> MacHealthToggleState {
        let lower = output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("stealth mode is on") || lower.contains("enabled") {
            return .on
        }
        if lower.contains("stealth mode is off") || lower.contains("disabled") {
            return .off
        }
        let reason = lower.isEmpty ? "exit \(exitCode)" : output.trimmingCharacters(in: .whitespacesAndNewlines)
        return .unavailable(reason)
    }

    public struct DiskutilParsedInfo: Equatable, Sendable {
        public let deviceNode: String?
        public let fileSystem: String?
        public let driveProtocol: String?
        public let isSolidState: Bool?
        public let smartStatus: MacHealthSMARTStatus
    }

    public static func parseDiskutilInfo(_ output: String, exitCode: Int32) -> DiskutilParsedInfo {
        guard exitCode == 0, !output.isEmpty else {
            return DiskutilParsedInfo(
                deviceNode: nil,
                fileSystem: nil,
                driveProtocol: nil,
                isSolidState: nil,
                smartStatus: .unavailable("diskutil exited \(exitCode)")
            )
        }

        var fields: [String: String] = [:]
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty && !value.isEmpty {
                fields[key] = value
            }
        }

        let solidState: Bool? = {
            guard let raw = fields["Solid State"]?.lowercased() else { return nil }
            if raw == "yes" { return true }
            if raw == "no" { return false }
            return nil
        }()

        let smartStatus: MacHealthSMARTStatus = {
            guard let raw = fields["SMART Status"] else {
                return .unavailable("Not reported")
            }
            let lower = raw.lowercased()
            if lower.contains("verified") {
                return .verified
            }
            if lower.contains("not supported") {
                return .notSupported
            }
            if lower.contains("failing") || lower.contains("fail") {
                return .failing(raw)
            }
            return .unavailable(raw)
        }()

        return DiskutilParsedInfo(
            deviceNode: fields["Device Node"],
            fileSystem: fields["File System Personality"] ?? fields["Name (User Visible)"],
            driveProtocol: fields["Protocol"],
            isSolidState: solidState,
            smartStatus: smartStatus
        )
    }

    public static func parseTimeMachine(
        destinationOutput: String,
        destinationExit: Int32,
        statusOutput: String,
        latestBackupOutput: String,
        latestBackupExit: Int32
    ) -> MacHealthTimeMachineStatus {
        let destLower = destinationOutput.lowercased()
        if destLower.contains("no destinations configured") {
            return .notConfigured
        }

        var destinationName: String?
        for line in destinationOutput.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Name") {
                if let colon = trimmed.firstIndex(of: ":") {
                    destinationName = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    break
                }
            }
        }

        if destinationExit != 0 && destinationName == nil {
            let reason = destinationOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            return .unavailable(reason.isEmpty ? "tmutil exited \(destinationExit)" : reason)
        }

        let isRunning = statusOutput.contains("Running = 1")
        var percent: Double?
        for line in statusOutput.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Percent =") {
                let raw = trimmed
                    .replacingOccurrences(of: "Percent =", with: "")
                    .replacingOccurrences(of: ";", with: "")
                    .replacingOccurrences(of: "\"", with: "")
                    .trimmingCharacters(in: .whitespaces)
                if let parsed = Double(raw), parsed >= 0 {
                    percent = parsed
                }
            }
        }

        let latestDate: Date? = latestBackupExit == 0 ? parseTimeMachineBackupDate(latestBackupOutput) : nil
        return .configured(
            destinationName: destinationName,
            latestBackup: latestDate,
            isRunning: isRunning,
            percentComplete: percent
        )
    }

    public static func parseTimeMachineBackupDate(_ latestPathOutput: String) -> Date? {
        let trimmed = latestPathOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let component = URL(fileURLWithPath: trimmed).lastPathComponent
        let clean = component.replacingOccurrences(of: ".backup", with: "")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.date(from: clean)
    }

    public static func parseSoftwareUpdatePlist(_ dictionary: [String: Any], osVersionString: String) -> MacHealthSoftwareUpdateStatus {
        let autoDownload = dictionary["AutomaticDownload"] as? Bool
        let autoMacOS = dictionary["AutomaticallyInstallMacOSUpdates"] as? Bool
        let critical = dictionary["CriticalUpdateInstall"] as? Bool
        let lastCheck = dictionary["LastFullSuccessfulDate"] as? Date ?? dictionary["LastSuccessfulDate"] as? Date

        var pending: [String] = []
        if let recommended = dictionary["RecommendedUpdates"] as? [[String: Any]] {
            for item in recommended {
                if let display = item["Display Name"] as? String, !display.isEmpty {
                    pending.append(display)
                } else if let key = item["Product Key"] as? String, !key.isEmpty {
                    pending.append(key)
                }
            }
        }

        let note = lastCheck == nil ? "Read from local macOS Software Update preferences." : nil
        return MacHealthSoftwareUpdateStatus(
            osVersionString: osVersionString,
            automaticDownload: autoDownload,
            automaticMacOSInstall: autoMacOS,
            criticalSecurityInstall: critical,
            pendingUpdates: pending,
            lastSuccessfulCheck: lastCheck,
            note: note
        )
    }

    public static func decodeSMCValue(dataType: String, bytes: [UInt8]) -> Double? {
        switch dataType {
        case "flt ":
            guard bytes.count == 4 else { return nil }
            let value = bytes.withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
            guard value.isFinite else { return nil }
            return Double(value)
        case "sp78":
            guard bytes.count == 2 else { return nil }
            let raw = (Int16(bytes[0]) << 8) | Int16(bytes[1])
            return Double(raw) / 256.0
        case "fpe2":
            guard bytes.count == 2 else { return nil }
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / 4.0
        case "ui8 ":
            guard bytes.count == 1 else { return nil }
            return Double(bytes[0])
        case "ui16":
            guard bytes.count == 2 else { return nil }
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw)
        case "ui32":
            guard bytes.count == 4 else { return nil }
            let raw = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
            return Double(raw)
        default:
            return nil
        }
    }

    public static func classifyDiagnosticReport(fileName: String, modifiedAt: Date, filePath: String) -> MacHealthStabilityIncident? {
        let lower = fileName.lowercased()
        let kind: MacHealthIncidentKind?
        if lower.contains("panic") {
            kind = .kernelPanic
        } else if lower.hasSuffix(".hang") || lower.hasSuffix(".spin") || lower.contains(".cpu_resource.") || lower.contains(".wakeups_resource.") {
            kind = .hang
        } else if lower.hasSuffix(".ips") || lower.hasSuffix(".crash") {
            if lower.hasPrefix("jetsam") || lower.hasPrefix("analytics") || lower.hasPrefix("sysdiagnose") {
                kind = nil
            } else {
                kind = .crash
            }
        } else {
            kind = nil
        }

        guard let resolvedKind = kind else { return nil }
        let processName: String = {
            if resolvedKind == .kernelPanic {
                return "Kernel Panic"
            }
            if let range = fileName.range(of: "-20") {
                return String(fileName[..<range.lowerBound])
            }
            if let range = fileName.range(of: "_20") {
                return String(fileName[..<range.lowerBound])
            }
            return URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
        }()

        return MacHealthStabilityIncident(
            id: filePath,
            processName: processName.isEmpty ? fileName : processName,
            kind: resolvedKind,
            occurredAt: modifiedAt,
            filePath: filePath
        )
    }

    public static func parseLaunchPlist(_ dictionary: [String: Any], scope: MacHealthStartupScope, path: String) -> MacHealthStartupItem? {
        guard let label = dictionary["Label"] as? String, !label.isEmpty else { return nil }
        let program: String? = {
            if let direct = dictionary["Program"] as? String, !direct.isEmpty {
                return direct
            }
            if let args = dictionary["ProgramArguments"] as? [String], let first = args.first, !first.isEmpty {
                return first
            }
            return nil
        }()
        let runAtLoad = (dictionary["RunAtLoad"] as? Bool) ?? false
        let keepAlive: Bool = {
            if let flag = dictionary["KeepAlive"] as? Bool { return flag }
            if let dict = dictionary["KeepAlive"] as? [String: Any], !dict.isEmpty { return true }
            return false
        }()
        let disabled = (dictionary["Disabled"] as? Bool) ?? false

        return MacHealthStartupItem(
            id: "\(scope.rawValue):\(label):\(path)",
            label: label,
            program: program,
            scope: scope,
            runAtLoad: runAtLoad,
            keepAlive: keepAlive,
            isDisabled: disabled,
            plistPath: path
        )
    }
}

public enum MacHealthProcessClassifier {
    private struct AIAgentRule {
        let label: String
        let tokens: [String]
    }

    private static let aiAgentRules: [AIAgentRule] = [
        AIAgentRule(label: "Claude", tokens: ["com.anthropic.claudefordesktop", "claude.app", "/claude", "claude-code"]),
        AIAgentRule(label: "Codex", tokens: ["codex", "openai.codex"]),
        AIAgentRule(label: "Cursor", tokens: ["com.todesktop.230313mzl4w4u92", "cursor.app", "cursor helper"]),
        AIAgentRule(label: "Antigravity", tokens: ["antigravity", "language_server_macos"]),
        AIAgentRule(label: "ChatGPT", tokens: ["com.openai.chat", "chatgpt.app"]),
        AIAgentRule(label: "Ollama", tokens: ["ollama", "com.electron.ollama"]),
        AIAgentRule(label: "LM Studio", tokens: ["lm studio", "lmstudio"]),
        AIAgentRule(label: "llama.cpp", tokens: ["llama-server", "llama-cli", "llama.cpp"]),
        AIAgentRule(label: "MLX", tokens: ["mlx_lm", "mlx-lm"]),
        AIAgentRule(label: "Aider", tokens: ["aider"]),
        AIAgentRule(label: "Goose", tokens: ["goose-cli", "/goose"]),
        AIAgentRule(label: "OpenCode", tokens: ["opencode"]),
        AIAgentRule(label: "GitHub Copilot", tokens: ["copilot-agent", "copilot-language-server"]),
        AIAgentRule(label: "Windsurf", tokens: ["windsurf.app", "codeium"])
    ]

    private static let helperNameTokens = [
        "helper", "renderer", "gpu", "plugin", "extension", "webcontent",
        "networking", "utility", "crashpad", "xpc", "worker", "broker"
    ]

    public static let protectedSystemNames: Set<String> = [
        "kernel_task", "launchd", "WindowServer", "loginwindow", "Finder", "Dock",
        "SystemUIServer", "ControlCenter", "NotificationCenter", "cfprefsd",
        "distnoted", "lsd", "trustd", "securityd", "coreaudiod", "bluetoothd",
        "powerd", "runningboardd", "UserEventAgent", "mds", "mds_stores",
        "spotlightknowledged", "universalaccessd", "tccd", "syslogd", "configd"
    ]

    public static func detectAIAgent(name: String, bundleIdentifier: String?, executablePath: String) -> String? {
        let haystack = [name, bundleIdentifier ?? "", executablePath].joined(separator: " ").lowercased()
        for rule in aiAgentRules {
            if rule.tokens.contains(where: { haystack.contains($0) }) {
                return rule.label
            }
        }
        return nil
    }

    public static func enclosingAppBundlePath(for executablePath: String) -> String? {
        guard !executablePath.isEmpty else { return nil }
        let components = executablePath.split(separator: "/").map(String.init)
        var built = ""
        var topAppPath: String?
        for part in components {
            built += "/" + part
            if part.hasSuffix(".app") {
                // Keep the outermost .app bundle so nested Helper.app processes roll up under their parent app.
                topAppPath = built
                break
            }
        }
        return topAppPath
    }

    public static func classifyRole(
        name: String,
        executablePath: String,
        isRegularApp: Bool,
        ownership: MacHealthProcessOwnership,
        enclosingBundlePath: String?
    ) -> MacHealthProcessRole {
        if ownership == .systemOrOtherUser {
            return .system
        }
        if isRegularApp {
            return .app
        }
        let lowerName = name.lowercased()
        let lowerPath = executablePath.lowercased()
        if lowerPath.contains(".appex/") || lowerPath.contains(".xpc/") || lowerPath.contains("frameworks/") {
            return .helper
        }
        if enclosingBundlePath != nil, helperNameTokens.contains(where: { lowerName.contains($0) || lowerPath.contains($0) }) {
            return .helper
        }
        if enclosingBundlePath != nil {
            return .helper
        }
        return .background
    }

    public static func groupProcesses(_ entries: [MacHealthProcessEntry]) -> [MacHealthProcessGroup] {
        var buckets: [String: [MacHealthProcessEntry]] = [:]
        var order: [String] = []

        for entry in entries {
            let key: String
            if let bundlePath = entry.bundlePath ?? enclosingAppBundlePath(for: entry.identity.executablePath) {
                key = "app:\(bundlePath)"
            } else {
                key = "pid:\(entry.identity.pid)"
            }
            if buckets[key] == nil {
                order.append(key)
            }
            buckets[key, default: []].append(entry)
        }

        var groups: [MacHealthProcessGroup] = []
        groups.reserveCapacity(order.count)

        for key in order {
            guard let members = buckets[key], !members.isEmpty else { continue }
            let sorted = members.sorted { lhs, rhs in
                if lhs.role == .app, rhs.role != .app { return true }
                if rhs.role == .app, lhs.role != .app { return false }
                if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
                return lhs.memoryBytes > rhs.memoryBytes
            }
            let primary = sorted[0]
            let helpers = Array(sorted.dropFirst())
            let totalCPU = members.reduce(0.0) { $0 + $1.cpuPercent }
            let totalMemory = members.reduce(UInt64(0)) { $0 + $1.memoryBytes }
            let aiLabel = members.compactMap(\.aiAgentLabel).first
            let displayName: String = {
                if let bundleName = primary.bundleName, !bundleName.isEmpty {
                    return bundleName
                }
                if let bundlePath = primary.bundlePath ?? enclosingAppBundlePath(for: primary.identity.executablePath) {
                    return URL(fileURLWithPath: bundlePath).deletingPathExtension().lastPathComponent
                }
                return primary.name
            }()

            groups.append(MacHealthProcessGroup(
                id: key,
                displayName: displayName,
                bundleIdentifier: primary.bundleIdentifier,
                primary: primary,
                helpers: helpers,
                totalCPUPercent: totalCPU,
                totalMemoryBytes: totalMemory,
                isAIAgentGroup: aiLabel != nil,
                aiAgentLabel: aiLabel
            ))
        }

        return groups.sorted { lhs, rhs in
            if lhs.totalCPUPercent != rhs.totalCPUPercent {
                return lhs.totalCPUPercent > rhs.totalCPUPercent
            }
            return lhs.totalMemoryBytes > rhs.totalMemoryBytes
        }
    }
}

public enum MacHealthProcessPolicy {
    public static func eligibility(
        for process: MacHealthProcessEntry,
        currentUID: UInt32,
        selfPID: Int32
    ) -> MacHealthPolicyDecision {
        if process.identity.pid <= 1 {
            return .rejected(.invalidPID)
        }
        if process.identity.pid == selfPID || process.ownership == .stillroomSelf {
            return .rejected(.stillroomSelf)
        }
        if process.identity.uid != currentUID || process.ownership == .systemOrOtherUser {
            return .rejected(.systemOrOtherUser)
        }
        if MacHealthProcessClassifier.protectedSystemNames.contains(process.name) {
            return .rejected(.protectedProcess(process.name))
        }
        if process.identity.executablePath.hasPrefix("/System/Library/") || process.identity.executablePath.hasPrefix("/usr/libexec/") {
            return .rejected(.protectedProcess(process.name))
        }
        return .allowed
    }

    public static func balanceEligibility(
        for process: MacHealthProcessEntry,
        currentUID: UInt32,
        selfPID: Int32
    ) -> MacHealthPolicyDecision {
        switch eligibility(for: process, currentUID: currentUID, selfPID: selfPID) {
        case .rejected(let rejection):
            return .rejected(rejection)
        case .allowed:
            if process.isBackgroundThrottled {
                return .rejected(.alreadyBalanced)
            }
            return .allowed
        }
    }

    public static func verifyIdentity(
        expected: MacHealthProcessIdentity,
        live: MacHealthProcessIdentity?
    ) -> MacHealthPolicyDecision {
        guard let live else {
            return .rejected(.processExited)
        }
        guard live.pid == expected.pid,
              live.uid == expected.uid,
              live.startTimeSeconds == expected.startTimeSeconds,
              live.startTimeMicroseconds == expected.startTimeMicroseconds,
              live.executablePath == expected.executablePath else {
            return .rejected(.identityMismatch)
        }
        return .allowed
    }

    public static func recommendBalanceCandidates(
        from processes: [MacHealthProcessEntry],
        currentUID: UInt32,
        selfPID: Int32,
        cpuThreshold: Double = 25.0
    ) -> [MacHealthProcessEntry] {
        processes
            .filter { entry in
                guard !entry.isFrontmost else { return false }
                guard entry.cpuPercent >= cpuThreshold else { return false }
                return balanceEligibility(for: entry, currentUID: currentUID, selfPID: selfPID) == .allowed
            }
            .sorted { $0.cpuPercent > $1.cpuPercent }
    }
}

public enum MacHealthScoring {
    public static func evaluate(_ snapshot: MacHealthSnapshot) -> MacHealthAssessment {
        var score = 100
        var findings: [MacHealthFinding] = []

        func add(_ finding: MacHealthFinding) {
            findings.append(finding)
            score -= finding.deduction
        }

        // 1. CPU & Load
        if let totalCPU = snapshot.cpu.totalUsagePercent {
            if totalCPU >= 90 {
                let busyPIDs = snapshot.processes.filter { $0.ownership == .currentUser && !$0.isFrontmost && $0.cpuPercent >= 25 }.map(\.identity.pid)
                add(MacHealthFinding(
                    id: "cpu-high",
                    category: .cpu,
                    severity: .critical,
                    title: "CPU is heavily loaded (\(Int(totalCPU.rounded()))%)",
                    detail: "Sustained CPU saturation can make foreground apps stutter and raise heat.",
                    deduction: 15,
                    action: busyPIDs.isEmpty ? .inspectSection("processes") : .suggestBalanceBusyProcesses(pids: busyPIDs)
                ))
            } else if totalCPU >= 75 {
                let busyPIDs = snapshot.processes.filter { $0.ownership == .currentUser && !$0.isFrontmost && $0.cpuPercent >= 25 }.map(\.identity.pid)
                add(MacHealthFinding(
                    id: "cpu-elevated",
                    category: .cpu,
                    severity: .warning,
                    title: "Elevated CPU usage (\(Int(totalCPU.rounded()))%)",
                    detail: "Background workloads are using a large share of CPU capacity.",
                    deduction: 7,
                    action: busyPIDs.isEmpty ? .inspectSection("processes") : .suggestBalanceBusyProcesses(pids: busyPIDs)
                ))
            }
        }

        // 2. Memory & Swap
        switch snapshot.memory.pressure {
        case .critical:
            add(MacHealthFinding(
                id: "memory-pressure-critical",
                category: .memory,
                severity: .critical,
                title: "Critical memory pressure",
                detail: "macOS is aggressively compressing and swapping memory.",
                deduction: 18,
                action: .inspectSection("processes")
            ))
        case .warning:
            add(MacHealthFinding(
                id: "memory-pressure-warning",
                category: .memory,
                severity: .warning,
                title: "Elevated memory pressure",
                detail: "Closing unused memory-heavy apps can restore headroom.",
                deduction: 9,
                action: .inspectSection("processes")
            ))
        case .normal, .unknown:
            if snapshot.memory.swapUsedBytes >= 4 * 1_073_741_824 {
                add(MacHealthFinding(
                    id: "swap-heavy",
                    category: .memory,
                    severity: .warning,
                    title: "Heavy swap usage",
                    detail: "Over 4 GB of SSD swap is active, which can slow app switching.",
                    deduction: 6,
                    action: .inspectSection("processes")
                ))
            }
        }

        // 3. Disk & Drive Health
        let freeGB = Double(snapshot.disk.availableImportantBytes) / 1_000_000_000
        if case .failing(let reason) = snapshot.disk.smartStatus {
            add(MacHealthFinding(
                id: "disk-smart-failing",
                category: .disk,
                severity: .critical,
                title: "Drive SMART status is failing",
                detail: "macOS reported \(reason). Back up immediately.",
                deduction: 30,
                action: .inspectSection("system")
            ))
        }
        if snapshot.disk.totalBytes > 0 {
            if freeGB < 15 || snapshot.disk.usedPercent >= 95 {
                add(MacHealthFinding(
                    id: "disk-low-critical",
                    category: .disk,
                    severity: .critical,
                    title: "Very low free disk space (\(String(format: "%.1f GB", freeGB)) free)",
                    detail: "macOS needs free SSD space for swap, updates, and snapshots.",
                    deduction: 16,
                    action: .openSystemSettings(urlString: "x-apple.systempreferences:com.apple.settings.Storage", label: "Storage Settings")
                ))
            } else if freeGB < 35 || snapshot.disk.usedPercent >= 88 {
                add(MacHealthFinding(
                    id: "disk-low-warning",
                    category: .disk,
                    severity: .warning,
                    title: "Disk space is getting tight (\(String(format: "%.1f GB", freeGB)) free)",
                    detail: "Keeping at least 15% free helps APFS performance and updates.",
                    deduction: 7,
                    action: .openSystemSettings(urlString: "x-apple.systempreferences:com.apple.settings.Storage", label: "Storage Settings")
                ))
            }
        }

        // 4. Thermal
        switch snapshot.thermal.level {
        case .critical:
            add(MacHealthFinding(
                id: "thermal-critical",
                category: .thermal,
                severity: .critical,
                title: "Thermal throttling active (Critical)",
                detail: "macOS is throttling performance to keep temperatures within safe limits.",
                deduction: 16,
                action: .inspectSection("thermal")
            ))
        case .serious:
            add(MacHealthFinding(
                id: "thermal-serious",
                category: .thermal,
                severity: .warning,
                title: "Mac is running hot",
                detail: "Thermal pressure is serious. Balancing busy background tasks can help it cool.",
                deduction: 9,
                action: .inspectSection("thermal")
            ))
        case .fair, .nominal:
            if let peak = snapshot.thermal.peakCelsius, peak >= 95 {
                add(MacHealthFinding(
                    id: "sensor-hot",
                    category: .thermal,
                    severity: .warning,
                    title: "High sensor temperature (\(Int(peak.rounded()))°C)",
                    detail: "At least one hardware temperature sensor is above 95°C under current load.",
                    deduction: 5,
                    action: .inspectSection("thermal")
                ))
            }
        }

        // 5. Battery
        if case .present(let details) = snapshot.battery.presence {
            if let health = details.healthPercent, health < 80 {
                add(MacHealthFinding(
                    id: "battery-health-low",
                    category: .battery,
                    severity: .warning,
                    title: "Battery capacity degraded (\(Int(health.rounded()))%)",
                    detail: "Maximum full charge capacity is below 80% of design capacity.",
                    deduction: 6,
                    action: .openSystemSettings(urlString: "x-apple.systempreferences:com.apple.Battery-Settings.extension", label: "Battery Settings")
                ))
            }
        }

        // 6. Security
        if case .off = snapshot.security.fileVault {
            add(MacHealthFinding(
                id: "security-filevault-off",
                category: .security,
                severity: .warning,
                title: "FileVault disk encryption is off",
                detail: "Turning on FileVault protects local files if your Mac is lost or stolen.",
                deduction: 10,
                action: .openSystemSettings(urlString: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension", label: "Privacy & Security")
            ))
        }
        if case .disabled = snapshot.security.gatekeeper {
            add(MacHealthFinding(
                id: "security-gatekeeper-off",
                category: .security,
                severity: .critical,
                title: "Gatekeeper app verification is disabled",
                detail: "macOS is not verifying developer signatures before launching apps.",
                deduction: 12,
                action: .openSystemSettings(urlString: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension", label: "Privacy & Security")
            ))
        }
        if case .disabled = snapshot.security.firewall {
            add(MacHealthFinding(
                id: "security-firewall-off",
                category: .security,
                severity: .info,
                title: "macOS Application Firewall is off",
                detail: "Enabling the firewall blocks unsolicited incoming connections on untrusted networks.",
                deduction: 4,
                action: .openSystemSettings(urlString: "x-apple.systempreferences:com.apple.Network-Settings.extension", label: "Network Settings")
            ))
        }

        // 7. Backups & Updates
        switch snapshot.backupsAndUpdates.timeMachine {
        case .notConfigured:
            add(MacHealthFinding(
                id: "backup-not-configured",
                category: .backups,
                severity: .info,
                title: "Time Machine is not configured",
                detail: "Configure an external drive or network backup to protect local files.",
                deduction: 4,
                action: .openSystemSettings(urlString: "x-apple.systempreferences:com.apple.Time-Machine-Settings.extension", label: "Time Machine")
            ))
        case .configured(_, let latest, let isRunning, _):
            if !isRunning, let latest, snapshot.capturedAt.timeIntervalSince(latest) > 14 * 86_400 {
                add(MacHealthFinding(
                    id: "backup-stale",
                    category: .backups,
                    severity: .warning,
                    title: "Last Time Machine backup is over 14 days old",
                    detail: "Connect your backup drive to bring local backups up to date.",
                    deduction: 5,
                    action: .openSystemSettings(urlString: "x-apple.systempreferences:com.apple.Time-Machine-Settings.extension", label: "Time Machine")
                ))
            }
        case .unavailable:
            break
        }

        if !snapshot.backupsAndUpdates.softwareUpdate.pendingUpdates.isEmpty {
            let count = snapshot.backupsAndUpdates.softwareUpdate.pendingUpdates.count
            add(MacHealthFinding(
                id: "updates-pending",
                category: .updates,
                severity: .info,
                title: "\(count) macOS \(count == 1 ? "update is" : "updates are") pending",
                detail: snapshot.backupsAndUpdates.softwareUpdate.pendingUpdates.joined(separator: ", "),
                deduction: 3,
                action: .openSystemSettings(urlString: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension", label: "Software Update")
            ))
        }

        // 8. Stability
        if snapshot.stability.panics7d > 0 {
            add(MacHealthFinding(
                id: "stability-panics",
                category: .stability,
                severity: .critical,
                title: "\(snapshot.stability.panics7d) kernel \(snapshot.stability.panics7d == 1 ? "panic" : "panics") in the past 7 days",
                detail: "Review recent panic logs in DiagnosticReports for hardware or driver faults.",
                deduction: 12,
                action: .inspectSection("system")
            ))
        } else if snapshot.stability.crashes24h >= 5 {
            add(MacHealthFinding(
                id: "stability-crashes",
                category: .stability,
                severity: .warning,
                title: "\(snapshot.stability.crashes24h) crash reports in the last 24 hours",
                detail: "Repeated crashes point to an unstable app, extension, or background tool.",
                deduction: 6,
                action: .inspectSection("system")
            ))
        }

        let clampedScore = max(0, min(100, score))
        let hasCritical = findings.contains { $0.severity == .critical }
        let verdict: MacHealthVerdict = {
            if clampedScore < 60 || hasCritical {
                return .critical
            }
            if clampedScore < 85 {
                return .attention
            }
            return .good
        }()

        let sortedFindings = findings.sorted { lhs, rhs in
            if lhs.severity != rhs.severity { return lhs.severity > rhs.severity }
            return lhs.deduction > rhs.deduction
        }

        let headline: String = {
            if let top = sortedFindings.first {
                if sortedFindings.count == 1 {
                    return top.title + "."
                }
                return "\(top.title), plus \(sortedFindings.count - 1) other \(sortedFindings.count - 1 == 1 ? "item" : "items") to review."
            }
            return "All checked vitals, thermal headroom, disk, and security settings look healthy."
        }()

        return MacHealthAssessment(
            score: clampedScore,
            verdict: verdict,
            headline: headline,
            findings: sortedFindings,
            evaluatedAt: snapshot.capturedAt
        )
    }
}

public enum MacHealthCleanupSummaryBuilder {
    public static func summarize(
        report: CleanupAnalysisReport,
        scannedScopeNames: [String],
        includedStorageAndJunk: Bool,
        scannedFileCount: Int
    ) -> MacHealthCleanupCheckupSummary {
        var categorySummaries: [MacHealthCleanupCategorySummary] = []
        var categoryAppearancesByPath: [String: Int] = [:]
        var uniqueBlockedPaths: Set<String> = []
        let uniqueActionableBytesByPath = report.uniqueEligibleBytesByPath()

        for category in CleanupAnalysisReport.actionableCategories {
            let eligibleBytesByPath = report.uniqueEligibleBytesByPath(for: category)
            var blockedPaths: Set<String> = []

            for item in report.items(for: category) where !item.isEligible && !item.isKeeper {
                let normalizedPath = FileWorkspacePaths.normalize(item.path)
                if !normalizedPath.isEmpty {
                    blockedPaths.insert(normalizedPath)
                }
            }

            blockedPaths.subtract(eligibleBytesByPath.keys)

            if !eligibleBytesByPath.isEmpty {
                let categoryBytes = eligibleBytesByPath.values.reduce(Int64(0), +)
                categorySummaries.append(MacHealthCleanupCategorySummary(
                    category: category,
                    actionableCount: eligibleBytesByPath.count,
                    actionableBytes: categoryBytes,
                    blockedCount: blockedPaths.count
                ))

                for path in eligibleBytesByPath.keys {
                    categoryAppearancesByPath[path, default: 0] += 1
                }
            }

            uniqueBlockedPaths.formUnion(blockedPaths)
        }

        uniqueBlockedPaths.subtract(uniqueActionableBytesByPath.keys)

        categorySummaries.sort { lhs, rhs in
            if lhs.actionableBytes != rhs.actionableBytes {
                return lhs.actionableBytes > rhs.actionableBytes
            }
            if lhs.actionableCount != rhs.actionableCount {
                return lhs.actionableCount > rhs.actionableCount
            }
            return lhs.category.title.localizedCaseInsensitiveCompare(rhs.category.title) == .orderedAscending
        }

        let overlappingPaths = categoryAppearancesByPath.values.filter { $0 > 1 }.count

        return MacHealthCleanupCheckupSummary(
            scannedAt: report.analyzedAt,
            scannedScopeNames: scannedScopeNames,
            includedStorageAndJunk: includedStorageAndJunk,
            scannedFileCount: max(0, scannedFileCount),
            categories: categorySummaries,
            uniqueActionableCount: report.uniqueReclaimableItemCount,
            uniqueActionableBytes: report.totalReclaimableBytes,
            blockedItemCount: uniqueBlockedPaths.count,
            overlappingPathCount: overlappingPaths
        )
    }
}
