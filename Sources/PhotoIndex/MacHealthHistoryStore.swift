#if canImport(SQLite3)
import Foundation
import SQLite3

public enum MacHealthHistoryStoreError: Error, LocalizedError, Sendable {
    case openFailed(String)
    case statementFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let message): return "Failed to open Mac Health history database: \(message)"
        case .statementFailed(let message): return "Mac Health history query failed: \(message)"
        }
    }
}

/// Local-only SQLite store for Mac Health samples and checkups. Uses system SQLite3 directly.
public final class MacHealthHistoryStore: @unchecked Sendable {
    private let lock = NSLock()
    private var db: OpaquePointer?

    public static func defaultURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Stillroom", isDirectory: true)
            .appendingPathComponent("mac-health-history.sqlite", isDirectory: false)
    }

    public init(path: String) throws {
        if path != ":memory:" {
            let directory = (path as NSString).deletingLastPathComponent
            if !directory.isEmpty {
                try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            }
        }
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let code = sqlite3_open_v2(path, &handle, flags, nil)
        guard code == SQLITE_OK, let opened = handle else {
            let message = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "SQLite error \(code)"
            if let handle { sqlite3_close(handle) }
            throw MacHealthHistoryStoreError.openFailed(message)
        }
        self.db = opened
        try execute("PRAGMA journal_mode = WAL;")
        try execute("PRAGMA synchronous = NORMAL;")
        try execute("PRAGMA busy_timeout = 3000;")
        try migrate()
    }

    public static func inMemory() throws -> MacHealthHistoryStore {
        try MacHealthHistoryStore(path: ":memory:")
    }

    deinit {
        lock.lock()
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
        lock.unlock()
    }

    private func migrate() throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS health_sample (
                timestamp REAL PRIMARY KEY,
                score INTEGER NOT NULL,
                cpu_percent REAL,
                memory_used_percent REAL NOT NULL,
                swap_used_bytes INTEGER NOT NULL,
                disk_free_bytes INTEGER NOT NULL,
                peak_temp_c REAL,
                thermal_level TEXT NOT NULL,
                battery_percent INTEGER,
                net_rx_bps REAL,
                net_tx_bps REAL,
                sleep_assertion_count INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_health_sample_timestamp ON health_sample(timestamp);
            CREATE TABLE IF NOT EXISTS health_checkup (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                completed_at REAL NOT NULL,
                score INTEGER NOT NULL,
                verdict TEXT NOT NULL,
                headline TEXT NOT NULL,
                finding_count INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_health_checkup_completed_at ON health_checkup(completed_at);
            """)
    }

    public func record(_ point: MacHealthHistoryPoint) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { throw MacHealthHistoryStoreError.statementFailed("Database closed") }

        let sql = """
            INSERT OR REPLACE INTO health_sample (
                timestamp, score, cpu_percent, memory_used_percent,
                swap_used_bytes, disk_free_bytes, peak_temp_c, thermal_level,
                battery_percent, net_rx_bps, net_tx_bps, sleep_assertion_count
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw MacHealthHistoryStoreError.statementFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, point.timestamp.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 2, Int32(point.score))
        bindOptionalDouble(stmt, 3, point.cpuPercent)
        sqlite3_bind_double(stmt, 4, point.memoryUsedPercent)
        sqlite3_bind_int64(stmt, 5, Int64(bitPattern: point.swapUsedBytes))
        sqlite3_bind_int64(stmt, 6, point.diskFreeBytes)
        bindOptionalDouble(stmt, 7, point.peakTemperatureCelsius)
        sqlite3_bind_text(stmt, 8, (point.thermalLevel.rawValue as NSString).utf8String, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        bindOptionalInt(stmt, 9, point.batteryPercent)
        bindOptionalDouble(stmt, 10, point.networkRxBytesPerSecond)
        bindOptionalDouble(stmt, 11, point.networkTxBytesPerSecond)
        sqlite3_bind_int(stmt, 12, Int32(point.sleepAssertionCount))

        let step = sqlite3_step(stmt)
        guard step == SQLITE_DONE else {
            throw MacHealthHistoryStoreError.statementFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    public func recordCheckup(_ assessment: MacHealthAssessment) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { throw MacHealthHistoryStoreError.statementFailed("Database closed") }

        let sql = """
            INSERT INTO health_checkup (completed_at, score, verdict, headline, finding_count)
            VALUES (?, ?, ?, ?, ?);
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw MacHealthHistoryStoreError.statementFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_double(stmt, 1, assessment.evaluatedAt.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 2, Int32(assessment.score))
        sqlite3_bind_text(stmt, 3, (assessment.verdict.rawValue as NSString).utf8String, -1, transient)
        sqlite3_bind_text(stmt, 4, (assessment.headline as NSString).utf8String, -1, transient)
        sqlite3_bind_int(stmt, 5, Int32(assessment.findings.count))

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw MacHealthHistoryStoreError.statementFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    public func lastCheckupDate() throws -> Date? {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { throw MacHealthHistoryStoreError.statementFailed("Database closed") }

        var stmt: OpaquePointer?
        let sql = "SELECT MAX(completed_at) FROM health_checkup;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw MacHealthHistoryStoreError.statementFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        if sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt, 0) != SQLITE_NULL {
            return Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
        }
        return nil
    }

    public func points(
        in range: MacHealthHistoryRange,
        now: Date = Date(),
        maxPoints: Int = 240
    ) throws -> [MacHealthHistoryPoint] {
        let cutoff = now.timeIntervalSince1970 - range.durationSeconds
        let raw = try fetchRawPoints(since: cutoff, until: now.timeIntervalSince1970)
        guard !raw.isEmpty else { return [] }

        let bucket = range.bucketSeconds
        if bucket <= 0 || raw.count <= maxPoints {
            if raw.count <= maxPoints { return raw }
            let strideSize = max(1, raw.count / maxPoints)
            return stride(from: 0, to: raw.count, by: strideSize).map { raw[$0] }
        }
        return Self.bucketPoints(raw, bucketSeconds: bucket)
    }

    public func pruneOlderThan(days: Int = 31, now: Date = Date()) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { throw MacHealthHistoryStoreError.statementFailed("Database closed") }

        let cutoff = now.timeIntervalSince1970 - Double(max(1, days)) * 86_400
        let sql = "DELETE FROM health_sample WHERE timestamp < ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw MacHealthHistoryStoreError.statementFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, cutoff)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw MacHealthHistoryStoreError.statementFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    public func sampleCount() throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { throw MacHealthHistoryStoreError.statementFailed("Database closed") }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM health_sample;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw MacHealthHistoryStoreError.statementFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
    }

    private func fetchRawPoints(since: TimeInterval, until: TimeInterval) throws -> [MacHealthHistoryPoint] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { throw MacHealthHistoryStoreError.statementFailed("Database closed") }

        let sql = """
            SELECT timestamp, score, cpu_percent, memory_used_percent,
                   swap_used_bytes, disk_free_bytes, peak_temp_c, thermal_level,
                   battery_percent, net_rx_bps, net_tx_bps, sleep_assertion_count
            FROM health_sample
            WHERE timestamp >= ? AND timestamp <= ?
            ORDER BY timestamp ASC;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw MacHealthHistoryStoreError.statementFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, since)
        sqlite3_bind_double(stmt, 2, until)

        var points: [MacHealthHistoryPoint] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let timestamp = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
            let score = Int(sqlite3_column_int(stmt, 1))
            let cpu = optionalDouble(stmt, 2)
            let memory = sqlite3_column_double(stmt, 3)
            let swap = UInt64(bitPattern: sqlite3_column_int64(stmt, 4))
            let diskFree = sqlite3_column_int64(stmt, 5)
            let peakTemp = optionalDouble(stmt, 6)
            let thermalRaw = sqlite3_column_text(stmt, 7).map { String(cString: $0) } ?? "nominal"
            let thermal = MacHealthThermalLevel(rawValue: thermalRaw) ?? .nominal
            let battery = optionalInt(stmt, 8)
            let rx = optionalDouble(stmt, 9)
            let tx = optionalDouble(stmt, 10)
            let assertions = Int(sqlite3_column_int(stmt, 11))

            points.append(MacHealthHistoryPoint(
                timestamp: timestamp,
                score: score,
                cpuPercent: cpu,
                memoryUsedPercent: memory,
                swapUsedBytes: swap,
                diskFreeBytes: diskFree,
                peakTemperatureCelsius: peakTemp,
                thermalLevel: thermal,
                batteryPercent: battery,
                networkRxBytesPerSecond: rx,
                networkTxBytesPerSecond: tx,
                sleepAssertionCount: assertions
            ))
        }
        return points
    }

    private static func bucketPoints(_ raw: [MacHealthHistoryPoint], bucketSeconds: TimeInterval) -> [MacHealthHistoryPoint] {
        var grouped: [Int64: [MacHealthHistoryPoint]] = [:]
        var keys: [Int64] = []

        for point in raw {
            let bucketKey = Int64(floor(point.timestamp.timeIntervalSince1970 / bucketSeconds))
            if grouped[bucketKey] == nil {
                keys.append(bucketKey)
            }
            grouped[bucketKey, default: []].append(point)
        }

        return keys.compactMap { key in
            guard let items = grouped[key], !items.isEmpty else { return nil }
            let count = Double(items.count)
            let avgScore = Int((Double(items.reduce(0) { $0 + $1.score }) / count).rounded())
            let cpuValues = items.compactMap(\.cpuPercent)
            let avgCPU = cpuValues.isEmpty ? nil : cpuValues.reduce(0, +) / Double(cpuValues.count)
            let avgMemory = items.reduce(0.0) { $0 + $1.memoryUsedPercent } / count
            let avgSwap = UInt64((Double(items.reduce(UInt64(0)) { $0 + $1.swapUsedBytes }) / count).rounded())
            let avgDiskFree = Int64((Double(items.reduce(Int64(0)) { $0 + $1.diskFreeBytes }) / count).rounded())
            let tempValues = items.compactMap(\.peakTemperatureCelsius)
            let maxTemp = tempValues.max()
            let worstThermal = items.map(\.thermalLevel).max(by: { thermalRank($0) < thermalRank($1) }) ?? .nominal
            let batteryValues = items.compactMap(\.batteryPercent)
            let avgBattery = batteryValues.isEmpty ? nil : Int((Double(batteryValues.reduce(0, +)) / Double(batteryValues.count)).rounded())
            let rxValues = items.compactMap(\.networkRxBytesPerSecond)
            let avgRx = rxValues.isEmpty ? nil : rxValues.reduce(0, +) / Double(rxValues.count)
            let txValues = items.compactMap(\.networkTxBytesPerSecond)
            let avgTx = txValues.isEmpty ? nil : txValues.reduce(0, +) / Double(txValues.count)
            let maxAssertions = items.map(\.sleepAssertionCount).max() ?? 0
            let bucketDate = Date(timeIntervalSince1970: Double(key) * bucketSeconds)

            return MacHealthHistoryPoint(
                timestamp: bucketDate,
                score: avgScore,
                cpuPercent: avgCPU,
                memoryUsedPercent: avgMemory,
                swapUsedBytes: avgSwap,
                diskFreeBytes: avgDiskFree,
                peakTemperatureCelsius: maxTemp,
                thermalLevel: worstThermal,
                batteryPercent: avgBattery,
                networkRxBytesPerSecond: avgRx,
                networkTxBytesPerSecond: avgTx,
                sleepAssertionCount: maxAssertions
            )
        }
    }

    private static func thermalRank(_ level: MacHealthThermalLevel) -> Int {
        switch level {
        case .nominal: return 0
        case .fair: return 1
        case .serious: return 2
        case .critical: return 3
        }
    }

    private func execute(_ sql: String) throws {
        guard let db else { throw MacHealthHistoryStoreError.statementFailed("Database closed") }
        var errorMessage: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errorMessage)
        if rc != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? "SQLite error \(rc)"
            sqlite3_free(errorMessage)
            throw MacHealthHistoryStoreError.statementFailed(message)
        }
    }

    private func bindOptionalDouble(_ stmt: OpaquePointer, _ index: Int32, _ value: Double?) {
        if let value, value.isFinite {
            sqlite3_bind_double(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalInt(_ stmt: OpaquePointer, _ index: Int32, _ value: Int?) {
        if let value {
            sqlite3_bind_int(stmt, index, Int32(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func optionalDouble(_ stmt: OpaquePointer, _ index: Int32) -> Double? {
        sqlite3_column_type(stmt, index) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, index)
    }

    private func optionalInt(_ stmt: OpaquePointer, _ index: Int32) -> Int? {
        sqlite3_column_type(stmt, index) == SQLITE_NULL ? nil : Int(sqlite3_column_int(stmt, index))
    }
}
#endif
