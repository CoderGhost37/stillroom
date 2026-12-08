import XCTest
@testable import PhotoIndex

final class SearchTests: XCTestCase {
    func testFTSFindsTextAcrossLinesAndIgnoresAPartialAsset() throws {
        let database = try IndexDatabase.inMemory()
        try saveDesk(database)
        try database.applyChanges(inserted: [
            photo(id: "both", path: "/desk/both.jpg"),
            photo(id: "one", path: "/desk/one.jpg")
        ], updated: [], deletedIDs: [])
        try database.replaceTextHits(assetID: "both", contentToken: "h:both", observations: [
            observation("invoice", y: 0.2),
            observation("total", y: 0.6)
        ])
        try database.replaceTextHits(assetID: "one", contentToken: "h:one", observations: [
            observation("invoice", y: 0.2)
        ])

        let plan = SearchPlan.parse("\"invoice\" total")
        let found = try database.searchLibrary(plan: plan, scope: LibraryQuery(sourceIDs: ["desk"]))
        XCTAssertEqual(found.map(\.asset.id), ["both"])
        let hits = try database.textHits(assetID: "both")
        XCTAssertEqual(hits.map(\.text), ["invoice", "total"])
        XCTAssertEqual(hits[0].box.y, 0.2)
        XCTAssertTrue(TextHighlight.matches(text: hits[0].text, tokens: plan.highlightTokens))
    }

    func testFilenamePlaceAndDateSearch() throws {
        let database = try IndexDatabase.inMemory()
        try saveDesk(database)
        let june = localDate(year: 2024, month: 6, day: 15)
        let may = localDate(year: 2020, month: 5, day: 2)
        try database.applyChanges(inserted: [
            photo(id: "named", path: "/desk/holiday-cat.JPG", created: may),
            photo(id: "lisbon", path: "/desk/img.jpg", created: may, place: "Lisbon, Portugal"),
            photo(id: "june", path: "/desk/plain.jpg", created: june),
            photo(id: "video", path: "/desk/clip.mov", created: june, kind: .video)
        ], updated: [], deletedIDs: [])

        let named = try database.searchLibrary(plan: SearchPlan.parse("holiday"), scope: LibraryQuery(sourceIDs: ["desk"]))
        XCTAssertEqual(named.map(\.asset.id), ["named"])

        let place = try database.searchLibrary(plan: SearchPlan.parse("lisbon"), scope: LibraryQuery(sourceIDs: ["desk"]))
        XCTAssertEqual(place.map(\.asset.id), ["lisbon"])

        let dated = try database.searchLibrary(plan: SearchPlan.parse("june 2024"), scope: LibraryQuery(sourceIDs: ["desk"], mediaKind: .photo))
        XCTAssertEqual(dated.map(\.asset.id), ["june"])

        let namedByYear = try database.searchLibrary(plan: SearchPlan.parse("2020"), scope: LibraryQuery(sourceIDs: ["desk"]))
        XCTAssertTrue(namedByYear.map(\.asset.id).contains("named"))
        XCTAssertTrue(namedByYear.map(\.asset.id).contains("lisbon"))
        XCTAssertFalse(namedByYear.map(\.asset.id).contains("june"))
    }

    func testDescriptionRankingBlendsWithTextMatches() throws {
        let database = try IndexDatabase.inMemory()
        try saveDesk(database)
        try database.applyChanges(inserted: [
            photo(id: "text", path: "/desk/text.jpg"),
            photo(id: "near", path: "/desk/near.jpg")
        ], updated: [], deletedIDs: [])
        try database.replaceTextHits(assetID: "text", contentToken: "h:text", observations: [observation("cat")])
        try database.saveEmbedding(assetID: "text", modelID: "test-model", values: [0, 1], contentToken: "h:text")
        try database.saveEmbedding(assetID: "near", modelID: "test-model", values: [1, 0], contentToken: "h:near")

        let blended = try database.searchLibrary(
            plan: SearchPlan.parse("cat"),
            scope: LibraryQuery(sourceIDs: ["desk"]),
            queryVector: [1, 0],
            embeddingModelID: "test-model"
        )
        XCTAssertEqual(blended.map(\.asset.id), ["text", "near"])
        XCTAssertEqual(blended[0].textScore, 1, accuracy: 0.0001)
        XCTAssertEqual(blended[0].semanticScore, 0, accuracy: 0.0001)
        XCTAssertEqual(blended[0].score, 0.6, accuracy: 0.0001)
        XCTAssertEqual(blended[1].textScore, 0, accuracy: 0.0001)
        XCTAssertEqual(blended[1].semanticScore, 1, accuracy: 0.0001)
        XCTAssertEqual(blended[1].score, 0.4, accuracy: 0.0001)

        let described = try database.searchLibrary(
            plan: SearchPlan.parse("a red bicycle"),
            scope: LibraryQuery(sourceIDs: ["desk"]),
            queryVector: [1, 0],
            embeddingModelID: "test-model"
        )
        XCTAssertEqual(described.map(\.asset.id), ["near"])
    }

    func testDeletingASourceDropsItsText() throws {
        let database = try IndexDatabase.inMemory()
        try saveDesk(database)
        try database.applyChanges(inserted: [photo(id: "gone", path: "/desk/gone.jpg")], updated: [], deletedIDs: [])
        try database.replaceTextHits(assetID: "gone", contentToken: "h:gone", observations: [observation("receipt")])
        try database.deleteSource(id: "desk")
        XCTAssertTrue(try database.textHits(assetID: "gone").isEmpty)
        let source = Source(id: "desk", kind: .folder, displayName: "Desk", rootPath: "/desk", bookmarkData: nil, enabled: true, lastScanAt: nil)
        try database.save(source: source)
        let found = try database.searchLibrary(plan: SearchPlan.parse("receipt"), scope: LibraryQuery(sourceIDs: ["desk"]))
        XCTAssertTrue(found.isEmpty)
    }

    func testOCRSelectionIsIncrementalAndSkipsVideoUnlessAsked() throws {
        let photoStamp = RecognitionStamp(assetID: "p", mediaKind: .photo, contentToken: "h:1")
        let done = RecognitionStamp(
            assetID: "d",
            mediaKind: .photo,
            contentToken: "h:1",
            textToken: "h:1",
            embeddingToken: "h:1",
            embeddingModelID: ClipModel.id
        )
        let changed = RecognitionStamp(assetID: "c", mediaKind: .screenshot, contentToken: "h:2", textToken: "h:1")
        let video = RecognitionStamp(assetID: "v", mediaKind: .video, contentToken: "h:3")
        let recording = RecognitionStamp(assetID: "r", mediaKind: .screenRecording, contentToken: "h:4")
        let stamps = [video, photoStamp, done, changed, recording]
        XCTAssertEqual(RecognitionPlan.needsTextRecognition(stamps, includeVideoKeyframes: false), ["c", "p"])
        XCTAssertEqual(RecognitionPlan.needsTextRecognition(stamps, includeVideoKeyframes: true), ["c", "p", "r", "v"])
        XCTAssertEqual(RecognitionPlan.needsEmbedding(stamps, modelID: ClipModel.id, includeVideoKeyframes: false), ["c", "p"])
        XCTAssertEqual(ContentToken.make(contentHash: "abc", fileSize: 1, modifiedAt: nil), "h:abc")
        XCTAssertEqual(ContentToken.make(contentHash: "  ", fileSize: 4, modifiedAt: nil), "t:4:none")

        let database = try IndexDatabase.inMemory()
        try saveDesk(database)
        try database.applyChanges(inserted: [
            photo(id: "still", path: "/desk/still.jpg", hash: "aaa"),
            photo(id: "clip", path: "/desk/clip.mov", kind: .video, hash: "bbb")
        ], updated: [], deletedIDs: [])
        var pending = try database.recognitionStamps()
        XCTAssertEqual(RecognitionPlan.needsTextRecognition(pending, includeVideoKeyframes: false), ["still"])
        let still = try XCTUnwrap(pending.first { $0.assetID == "still" })
        try database.replaceTextHits(assetID: "still", contentToken: still.contentToken, observations: [])
        try database.saveEmbedding(assetID: "still", modelID: ClipModel.id, values: [1, 0], contentToken: still.contentToken)
        pending = try database.recognitionStamps()
        XCTAssertTrue(RecognitionPlan.needsTextRecognition(pending, includeVideoKeyframes: false).isEmpty)
        XCTAssertTrue(RecognitionPlan.needsEmbedding(pending, modelID: ClipModel.id, includeVideoKeyframes: false).isEmpty)

        var updated = try XCTUnwrap(try database.asset(id: "still"))
        updated.contentHash = "changed"
        try database.applyChanges(inserted: [], updated: [updated], deletedIDs: [])
        pending = try database.recognitionStamps()
        XCTAssertEqual(RecognitionPlan.needsTextRecognition(pending, includeVideoKeyframes: false), ["still"])
        XCTAssertEqual(RecognitionPlan.needsEmbedding(pending, modelID: ClipModel.id, includeVideoKeyframes: false), ["still"])
    }

    func testQueryBuilderDatesAndRankingMath() throws {
        XCTAssertEqual(FTSQuery.expression(matching: ["hello", "world"]), "\"hello\"* AND \"world\"*")
        XCTAssertEqual(FTSQuery.expression(matching: ["and"]), "\"and\"*")
        XCTAssertNil(FTSQuery.expression(matching: []))
        XCTAssertEqual(SearchPlan.parse("Hello, \"World\"!").tokens, ["hello", "world"])
        XCTAssertFalse(SearchPlan.parse("   ").isActive)
        XCTAssertEqual(SearchPlan.parse("may").tokens, ["may"])
        XCTAssertNil(SearchPlan.parse("may").dateRange)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 6, day: 15, hour: 15)))
        let mixed = SearchPlan.parse("beach june 2024", now: now, calendar: calendar)
        XCTAssertEqual(mixed.tokens, ["beach"])
        XCTAssertEqual(mixed.dateTokens, ["june", "2024"])
        let june = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 6, day: 1)))
        XCTAssertEqual(mixed.dateRange?.start, june)
        XCTAssertTrue(SearchPlan.parse("june 2024 may 2024", now: now, calendar: calendar).matchesNothing)
        let today = SearchPlan.parse("today", now: now, calendar: calendar)
        XCTAssertEqual(today.dateRange?.start, calendar.startOfDay(for: now))
        XCTAssertTrue(today.tokens.isEmpty)

        let scores = SearchRanker.textScores([
            SearchEvidence(assetID: "ocr", ocr: 4),
            SearchEvidence(assetID: "file", filename: true),
            SearchEvidence(assetID: "split", combinedFields: true)
        ])
        XCTAssertEqual(scores["ocr"], 1)
        XCTAssertEqual(scores["file"], 0.92)
        XCTAssertEqual(scores["split"], 0.64)
        let ranked = SearchRanker.rank(
            textScores: ["a": 1, "b": 0.5],
            semanticScores: ["b": 1, "c": 1],
            textWeight: 0.6,
            semanticWeight: 0.4,
            limit: 10
        )
        XCTAssertEqual(ranked.map(\.assetID), ["b", "a", "c"])
        XCTAssertEqual(ranked[0].score, 0.7, accuracy: 0.0001)
        XCTAssertEqual(ranked[1].score, 0.6, accuracy: 0.0001)
        XCTAssertEqual(ranked[2].score, 0.4, accuracy: 0.0001)
        XCTAssertEqual(SearchRanker.semanticUnit(cosine: 0.15), 0)
        XCTAssertEqual(SearchRanker.semanticUnit(cosine: 1), 1)
        XCTAssertEqual(SearchRanker.semanticUnit(cosine: 0.575), 0.5, accuracy: 0.0001)
        XCTAssertTrue(SearchRanker.rank(textScores: ["a": 1], semanticScores: [:], limit: 0).isEmpty)

        let box = NormalizedBox(x: 0.1, y: 0.2, width: 0.3, height: 0.4)
        XCTAssertEqual(box.flippedVertically(), NormalizedBox(x: 0.1, y: 0.4, width: 0.3, height: 0.4))
        XCTAssertEqual(NormalizedBox(x: -0.2, y: 0.8, width: 0.5, height: 0.5).clamped().width, 0.5, accuracy: 0.0001)
        XCTAssertTrue(TextHighlight.matches(text: "Receipt total", tokens: ["rece"]))
        XCTAssertFalse(TextHighlight.matches(text: "Receipt", tokens: []))
    }

    func testStructuredSearchParsingCoversMediaKindsByteBoundsAndLegacyQueries() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 6, day: 15, hour: 12)))

        let brello = SearchPlan.parse("videos bigger than 400 MB", now: now, calendar: calendar)
        XCTAssertTrue(brello.isActive)
        XCTAssertFalse(brello.matchesNothing)
        XCTAssertEqual(brello.mediaKinds, [.video])
        XCTAssertEqual(brello.fileSizeRange, FileSizeRange(minimum: FileSizeBound(bytes: 400_000_000, inclusive: false)))
        XCTAssertTrue(brello.tokens.isEmpty)
        XCTAssertNil(brello.semanticQuery)
        XCTAssertEqual(brello.interpretedFilters, [
            .mediaKinds([.video]),
            .fileSize(FileSizeRange(minimum: FileSizeBound(bytes: 400_000_000, inclusive: false)))
        ])

        XCTAssertEqual(SearchPlan.parse("video").mediaKinds, [.video])
        XCTAssertEqual(SearchPlan.parse("movies").mediaKinds, [.video])
        XCTAssertEqual(SearchPlan.parse("photo").mediaKinds, [.photo])
        XCTAssertEqual(SearchPlan.parse("pictures").mediaKinds, [.photo])
        XCTAssertEqual(SearchPlan.parse("images").mediaKinds, [.photo])
        XCTAssertEqual(SearchPlan.parse("screenshot").mediaKinds, [.screenshot])
        XCTAssertEqual(SearchPlan.parse("screen shots").mediaKinds, [.screenshot])
        XCTAssertEqual(SearchPlan.parse("screen recording").mediaKinds, [.screenRecording])
        XCTAssertEqual(SearchPlan.parse("screen recordings").mediaKinds, [.screenRecording])

        let decimalGB = SearchPlan.parse("video larger than 1.5 GB", now: now, calendar: calendar)
        XCTAssertEqual(decimalGB.fileSizeRange?.minimum, FileSizeBound(bytes: 1_500_000_000, inclusive: false))
        let exactDecimal = SearchPlan.parse("over 0.3 MB", now: now, calendar: calendar)
        XCTAssertEqual(exactDecimal.fileSizeRange?.minimum, FileSizeBound(bytes: 300_000, inclusive: false))
        let attached = SearchPlan.parse("videos >=400MB", now: now, calendar: calendar)
        XCTAssertEqual(attached.fileSizeRange?.minimum, FileSizeBound(bytes: 400_000_000, inclusive: true))
        let kilobytes = SearchPlan.parse("under 500 kilobytes", now: now, calendar: calendar)
        XCTAssertEqual(kilobytes.fileSizeRange?.maximum, FileSizeBound(bytes: 500_000, inclusive: false))
        let binaryUnit = SearchPlan.parse("at least 2 MiB", now: now, calendar: calendar)
        XCTAssertEqual(binaryUnit.fileSizeRange?.minimum, FileSizeBound(bytes: 2_097_152, inclusive: true))
        let between = SearchPlan.parse("between 10 MB and 100 MB", now: now, calendar: calendar)
        XCTAssertEqual(
            between.fileSizeRange,
            FileSizeRange(
                minimum: FileSizeBound(bytes: 10_000_000, inclusive: true),
                maximum: FileSizeBound(bytes: 100_000_000, inclusive: true)
            )
        )

        let combined = SearchPlan.parse(
            "photos and videos from june 2024 bigger than 10 MB and smaller than 1.5 GB lisbon",
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(combined.mediaKinds, [.photo, .video])
        XCTAssertEqual(combined.tokens, ["lisbon"])
        XCTAssertEqual(combined.semanticQuery, "lisbon")
        XCTAssertEqual(combined.dateTokens, ["june", "2024"])
        XCTAssertNotNil(combined.dateRange)
        XCTAssertEqual(
            combined.fileSizeRange,
            FileSizeRange(
                minimum: FileSizeBound(bytes: 10_000_000, inclusive: false),
                maximum: FileSizeBound(bytes: 1_500_000_000, inclusive: false)
            )
        )

        let notAYear = SearchPlan.parse("videos over 2000 KB", now: now, calendar: calendar)
        XCTAssertNil(notAYear.dateRange)
        XCTAssertEqual(notAYear.fileSizeRange?.minimum, FileSizeBound(bytes: 2_000_000, inclusive: false))

        let contradictory = SearchPlan.parse("videos bigger than 500 MB and smaller than 100 MB", now: now, calendar: calendar)
        XCTAssertTrue(contradictory.matchesNothing)
        XCTAssertTrue(contradictory.interpretedFilters.contains(.conflict))

        let strictEqual = SearchPlan.parse("videos > 400 MB < 400 MB", now: now, calendar: calendar)
        XCTAssertTrue(strictEqual.matchesNothing)

        let exactBound = SearchPlan.parse("videos >= 400 MB <= 400 MB", now: now, calendar: calendar)
        XCTAssertFalse(exactBound.matchesNothing)
        XCTAssertEqual(exactBound.fileSizeRange?.contains(400_000_000), true)
        XCTAssertEqual(exactBound.fileSizeRange?.contains(399_999_999), false)

        let quoted = SearchPlan.parse("\"video\" cover", now: now, calendar: calendar)
        XCTAssertTrue(quoted.mediaKinds.isEmpty)
        XCTAssertEqual(quoted.tokens, ["video", "cover"])

        let bareSizeText = SearchPlan.parse("400 MB", now: now, calendar: calendar)
        XCTAssertNil(bareSizeText.fileSizeRange)
        XCTAssertEqual(bareSizeText.tokens, ["400", "mb"])

        XCTAssertEqual(SearchPlan.parse("bread and butter").tokens, ["bread", "and", "butter"])
        XCTAssertEqual(SearchPlan.parse("man in black").tokens, ["man", "in", "black"])
    }

    func testStructuredSearchEnforcesConstraintsAcrossTextSemanticHiddenAndSourceScopes() throws {
        let database = try IndexDatabase.inMemory()
        try saveDesk(database)
        let downloads = Source(id: "downloads", kind: .downloads, displayName: "Downloads", rootPath: "/downloads", bookmarkData: nil, enabled: false, lastScanAt: nil)
        try database.save(source: downloads)

        let june = localDate(year: 2024, month: 6, day: 15)
        try database.applyChanges(inserted: [
            asset(id: "big-undated-video", source: "desk", path: "/desk/undated.mov", created: nil, kind: .video, size: 500_000_000),
            asset(id: "exact-400mb-video", source: "desk", path: "/desk/exact.mov", created: june, kind: .video, size: 400_000_000),
            asset(id: "small-video", source: "desk", path: "/desk/small.mov", created: june, kind: .video, size: 100_000_000),
            asset(id: "big-photo", source: "desk", path: "/desk/sunset.jpg", created: june, kind: .photo, size: 600_000_000),
            asset(id: "hidden-video", source: "desk", path: "/desk/secret.mov", created: june, kind: .video, size: 700_000_000),
            asset(id: "disabled-source-video", source: "downloads", path: "/downloads/large.mov", created: june, kind: .video, size: 800_000_000),
            asset(id: "unknown-size-video", source: "desk", path: "/desk/nosize.mov", created: june, kind: .video, size: nil)
        ], updated: [], deletedIDs: [])
        try database.setHidden(true, assetIDs: ["hidden-video"])
        try database.replaceTextHits(assetID: "big-photo", contentToken: "h:p", observations: [observation("sunset")])

        for id in ["exact-400mb-video", "small-video", "big-photo", "hidden-video", "disabled-source-video", "unknown-size-video"] {
            try database.saveEmbedding(assetID: id, modelID: "test-model", values: [1, 0], contentToken: "h:\(id)")
        }
        try database.saveEmbedding(assetID: "big-undated-video", modelID: "test-model", values: [0, 1], contentToken: "h:big-undated-video")

        let over400 = try database.searchLibrary(
            plan: SearchPlan.parse("videos bigger than 400 MB"),
            scope: LibraryQuery(sourceIDs: ["desk"])
        )
        XCTAssertEqual(over400.map(\.asset.id), ["big-undated-video"])

        let atLeast400 = try database.searchLibrary(
            plan: SearchPlan.parse("videos at least 400 MB"),
            scope: LibraryQuery(sourceIDs: ["desk"])
        )
        XCTAssertEqual(atLeast400.map(\.asset.id), ["exact-400mb-video", "big-undated-video"])

        let semanticOver400 = try database.searchLibrary(
            plan: SearchPlan.parse("videos bigger than 400 MB"),
            scope: LibraryQuery(sourceIDs: ["desk"]),
            queryVector: [1, 0],
            embeddingModelID: "test-model"
        )
        XCTAssertEqual(semanticOver400.map(\.asset.id), ["big-undated-video"])

        let semanticFiltered = try database.searchLibrary(
            plan: SearchPlan.parse("sunset videos bigger than 400 MB"),
            scope: LibraryQuery(sourceIDs: ["desk"]),
            queryVector: [1, 0],
            embeddingModelID: "test-model"
        )
        XCTAssertTrue(semanticFiltered.isEmpty)

        let hiddenOnly = try database.searchLibrary(
            plan: SearchPlan.parse("videos bigger than 400 MB"),
            scope: LibraryQuery(sourceIDs: ["desk", "downloads"], visibility: .hidden),
            queryVector: [1, 0],
            embeddingModelID: "test-model"
        )
        XCTAssertEqual(hiddenOnly.map(\.asset.id), ["hidden-video"])

        let mismatchedScope = try database.searchLibrary(
            plan: SearchPlan.parse("videos bigger than 400 MB"),
            scope: LibraryQuery(sourceIDs: ["desk"], mediaKind: .photo)
        )
        XCTAssertTrue(mismatchedScope.isEmpty)
    }

    func testSearchPaginationAndRankingOrder() throws {
        let database = try IndexDatabase.inMemory()
        try saveDesk(database)
        try database.applyChanges(inserted: [
            asset(id: "v1", source: "desk", path: "/desk/v1.mov", created: localDate(year: 2024, month: 1, day: 1), kind: .video, size: 410_000_000),
            asset(id: "v2", source: "desk", path: "/desk/v2.mov", created: localDate(year: 2024, month: 2, day: 1), kind: .video, size: 420_000_000),
            asset(id: "v3", source: "desk", path: "/desk/v3.mov", created: localDate(year: 2024, month: 3, day: 1), kind: .video, size: 430_000_000),
            asset(id: "v4", source: "desk", path: "/desk/v4.mov", created: localDate(year: 2024, month: 4, day: 1), kind: .video, size: 440_000_000),
            asset(id: "v5", source: "desk", path: "/desk/v5.mov", created: localDate(year: 2024, month: 5, day: 1), kind: .video, size: 450_000_000)
        ], updated: [], deletedIDs: [])
        try database.replaceTextHits(assetID: "v2", contentToken: "h:v2", observations: [observation("keynote")])
        try database.saveEmbedding(assetID: "v4", modelID: "test-model", values: [1, 0], contentToken: "h:v4")
        try database.saveEmbedding(assetID: "v2", modelID: "test-model", values: [0, 1], contentToken: "h:v2")

        let plan = SearchPlan.parse("videos bigger than 400 MB")
        let scope = LibraryQuery(sourceIDs: ["desk"])
        let all = try database.searchLibrary(plan: plan, scope: scope)
        XCTAssertEqual(all.map(\.asset.id), ["v5", "v4", "v3", "v2", "v1"])

        let page1 = try database.searchLibrary(plan: plan, scope: scope, limit: 2, offset: 0)
        let page2 = try database.searchLibrary(plan: plan, scope: scope, limit: 2, offset: 2)
        let page3 = try database.searchLibrary(plan: plan, scope: scope, limit: 2, offset: 4)
        let page4 = try database.searchLibrary(plan: plan, scope: scope, limit: 2, offset: 6)
        XCTAssertEqual(page1.map(\.asset.id), ["v5", "v4"])
        XCTAssertEqual(page2.map(\.asset.id), ["v3", "v2"])
        XCTAssertEqual(page3.map(\.asset.id), ["v1"])
        XCTAssertTrue(page4.isEmpty)

        let mixedPlan = SearchPlan.parse("keynote videos bigger than 400 MB")
        let mixedPage1 = try database.searchLibrary(
            plan: mixedPlan,
            scope: scope,
            queryVector: [1, 0],
            embeddingModelID: "test-model",
            limit: 1,
            offset: 0
        )
        let mixedPage2 = try database.searchLibrary(
            plan: mixedPlan,
            scope: scope,
            queryVector: [1, 0],
            embeddingModelID: "test-model",
            limit: 1,
            offset: 1
        )
        XCTAssertEqual(mixedPage1.map(\.asset.id), ["v2"])
        XCTAssertEqual(mixedPage2.map(\.asset.id), ["v4"])
    }

    func testSavedSearchesPersistReevaluateOnReopenAndScopeCommandS() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stillroom-saved-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dbPath = directory.appendingPathComponent("index.sqlite").path

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let day1 = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 6, day: 15, hour: 12)))
        let day2 = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 6, day: 16, hour: 12)))

        let bigVideosSaved = SavedSearch(id: "saved-videos", title: "Big Videos", query: "videos bigger than 400 MB", createdAt: day1, updatedAt: day1)
        let todaySaved = SavedSearch(id: "saved-today", title: "Today", query: "today", createdAt: day1.addingTimeInterval(10), updatedAt: day1.addingTimeInterval(10))
        let scopedSaved = SavedSearch(id: "saved-scoped", title: "Desk Shots", query: "screenshots", sourceID: "desk", createdAt: day1.addingTimeInterval(20), updatedAt: day1.addingTimeInterval(20))

        do {
            let db = try IndexDatabase(path: dbPath)
            try saveDesk(db)
            try db.applyChanges(inserted: [
                asset(id: "v-old", source: "desk", path: "/desk/old.mov", created: day1, kind: .video, size: 600_000_000),
                asset(id: "s-desk", source: "desk", path: "/desk/shot.png", created: day1, kind: .screenshot, size: 200_000)
            ], updated: [], deletedIDs: [])
            try db.saveSavedSearch(bigVideosSaved)
            try db.saveSavedSearch(todaySaved)
            try db.saveSavedSearch(scopedSaved)
        }

        let reopened = try IndexDatabase(path: dbPath)
        let listed = try reopened.savedSearches()
        XCTAssertEqual(listed.map(\.id), ["saved-scoped", "saved-today", "saved-videos"])

        try reopened.applyChanges(inserted: [
            asset(id: "v-new", source: "desk", path: "/desk/new.mov", created: day2, kind: .video, size: 500_000_000)
        ], updated: [], deletedIDs: [])
        try reopened.setHidden(true, assetIDs: ["v-old"])

        let rerunVideos = try reopened.executeSavedSearch(bigVideosSaved, enabledSourceIDs: ["desk"], now: day2, calendar: calendar)
        XCTAssertEqual(rerunVideos.map(\.asset.id), ["v-new"])

        let rerunTodayOnDay2 = try reopened.executeSavedSearch(todaySaved, enabledSourceIDs: ["desk"], now: day2, calendar: calendar)
        XCTAssertEqual(rerunTodayOnDay2.map(\.asset.id), ["v-new"])

        let scopedDisabled = try reopened.executeSavedSearch(scopedSaved, enabledSourceIDs: [], now: day2, calendar: calendar)
        XCTAssertTrue(scopedDisabled.isEmpty)
        let scopedEnabled = try reopened.executeSavedSearch(scopedSaved, enabledSourceIDs: ["desk"], now: day2, calendar: calendar)
        XCTAssertEqual(scopedEnabled.map(\.asset.id), ["s-desk"])

        try reopened.deleteSavedSearch(id: "saved-today")
        let afterDelete = try IndexDatabase(path: dbPath)
        XCTAssertEqual(try afterDelete.savedSearches().map(\.id), ["saved-scoped", "saved-videos"])

        let validPlan = SearchPlan.parse("videos bigger than 400 MB")
        let conflictPlan = SearchPlan.parse("videos > 500 MB < 100 MB")
        XCTAssertTrue(SearchCommandPolicy.canSaveSearch(
            isLibraryWindowKey: true,
            isHiddenContext: false,
            hasPresentedSheet: false,
            isPlayingMemory: false,
            isViewerOpen: false,
            plan: validPlan
        ))
        XCTAssertFalse(SearchCommandPolicy.canSaveSearch(
            isLibraryWindowKey: false,
            isHiddenContext: false,
            hasPresentedSheet: false,
            isPlayingMemory: false,
            isViewerOpen: false,
            plan: validPlan
        ))
        XCTAssertFalse(SearchCommandPolicy.canSaveSearch(
            isLibraryWindowKey: true,
            isHiddenContext: true,
            hasPresentedSheet: false,
            isPlayingMemory: false,
            isViewerOpen: false,
            plan: validPlan
        ))
        XCTAssertFalse(SearchCommandPolicy.canSaveSearch(
            isLibraryWindowKey: true,
            isHiddenContext: false,
            hasPresentedSheet: true,
            isPlayingMemory: false,
            isViewerOpen: false,
            plan: validPlan
        ))
        XCTAssertFalse(SearchCommandPolicy.canSaveSearch(
            isLibraryWindowKey: true,
            isHiddenContext: false,
            hasPresentedSheet: false,
            isPlayingMemory: true,
            isViewerOpen: false,
            plan: validPlan
        ))
        XCTAssertFalse(SearchCommandPolicy.canSaveSearch(
            isLibraryWindowKey: true,
            isHiddenContext: false,
            hasPresentedSheet: false,
            isPlayingMemory: false,
            isViewerOpen: true,
            plan: validPlan
        ))
        XCTAssertFalse(SearchCommandPolicy.canSaveSearch(
            isLibraryWindowKey: true,
            isHiddenContext: false,
            hasPresentedSheet: false,
            isPlayingMemory: false,
            isViewerOpen: false,
            plan: conflictPlan
        ))
        XCTAssertFalse(SearchCommandPolicy.canSaveSearch(
            isLibraryWindowKey: true,
            isHiddenContext: false,
            hasPresentedSheet: false,
            isPlayingMemory: false,
            isViewerOpen: false,
            plan: .inactive
        ))
    }
}

final class EmbeddingTests: XCTestCase {
    func testCosineTopKOrdersTiesAndRejectsBadVectors() {
        let corpus = [
            EmbeddedAsset(id: "b", values: [1, 0]),
            EmbeddedAsset(id: "a", values: [1, 0]),
            EmbeddedAsset(id: "c", values: [0, 1]),
            EmbeddedAsset(id: "z", values: [0, 0]),
            EmbeddedAsset(id: "short", values: [1])
        ]
        let top = EmbeddingMath.topK(query: [1, 0], corpus: corpus, k: 2)
        XCTAssertEqual(top.map(\.id), ["a", "b"])
        XCTAssertEqual(top[0].cosine, 1, accuracy: 0.0001)
        XCTAssertEqual(EmbeddingMath.topK(query: [1, 0], corpus: corpus, k: 3).map(\.id), ["a", "b", "c"])
        XCTAssertTrue(EmbeddingMath.topK(query: [1, 0], corpus: corpus, k: 0).isEmpty)
        XCTAssertEqual(EmbeddingMath.cosine([1, 0], [0, 0]), 0)
        XCTAssertEqual(EmbeddingMath.cosine([1], [1, 0]), 0)
        XCTAssertEqual(EmbeddingMath.cosine([1, 0], [-1, 0]), -1, accuracy: 0.0001)
        let pooled = EmbeddingMath.pooledText(
            sequence: [1, 0, 0, 2, 3, 0],
            tokens: [10, 99, 0],
            endOfText: 99,
            dimension: 2
        )
        XCTAssertEqual(pooled ?? [], [0, 1])
        XCTAssertEqual(VectorBlob.unpack(VectorBlob.pack([1.5, -2])), [1.5, -2])
        XCTAssertNil(VectorBlob.unpack(Data([1, 2, 3])))
    }

    func testTokenizerMatchesTheCLIPBytePairRules() {
        let merged = CLIPTokenizer(mergesText: "#version: 0.2\na b</w>\n")
        XCTAssertEqual(merged.startOfText, 513)
        XCTAssertEqual(merged.endOfText, 514)
        XCTAssertEqual(Array(merged.encode("ab").prefix(4)), [513, 512, 514, 0])
        XCTAssertEqual(merged.encode("ab").count, ClipModel.contextLength)
        XCTAssertEqual(Array(merged.encode("AB").prefix(4)), [513, 512, 514, 0])
        XCTAssertEqual(Array(merged.encode("a b").prefix(5)), [513, 320, 321, 514, 0])
        let plain = CLIPTokenizer(mergesText: "#version: 0.2\n")
        XCTAssertEqual(plain.pieceIDs(for: "ab"), [64, 321])
        let truncated = CLIPTokenizer(mergesText: "#version: 0.2\na b</w>\n", contextLength: 2)
        XCTAssertEqual(truncated.encode("ab"), [513, 514])
    }

    func testChecksumManifestAndGeometry() throws {
        let manifest = """
        # comment
        \(SHA256Digest.hex(Data("hello".utf8)))  a.txt
        \(SHA256Digest.hex(Data("world".utf8)))  sub/b.txt
        """
        let parsed = ModelChecksums.parse(manifest)
        XCTAssertEqual(parsed["a.txt"], SHA256Digest.hex(Data("hello".utf8)))
        XCTAssertNil(ModelChecksums.parse("nope").first?.key)
        XCTAssertEqual(ModelChecksums.failures(expected: parsed, actual: parsed), [])
        XCTAssertEqual(ModelChecksums.failures(expected: parsed, actual: ["a.txt": parsed["a.txt"]!]), ["sub/b.txt"])

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stillroom-model-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: directory.appendingPathComponent("a.txt"))
        try Data("world".utf8).write(to: directory.appendingPathComponent("sub/b.txt"))
        try manifest.write(to: directory.appendingPathComponent("checksums.sha256"), atomically: true, encoding: .utf8)
        let actual = try ModelChecksums.hashTree(directory: directory)
        XCTAssertEqual(ModelChecksums.failures(expected: parsed, actual: actual), [])
        try Data("hello!".utf8).write(to: directory.appendingPathComponent("a.txt"))
        let changed = try ModelChecksums.hashTree(directory: directory)
        XCTAssertEqual(ModelChecksums.failures(expected: parsed, actual: changed), ["a.txt"])

        let fitted = try XCTUnwrap(AspectFit.rect(containerWidth: 100, containerHeight: 100, imageWidth: 200, imageHeight: 100))
        XCTAssertEqual(fitted, FittedRect(x: 0, y: 25, width: 100, height: 50))
        XCTAssertNil(AspectFit.rect(containerWidth: 0, containerHeight: 10, imageWidth: 10, imageHeight: 10))
        XCTAssertEqual(CenterSquare.crop(width: 100, height: 40), PixelRect(x: 30, y: 0, width: 40, height: 40))
        XCTAssertNil(CenterSquare.crop(width: 0, height: 10))

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 6, day: 15, hour: 12)))
        let words = SearchDocument.dateText(for: date, calendar: calendar)
        XCTAssertTrue(words.contains("june"))
        XCTAssertTrue(words.contains("2024"))
    }
}

private func saveDesk(_ database: IndexDatabase) throws {
    let source = Source(id: "desk", kind: .folder, displayName: "Desk", rootPath: "/desk", bookmarkData: nil, enabled: true, lastScanAt: nil)
    try database.save(source: source)
}

private func photo(
    id: String,
    path: String,
    created: Date? = nil,
    place: String? = nil,
    kind: MediaKind = .photo,
    hash: String? = nil
) -> Asset {
    asset(id: id, source: "desk", path: path, created: created, place: place, kind: kind, size: 100, hash: hash)
}

private func asset(
    id: String,
    source: String,
    path: String,
    created: Date? = nil,
    place: String? = nil,
    kind: MediaKind = .photo,
    size: Int64? = 100,
    hash: String? = nil
) -> Asset {
    Asset(
        id: id,
        sourceID: source,
        filePath: path,
        photosLocalIdentifier: nil,
        mediaKind: kind,
        createdAt: created,
        modifiedAt: created,
        pixelWidth: 20,
        pixelHeight: 10,
        fileSize: size,
        duration: kind == .video || kind == .screenRecording ? 3 : nil,
        latitude: nil,
        longitude: nil,
        placeName: place,
        contentHash: hash ?? "hash-\(id)",
        fileMTime: created,
        indexedAt: created
    )
}

private func observation(_ text: String, y: Double = 0.1) -> TextObservation {
    TextObservation(text: text, box: NormalizedBox(x: 0.1, y: y, width: 0.4, height: 0.1), confidence: 0.9)
}

private func localDate(year: Int, month: Int, day: Int) -> Date {
    var components = DateComponents()
    components.year = year
    components.month = month
    components.day = day
    components.hour = 12
    return Calendar.current.date(from: components)!
}
