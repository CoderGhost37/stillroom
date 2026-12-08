import Foundation
import GRDB

public struct SavedSearch: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: String
    public var title: String
    public var query: String
    public var sourceID: String?
    public var mediaKind: MediaKind?
    public var favoritesOnly: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        title: String,
        query: String,
        sourceID: String? = nil,
        mediaKind: MediaKind? = nil,
        favoritesOnly: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = id
        self.query = trimmedQuery
        self.title = trimmedTitle.isEmpty ? trimmedQuery : trimmedTitle
        self.sourceID = sourceID
        self.mediaKind = mediaKind
        self.favoritesOnly = favoritesOnly
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// Always runs against visible items and respects current enabled sources.
    public func libraryQuery(enabledSourceIDs: [String]) -> LibraryQuery {
        let allowedSources: [String]
        if let sourceID {
            allowedSources = enabledSourceIDs.contains(sourceID) ? [sourceID] : []
        } else {
            allowedSources = enabledSourceIDs
        }
        return LibraryQuery(
            sourceIDs: allowedSources,
            mediaKind: mediaKind,
            visibility: .visible,
            favoritesOnly: favoritesOnly
        )
    }

    public func matchesDefinition(
        query otherQuery: String,
        sourceID otherSourceID: String?,
        mediaKind otherMediaKind: MediaKind?,
        favoritesOnly otherFavoritesOnly: Bool
    ) -> Bool {
        let left = SearchFold.string(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let right = SearchFold.string(otherQuery.trimmingCharacters(in: .whitespacesAndNewlines))
        return left == right
            && sourceID == otherSourceID
            && mediaKind == otherMediaKind
            && favoritesOnly == otherFavoritesOnly
    }
}

public enum SearchCommandPolicy {
    public static func canSaveSearch(
        isLibraryWindowKey: Bool,
        isHiddenContext: Bool,
        hasPresentedSheet: Bool,
        isPlayingMemory: Bool,
        isViewerOpen: Bool,
        plan: SearchPlan
    ) -> Bool {
        isLibraryWindowKey
            && !isHiddenContext
            && !hasPresentedSheet
            && !isPlayingMemory
            && !isViewerOpen
            && plan.isActive
            && !plan.matchesNothing
    }
}

enum SavedSearchSchema {
    static let statements: [String] = [
        """
        CREATE TABLE saved_search (
          id TEXT PRIMARY KEY,
          title TEXT NOT NULL,
          query TEXT NOT NULL,
          sourceID TEXT,
          mediaKind TEXT,
          favoritesOnly INTEGER NOT NULL DEFAULT 0,
          createdAt REAL NOT NULL,
          updatedAt REAL NOT NULL
        )
        """,
        "CREATE INDEX saved_search_created ON saved_search(createdAt DESC, updatedAt DESC)"
    ]
}

extension IndexDatabase {
    public func savedSearches() throws -> [SavedSearch] {
        try db.read { database in
            try SavedSearch.fetchAll(
                database,
                sql: "SELECT * FROM saved_search ORDER BY createdAt DESC, updatedAt DESC, id ASC"
            )
        }
    }

    public func savedSearch(id: String) throws -> SavedSearch? {
        try db.read { database in
            try SavedSearch.fetchOne(
                database,
                sql: "SELECT * FROM saved_search WHERE id = ?",
                arguments: [id]
            )
        }
    }

    public func saveSavedSearch(_ search: SavedSearch) throws {
        let normalized = SavedSearch(
            id: search.id,
            title: search.title,
            query: search.query,
            sourceID: search.sourceID,
            mediaKind: search.mediaKind,
            favoritesOnly: search.favoritesOnly,
            createdAt: search.createdAt,
            updatedAt: search.updatedAt
        )
        guard !normalized.query.isEmpty else { return }
        try db.write { database in
            try normalized.save(database)
        }
    }

    public func deleteSavedSearch(id: String) throws {
        try db.write { database in
            try database.execute(sql: "DELETE FROM saved_search WHERE id = ?", arguments: [id])
        }
    }

    public func executeSavedSearch(
        _ saved: SavedSearch,
        enabledSourceIDs: [String],
        now: Date = Date(),
        calendar: Calendar = .current,
        queryVector: [Float]? = nil,
        embeddingModelID: String = ClipModel.id,
        limit: Int = SearchRanker.resultLimit,
        offset: Int = 0
    ) throws -> [RankedAsset] {
        let plan = SearchPlan.parse(saved.query, now: now, calendar: calendar)
        let scope = saved.libraryQuery(enabledSourceIDs: enabledSourceIDs)
        return try searchLibrary(
            plan: plan,
            scope: scope,
            queryVector: queryVector,
            embeddingModelID: embeddingModelID,
            limit: limit,
            offset: offset
        )
    }
}

extension SavedSearch: FetchableRecord, PersistableRecord, TableRecord {
    public static let databaseTableName = "saved_search"

    public init(row: Row) {
        id = row["id"]
        title = row["title"]
        query = row["query"]
        sourceID = row["sourceID"]
        if let rawKind: String = row["mediaKind"] {
            mediaKind = MediaKind(rawValue: rawKind)
        } else {
            mediaKind = nil
        }
        favoritesOnly = row["favoritesOnly"] ?? false
        let createdStamp: Double = row["createdAt"] ?? 0
        let updatedStamp: Double = row["updatedAt"] ?? createdStamp
        createdAt = Date(timeIntervalSince1970: createdStamp)
        updatedAt = Date(timeIntervalSince1970: updatedStamp)
    }

    public func encode(to container: inout PersistenceContainer) {
        container["id"] = id
        container["title"] = title
        container["query"] = query
        container["sourceID"] = sourceID
        container["mediaKind"] = mediaKind?.rawValue
        container["favoritesOnly"] = favoritesOnly
        container["createdAt"] = createdAt.timeIntervalSince1970
        container["updatedAt"] = updatedAt.timeIntervalSince1970
    }
}
