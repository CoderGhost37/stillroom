#if os(macOS)
import Darwin
import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import Network

public struct MacHealthAppMetadata: Equatable, Sendable {
    public let pid: Int32
    public let localizedName: String?
    public let bundleIdentifier: String?
    public let bundlePath: String?
    public let isRegularApp: Bool
    public let isFrontmost: Bool

    public init(
        pid: Int32,
        localizedName: String?,
        bundleIdentifier: String?,
        bundlePath: String?,
        isRegularApp: Bool,
        isFrontmost: Bool
    ) {
        self.pid = pid
        self.localizedName = localizedName
        self.bundleIdentifier = bundleIdentifier
        self.bundlePath = bundlePath
        self.isRegularApp = isRegularApp
        self.isFrontmost = isFrontmost
    }
}

public final class MacHealthSystemProbe: @unchecked Sendable {
    private struct CPUTicks {
        let user: UInt64
        let system: UInt64
        let idle: UInt64
        let nice: UInt64
    }

    private struct NetworkCounters {
        let timestamp: Date
        let rxBytes: UInt64
        let txBytes: UInt64
    }

    private struct ProcessCPUSample {
        let timestamp: TimeInterval
        let totalNanoseconds: UInt64
    }

    private struct SlowCache {
        let capturedAt: Date
        let diskInfo: MacHealthParsers.DiskutilParsedInfo
        let security: MacHealthSecuritySnapshot
        let backupsAndUpdates: MacHealthBackupsUpdatesSnapshot
        let stability: MacHealthStabilitySnapshot
        let startup: MacHealthStartupSnapshot
    }

    private let lock = NSLock()
    private var previousAggregateCPU: CPUTicks?
    private var previousPerCoreCPU: [CPUTicks] = []
    private var previousNetwork: NetworkCounters?
    private var previousProcessCPU: [MacHealthProcessIdentity: ProcessCPUSample] = [:]
    private var slowCache: SlowCache?

    private let pathMonitor: NWPathMonitor
    private let pathQueue = DispatchQueue(label: "com.stillroom.machealth.nwpath")
    private var latestNetworkStatus: MacHealthNetworkStatus = .unknown
    private var latestInterfaceKind: String = "Checking…"

    private static let timebaseInfo: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    public init() {
        self.pathMonitor = NWPathMonitor()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let status: MacHealthNetworkStatus = path.status == .satisfied ? .connected : .disconnected
            let kind: String
            if path.status != .satisfied {
                kind = "Offline"
            } else if path.usesInterfaceType(.wiredEthernet) {
                kind = "Ethernet"
            } else if path.usesInterfaceType(.wifi) {
                kind = "Wi-Fi"
            } else if path.usesInterfaceType(.cellular) {
                kind = "Cellular"
            } else {
                kind = "Network"
            }
            self.lock.lock()
            self.latestNetworkStatus = status
            self.latestInterfaceKind = kind
            self.lock.unlock()
        }
        pathMonitor.start(queue: pathQueue)
    }

    deinit {
        pathMonitor.cancel()
    }

    public func captureSnapshot(
        includeSlowProbes: Bool,
        ensureCPUDelta: Bool = false,
        appMetadata: [Int32: MacHealthAppMetadata] = [:]
    ) -> MacHealthSnapshot {
        if ensureCPUDelta {
            lock.lock()
            let needsBaseline = previousAggregateCPU == nil
            lock.unlock()
            if needsBaseline {
                _ = readCPU()
                _ = readProcesses(appMetadata: appMetadata)
                Thread.sleep(forTimeInterval: 0.25)
            }
        }

        let now = Date()
        let cpu = readCPU()
        let memory = readMemory()
        let slow = readSlowData(forceRefresh: includeSlowProbes, now: now)
        let disk = readDisk(parsedDiskutil: slow.diskInfo)
        let battery = readBattery()
        let batteryTemp: Double? = {
            if case .present(let details) = battery.presence { return details.temperatureCelsius }
            return nil
        }()
        let thermal = readThermal(fallbackBatteryTemp: batteryTemp)
        let network = readNetwork(now: now)
        let sleepAssertions = readSleepAssertions()
        let processes = readProcesses(appMetadata: appMetadata)

        return MacHealthSnapshot(
            capturedAt: now,
            cpu: cpu,
            memory: memory,
            disk: disk,
            thermal: thermal,
            battery: battery,
            network: network,
            sleepAssertions: sleepAssertions,
            security: slow.security,
            backupsAndUpdates: slow.backupsAndUpdates,
            stability: slow.stability,
            startup: slow.startup,
            processes: processes
        )
    }

    // MARK: - CPU & Load

    private func readCPU() -> MacHealthCPUSnapshot {
        let currentAgg = readAggregateCPUTicks()
        let currentCores = readPerCoreCPUTicks()

        var totalPct: Double?
        var userPct: Double?
        var systemPct: Double?
        var idlePct: Double?
        var perCorePct: [Double] = []

        lock.lock()
        let prevAgg = previousAggregateCPU
        let prevCores = previousPerCoreCPU
        if let currentAgg {
            previousAggregateCPU = currentAgg
        }
        if !currentCores.isEmpty {
            previousPerCoreCPU = currentCores
        }
        lock.unlock()

        if let cur = currentAgg, let prev = prevAgg {
            let dUser = Double(cur.user &- prev.user) + Double(cur.nice &- prev.nice)
            let dSystem = Double(cur.system &- prev.system)
            let dIdle = Double(cur.idle &- prev.idle)
            let sum = dUser + dSystem + dIdle
            if sum > 0 {
                userPct = min(100, max(0, (dUser / sum) * 100))
                systemPct = min(100, max(0, (dSystem / sum) * 100))
                idlePct = min(100, max(0, (dIdle / sum) * 100))
                totalPct = min(100, max(0, ((dUser + dSystem) / sum) * 100))
            }
        }

        if !currentCores.isEmpty, currentCores.count == prevCores.count {
            perCorePct = zip(prevCores, currentCores).map { prev, cur in
                let active = Double(cur.user &- prev.user) + Double(cur.nice &- prev.nice) + Double(cur.system &- prev.system)
                let idle = Double(cur.idle &- prev.idle)
                let total = active + idle
                guard total > 0 else { return 0 }
                return min(100, max(0, (active / total) * 100))
            }
        }

        var load = [Double](repeating: 0, count: 3)
        _ = getloadavg(&load, 3)

        let logicalCores = Int(sysctlInt32("hw.ncpu") ?? Int32(ProcessInfo.processInfo.processorCount))
        let perfCores = sysctlInt32("hw.perflevel0.logicalcpu").map(Int.init)
        let effCores = sysctlInt32("hw.perflevel1.logicalcpu").map(Int.init)
        let brand = sysctlString("machdep.cpu.brand_string") ?? "Apple Mac"
        #if arch(arm64)
        let arch = "Apple Silicon (arm64)"
        #elseif arch(x86_64)
        let arch = "Intel (x86_64)"
        #else
        let arch = "macOS"
        #endif

        return MacHealthCPUSnapshot(
            totalUsagePercent: totalPct,
            userUsagePercent: userPct,
            systemUsagePercent: systemPct,
            idlePercent: idlePct,
            loadAverage1m: load[0],
            loadAverage5m: load[1],
            loadAverage15m: load[2],
            logicalCores: logicalCores,
            performanceCores: perfCores,
            efficiencyCores: effCores,
            brandString: brand,
            architecture: arch,
            perCoreUsagePercent: perCorePct
        )
    }

    private func readAggregateCPUTicks() -> CPUTicks? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_CPU_LOAD_INFO, intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        return CPUTicks(
            user: UInt64(info.cpu_ticks.0),
            system: UInt64(info.cpu_ticks.1),
            idle: UInt64(info.cpu_ticks.2),
            nice: UInt64(info.cpu_ticks.3)
        )
    }

    private func readPerCoreCPUTicks() -> [CPUTicks] {
        var numCPUs: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0
        let kr = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &numCPUs, &cpuInfo, &numCPUInfo)
        guard kr == KERN_SUCCESS, let cpuInfo else { return [] }
        defer {
            let byteCount = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: cpuInfo), byteCount)
        }

        let stride = Int(CPU_STATE_MAX)
        var result: [CPUTicks] = []
        result.reserveCapacity(Int(numCPUs))
        for i in 0..<Int(numCPUs) {
            let base = i * stride
            guard base + Int(CPU_STATE_NICE) < Int(numCPUInfo) else { break }
            result.append(CPUTicks(
                user: UInt64(UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_USER)])),
                system: UInt64(UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_SYSTEM)])),
                idle: UInt64(UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_IDLE)])),
                nice: UInt64(UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_NICE)]))
            ))
        }
        return result
    }

    // MARK: - Memory & Swap

    private func readMemory() -> MacHealthMemorySnapshot {
        let totalMemory = sysctlUInt64("hw.memsize") ?? ProcessInfo.processInfo.physicalMemory
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let pageBytes = UInt64(pageSize == 0 ? 4096 : pageSize)

        var vmStats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }

        var appBytes: UInt64 = 0
        var wiredBytes: UInt64 = 0
        var compressedBytes: UInt64 = 0
        var cachedBytes: UInt64 = 0
        var usedBytes: UInt64 = 0

        if kr == KERN_SUCCESS {
            let internalPages = UInt64(vmStats.internal_page_count)
            let purgeablePages = UInt64(vmStats.purgeable_count)
            let appPages = internalPages >= purgeablePages ? (internalPages - purgeablePages) : internalPages
            appBytes = appPages * pageBytes
            wiredBytes = UInt64(vmStats.wire_count) * pageBytes
            compressedBytes = UInt64(vmStats.compressor_page_count) * pageBytes
            cachedBytes = (UInt64(vmStats.external_page_count) + purgeablePages) * pageBytes
            usedBytes = min(totalMemory, appBytes + wiredBytes + compressedBytes)
        }

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        var swapTotal: UInt64 = 0
        var swapUsed: UInt64 = 0
        var swapFree: UInt64 = 0
        var swapEncrypted: Bool?
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
            swapTotal = swap.xsu_total
            swapUsed = swap.xsu_used
            swapFree = swap.xsu_avail
            swapEncrypted = swap.xsu_encrypted != 0
        }

        let pressure: MacHealthMemoryPressure = {
            guard let level = sysctlInt32("kern.memorystatus_vm_pressure_level") else { return .unknown }
            switch level {
            case 1: return .normal
            case 2: return .warning
            case 4: return .critical
            default: return .unknown
            }
        }()

        return MacHealthMemorySnapshot(
            totalBytes: totalMemory,
            usedBytes: usedBytes,
            appBytes: appBytes,
            wiredBytes: wiredBytes,
            compressedBytes: compressedBytes,
            cachedBytes: cachedBytes,
            swapTotalBytes: swapTotal,
            swapUsedBytes: swapUsed,
            swapFreeBytes: swapFree,
            swapEncrypted: swapEncrypted,
            pressure: pressure
        )
    }

    // MARK: - Disk

    private func readDisk(parsedDiskutil: MacHealthParsers.DiskutilParsedInfo) -> MacHealthDiskSnapshot {
        let rootURL = URL(fileURLWithPath: "/")
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey
        ]
        let values = try? rootURL.resourceValues(forKeys: keys)
        let volumeName = values?.volumeName ?? "Macintosh HD"
        let total = Int64(values?.volumeTotalCapacity ?? 0)
        let availableRaw = Int64(values?.volumeAvailableCapacity ?? 0)
        let availableImportant = values?.volumeAvailableCapacityForImportantUsage ?? availableRaw

        return MacHealthDiskSnapshot(
            volumeName: volumeName,
            mountPath: "/",
            totalBytes: total,
            availableBytes: availableRaw,
            availableImportantBytes: availableImportant,
            fileSystem: parsedDiskutil.fileSystem,
            driveProtocol: parsedDiskutil.driveProtocol,
            deviceNode: parsedDiskutil.deviceNode,
            isSolidState: parsedDiskutil.isSolidState,
            smartStatus: parsedDiskutil.smartStatus
        )
    }

    // MARK: - Thermal, SMC Sensors & Fans

    private func readThermal(fallbackBatteryTemp: Double?) -> MacHealthThermalSnapshot {
        let level: MacHealthThermalLevel = {
            switch ProcessInfo.processInfo.thermalState {
            case .nominal: return .nominal
            case .fair: return .fair
            case .serious: return .serious
            case .critical: return .critical
            @unknown default: return .nominal
            }
        }()

        let smc = AppleSMCClient.readThermalAndFans()
        var sensors = smc.sensors
        if let batteryTemp = fallbackBatteryTemp,
           !sensors.contains(where: { $0.group == .battery }),
           batteryTemp >= 5 && batteryTemp <= 90 {
            sensors.append(MacHealthTemperatureSensor(
                id: "iokit-battery-temp",
                label: "Battery (SmartBattery)",
                group: .battery,
                celsius: batteryTemp
            ))
        }

        let note: String? = {
            if !sensors.isEmpty { return nil }
            return smc.note ?? "Hardware temperature sensors are unavailable without elevated access on this Mac."
        }()

        return MacHealthThermalSnapshot(
            level: level,
            sensors: sensors,
            sensorNote: note,
            fans: smc.fans
        )
    }

    // MARK: - Battery

    private func readBattery() -> MacHealthBatterySnapshot {
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let smart = readAppleSmartBatteryRegistry()

        var psCharge: Int?
        var psCharging: Bool?
        var psPluggedIn: Bool?
        var psTimeRemaining: Int?
        var hasBatteryPowerSource = false

        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for source in sources {
                guard let desc = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any] else {
                    continue
                }
                let type = desc[kIOPSTypeKey as String] as? String
                if type == (kIOPSInternalBatteryType as String) || desc[kIOPSCurrentCapacityKey as String] != nil {
                    hasBatteryPowerSource = true
                    if let cur = asInt(desc[kIOPSCurrentCapacityKey as String]),
                       let maxCap = asInt(desc[kIOPSMaxCapacityKey as String]),
                       maxCap > 0 {
                        psCharge = Int((Double(cur) / Double(maxCap) * 100).rounded())
                    }
                    psCharging = desc[kIOPSIsChargingKey as String] as? Bool
                    let powerState = desc[kIOPSPowerSourceStateKey as String] as? String
                    psPluggedIn = (powerState == (kIOPSACPowerValue as String))
                    if let toEmpty = asInt(desc[kIOPSTimeToEmptyKey as String]), toEmpty > 0, psCharging != true {
                        psTimeRemaining = toEmpty
                    } else if let toFull = asInt(desc[kIOPSTimeToFullChargeKey as String]), toFull > 0, psCharging == true {
                        psTimeRemaining = toFull
                    }
                }
            }
        }

        guard hasBatteryPowerSource || smart != nil else {
            return MacHealthBatterySnapshot(presence: .notPresent, lowPowerMode: lowPower)
        }

        let charge = psCharge ?? smart?.chargePercent ?? 0
        let isCharging = psCharging ?? smart?.isCharging ?? false
        let isPluggedIn = psPluggedIn ?? smart?.externalConnected ?? false
        let timeRem = psTimeRemaining ?? smart?.timeRemainingMinutes

        let healthPct: Double? = {
            guard let rawMax = smart?.rawMaxCapacityMah, let design = smart?.designCapacityMah, design > 0 else {
                return nil
            }
            return min(110, max(0, (Double(rawMax) / Double(design)) * 100))
        }()

        let watts: Double? = {
            guard let v = smart?.voltageVolts, let a = smart?.amperageAmps else { return nil }
            return abs(v * a)
        }()

        return MacHealthBatterySnapshot(
            presence: .present(MacHealthBatteryDetails(
                chargePercent: charge,
                isCharging: isCharging,
                isPluggedIn: isPluggedIn,
                timeRemainingMinutes: timeRem,
                cycleCount: smart?.cycleCount,
                healthPercent: healthPct,
                designCapacityMah: smart?.designCapacityMah,
                rawMaxCapacityMah: smart?.rawMaxCapacityMah,
                voltageVolts: smart?.voltageVolts,
                amperageAmps: smart?.amperageAmps,
                watts: watts,
                temperatureCelsius: smart?.temperatureCelsius
            )),
            lowPowerMode: lowPower
        )
    }

    private struct SmartBatteryRegistry {
        let chargePercent: Int?
        let isCharging: Bool?
        let externalConnected: Bool?
        let timeRemainingMinutes: Int?
        let cycleCount: Int?
        let designCapacityMah: Int?
        let rawMaxCapacityMah: Int?
        let voltageVolts: Double?
        let amperageAmps: Double?
        let temperatureCelsius: Double?
    }

    private func readAppleSmartBatteryRegistry() -> SmartBatteryRegistry? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var propsRef: Unmanaged<CFMutableDictionary>?
        let kr = IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0)
        guard kr == KERN_SUCCESS, let props = propsRef?.takeRetainedValue() as? [String: Any] else { return nil }

        let currentCap = asInt(props["CurrentCapacity"])
        let maxCap = asInt(props["MaxCapacity"])
        let chargePct: Int? = {
            if let cur = currentCap, let maxCap, maxCap > 0 {
                return Int((Double(cur) / Double(maxCap) * 100).rounded())
            }
            return nil
        }()

        let designCap = asInt(props["DesignCapacity"])
        let rawMaxCap = asInt(props["AppleRawMaxCapacity"]) ?? asInt(props["NominalChargeCapacity"])
        let cycleCount = asInt(props["CycleCount"])
        let voltageMv = asInt(props["Voltage"])
        let rawAmp = asSignedInt64(props["InstantAmperage"]) ?? asSignedInt64(props["Amperage"])
        let tempCenti = asInt(props["Temperature"])
        let timeRem: Int? = {
            guard let t = asInt(props["TimeRemaining"]), t > 0, t < 65535 else { return nil }
            return t
        }()

        return SmartBatteryRegistry(
            chargePercent: chargePct,
            isCharging: props["IsCharging"] as? Bool,
            externalConnected: props["ExternalConnected"] as? Bool,
            timeRemainingMinutes: timeRem,
            cycleCount: cycleCount,
            designCapacityMah: designCap,
            rawMaxCapacityMah: rawMaxCap,
            voltageVolts: voltageMv.map { Double($0) / 1000.0 },
            amperageAmps: rawAmp.map { Double($0) / 1000.0 },
            temperatureCelsius: tempCenti.map { Double($0) / 100.0 }
        )
    }

    // MARK: - Network

    private func readNetwork(now: Date) -> MacHealthNetworkSnapshot {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        var totalRx: UInt64 = 0
        var totalTx: UInt64 = 0
        var primaryInterface: String?
        var ipv4ByInterface: [String: [String]] = [:]

        if getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr {
            defer { freeifaddrs(first) }
            var cursor: UnsafeMutablePointer<ifaddrs>? = first
            while let current = cursor {
                let name = String(cString: current.pointee.ifa_name)
                let flags = Int32(current.pointee.ifa_flags)
                let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
                let isLoopback = (flags & IFF_LOOPBACK) != 0

                if isUp && !isLoopback, let addr = current.pointee.ifa_addr {
                    let family = Int32(addr.pointee.sa_family)
                    if family == AF_LINK, let data = current.pointee.ifa_data {
                        if name.hasPrefix("en") || name.hasPrefix("pdp_ip") || name.hasPrefix("bridge") {
                            let ifData = data.assumingMemoryBound(to: if_data.self).pointee
                            totalRx &+= UInt64(ifData.ifi_ibytes)
                            totalTx &+= UInt64(ifData.ifi_obytes)
                            if primaryInterface == nil && name.hasPrefix("en") {
                                primaryInterface = name
                            }
                        }
                    } else if family == AF_INET {
                        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        let len = socklen_t(addr.pointee.sa_len)
                        if getnameinfo(addr, len, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                            let ip = String(cString: host)
                            if !ip.hasPrefix("169.254.") {
                                ipv4ByInterface[name, default: []].append(ip)
                                if name.hasPrefix("en") {
                                    primaryInterface = name
                                }
                            }
                        }
                    }
                }
                cursor = current.pointee.ifa_next
            }
        }

        lock.lock()
        let prev = previousNetwork
        previousNetwork = NetworkCounters(timestamp: now, rxBytes: totalRx, txBytes: totalTx)
        let nwStatus = latestNetworkStatus
        let nwKind = latestInterfaceKind
        lock.unlock()

        var rxRate: Double?
        var txRate: Double?
        if let prev {
            let dt = now.timeIntervalSince(prev.timestamp)
            if dt >= 0.1 {
                let dRx = totalRx >= prev.rxBytes ? (totalRx - prev.rxBytes) : 0
                let dTx = totalTx >= prev.txBytes ? (totalTx - prev.txBytes) : 0
                rxRate = Double(dRx) / dt
                txRate = Double(dTx) / dt
            }
        }

        let ips = primaryInterface.flatMap { ipv4ByInterface[$0] } ?? ipv4ByInterface.values.flatMap { $0 }
        let resolvedStatus: MacHealthNetworkStatus = {
            if nwStatus != .unknown { return nwStatus }
            return ips.isEmpty ? .disconnected : .connected
        }()

        return MacHealthNetworkSnapshot(
            status: resolvedStatus,
            interfaceKind: nwKind,
            primaryInterface: primaryInterface,
            ipAddresses: ips,
            rxBytesPerSecond: rxRate,
            txBytesPerSecond: txRate,
            totalRxBytes: totalRx,
            totalTxBytes: totalTx
        )
    }

    // MARK: - Sleep Assertions

    private func readSleepAssertions() -> [MacHealthSleepAssertion] {
        var ref: Unmanaged<CFDictionary>?
        let kr = IOPMCopyAssertionsByProcess(&ref)
        guard kr == kIOReturnSuccess,
              let byProcess = ref?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else {
            return []
        }

        var results: [MacHealthSleepAssertion] = []
        for (pidNumber, list) in byProcess {
            let pid = pidNumber.int32Value
            for (index, item) in list.enumerated() {
                let type = (item["AssertType"] as? String) ?? "Unknown"
                let name = (item["AssertName"] as? String) ?? ""
                let processName = (item["Process Name"] as? String) ?? processNameForPID(pid) ?? "PID \(pid)"
                let preventsSystem = type.contains("SystemSleep") || type == "NoIdleSleepAssertion" || type == "PreventSystemSleep"
                let preventsDisplay = type.contains("DisplaySleep") || type == "NoDisplaySleepAssertion"
                guard preventsSystem || preventsDisplay || type == "BackgroundTask" || type == "SoftwareUpdateTask" else {
                    continue
                }
                let id = "\(pid)-\(type)-\(index)-\(name)"
                results.append(MacHealthSleepAssertion(
                    id: id,
                    pid: pid,
                    processName: processName,
                    assertionType: type,
                    assertionName: name,
                    durationSeconds: nil,
                    preventsSystemSleep: preventsSystem,
                    preventsDisplaySleep: preventsDisplay
                ))
            }
        }

        return results.sorted { lhs, rhs in
            if lhs.preventsSystemSleep != rhs.preventsSystemSleep { return lhs.preventsSystemSleep }
            if lhs.preventsDisplaySleep != rhs.preventsDisplaySleep { return lhs.preventsDisplaySleep }
            return lhs.processName.localizedCaseInsensitiveCompare(rhs.processName) == .orderedAscending
        }
    }

    // MARK: - Slow Probes (Diskutil, Security, Backups, Updates, Stability, Startup)

    private func readSlowData(forceRefresh: Bool, now: Date) -> SlowCache {
        lock.lock()
        let cached = slowCache
        lock.unlock()

        if !forceRefresh, let cached, now.timeIntervalSince(cached.capturedAt) < 60 {
            return cached
        }

        let diskRes = Self.runFixedCommand("/usr/sbin/diskutil", arguments: ["info", "/"], timeout: 4)
        let diskInfo = MacHealthParsers.parseDiskutilInfo(diskRes.output, exitCode: diskRes.exitCode)

        let fvRes = Self.runFixedCommand("/usr/bin/fdesetup", arguments: ["status"], timeout: 4)
        let gkRes = Self.runFixedCommand("/usr/sbin/spctl", arguments: ["--status"], timeout: 4)
        let fwRes = Self.runFixedCommand("/usr/libexec/ApplicationFirewall/socketfilterfw", arguments: ["--getglobalstate"], timeout: 4)
        let stealthRes = Self.runFixedCommand("/usr/libexec/ApplicationFirewall/socketfilterfw", arguments: ["--getstealthmode"], timeout: 4)
        let security = MacHealthSecuritySnapshot(
            fileVault: MacHealthParsers.parseFileVaultStatus(fvRes.output, exitCode: fvRes.exitCode),
            gatekeeper: MacHealthParsers.parseGatekeeperStatus(gkRes.output, exitCode: gkRes.exitCode),
            firewall: MacHealthParsers.parseFirewallState(fwRes.output, exitCode: fwRes.exitCode),
            stealthMode: MacHealthParsers.parseFirewallStealthMode(stealthRes.output, exitCode: stealthRes.exitCode)
        )

        let tmDest = Self.runFixedCommand("/usr/bin/tmutil", arguments: ["destinationinfo"], timeout: 4)
        let tmStatus = Self.runFixedCommand("/usr/bin/tmutil", arguments: ["status"], timeout: 4)
        let tmLatest = Self.runFixedCommand("/usr/bin/tmutil", arguments: ["latestbackup"], timeout: 4)
        let timeMachine = MacHealthParsers.parseTimeMachine(
            destinationOutput: tmDest.output,
            destinationExit: tmDest.exitCode,
            statusOutput: tmStatus.output,
            latestBackupOutput: tmLatest.output,
            latestBackupExit: tmLatest.exitCode
        )

        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let softwareUpdate: MacHealthSoftwareUpdateStatus = {
            let plistPath = "/Library/Preferences/com.apple.SoftwareUpdate.plist"
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: plistPath)),
                  let raw = try? PropertyListSerialization.propertyList(from: data, format: nil),
                  let dict = raw as? [String: Any] else {
                return MacHealthSoftwareUpdateStatus(
                    osVersionString: osVersion,
                    automaticDownload: nil,
                    automaticMacOSInstall: nil,
                    criticalSecurityInstall: nil,
                    pendingUpdates: [],
                    lastSuccessfulCheck: nil,
                    note: "Local Software Update preferences could not be read."
                )
            }
            return MacHealthParsers.parseSoftwareUpdatePlist(dict, osVersionString: osVersion)
        }()

        let backupsAndUpdates = MacHealthBackupsUpdatesSnapshot(
            timeMachine: timeMachine,
            softwareUpdate: softwareUpdate
        )

        let stability = readStability(now: now)
        let startup = readStartupItems()

        let fresh = SlowCache(
            capturedAt: now,
            diskInfo: diskInfo,
            security: security,
            backupsAndUpdates: backupsAndUpdates,
            stability: stability,
            startup: startup
        )

        lock.lock()
        slowCache = fresh
        lock.unlock()
        return fresh
    }

    private func readStability(now: Date) -> MacHealthStabilitySnapshot {
        let uptime = readUptimeSeconds(now: now)
        let home = FileManager.default.homeDirectoryForCurrentUser
        let dirs = [
            home.appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true),
            URL(fileURLWithPath: "/Library/Logs/DiagnosticReports", isDirectory: true)
        ]

        let cutoff7d = now.addingTimeInterval(-7 * 86_400)
        let cutoff24h = now.addingTimeInterval(-86_400)

        var incidents: [MacHealthStabilityIncident] = []
        let fm = FileManager.default
        for dir in dirs {
            guard let urls = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in urls {
                guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                      values.isRegularFile == true,
                      let modDate = values.contentModificationDate,
                      modDate >= cutoff7d else { continue }
                if let incident = MacHealthParsers.classifyDiagnosticReport(
                    fileName: url.lastPathComponent,
                    modifiedAt: modDate,
                    filePath: url.path
                ) {
                    incidents.append(incident)
                }
            }
        }

        incidents.sort { $0.occurredAt > $1.occurredAt }
        let crashes24h = incidents.filter { $0.kind == .crash && $0.occurredAt >= cutoff24h }.count
        let crashes7d = incidents.filter { $0.kind == .crash }.count
        let panics7d = incidents.filter { $0.kind == .kernelPanic }.count
        let hangs7d = incidents.filter { $0.kind == .hang }.count

        return MacHealthStabilitySnapshot(
            uptimeSeconds: uptime,
            crashes24h: crashes24h,
            crashes7d: crashes7d,
            panics7d: panics7d,
            hangs7d: hangs7d,
            recentIncidents: Array(incidents.prefix(20))
        )
    }

    private func readUptimeSeconds(now: Date) -> TimeInterval {
        var bootTime = timeval()
        var size = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &bootTime, &size, nil, 0) == 0 else {
            return ProcessInfo.processInfo.systemUptime
        }
        let boot = TimeInterval(bootTime.tv_sec) + TimeInterval(bootTime.tv_usec) / 1_000_000.0
        return max(0, now.timeIntervalSince1970 - boot)
    }

    private func readStartupItems() -> MacHealthStartupSnapshot {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let locations: [(URL, MacHealthStartupScope)] = [
            (home.appendingPathComponent("Library/LaunchAgents", isDirectory: true), .userAgent),
            (URL(fileURLWithPath: "/Library/LaunchAgents", isDirectory: true), .globalAgent),
            (URL(fileURLWithPath: "/Library/LaunchDaemons", isDirectory: true), .globalDaemon)
        ]

        var items: [MacHealthStartupItem] = []
        let fm = FileManager.default
        for (dir, scope) in locations {
            guard let urls = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in urls where url.pathExtension == "plist" {
                guard let data = try? Data(contentsOf: url),
                      let raw = try? PropertyListSerialization.propertyList(from: data, format: nil),
                      let dict = raw as? [String: Any],
                      let item = MacHealthParsers.parseLaunchPlist(dict, scope: scope, path: url.path) else {
                    continue
                }
                items.append(item)
            }
        }

        items.sort { lhs, rhs in
            if lhs.isDisabled != rhs.isDisabled { return !lhs.isDisabled }
            if lhs.scope != rhs.scope { return lhs.scope.rawValue < rhs.scope.rawValue }
            return lhs.label.localizedCaseInsensitiveCompare(rhs.label) == .orderedAscending
        }

        return MacHealthStartupSnapshot(
            items: items,
            loginItemsNote: "Inspects user and global LaunchAgents/LaunchDaemons plists. Manage App Login Items in System Settings > General > Login Items & Extensions."
        )
    }

    // MARK: - Processes

    private func readProcesses(appMetadata: [Int32: MacHealthAppMetadata]) -> [MacHealthProcessEntry] {
        let pids = Self.listAllPIDs()
        let currentUID = getuid()
        let selfPID = getpid()
        let nowMono = ProcessInfo.processInfo.systemUptime
        let tbNumer = UInt64(Self.timebaseInfo.numer)
        let tbDenom = UInt64(max(1, Self.timebaseInfo.denom))

        var nextSamples: [MacHealthProcessIdentity: ProcessCPUSample] = [:]
        nextSamples.reserveCapacity(pids.count)

        lock.lock()
        let prevSamples = previousProcessCPU
        lock.unlock()

        var entries: [MacHealthProcessEntry] = []
        entries.reserveCapacity(pids.count)

        for pid in pids where pid > 0 {
            var taskAll = proc_taskallinfo()
            let size = Int32(MemoryLayout<proc_taskallinfo>.size)
            let got = proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &taskAll, size)
            guard got == size else { continue }

            let bsd = taskAll.pbsd
            let task = taskAll.ptinfo
            let path = Self.executablePathForPID(pid)
            let identity = MacHealthProcessIdentity(
                pid: pid,
                startTimeSeconds: bsd.pbi_start_tvsec,
                startTimeMicroseconds: bsd.pbi_start_tvusec,
                uid: bsd.pbi_uid,
                executablePath: path
            )

            let ownership: MacHealthProcessOwnership = {
                if pid == selfPID { return .stillroomSelf }
                if bsd.pbi_uid == currentUID { return .currentUser }
                return .systemOrOtherUser
            }()

            let meta = appMetadata[pid]
            let rawName = Self.extractProcessName(bsd: bsd, path: path)
            let displayName = meta?.localizedName ?? rawName
            let bundlePath = meta?.bundlePath ?? MacHealthProcessClassifier.enclosingAppBundlePath(for: path)
            let bundleName: String? = {
                if let localized = meta?.localizedName, meta?.isRegularApp == true { return localized }
                if let bundlePath {
                    return URL(fileURLWithPath: bundlePath).deletingPathExtension().lastPathComponent
                }
                return nil
            }()

            let totalMachTime = task.pti_total_user &+ task.pti_total_system
            let totalNs = (totalMachTime / tbDenom) &* tbNumer &+ ((totalMachTime % tbDenom) &* tbNumer) / tbDenom
            nextSamples[identity] = ProcessCPUSample(timestamp: nowMono, totalNanoseconds: totalNs)

            var cpuPercent = 0.0
            if let prev = prevSamples[identity] {
                let dt = nowMono - prev.timestamp
                if dt >= 0.05, totalNs >= prev.totalNanoseconds {
                    let deltaNs = Double(totalNs - prev.totalNanoseconds)
                    cpuPercent = max(0, (deltaNs / (dt * 1_000_000_000.0)) * 100.0)
                }
            }

            // Use proc_pid_rusage for Activity Monitor physical footprint and disk I/O where permitted.
            var memoryBytes = task.pti_resident_size
            var diskReadBytes: UInt64 = 0
            var diskWriteBytes: UInt64 = 0
            var rusage = rusage_info_v4()
            let rusageResult = withUnsafeMutablePointer(to: &rusage) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rPtr in
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, rPtr)
                }
            }
            if rusageResult == 0 {
                if rusage.ri_phys_footprint > 0 {
                    memoryBytes = rusage.ri_phys_footprint
                }
                diskReadBytes = rusage.ri_diskio_bytesread
                diskWriteBytes = rusage.ri_diskio_byteswritten
            }

            let isBackgroundThrottled = (bsd.pbi_flags & UInt32(PROC_FLAG_EXT_DARWINBG | PROC_FLAG_DARWINBG)) != 0
            let role = MacHealthProcessClassifier.classifyRole(
                name: displayName,
                executablePath: path,
                isRegularApp: meta?.isRegularApp ?? false,
                ownership: ownership,
                enclosingBundlePath: bundlePath
            )
            let aiLabel = MacHealthProcessClassifier.detectAIAgent(
                name: displayName,
                bundleIdentifier: meta?.bundleIdentifier,
                executablePath: path
            )

            entries.append(MacHealthProcessEntry(
                identity: identity,
                name: displayName,
                parentPID: Int32(bsd.pbi_ppid),
                bundleIdentifier: meta?.bundleIdentifier,
                bundleName: bundleName,
                bundlePath: bundlePath,
                cpuPercent: cpuPercent,
                memoryBytes: memoryBytes,
                diskReadBytes: diskReadBytes,
                diskWriteBytes: diskWriteBytes,
                threadCount: task.pti_threadnum,
                isBackgroundThrottled: isBackgroundThrottled,
                ownership: ownership,
                role: role,
                isAIAgent: aiLabel != nil,
                aiAgentLabel: aiLabel,
                isFrontmost: meta?.isFrontmost ?? false
            ))
        }

        lock.lock()
        previousProcessCPU = nextSamples
        lock.unlock()

        return entries.sorted { lhs, rhs in
            if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
            return lhs.memoryBytes > rhs.memoryBytes
        }
    }

    // MARK: - Low-level Helpers

    static func listAllPIDs() -> [Int32] {
        let initialCount = proc_listallpids(nil, 0)
        guard initialCount > 0 else { return [] }
        let capacity = Int(initialCount) + 64
        var buffer = [pid_t](repeating: 0, count: capacity)
        let bytes = Int32(capacity * MemoryLayout<pid_t>.stride)
        let returned = proc_listallpids(&buffer, bytes)
        guard returned > 0 else { return [] }
        let count = min(capacity, Int(returned))
        return Array(buffer.prefix(count))
    }

    static func executablePathForPID(_ pid: Int32) -> String {
        var buf = [CChar](repeating: 0, count: 4096)
        let len = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard len > 0 else { return "" }
        return String(cString: buf)
    }

    private static func extractProcessName(bsd: proc_bsdinfo, path: String) -> String {
        let name = withUnsafeBytes(of: bsd.pbi_name) { raw -> String in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
        if !name.isEmpty { return name }
        let comm = withUnsafeBytes(of: bsd.pbi_comm) { raw -> String in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
        if !comm.isEmpty { return comm }
        if !path.isEmpty { return URL(fileURLWithPath: path).lastPathComponent }
        return "PID \(bsd.pbi_pid)"
    }

    private func processNameForPID(_ pid: Int32) -> String? {
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size else { return nil }
        return Self.extractProcessName(bsd: bsd, path: Self.executablePathForPID(pid))
    }

    private func sysctlInt32(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    private func sysctlUInt64(_ name: String) -> UInt64? {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    private func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf)
    }

    private func asInt(_ value: Any?) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let i = value as? Int { return i }
        return nil
    }

    private func asSignedInt64(_ value: Any?) -> Int64? {
        if let n = value as? NSNumber { return n.int64Value }
        if let i = value as? Int64 { return i }
        if let u = value as? UInt64 { return Int64(bitPattern: u) }
        return nil
    }

    private struct CommandOutput {
        let output: String
        let exitCode: Int32
    }

    private static func runFixedCommand(_ executablePath: String, arguments: [String], timeout: TimeInterval) -> CommandOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        do {
            try process.run()
        } catch {
            return CommandOutput(output: error.localizedDescription, exitCode: -1)
        }

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning {
            process.terminate()
            Thread.sleep(forTimeInterval: 0.05)
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            return CommandOutput(output: "Timed out", exitCode: -2)
        }

        let outData = stdout.fileHandleForReading.readDataToEndOfFile()
        let errData = stderr.fileHandleForReading.readDataToEndOfFile()
        let combined = String(data: outData, encoding: .utf8) ?? ""
        let errText = String(data: errData, encoding: .utf8) ?? ""
        let text = combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? errText : combined
        return CommandOutput(output: text, exitCode: process.terminationStatus)
    }
}

// MARK: - AppleSMC Unprivileged Reader (Apple Silicon + Intel)

private enum AppleSMCClient {
    struct SensorDescriptor {
        let key: String
        let label: String
        let group: MacHealthSensorGroup
    }

    private static let candidateSensors: [SensorDescriptor] = [
        // Apple Silicon (M1-M4)
        SensorDescriptor(key: "Tp01", label: "CPU P-Core 1", group: .cpuPerformance),
        SensorDescriptor(key: "Tp05", label: "CPU P-Core 2", group: .cpuPerformance),
        SensorDescriptor(key: "Tp09", label: "CPU P-Core 3", group: .cpuPerformance),
        SensorDescriptor(key: "Tp0D", label: "CPU P-Core 4", group: .cpuPerformance),
        SensorDescriptor(key: "Tp0H", label: "CPU P-Core 5", group: .cpuPerformance),
        SensorDescriptor(key: "Tp0L", label: "CPU P-Core 6", group: .cpuPerformance),
        SensorDescriptor(key: "Tp0P", label: "CPU P-Core 7", group: .cpuPerformance),
        SensorDescriptor(key: "Tp0T", label: "CPU P-Core 8", group: .cpuPerformance),
        SensorDescriptor(key: "Te05", label: "CPU E-Core 1", group: .cpuEfficiency),
        SensorDescriptor(key: "Te0S", label: "CPU E-Core 2", group: .cpuEfficiency),
        SensorDescriptor(key: "Tg05", label: "GPU Core 1", group: .gpu),
        SensorDescriptor(key: "Tg0D", label: "GPU Core 2", group: .gpu),
        SensorDescriptor(key: "Tg0f", label: "GPU Core 3", group: .gpu),
        SensorDescriptor(key: "Tg0j", label: "GPU Core 4", group: .gpu),
        SensorDescriptor(key: "Ts0S", label: "SoC Die", group: .soc),
        SensorDescriptor(key: "TH0a", label: "NAND Storage 1", group: .storage),
        SensorDescriptor(key: "TH0b", label: "NAND Storage 2", group: .storage),
        SensorDescriptor(key: "Ts0P", label: "Palm Rest", group: .chassis),
        SensorDescriptor(key: "TB0T", label: "Battery 1", group: .battery),
        SensorDescriptor(key: "TB1T", label: "Battery 2", group: .battery),
        // Intel Macs
        SensorDescriptor(key: "TC0P", label: "CPU Proximity", group: .cpu),
        SensorDescriptor(key: "TC0E", label: "CPU Core", group: .cpu),
        SensorDescriptor(key: "TC0F", label: "CPU Package", group: .cpu),
        SensorDescriptor(key: "TC0D", label: "CPU Die", group: .cpu),
        SensorDescriptor(key: "TG0P", label: "GPU Proximity", group: .gpu),
        SensorDescriptor(key: "TG0D", label: "GPU Die", group: .gpu),
        SensorDescriptor(key: "TM0P", label: "Memory Proximity", group: .memory),
        SensorDescriptor(key: "TH0P", label: "Drive Proximity", group: .storage)
    ]

    struct Result {
        let sensors: [MacHealthTemperatureSensor]
        let fans: MacHealthFanReport
        let note: String?
    }

    static func readThermalAndFans() -> Result {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else {
            return Result(sensors: [], fans: .unavailable("AppleSMC service not found"), note: "AppleSMC service not found.")
        }
        defer { IOObjectRelease(service) }

        var conn: io_connect_t = 0
        let openKR = IOServiceOpen(service, mach_task_self_, 0, &conn)
        guard openKR == KERN_SUCCESS else {
            return Result(sensors: [], fans: .unavailable("SMC connection unavailable"), note: "SMC connection unavailable.")
        }
        defer { IOServiceClose(conn) }

        var sensors: [MacHealthTemperatureSensor] = []
        for desc in candidateSensors {
            if let value = readNumericKey(desc.key, conn: conn), value >= 5.0, value <= 125.0 {
                sensors.append(MacHealthTemperatureSensor(
                    id: desc.key,
                    label: desc.label,
                    group: desc.group,
                    celsius: value
                ))
            }
        }

        let fanReport: MacHealthFanReport = {
            guard let countRaw = readNumericKey("FNum", conn: conn) else {
                return .fanless
            }
            let count = Int(countRaw.rounded())
            guard count > 0 else {
                return .fanless
            }
            var readings: [MacHealthFanReading] = []
            for idx in 0..<min(count, 8) {
                guard let actual = readNumericKey("F\(idx)Ac", conn: conn), actual >= 0 else { continue }
                let minRPM = readNumericKey("F\(idx)Mn", conn: conn)
                let maxRPM = readNumericKey("F\(idx)Mx", conn: conn)
                readings.append(MacHealthFanReading(
                    id: idx,
                    name: count == 1 ? "System Fan" : "Fan \(idx + 1)",
                    currentRPM: actual,
                    minRPM: minRPM,
                    maxRPM: maxRPM
                ))
            }
            return readings.isEmpty ? .unavailable("Fan sensors reported no RPM values") : .active(readings)
        }()

        return Result(sensors: sensors, fans: fanReport, note: nil)
    }

    private static func readNumericKey(_ key: String, conn: io_connect_t) -> Double? {
        guard let (dataType, bytes) = readRawKey(key, conn: conn) else { return nil }
        return MacHealthParsers.decodeSMCValue(dataType: dataType, bytes: bytes)
    }

    // Exact 80-byte C ABI layout for AppleSMCClient struct method selector 2 (kSMCHandleYPCEvent).
    private static func readRawKey(_ key: String, conn: io_connect_t) -> (String, [UInt8])? {
        var infoIn = [UInt8](repeating: 0, count: 80)
        writeUInt32(&infoIn, offset: 0, value: fourCC(key))
        infoIn[42] = 9 // kSMCGetKeyInfo
        let (kr1, infoOut) = callSMC(conn: conn, input: infoIn)
        guard kr1 == KERN_SUCCESS, infoOut[40] == 0 else { return nil }

        let dataSize = readUInt32(infoOut, offset: 28)
        let dataType = readUInt32(infoOut, offset: 32)
        guard dataSize > 0, dataSize <= 32 else { return nil }

        var readIn = [UInt8](repeating: 0, count: 80)
        writeUInt32(&readIn, offset: 0, value: fourCC(key))
        writeUInt32(&readIn, offset: 28, value: dataSize)
        readIn[42] = 5 // kSMCReadKey
        let (kr2, readOut) = callSMC(conn: conn, input: readIn)
        guard kr2 == KERN_SUCCESS, readOut[40] == 0 else { return nil }

        return (fourCCString(dataType), Array(readOut[48..<(48 + Int(dataSize))]))
    }

    private static func callSMC(conn: io_connect_t, input: [UInt8]) -> (kern_return_t, [UInt8]) {
        var output = [UInt8](repeating: 0, count: 80)
        var outSize = 80
        let kr = input.withUnsafeBytes { inPtr in
            output.withUnsafeMutableBytes { outPtr in
                IOConnectCallStructMethod(conn, 2, inPtr.baseAddress, 80, outPtr.baseAddress, &outSize)
            }
        }
        return (kr, output)
    }

    private static func fourCC(_ s: String) -> UInt32 {
        var v: UInt32 = 0
        for b in s.utf8.prefix(4) { v = (v << 8) | UInt32(b) }
        return v
    }

    private static func fourCCString(_ v: UInt32) -> String {
        let bytes = [UInt8((v >> 24) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]
        return String(bytes: bytes, encoding: .ascii) ?? "????"
    }

    private static func readUInt32(_ buf: [UInt8], offset: Int) -> UInt32 {
        buf.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
    }

    private static func writeUInt32(_ buf: inout [UInt8], offset: Int, value: UInt32) {
        withUnsafeBytes(of: value) { src in
            for i in 0..<4 { buf[offset + i] = src[i] }
        }
    }
}

// MARK: - Verified Process Control (Reversible Darwin Background QoS + Confirmed Quit/Force Quit)

public enum MacHealthProcessController {
    public static let balancePolicyDescription = "Darwin background QoS & I/O throttling (PRIO_DARWIN_BG)"

    public static func liveIdentityAndFlags(for pid: Int32) -> (identity: MacHealthProcessIdentity, flags: UInt32)? {
        guard pid > 0 else { return nil }
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size else { return nil }
        let path = MacHealthSystemProbe.executablePathForPID(pid)
        let identity = MacHealthProcessIdentity(
            pid: pid,
            startTimeSeconds: bsd.pbi_start_tvsec,
            startTimeMicroseconds: bsd.pbi_start_tvusec,
            uid: bsd.pbi_uid,
            executablePath: path
        )
        return (identity, bsd.pbi_flags)
    }

    public static func isExternallyBackgroundBalanced(_ identity: MacHealthProcessIdentity) -> Bool? {
        guard let live = liveIdentityAndFlags(for: identity.pid) else { return nil }
        guard MacHealthProcessPolicy.verifyIdentity(expected: identity, live: live.identity) == .allowed else {
            return nil
        }
        return (live.flags & UInt32(PROC_FLAG_EXT_DARWINBG)) != 0
    }

    /// Applies unprivileged, reversible Darwin background QoS and disk I/O throttling (`PRIO_DARWIN_BG`).
    /// Does not claim CPU core migration; macOS scheduler controls core placement.
    public static func applyBackgroundBalance(
        to process: MacHealthProcessEntry,
        currentUID: UInt32 = getuid(),
        selfPID: Int32 = getpid()
    ) -> MacHealthProcessActionOutcome {
        if case .rejected(let rejection) = MacHealthProcessPolicy.balanceEligibility(
            for: process,
            currentUID: currentUID,
            selfPID: selfPID
        ) {
            return .rejected(rejection)
        }

        let live = liveIdentityAndFlags(for: process.identity.pid)
        if case .rejected(let rejection) = MacHealthProcessPolicy.verifyIdentity(
            expected: process.identity,
            live: live?.identity
        ) {
            return .rejected(rejection)
        }

        errno = 0
        let status = setpriority(PRIO_DARWIN_PROCESS, id_t(process.identity.pid), PRIO_DARWIN_BG)
        if status != 0 {
            let code = errno
            return .rejected(.syscallFailed(code: code, message: String(cString: strerror(code))))
        }

        guard let verified = liveIdentityAndFlags(for: process.identity.pid),
              MacHealthProcessPolicy.verifyIdentity(expected: process.identity, live: verified.identity) == .allowed,
              (verified.flags & UInt32(PROC_FLAG_EXT_DARWINBG)) != 0 else {
            return .rejected(.syscallFailed(code: EPERM, message: "Kernel did not confirm PRIO_DARWIN_BG flag"))
        }

        return .succeeded(detail: "Applied \(balancePolicyDescription) to \(process.name) (PID \(process.identity.pid)).")
    }

    /// Explicitly reverses `PRIO_DARWIN_BG` back to default scheduling policy (`0`) after verifying process identity.
    public static func restoreBackgroundBalance(
        for record: MacHealthBalanceRecord,
        currentUID: UInt32 = getuid(),
        selfPID: Int32 = getpid()
    ) -> MacHealthProcessActionOutcome {
        guard record.identity.pid > 1 else { return .rejected(.invalidPID) }
        guard record.identity.pid != selfPID else { return .rejected(.stillroomSelf) }
        guard record.identity.uid == currentUID else { return .rejected(.systemOrOtherUser) }

        let live = liveIdentityAndFlags(for: record.identity.pid)
        if case .rejected(let rejection) = MacHealthProcessPolicy.verifyIdentity(
            expected: record.identity,
            live: live?.identity
        ) {
            return .rejected(rejection)
        }

        errno = 0
        let status = setpriority(PRIO_DARWIN_PROCESS, id_t(record.identity.pid), 0)
        if status != 0 {
            let code = errno
            return .rejected(.syscallFailed(code: code, message: String(cString: strerror(code))))
        }

        guard let verified = liveIdentityAndFlags(for: record.identity.pid),
              MacHealthProcessPolicy.verifyIdentity(expected: record.identity, live: verified.identity) == .allowed,
              (verified.flags & UInt32(PROC_FLAG_EXT_DARWINBG)) == 0 else {
            return .rejected(.syscallFailed(code: EPERM, message: "Kernel did not clear PRIO_DARWIN_BG flag"))
        }

        return .succeeded(detail: "Restored normal priority for \(record.processName) (PID \(record.identity.pid)).")
    }

    /// Terminates a verified current-user process after explicit caller confirmation.
    public static func terminate(
        process: MacHealthProcessEntry,
        force: Bool,
        currentUID: UInt32 = getuid(),
        selfPID: Int32 = getpid(),
        appTerminator: ((Int32, Bool) -> Bool)? = nil
    ) -> MacHealthProcessActionOutcome {
        if case .rejected(let rejection) = MacHealthProcessPolicy.eligibility(
            for: process,
            currentUID: currentUID,
            selfPID: selfPID
        ) {
            return .rejected(rejection)
        }

        let live = liveIdentityAndFlags(for: process.identity.pid)
        if case .rejected(let rejection) = MacHealthProcessPolicy.verifyIdentity(
            expected: process.identity,
            live: live?.identity
        ) {
            return .rejected(rejection)
        }

        if let appTerminator, appTerminator(process.identity.pid, force) {
            return .succeeded(detail: "\(force ? "Force-quit" : "Quit") requested for \(process.name) (PID \(process.identity.pid)).")
        }

        errno = 0
        let signalToSend = force ? SIGKILL : SIGTERM
        let rc = kill(process.identity.pid, signalToSend)
        if rc != 0 {
            let code = errno
            if code == ESRCH {
                return .rejected(.processExited)
            }
            return .rejected(.syscallFailed(code: code, message: String(cString: strerror(code))))
        }

        return .succeeded(detail: "Sent \(force ? "SIGKILL" : "SIGTERM") to \(process.name) (PID \(process.identity.pid)).")
    }
}
#endif
