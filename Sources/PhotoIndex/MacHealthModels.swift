import Foundation

public enum MacHealthMeasurement<Value: Equatable & Sendable>: Equatable, Sendable {
    case available(Value)
    case unavailable(reason: String)

    public var value: Value? {
        if case .available(let value) = self { return value }
        return nil
    }

    public var unavailableReason: String? {
        if case .unavailable(let reason) = self { return reason }
        return nil
    }
}

public enum MacHealthVerdict: String, Codable, Equatable, Sendable {
    case good
    case attention
    case critical

    public var label: String {
        switch self {
        case .good: return "Good"
        case .attention: return "Needs Attention"
        case .critical: return "Action Needed"
        }
    }
}

public enum MacHealthSeverity: Int, Codable, Equatable, Comparable, Sendable {
    case info = 0
    case warning = 1
    case critical = 2

    public static func < (lhs: MacHealthSeverity, rhs: MacHealthSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public enum MacHealthFindingCategory: String, Codable, Equatable, Sendable {
    case cpu
    case memory
    case disk
    case thermal
    case battery
    case network
    case sleep
    case security
    case backups
    case updates
    case stability
    case startup
    case processes
}

public enum MacHealthFindingAction: Equatable, Sendable {
    case openSystemSettings(urlString: String, label: String)
    case suggestBalanceBusyProcesses(pids: [Int32])
    case inspectSection(String)
}

public struct MacHealthFinding: Identifiable, Equatable, Sendable {
    public let id: String
    public let category: MacHealthFindingCategory
    public let severity: MacHealthSeverity
    public let title: String
    public let detail: String
    public let deduction: Int
    public let action: MacHealthFindingAction?

    public init(
        id: String,
        category: MacHealthFindingCategory,
        severity: MacHealthSeverity,
        title: String,
        detail: String,
        deduction: Int,
        action: MacHealthFindingAction? = nil
    ) {
        self.id = id
        self.category = category
        self.severity = severity
        self.title = title
        self.detail = detail
        self.deduction = deduction
        self.action = action
    }
}

public struct MacHealthAssessment: Equatable, Sendable {
    public let score: Int
    public let verdict: MacHealthVerdict
    public let headline: String
    public let findings: [MacHealthFinding]
    public let evaluatedAt: Date

    public init(
        score: Int,
        verdict: MacHealthVerdict,
        headline: String,
        findings: [MacHealthFinding],
        evaluatedAt: Date
    ) {
        self.score = score
        self.verdict = verdict
        self.headline = headline
        self.findings = findings
        self.evaluatedAt = evaluatedAt
    }
}

public struct MacHealthCPUSnapshot: Equatable, Sendable {
    public let totalUsagePercent: Double?
    public let userUsagePercent: Double?
    public let systemUsagePercent: Double?
    public let idlePercent: Double?
    public let loadAverage1m: Double
    public let loadAverage5m: Double
    public let loadAverage15m: Double
    public let logicalCores: Int
    public let performanceCores: Int?
    public let efficiencyCores: Int?
    public let brandString: String
    public let architecture: String
    public let perCoreUsagePercent: [Double]

    public init(
        totalUsagePercent: Double?,
        userUsagePercent: Double?,
        systemUsagePercent: Double?,
        idlePercent: Double?,
        loadAverage1m: Double,
        loadAverage5m: Double,
        loadAverage15m: Double,
        logicalCores: Int,
        performanceCores: Int?,
        efficiencyCores: Int?,
        brandString: String,
        architecture: String,
        perCoreUsagePercent: [Double] = []
    ) {
        self.totalUsagePercent = totalUsagePercent
        self.userUsagePercent = userUsagePercent
        self.systemUsagePercent = systemUsagePercent
        self.idlePercent = idlePercent
        self.loadAverage1m = loadAverage1m
        self.loadAverage5m = loadAverage5m
        self.loadAverage15m = loadAverage15m
        self.logicalCores = logicalCores
        self.performanceCores = performanceCores
        self.efficiencyCores = efficiencyCores
        self.brandString = brandString
        self.architecture = architecture
        self.perCoreUsagePercent = perCoreUsagePercent
    }
}

public enum MacHealthMemoryPressure: String, Codable, Equatable, Sendable {
    case normal
    case warning
    case critical
    case unknown

    public var label: String {
        switch self {
        case .normal: return "Normal"
        case .warning: return "Warning"
        case .critical: return "Critical"
        case .unknown: return "Unavailable"
        }
    }
}

public struct MacHealthMemorySnapshot: Equatable, Sendable {
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let appBytes: UInt64
    public let wiredBytes: UInt64
    public let compressedBytes: UInt64
    public let cachedBytes: UInt64
    public let swapTotalBytes: UInt64
    public let swapUsedBytes: UInt64
    public let swapFreeBytes: UInt64
    public let swapEncrypted: Bool?
    public let pressure: MacHealthMemoryPressure

    public var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100, max(0, (Double(usedBytes) / Double(totalBytes)) * 100))
    }

    public init(
        totalBytes: UInt64,
        usedBytes: UInt64,
        appBytes: UInt64,
        wiredBytes: UInt64,
        compressedBytes: UInt64,
        cachedBytes: UInt64,
        swapTotalBytes: UInt64,
        swapUsedBytes: UInt64,
        swapFreeBytes: UInt64,
        swapEncrypted: Bool?,
        pressure: MacHealthMemoryPressure
    ) {
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.appBytes = appBytes
        self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes
        self.cachedBytes = cachedBytes
        self.swapTotalBytes = swapTotalBytes
        self.swapUsedBytes = swapUsedBytes
        self.swapFreeBytes = swapFreeBytes
        self.swapEncrypted = swapEncrypted
        self.pressure = pressure
    }
}

public enum MacHealthSMARTStatus: Equatable, Sendable {
    case verified
    case failing(String)
    case notSupported
    case unavailable(String)

    public var label: String {
        switch self {
        case .verified: return "Verified"
        case .failing(let detail): return "Failing (\(detail))"
        case .notSupported: return "Not Supported"
        case .unavailable(let reason): return "Unavailable (\(reason))"
        }
    }
}

public struct MacHealthDiskSnapshot: Equatable, Sendable {
    public let volumeName: String
    public let mountPath: String
    public let totalBytes: Int64
    public let availableBytes: Int64
    public let availableImportantBytes: Int64
    public let fileSystem: String?
    public let driveProtocol: String?
    public let deviceNode: String?
    public let isSolidState: Bool?
    public let smartStatus: MacHealthSMARTStatus

    public var usedBytes: Int64 {
        max(0, totalBytes - availableImportantBytes)
    }

    public var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100, max(0, (Double(usedBytes) / Double(totalBytes)) * 100))
    }

    public init(
        volumeName: String,
        mountPath: String,
        totalBytes: Int64,
        availableBytes: Int64,
        availableImportantBytes: Int64,
        fileSystem: String?,
        driveProtocol: String?,
        deviceNode: String?,
        isSolidState: Bool?,
        smartStatus: MacHealthSMARTStatus
    ) {
        self.volumeName = volumeName
        self.mountPath = mountPath
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.availableImportantBytes = availableImportantBytes
        self.fileSystem = fileSystem
        self.driveProtocol = driveProtocol
        self.deviceNode = deviceNode
        self.isSolidState = isSolidState
        self.smartStatus = smartStatus
    }
}

public enum MacHealthThermalLevel: String, Codable, Equatable, Sendable {
    case nominal
    case fair
    case serious
    case critical

    public var label: String {
        switch self {
        case .nominal: return "Nominal"
        case .fair: return "Warm"
        case .serious: return "Hot"
        case .critical: return "Critical"
        }
    }
}

public enum MacHealthSensorGroup: String, Codable, Equatable, Sendable {
    case cpuPerformance = "CPU Performance"
    case cpuEfficiency = "CPU Efficiency"
    case cpu = "CPU"
    case gpu = "GPU"
    case soc = "SoC"
    case memory = "Memory"
    case storage = "Storage"
    case battery = "Battery"
    case chassis = "Chassis"
}

public struct MacHealthTemperatureSensor: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let group: MacHealthSensorGroup
    public let celsius: Double

    public init(id: String, label: String, group: MacHealthSensorGroup, celsius: Double) {
        self.id = id
        self.label = label
        self.group = group
        self.celsius = celsius
    }
}

public struct MacHealthFanReading: Identifiable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let currentRPM: Double
    public let minRPM: Double?
    public let maxRPM: Double?

    public init(id: Int, name: String, currentRPM: Double, minRPM: Double?, maxRPM: Double?) {
        self.id = id
        self.name = name
        self.currentRPM = currentRPM
        self.minRPM = minRPM
        self.maxRPM = maxRPM
    }
}

public enum MacHealthFanReport: Equatable, Sendable {
    case active([MacHealthFanReading])
    case fanless
    case unavailable(String)
}

public struct MacHealthThermalSnapshot: Equatable, Sendable {
    public let level: MacHealthThermalLevel
    public let sensors: [MacHealthTemperatureSensor]
    public let sensorNote: String?
    public let fans: MacHealthFanReport

    public var peakCelsius: Double? {
        sensors.map(\.celsius).max()
    }

    public init(
        level: MacHealthThermalLevel,
        sensors: [MacHealthTemperatureSensor],
        sensorNote: String?,
        fans: MacHealthFanReport
    ) {
        self.level = level
        self.sensors = sensors
        self.sensorNote = sensorNote
        self.fans = fans
    }
}

public struct MacHealthBatteryDetails: Equatable, Sendable {
    public let chargePercent: Int
    public let isCharging: Bool
    public let isPluggedIn: Bool
    public let timeRemainingMinutes: Int?
    public let cycleCount: Int?
    public let healthPercent: Double?
    public let designCapacityMah: Int?
    public let rawMaxCapacityMah: Int?
    public let voltageVolts: Double?
    public let amperageAmps: Double?
    public let watts: Double?
    public let temperatureCelsius: Double?

    public init(
        chargePercent: Int,
        isCharging: Bool,
        isPluggedIn: Bool,
        timeRemainingMinutes: Int?,
        cycleCount: Int?,
        healthPercent: Double?,
        designCapacityMah: Int?,
        rawMaxCapacityMah: Int?,
        voltageVolts: Double?,
        amperageAmps: Double?,
        watts: Double?,
        temperatureCelsius: Double?
    ) {
        self.chargePercent = chargePercent
        self.isCharging = isCharging
        self.isPluggedIn = isPluggedIn
        self.timeRemainingMinutes = timeRemainingMinutes
        self.cycleCount = cycleCount
        self.healthPercent = healthPercent
        self.designCapacityMah = designCapacityMah
        self.rawMaxCapacityMah = rawMaxCapacityMah
        self.voltageVolts = voltageVolts
        self.amperageAmps = amperageAmps
        self.watts = watts
        self.temperatureCelsius = temperatureCelsius
    }
}

public enum MacHealthBatteryPresence: Equatable, Sendable {
    case present(MacHealthBatteryDetails)
    case notPresent
    case unavailable(String)
}

public struct MacHealthBatterySnapshot: Equatable, Sendable {
    public let presence: MacHealthBatteryPresence
    public let lowPowerMode: Bool

    public init(presence: MacHealthBatteryPresence, lowPowerMode: Bool) {
        self.presence = presence
        self.lowPowerMode = lowPowerMode
    }
}

public enum MacHealthNetworkStatus: String, Codable, Equatable, Sendable {
    case connected
    case disconnected
    case unknown

    public var label: String {
        switch self {
        case .connected: return "Connected"
        case .disconnected: return "Offline"
        case .unknown: return "Unknown"
        }
    }
}

public struct MacHealthNetworkSnapshot: Equatable, Sendable {
    public let status: MacHealthNetworkStatus
    public let interfaceKind: String
    public let primaryInterface: String?
    public let ipAddresses: [String]
    public let rxBytesPerSecond: Double?
    public let txBytesPerSecond: Double?
    public let totalRxBytes: UInt64
    public let totalTxBytes: UInt64

    public init(
        status: MacHealthNetworkStatus,
        interfaceKind: String,
        primaryInterface: String?,
        ipAddresses: [String],
        rxBytesPerSecond: Double?,
        txBytesPerSecond: Double?,
        totalRxBytes: UInt64,
        totalTxBytes: UInt64
    ) {
        self.status = status
        self.interfaceKind = interfaceKind
        self.primaryInterface = primaryInterface
        self.ipAddresses = ipAddresses
        self.rxBytesPerSecond = rxBytesPerSecond
        self.txBytesPerSecond = txBytesPerSecond
        self.totalRxBytes = totalRxBytes
        self.totalTxBytes = totalTxBytes
    }
}

public struct MacHealthSleepAssertion: Identifiable, Equatable, Sendable {
    public let id: String
    public let pid: Int32
    public let processName: String
    public let assertionType: String
    public let assertionName: String
    public let durationSeconds: TimeInterval?
    public let preventsSystemSleep: Bool
    public let preventsDisplaySleep: Bool

    public init(
        id: String,
        pid: Int32,
        processName: String,
        assertionType: String,
        assertionName: String,
        durationSeconds: TimeInterval?,
        preventsSystemSleep: Bool,
        preventsDisplaySleep: Bool
    ) {
        self.id = id
        self.pid = pid
        self.processName = processName
        self.assertionType = assertionType
        self.assertionName = assertionName
        self.durationSeconds = durationSeconds
        self.preventsSystemSleep = preventsSystemSleep
        self.preventsDisplaySleep = preventsDisplaySleep
    }
}

public enum MacHealthFileVaultState: Equatable, Sendable {
    case on
    case off
    case inProgress(String)
    case unavailable(String)

    public var label: String {
        switch self {
        case .on: return "On"
        case .off: return "Off"
        case .inProgress(let detail): return detail
        case .unavailable(let reason): return "Unavailable (\(reason))"
        }
    }
}

public enum MacHealthGatekeeperState: Equatable, Sendable {
    case enabled
    case disabled
    case unavailable(String)

    public var label: String {
        switch self {
        case .enabled: return "Enabled"
        case .disabled: return "Disabled"
        case .unavailable(let reason): return "Unavailable (\(reason))"
        }
    }
}

public enum MacHealthFirewallState: Equatable, Sendable {
    case enabled(blockAllIncoming: Bool)
    case disabled
    case unavailable(String)

    public var label: String {
        switch self {
        case .enabled(let blockAll): return blockAll ? "On (Block All)" : "On"
        case .disabled: return "Off"
        case .unavailable(let reason): return "Unavailable (\(reason))"
        }
    }
}

public enum MacHealthToggleState: Equatable, Sendable {
    case on
    case off
    case unavailable(String)

    public var label: String {
        switch self {
        case .on: return "On"
        case .off: return "Off"
        case .unavailable(let reason): return "Unavailable (\(reason))"
        }
    }
}

public struct MacHealthSecuritySnapshot: Equatable, Sendable {
    public let fileVault: MacHealthFileVaultState
    public let gatekeeper: MacHealthGatekeeperState
    public let firewall: MacHealthFirewallState
    public let stealthMode: MacHealthToggleState

    public init(
        fileVault: MacHealthFileVaultState,
        gatekeeper: MacHealthGatekeeperState,
        firewall: MacHealthFirewallState,
        stealthMode: MacHealthToggleState
    ) {
        self.fileVault = fileVault
        self.gatekeeper = gatekeeper
        self.firewall = firewall
        self.stealthMode = stealthMode
    }
}

public enum MacHealthTimeMachineStatus: Equatable, Sendable {
    case configured(destinationName: String?, latestBackup: Date?, isRunning: Bool, percentComplete: Double?)
    case notConfigured
    case unavailable(String)

    public var label: String {
        switch self {
        case .configured(_, let latest, let running, let pct):
            if running {
                if let pct { return String(format: "Backing up (%.0f%%)", pct * 100) }
                return "Backing up"
            }
            if latest != nil { return "Configured" }
            return "Configured (No mounted backup found)"
        case .notConfigured:
            return "Not Configured"
        case .unavailable(let reason):
            return "Unavailable (\(reason))"
        }
    }
}

public struct MacHealthSoftwareUpdateStatus: Equatable, Sendable {
    public let osVersionString: String
    public let automaticDownload: Bool?
    public let automaticMacOSInstall: Bool?
    public let criticalSecurityInstall: Bool?
    public let pendingUpdates: [String]
    public let lastSuccessfulCheck: Date?
    public let note: String?

    public init(
        osVersionString: String,
        automaticDownload: Bool?,
        automaticMacOSInstall: Bool?,
        criticalSecurityInstall: Bool?,
        pendingUpdates: [String],
        lastSuccessfulCheck: Date?,
        note: String?
    ) {
        self.osVersionString = osVersionString
        self.automaticDownload = automaticDownload
        self.automaticMacOSInstall = automaticMacOSInstall
        self.criticalSecurityInstall = criticalSecurityInstall
        self.pendingUpdates = pendingUpdates
        self.lastSuccessfulCheck = lastSuccessfulCheck
        self.note = note
    }
}

public struct MacHealthBackupsUpdatesSnapshot: Equatable, Sendable {
    public let timeMachine: MacHealthTimeMachineStatus
    public let softwareUpdate: MacHealthSoftwareUpdateStatus

    public init(
        timeMachine: MacHealthTimeMachineStatus,
        softwareUpdate: MacHealthSoftwareUpdateStatus
    ) {
        self.timeMachine = timeMachine
        self.softwareUpdate = softwareUpdate
    }
}

public enum MacHealthIncidentKind: String, Codable, Equatable, Sendable {
    case kernelPanic
    case crash
    case hang
}

public struct MacHealthStabilityIncident: Identifiable, Equatable, Sendable {
    public let id: String
    public let processName: String
    public let kind: MacHealthIncidentKind
    public let occurredAt: Date
    public let filePath: String

    public init(
        id: String,
        processName: String,
        kind: MacHealthIncidentKind,
        occurredAt: Date,
        filePath: String
    ) {
        self.id = id
        self.processName = processName
        self.kind = kind
        self.occurredAt = occurredAt
        self.filePath = filePath
    }
}

public struct MacHealthStabilitySnapshot: Equatable, Sendable {
    public let uptimeSeconds: TimeInterval
    public let crashes24h: Int
    public let crashes7d: Int
    public let panics7d: Int
    public let hangs7d: Int
    public let recentIncidents: [MacHealthStabilityIncident]

    public init(
        uptimeSeconds: TimeInterval,
        crashes24h: Int,
        crashes7d: Int,
        panics7d: Int,
        hangs7d: Int,
        recentIncidents: [MacHealthStabilityIncident]
    ) {
        self.uptimeSeconds = uptimeSeconds
        self.crashes24h = crashes24h
        self.crashes7d = crashes7d
        self.panics7d = panics7d
        self.hangs7d = hangs7d
        self.recentIncidents = recentIncidents
    }
}

public enum MacHealthStartupScope: String, Codable, Equatable, Sendable {
    case userAgent = "User Agent"
    case globalAgent = "Global Agent"
    case globalDaemon = "Global Daemon"
}

public struct MacHealthStartupItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let program: String?
    public let scope: MacHealthStartupScope
    public let runAtLoad: Bool
    public let keepAlive: Bool
    public let isDisabled: Bool
    public let plistPath: String

    public init(
        id: String,
        label: String,
        program: String?,
        scope: MacHealthStartupScope,
        runAtLoad: Bool,
        keepAlive: Bool,
        isDisabled: Bool,
        plistPath: String
    ) {
        self.id = id
        self.label = label
        self.program = program
        self.scope = scope
        self.runAtLoad = runAtLoad
        self.keepAlive = keepAlive
        self.isDisabled = isDisabled
        self.plistPath = plistPath
    }
}

public struct MacHealthStartupSnapshot: Equatable, Sendable {
    public let items: [MacHealthStartupItem]
    public let loginItemsNote: String

    public var enabledCount: Int {
        items.filter { !$0.isDisabled }.count
    }

    public init(items: [MacHealthStartupItem], loginItemsNote: String) {
        self.items = items
        self.loginItemsNote = loginItemsNote
    }
}

/// Stable kernel-level identity verified immediately before any process action to prevent acting on a reused PID.
public struct MacHealthProcessIdentity: Hashable, Codable, Sendable {
    public let pid: Int32
    public let startTimeSeconds: UInt64
    public let startTimeMicroseconds: UInt64
    public let uid: UInt32
    public let executablePath: String

    public init(
        pid: Int32,
        startTimeSeconds: UInt64,
        startTimeMicroseconds: UInt64,
        uid: UInt32,
        executablePath: String
    ) {
        self.pid = pid
        self.startTimeSeconds = startTimeSeconds
        self.startTimeMicroseconds = startTimeMicroseconds
        self.uid = uid
        self.executablePath = executablePath
    }
}

public enum MacHealthProcessOwnership: String, Codable, Equatable, Sendable {
    case currentUser
    case stillroomSelf
    case systemOrOtherUser
}

public enum MacHealthProcessRole: String, Codable, Equatable, Sendable {
    case app
    case helper
    case background
    case system
}

public struct MacHealthProcessEntry: Identifiable, Equatable, Sendable {
    public var id: MacHealthProcessIdentity { identity }
    public let identity: MacHealthProcessIdentity
    public let name: String
    public let parentPID: Int32
    public let bundleIdentifier: String?
    public let bundleName: String?
    public let bundlePath: String?
    public let cpuPercent: Double
    public let memoryBytes: UInt64
    public let diskReadBytes: UInt64
    public let diskWriteBytes: UInt64
    public let threadCount: Int32
    public let isBackgroundThrottled: Bool
    public let ownership: MacHealthProcessOwnership
    public let role: MacHealthProcessRole
    public let isAIAgent: Bool
    public let aiAgentLabel: String?
    public let isFrontmost: Bool

    public init(
        identity: MacHealthProcessIdentity,
        name: String,
        parentPID: Int32,
        bundleIdentifier: String?,
        bundleName: String?,
        bundlePath: String?,
        cpuPercent: Double,
        memoryBytes: UInt64,
        diskReadBytes: UInt64 = 0,
        diskWriteBytes: UInt64 = 0,
        threadCount: Int32,
        isBackgroundThrottled: Bool,
        ownership: MacHealthProcessOwnership,
        role: MacHealthProcessRole,
        isAIAgent: Bool,
        aiAgentLabel: String?,
        isFrontmost: Bool
    ) {
        self.identity = identity
        self.name = name
        self.parentPID = parentPID
        self.bundleIdentifier = bundleIdentifier
        self.bundleName = bundleName
        self.bundlePath = bundlePath
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.diskReadBytes = diskReadBytes
        self.diskWriteBytes = diskWriteBytes
        self.threadCount = threadCount
        self.isBackgroundThrottled = isBackgroundThrottled
        self.ownership = ownership
        self.role = role
        self.isAIAgent = isAIAgent
        self.aiAgentLabel = aiAgentLabel
        self.isFrontmost = isFrontmost
    }
}

public struct MacHealthProcessGroup: Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let bundleIdentifier: String?
    public let primary: MacHealthProcessEntry
    public let helpers: [MacHealthProcessEntry]
    public let totalCPUPercent: Double
    public let totalMemoryBytes: UInt64
    public let isAIAgentGroup: Bool
    public let aiAgentLabel: String?

    public var allProcesses: [MacHealthProcessEntry] {
        [primary] + helpers
    }

    public init(
        id: String,
        displayName: String,
        bundleIdentifier: String?,
        primary: MacHealthProcessEntry,
        helpers: [MacHealthProcessEntry],
        totalCPUPercent: Double,
        totalMemoryBytes: UInt64,
        isAIAgentGroup: Bool,
        aiAgentLabel: String?
    ) {
        self.id = id
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.primary = primary
        self.helpers = helpers
        self.totalCPUPercent = totalCPUPercent
        self.totalMemoryBytes = totalMemoryBytes
        self.isAIAgentGroup = isAIAgentGroup
        self.aiAgentLabel = aiAgentLabel
    }
}

public struct MacHealthBalanceRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: MacHealthProcessIdentity { identity }
    public let identity: MacHealthProcessIdentity
    public let processName: String
    public let appliedAt: Date
    public let policySummary: String

    public init(
        identity: MacHealthProcessIdentity,
        processName: String,
        appliedAt: Date,
        policySummary: String
    ) {
        self.identity = identity
        self.processName = processName
        self.appliedAt = appliedAt
        self.policySummary = policySummary
    }
}

public enum MacHealthProcessActionRejection: Error, Equatable, Sendable {
    case systemOrOtherUser
    case protectedProcess(String)
    case stillroomSelf
    case invalidPID
    case alreadyBalanced
    case identityMismatch
    case processExited
    case syscallFailed(code: Int32, message: String)

    public var explanation: String {
        switch self {
        case .systemOrOtherUser:
            return "Excluded because the process belongs to macOS or another user."
        case .protectedProcess(let name):
            return "Excluded because \(name) is a protected macOS desktop or system component."
        case .stillroomSelf:
            return "Excluded because Stillroom does not throttle or quit itself."
        case .invalidPID:
            return "Invalid process identifier."
        case .alreadyBalanced:
            return "Background QoS throttling is already active for this process."
        case .identityMismatch:
            return "Aborted because the PID was reused by a different process."
        case .processExited:
            return "The process already exited."
        case .syscallFailed(let code, let message):
            return "macOS refused the operation (errno \(code)): \(message)."
        }
    }
}

public enum MacHealthPolicyDecision: Equatable, Sendable {
    case allowed
    case rejected(MacHealthProcessActionRejection)
}

public enum MacHealthProcessActionOutcome: Equatable, Sendable {
    case succeeded(detail: String)
    case rejected(MacHealthProcessActionRejection)

    public var isSuccess: Bool {
        if case .succeeded = self { return true }
        return false
    }
}

public struct MacHealthSnapshot: Equatable, Sendable {
    public let capturedAt: Date
    public let cpu: MacHealthCPUSnapshot
    public let memory: MacHealthMemorySnapshot
    public let disk: MacHealthDiskSnapshot
    public let thermal: MacHealthThermalSnapshot
    public let battery: MacHealthBatterySnapshot
    public let network: MacHealthNetworkSnapshot
    public let sleepAssertions: [MacHealthSleepAssertion]
    public let security: MacHealthSecuritySnapshot
    public let backupsAndUpdates: MacHealthBackupsUpdatesSnapshot
    public let stability: MacHealthStabilitySnapshot
    public let startup: MacHealthStartupSnapshot
    public let processes: [MacHealthProcessEntry]

    public init(
        capturedAt: Date,
        cpu: MacHealthCPUSnapshot,
        memory: MacHealthMemorySnapshot,
        disk: MacHealthDiskSnapshot,
        thermal: MacHealthThermalSnapshot,
        battery: MacHealthBatterySnapshot,
        network: MacHealthNetworkSnapshot,
        sleepAssertions: [MacHealthSleepAssertion],
        security: MacHealthSecuritySnapshot,
        backupsAndUpdates: MacHealthBackupsUpdatesSnapshot,
        stability: MacHealthStabilitySnapshot,
        startup: MacHealthStartupSnapshot,
        processes: [MacHealthProcessEntry]
    ) {
        self.capturedAt = capturedAt
        self.cpu = cpu
        self.memory = memory
        self.disk = disk
        self.thermal = thermal
        self.battery = battery
        self.network = network
        self.sleepAssertions = sleepAssertions
        self.security = security
        self.backupsAndUpdates = backupsAndUpdates
        self.stability = stability
        self.startup = startup
        self.processes = processes
    }
}

public enum MacHealthHistoryRange: String, CaseIterable, Identifiable, Codable, Sendable {
    case hour
    case day
    case week
    case month

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .hour: return "Hour"
        case .day: return "Day"
        case .week: return "Week"
        case .month: return "Month"
        }
    }

    public var durationSeconds: TimeInterval {
        switch self {
        case .hour: return 3_600
        case .day: return 86_400
        case .week: return 7 * 86_400
        case .month: return 30 * 86_400
        }
    }

    public var bucketSeconds: TimeInterval {
        switch self {
        case .hour: return 0
        case .day: return 600
        case .week: return 3_600
        case .month: return 14_400
        }
    }
}

public struct MacHealthHistoryPoint: Identifiable, Codable, Equatable, Sendable {
    public var id: Double { timestamp.timeIntervalSince1970 }
    public let timestamp: Date
    public let score: Int
    public let cpuPercent: Double?
    public let memoryUsedPercent: Double
    public let swapUsedBytes: UInt64
    public let diskFreeBytes: Int64
    public let peakTemperatureCelsius: Double?
    public let thermalLevel: MacHealthThermalLevel
    public let batteryPercent: Int?
    public let networkRxBytesPerSecond: Double?
    public let networkTxBytesPerSecond: Double?
    public let sleepAssertionCount: Int

    public init(
        timestamp: Date,
        score: Int,
        cpuPercent: Double?,
        memoryUsedPercent: Double,
        swapUsedBytes: UInt64,
        diskFreeBytes: Int64,
        peakTemperatureCelsius: Double?,
        thermalLevel: MacHealthThermalLevel,
        batteryPercent: Int?,
        networkRxBytesPerSecond: Double?,
        networkTxBytesPerSecond: Double?,
        sleepAssertionCount: Int
    ) {
        self.timestamp = timestamp
        self.score = score
        self.cpuPercent = cpuPercent
        self.memoryUsedPercent = memoryUsedPercent
        self.swapUsedBytes = swapUsedBytes
        self.diskFreeBytes = diskFreeBytes
        self.peakTemperatureCelsius = peakTemperatureCelsius
        self.thermalLevel = thermalLevel
        self.batteryPercent = batteryPercent
        self.networkRxBytesPerSecond = networkRxBytesPerSecond
        self.networkTxBytesPerSecond = networkTxBytesPerSecond
        self.sleepAssertionCount = sleepAssertionCount
    }
}

public struct MacHealthCleanupCategorySummary: Identifiable, Equatable, Sendable {
    public var id: CleanupCategory { category }
    public let category: CleanupCategory
    public let actionableCount: Int
    public let actionableBytes: Int64
    public let blockedCount: Int

    public init(
        category: CleanupCategory,
        actionableCount: Int,
        actionableBytes: Int64,
        blockedCount: Int = 0
    ) {
        self.category = category
        self.actionableCount = actionableCount
        self.actionableBytes = actionableBytes
        self.blockedCount = blockedCount
    }
}

public struct MacHealthCleanupCheckupSummary: Equatable, Sendable {
    public let scannedAt: Date
    public let scannedScopeNames: [String]
    public let includedStorageAndJunk: Bool
    public let scannedFileCount: Int
    public let categories: [MacHealthCleanupCategorySummary]
    public let uniqueActionableCount: Int
    public let uniqueActionableBytes: Int64
    public let blockedItemCount: Int
    public let overlappingPathCount: Int

    public var isEmpty: Bool {
        uniqueActionableCount == 0
    }

    public init(
        scannedAt: Date,
        scannedScopeNames: [String],
        includedStorageAndJunk: Bool,
        scannedFileCount: Int,
        categories: [MacHealthCleanupCategorySummary],
        uniqueActionableCount: Int,
        uniqueActionableBytes: Int64,
        blockedItemCount: Int = 0,
        overlappingPathCount: Int = 0
    ) {
        self.scannedAt = scannedAt
        self.scannedScopeNames = scannedScopeNames
        self.includedStorageAndJunk = includedStorageAndJunk
        self.scannedFileCount = scannedFileCount
        self.categories = categories
        self.uniqueActionableCount = uniqueActionableCount
        self.uniqueActionableBytes = uniqueActionableBytes
        self.blockedItemCount = blockedItemCount
        self.overlappingPathCount = overlappingPathCount
    }
}

public enum MacHealthCleanupCheckupState: Equatable, Sendable {
    case notRun
    case running(progress: String)
    case ready(MacHealthCleanupCheckupSummary)
    case unavailable(reason: String)
    case failed(reason: String)

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}
