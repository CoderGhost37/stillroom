import Foundation
import GRDB

public enum HiddenMediaIndexReader {
    /// Distinguishes an absent index (new install) from an existing index that cannot be opened or read.
    /// Callers must fail closed on `.unreadable`.
    public static func loadHiddenPaths(homeDirectory: URL) -> HiddenMediaLoadResult {
        let dbURL = IndexLocation.databaseURL(home: homeDirectory)
        guard FileManager.default.fileExists(atPath: dbURL.path) else {
            return .absent
        }
        do {
            let database = try IndexDatabase(path: dbURL.path)
            let paths = try database.hiddenFilePaths()
            return .loaded(paths)
        } catch {
            return .unreadable(error.localizedDescription)
        }
    }
}

extension IndexDatabase {
    /// Returns normalized file paths for all assets marked Hidden across every source
    /// so whole-Mac File Workspace and Clean Up never expose or touch Hidden media.
    public func hiddenFilePaths() throws -> Set<String> {
        try db.read { database in
            let rows = try String.fetchAll(
                database,
                sql: "SELECT filePath FROM asset WHERE isHidden = 1 AND filePath IS NOT NULL"
            )
            var result: Set<String> = []
            for raw in rows {
                let normalized = FileWorkspacePaths.normalize(raw)
                if !normalized.isEmpty { result.insert(normalized) }
                let canonical = FileWorkspacePaths.canonicalPath(raw)
                if !canonical.isEmpty { result.insert(canonical) }
            }
            return result
        }
    }
}
