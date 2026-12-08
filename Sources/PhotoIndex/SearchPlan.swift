import Foundation

public struct DateRange: Equatable, Hashable, Sendable {
    /// Inclusive.
    public var start: Date
    /// Exclusive.
    public var end: Date

    public init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }

    public func contains(_ date: Date) -> Bool {
        date >= start && date < end
    }
}

public struct FileSizeBound: Equatable, Hashable, Sendable {
    public var bytes: Int64
    public var inclusive: Bool

    public init(bytes: Int64, inclusive: Bool) {
        self.bytes = max(0, bytes)
        self.inclusive = inclusive
    }
}

public struct FileSizeRange: Equatable, Hashable, Sendable {
    public var minimum: FileSizeBound?
    public var maximum: FileSizeBound?

    public init(minimum: FileSizeBound? = nil, maximum: FileSizeBound? = nil) {
        self.minimum = minimum
        self.maximum = maximum
    }

    public var isEmpty: Bool {
        minimum == nil && maximum == nil
    }

    public var isImpossible: Bool {
        if let maximum, !maximum.inclusive, maximum.bytes <= 0 {
            return true
        }
        guard let minimum, let maximum else { return false }
        if minimum.bytes > maximum.bytes { return true }
        if minimum.bytes == maximum.bytes && (!minimum.inclusive || !maximum.inclusive) {
            return true
        }
        return false
    }

    public func contains(_ size: Int64?) -> Bool {
        guard let size, !isImpossible else { return false }
        if let minimum {
            if minimum.inclusive ? size < minimum.bytes : size <= minimum.bytes {
                return false
            }
        }
        if let maximum {
            if maximum.inclusive ? size > maximum.bytes : size >= maximum.bytes {
                return false
            }
        }
        return true
    }

    public static func intersect(_ ranges: [FileSizeRange]) -> (range: FileSizeRange?, impossible: Bool) {
        let active = ranges.filter { !$0.isEmpty }
        guard !active.isEmpty else { return (nil, false) }
        var minBound: FileSizeBound?
        var maxBound: FileSizeBound?
        for range in active {
            if let candidate = range.minimum {
                if let current = minBound {
                    if candidate.bytes > current.bytes {
                        minBound = candidate
                    } else if candidate.bytes == current.bytes, !candidate.inclusive {
                        minBound = candidate
                    }
                } else {
                    minBound = candidate
                }
            }
            if let candidate = range.maximum {
                if let current = maxBound {
                    if candidate.bytes < current.bytes {
                        maxBound = candidate
                    } else if candidate.bytes == current.bytes, !candidate.inclusive {
                        maxBound = candidate
                    }
                } else {
                    maxBound = candidate
                }
            }
        }
        let combined = FileSizeRange(minimum: minBound, maximum: maxBound)
        if combined.isImpossible {
            return (nil, true)
        }
        return (combined, false)
    }
}

public enum SearchFilterItem: Equatable, Hashable, Identifiable, Sendable {
    case mediaKinds([MediaKind])
    case fileSize(FileSizeRange)
    case date(DateRange)
    case text([String])
    case conflict

    public var id: String {
        switch self {
        case .mediaKinds(let kinds):
            return "kinds:\(kinds.map(\.rawValue).joined(separator: ","))"
        case .fileSize(let range):
            let lo = range.minimum.map { "\($0.inclusive ? ">=" : ">")\($0.bytes)" } ?? ""
            let hi = range.maximum.map { "\($0.inclusive ? "<=" : "<")\($0.bytes)" } ?? ""
            return "size:\(lo)|\(hi)"
        case .date(let range):
            return "date:\(range.start.timeIntervalSince1970)-\(range.end.timeIntervalSince1970)"
        case .text(let words):
            return "text:\(words.joined(separator: " "))"
        case .conflict:
            return "conflict"
        }
    }
}

/// A parsed toolbar query. Tokens are AND-ed. A date narrows mixed queries and,
/// on its own, also matches file names that contain the same words.
public struct SearchPlan: Equatable, Sendable {
    public var raw: String
    public var tokens: [String]
    public var dateTokens: [String]
    public var dateRange: DateRange?
    public var mediaKinds: Set<MediaKind>
    public var fileSizeRange: FileSizeRange?
    public var matchesNothing: Bool

    public init(
        raw: String,
        tokens: [String],
        dateTokens: [String],
        dateRange: DateRange?,
        mediaKinds: Set<MediaKind> = [],
        fileSizeRange: FileSizeRange? = nil,
        matchesNothing: Bool
    ) {
        self.raw = raw
        self.tokens = tokens
        self.dateTokens = dateTokens
        self.dateRange = dateRange
        self.mediaKinds = mediaKinds
        self.fileSizeRange = fileSizeRange
        self.matchesNothing = matchesNothing
    }

    public static let inactive = SearchPlan(
        raw: "",
        tokens: [],
        dateTokens: [],
        dateRange: nil,
        mediaKinds: [],
        fileSizeRange: nil,
        matchesNothing: false
    )

    public var isActive: Bool {
        matchesNothing
            || dateRange != nil
            || !tokens.isEmpty
            || !dateTokens.isEmpty
            || !mediaKinds.isEmpty
            || fileSizeRange != nil
    }

    public var hasStructuredFilters: Bool {
        matchesNothing || dateRange != nil || !mediaKinds.isEmpty || fileSizeRange != nil
    }

    public var orderedMediaKinds: [MediaKind] {
        MediaKind.allCases.filter { mediaKinds.contains($0) }
    }

    /// Free-text description remaining after structured filters are removed.
    public var semanticQuery: String? {
        guard !tokens.isEmpty else { return nil }
        return tokens.joined(separator: " ")
    }

    public var interpretedFilters: [SearchFilterItem] {
        guard isActive else { return [] }
        var items: [SearchFilterItem] = []
        let kinds = orderedMediaKinds
        if !kinds.isEmpty {
            items.append(.mediaKinds(kinds))
        }
        if let fileSizeRange {
            items.append(.fileSize(fileSizeRange))
        }
        if let dateRange {
            items.append(.date(dateRange))
        }
        if !tokens.isEmpty {
            items.append(.text(tokens))
        }
        if matchesNothing {
            items.append(.conflict)
        }
        return items
    }

    /// Words to draw boxes for. Date words are included so a year typed in a picture still highlights.
    public var highlightTokens: [String] {
        var seen = Set<String>()
        return (tokens + dateTokens).filter { seen.insert($0).inserted }
    }

    public var ftsExpression: String? {
        FTSQuery.expression(matching: tokens)
    }

    public static func parse(_ raw: String, now: Date = Date(), calendar: Calendar = .current) -> SearchPlan {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = SearchFold.string(trimmed)
        let lexed = SearchLexer.tokenize(folded)
        if lexed.isEmpty {
            return SearchPlan(
                raw: trimmed,
                tokens: [],
                dateTokens: [],
                dateRange: nil,
                mediaKinds: [],
                fileSizeRange: nil,
                matchesNothing: false
            )
        }

        let sizeExtraction = SearchSizes.extract(from: lexed)
        var slots: [ParsedSlot] = []
        var lexIndex = 0
        while lexIndex < lexed.count {
            if sizeExtraction.used[lexIndex] {
                if slots.last?.isSize != true {
                    slots.append(.structured(.size))
                }
                lexIndex += 1
                continue
            }
            switch lexed[lexIndex] {
            case .op:
                break
            case .word(let text, let quoted):
                for piece in SearchFold.tokens(in: text) {
                    slots.append(.word(piece, quoted: quoted))
                }
            }
            lexIndex += 1
        }

        let pieces = slots.map { slot -> String in
            if case .word(let text, _) = slot { return text }
            return ""
        }
        var slotRole: [SlotRole] = slots.map { slot in
            switch slot {
            case .word: return .unused
            case .structured(let kind): return .structured(kind)
            }
        }

        var dateRanges: [DateRange] = []
        var dateWords: [String] = []
        var index = 0
        while index < slots.count {
            guard case .word(let piece, let quoted) = slots[index], slotRole[index] == .unused, !quoted else {
                index += 1
                continue
            }
            if piece == "today" {
                dateRanges.append(SearchDates.day(containing: now, calendar: calendar))
                slotRole[index] = .structured(.date)
                index += 1
                continue
            }
            if piece == "yesterday" {
                let previous = calendar.date(byAdding: .day, value: -1, to: now) ?? now
                dateRanges.append(SearchDates.day(containing: previous, calendar: calendar))
                slotRole[index] = .structured(.date)
                index += 1
                continue
            }
            let usedMask = slotRole.enumerated().map { offset, role in
                if role != .unused { return true }
                if case .word(_, let isQuoted) = slots[offset] { return isQuoted }
                return true
            }
            if let match = SearchDates.longestMatch(in: pieces, from: index, used: usedMask, calendar: calendar) {
                dateRanges.append(match.range)
                for item in match.indexes {
                    slotRole[item] = .structured(.date)
                    dateWords.append(pieces[item])
                }
                index = (match.indexes.max() ?? index) + 1
                continue
            }
            index += 1
        }

        var kinds = Set<MediaKind>()
        index = 0
        while index < slots.count {
            guard slotRole[index] == .unused, case .word(_, let quoted) = slots[index], !quoted else {
                index += 1
                continue
            }
            if let match = SearchKinds.match(in: slots, roles: slotRole, from: index) {
                kinds.insert(match.kind)
                for item in match.indexes {
                    slotRole[item] = .structured(.kind)
                }
                index = (match.indexes.max() ?? index) + 1
                continue
            }
            index += 1
        }

        SearchGlue.consume(slots: slots, roles: &slotRole)

        let tokens = slots.enumerated().compactMap { offset, slot -> String? in
            guard slotRole[offset] == .unused, case .word(let text, _) = slot else { return nil }
            return text
        }
        let combinedDates = SearchDates.intersect(dateRanges)
        let combinedSizes = FileSizeRange.intersect(sizeExtraction.ranges)
        return SearchPlan(
            raw: trimmed,
            tokens: tokens,
            dateTokens: dateWords,
            dateRange: combinedDates.range,
            mediaKinds: kinds,
            fileSizeRange: combinedSizes.range,
            matchesNothing: combinedDates.impossible || combinedSizes.impossible
        )
    }
}

public enum FTSQuery {
    /// Prefix query. Tokens are already folded; each one is quoted so words like "and" stay literals.
    public static func expression(matching tokens: [String]) -> String? {
        let safe = tokens.filter(isToken)
        guard !safe.isEmpty else { return nil }
        return safe.map { "\"\($0)\"*" }.joined(separator: " AND ")
    }

    public static func column(_ name: String, token: String) -> String? {
        guard isToken(token), isColumn(name), let body = expression(matching: [token]) else { return nil }
        return "\(name) : \(body)"
    }

    private static func isToken(_ token: String) -> Bool {
        !token.isEmpty && token.allSatisfy { $0.isLetter || $0.isNumber || $0 == "'" }
    }

    private static func isColumn(_ name: String) -> Bool {
        name.allSatisfy { $0.isLetter }
    }
}

public enum TextHighlight {
    public static func matches(text: String, tokens: [String]) -> Bool {
        guard !tokens.isEmpty else { return false }
        let haystack = SearchFold.string(text)
        return tokens.contains { haystack.contains($0) }
    }
}

private enum StructuredSlotKind: Equatable {
    case size
    case date
    case kind
    case glue
}

private enum ParsedSlot: Equatable {
    case word(String, quoted: Bool)
    case structured(StructuredSlotKind)

    var isSize: Bool {
        self == .structured(.size)
    }
}

private enum SlotRole: Equatable {
    case unused
    case structured(StructuredSlotKind)

    var isStructuredClause: Bool {
        switch self {
        case .structured(.size), .structured(.date), .structured(.kind):
            return true
        case .unused, .structured(.glue):
            return false
        }
    }
}

private enum CompareOperator: Equatable {
    case gt
    case gte
    case lt
    case lte
}

private enum LexToken: Equatable {
    case op(CompareOperator)
    case word(String, quoted: Bool)
}

private enum SearchLexer {
    static func tokenize(_ folded: String) -> [LexToken] {
        let chars = Array(folded)
        var tokens: [LexToken] = []
        var current = ""
        var inQuotes = false
        var currentQuoted = false

        func flush() {
            let trimmed = current.trimmingCharacters(in: CharacterSet(charactersIn: "'"))
            if !trimmed.isEmpty {
                tokens.append(.word(trimmed, quoted: currentQuoted))
            }
            current = ""
            currentQuoted = inQuotes
        }

        var index = 0
        while index < chars.count {
            let ch = chars[index]
            if ch == "\"" {
                flush()
                inQuotes.toggle()
                currentQuoted = inQuotes
                index += 1
                continue
            }
            if !inQuotes && (ch == ">" || ch == "<") {
                flush()
                let nextIsEquals = (index + 1 < chars.count) && chars[index + 1] == "="
                if ch == ">" {
                    tokens.append(.op(nextIsEquals ? .gte : .gt))
                } else {
                    tokens.append(.op(nextIsEquals ? .lte : .lt))
                }
                index += nextIsEquals ? 2 : 1
                continue
            }
            if ch.isLetter || ch.isNumber || ch == "'" {
                if current.isEmpty { currentQuoted = inQuotes }
                current.append(ch)
                index += 1
                continue
            }
            if ch == "." && !inQuotes {
                let nextIsDigit = (index + 1 < chars.count) && chars[index + 1].isNumber
                let canContinueDecimal = nextIsDigit && !current.contains(".") && (current.isEmpty || current.allSatisfy(\.isNumber))
                if canContinueDecimal {
                    if current.isEmpty { currentQuoted = inQuotes }
                    current.append(ch)
                    index += 1
                    continue
                }
            }
            flush()
            index += 1
        }
        flush()
        return tokens
    }
}

private enum SearchSizes {
    struct Extraction {
        var used: [Bool]
        var ranges: [FileSizeRange]
    }

    private struct BoundMatch {
        var range: FileSizeRange
        var nextIndex: Int
    }

    private struct ByteMatch {
        var bytes: Int64
        var nextIndex: Int
    }

    private static let unitMultipliers: [String: Int64] = [
        "b": 1,
        "byte": 1,
        "bytes": 1,
        "kb": 1_000,
        "kilobyte": 1_000,
        "kilobytes": 1_000,
        "mb": 1_000_000,
        "megabyte": 1_000_000,
        "megabytes": 1_000_000,
        "gb": 1_000_000_000,
        "gigabyte": 1_000_000_000,
        "gigabytes": 1_000_000_000,
        "tb": 1_000_000_000_000,
        "terabyte": 1_000_000_000_000,
        "terabytes": 1_000_000_000_000,
        "kib": 1_024,
        "kibibyte": 1_024,
        "kibibytes": 1_024,
        "mib": 1_048_576,
        "mebibyte": 1_048_576,
        "mebibytes": 1_048_576,
        "gib": 1_073_741_824,
        "gibibyte": 1_073_741_824,
        "gibibytes": 1_073_741_824,
        "tib": 1_099_511_627_776,
        "tebibyte": 1_099_511_627_776,
        "tebibytes": 1_099_511_627_776
    ]

    static func extract(from tokens: [LexToken]) -> Extraction {
        var used = Array(repeating: false, count: tokens.count)
        var ranges: [FileSizeRange] = []
        var index = 0
        while index < tokens.count {
            if let match = matchClause(in: tokens, from: index) {
                for cursor in index..<match.nextIndex {
                    used[cursor] = true
                }
                ranges.append(match.range)
                index = match.nextIndex
                continue
            }
            index += 1
        }
        return Extraction(used: used, ranges: ranges)
    }

    private static func matchClause(in tokens: [LexToken], from start: Int) -> BoundMatch? {
        if let direct = matchCore(in: tokens, from: start) {
            return direct
        }
        if word(tokens, at: start) == "size", let prefixed = matchCore(in: tokens, from: start + 1) {
            return prefixed
        }
        return nil
    }

    private static func matchCore(in tokens: [LexToken], from index: Int) -> BoundMatch? {
        if let range = matchBetween(in: tokens, from: index) {
            return range
        }
        if let range = matchComparison(in: tokens, from: index) {
            return range
        }
        if let first = parseByteValue(in: tokens, from: index),
           word(tokens, at: first.nextIndex) == "to",
           let second = parseByteValue(in: tokens, from: first.nextIndex + 1) {
            return BoundMatch(
                range: FileSizeRange(
                    minimum: FileSizeBound(bytes: first.bytes, inclusive: true),
                    maximum: FileSizeBound(bytes: second.bytes, inclusive: true)
                ),
                nextIndex: second.nextIndex
            )
        }
        return nil
    }

    private static func matchBetween(in tokens: [LexToken], from index: Int) -> BoundMatch? {
        let lead = word(tokens, at: index)
        let separator: String
        if lead == "between" {
            separator = "and"
        } else if lead == "from" {
            separator = "to"
        } else {
            return nil
        }
        guard let first = parseByteValue(in: tokens, from: index + 1),
              word(tokens, at: first.nextIndex) == separator,
              let second = parseByteValue(in: tokens, from: first.nextIndex + 1) else {
            return nil
        }
        return BoundMatch(
            range: FileSizeRange(
                minimum: FileSizeBound(bytes: first.bytes, inclusive: true),
                maximum: FileSizeBound(bytes: second.bytes, inclusive: true)
            ),
            nextIndex: second.nextIndex
        )
    }

    private static func matchComparison(in tokens: [LexToken], from index: Int) -> BoundMatch? {
        guard index < tokens.count else { return nil }
        if case .op(let op) = tokens[index] {
            guard let value = parseByteValue(in: tokens, from: index + 1) else { return nil }
            return BoundMatch(range: range(for: op, bytes: value.bytes), nextIndex: value.nextIndex)
        }
        if let first = word(tokens, at: index), let second = word(tokens, at: index + 1) {
            if let op = twoWordOperator(first, second),
               let value = parseByteValue(in: tokens, from: index + 2) {
                return BoundMatch(range: range(for: op, bytes: value.bytes), nextIndex: value.nextIndex)
            }
        }
        if let first = word(tokens, at: index),
           let op = oneWordOperator(first),
           let value = parseByteValue(in: tokens, from: index + 1) {
            return BoundMatch(range: range(for: op, bytes: value.bytes), nextIndex: value.nextIndex)
        }
        return nil
    }

    private static func twoWordOperator(_ first: String, _ second: String) -> CompareOperator? {
        switch (first, second) {
        case ("bigger", "than"), ("larger", "than"), ("greater", "than"), ("more", "than"):
            return .gt
        case ("at", "least"):
            return .gte
        case ("smaller", "than"), ("less", "than"), ("fewer", "than"):
            return .lt
        case ("at", "most"), ("up", "to"):
            return .lte
        default:
            return nil
        }
    }

    private static func oneWordOperator(_ word: String) -> CompareOperator? {
        switch word {
        case "over", "above", "exceeding":
            return .gt
        case "min", "minimum":
            return .gte
        case "under", "below":
            return .lt
        case "max", "maximum":
            return .lte
        default:
            return nil
        }
    }

    private static func range(for op: CompareOperator, bytes: Int64) -> FileSizeRange {
        switch op {
        case .gt:
            return FileSizeRange(minimum: FileSizeBound(bytes: bytes, inclusive: false))
        case .gte:
            return FileSizeRange(minimum: FileSizeBound(bytes: bytes, inclusive: true))
        case .lt:
            return FileSizeRange(maximum: FileSizeBound(bytes: bytes, inclusive: false))
        case .lte:
            return FileSizeRange(maximum: FileSizeBound(bytes: bytes, inclusive: true))
        }
    }

    private static func parseByteValue(in tokens: [LexToken], from index: Int) -> ByteMatch? {
        guard let token = word(tokens, at: index) else { return nil }
        if let attached = splitNumberAndUnit(token),
           let multiplier = unitMultipliers[attached.unit],
           let bytes = decimalBytes(number: attached.number, multiplier: multiplier) {
            return ByteMatch(bytes: bytes, nextIndex: index + 1)
        }
        if isDecimalNumber(token),
           let unitWord = word(tokens, at: index + 1),
           let multiplier = unitMultipliers[unitWord],
           let bytes = decimalBytes(number: token, multiplier: multiplier) {
            return ByteMatch(bytes: bytes, nextIndex: index + 2)
        }
        return nil
    }

    private static func splitNumberAndUnit(_ token: String) -> (number: String, unit: String)? {
        var number = ""
        var unit = ""
        var seenDot = false
        var inUnit = false
        for ch in token {
            if !inUnit {
                if ch.isNumber {
                    number.append(ch)
                    continue
                }
                if ch == "." && !seenDot {
                    seenDot = true
                    number.append(ch)
                    continue
                }
                inUnit = true
            }
            if ch.isLetter {
                unit.append(ch)
            } else {
                return nil
            }
        }
        guard !unit.isEmpty, isDecimalNumber(number) else { return nil }
        return (number, unit)
    }

    private static func isDecimalNumber(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        var dotCount = 0
        var digitCount = 0
        for ch in text {
            if ch.isNumber {
                digitCount += 1
            } else if ch == "." {
                dotCount += 1
                if dotCount > 1 { return false }
            } else {
                return false
            }
        }
        return digitCount > 0 && !text.hasSuffix(".")
    }

    /// Exact decimal-to-byte conversion avoiding binary floating-point drift (e.g. 0.3 MB -> 300_000).
    private static func decimalBytes(number: String, multiplier: Int64) -> Int64? {
        let parts = number.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2 else { return nil }
        let wholeText = parts[0].isEmpty ? "0" : String(parts[0])
        let fracText = parts.count == 2 ? String(parts[1]) : ""
        guard let whole = UInt64(wholeText) else { return nil }
        let mult = UInt64(multiplier)
        let (wholeBytes, wholeOverflow) = whole.multipliedReportingOverflow(by: mult)
        if wholeOverflow { return nil }

        var fractionalBytes: UInt64 = 0
        if !fracText.isEmpty {
            let trimmed = String(fracText.prefix(18))
            var numerator: UInt64 = 0
            var scale: UInt64 = 1
            for ch in trimmed {
                guard let digit = ch.wholeNumberValue else { return nil }
                let (nextScale, scaleOverflow) = scale.multipliedReportingOverflow(by: 10)
                if scaleOverflow { break }
                numerator = numerator * 10 + UInt64(digit)
                scale = nextScale
            }
            let (scaled, prodOverflow) = numerator.multipliedReportingOverflow(by: mult)
            if prodOverflow {
                let exact = (Double(numerator) / Double(scale)) * Double(mult)
                guard exact.isFinite, exact >= 0, exact <= Double(Int64.max) else { return nil }
                fractionalBytes = UInt64(exact.rounded())
            } else {
                fractionalBytes = (scaled + scale / 2) / scale
            }
        }

        let (total, addOverflow) = wholeBytes.addingReportingOverflow(fractionalBytes)
        if addOverflow || total > UInt64(Int64.max) { return nil }
        return Int64(total)
    }

    private static func word(_ tokens: [LexToken], at index: Int) -> String? {
        guard index >= 0, index < tokens.count else { return nil }
        if case .word(let text, let quoted) = tokens[index], !quoted {
            return text
        }
        return nil
    }
}

private enum SearchKinds {
    struct Match {
        var indexes: [Int]
        var kind: MediaKind
    }

    static func match(in slots: [ParsedSlot], roles: [SlotRole], from index: Int) -> Match? {
        guard let first = unquotedUnusedWord(slots, roles, at: index) else { return nil }
        if let second = unquotedUnusedWord(slots, roles, at: index + 1) {
            switch (first, second) {
            case ("screen", "recording"), ("screen", "recordings"):
                return Match(indexes: [index, index + 1], kind: .screenRecording)
            case ("screen", "shot"), ("screen", "shots"):
                return Match(indexes: [index, index + 1], kind: .screenshot)
            default:
                break
            }
        }
        switch first {
        case "screenrecording", "screenrecordings":
            return Match(indexes: [index], kind: .screenRecording)
        case "screenshot", "screenshots":
            return Match(indexes: [index], kind: .screenshot)
        case "video", "videos", "movie", "movies":
            return Match(indexes: [index], kind: .video)
        case "photo", "photos", "image", "images", "picture", "pictures":
            return Match(indexes: [index], kind: .photo)
        default:
            return nil
        }
    }

    private static func unquotedUnusedWord(_ slots: [ParsedSlot], _ roles: [SlotRole], at index: Int) -> String? {
        guard index >= 0, index < slots.count, roles[index] == .unused else { return nil }
        if case .word(let text, let quoted) = slots[index], !quoted {
            return text
        }
        return nil
    }
}

private enum SearchGlue {
    static func consume(slots: [ParsedSlot], roles: inout [SlotRole]) {
        for index in slots.indices {
            guard roles[index] == .unused, case .word(let word, let quoted) = slots[index], !quoted else { continue }
            if word == "and" {
                let prevStructured = index > 0 && roles[index - 1].isStructuredClause
                let nextStructured = index + 1 < slots.count && roles[index + 1].isStructuredClause
                if prevStructured && nextStructured {
                    roles[index] = .structured(.glue)
                }
                continue
            }
            if word == "from" || word == "in" || word == "on" || word == "during" {
                if index + 1 < slots.count, roles[index + 1] == .structured(.date) {
                    roles[index] = .structured(.glue)
                }
                continue
            }
            if word == "that", index + 2 < slots.count,
               roles[index + 1] == .unused,
               case .word("are", false) = slots[index + 1],
               roles[index + 2] == .structured(.size) {
                roles[index] = .structured(.glue)
                roles[index + 1] = .structured(.glue)
            }
        }
    }
}

enum SearchFold {
    static func string(_ raw: String) -> String {
        raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
    }

    static func tokens(in folded: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        func flush() {
            let trimmed = current.trimmingCharacters(in: CharacterSet(charactersIn: "'"))
            if !trimmed.isEmpty {
                tokens.append(trimmed)
            }
            current = ""
        }
        for character in folded {
            if character.isLetter || character.isNumber || character == "'" {
                current.append(character)
            } else {
                flush()
            }
        }
        flush()
        return tokens
    }
}

enum SearchDates {
    struct Match {
        var indexes: [Int]
        var range: DateRange
    }

    static let monthNames: [(String, Int)] = [
        ("january", 1), ("february", 2), ("march", 3), ("april", 4),
        ("may", 5), ("june", 6), ("july", 7), ("august", 8),
        ("september", 9), ("sept", 9), ("october", 10), ("november", 11), ("december", 12),
        ("jan", 1), ("feb", 2), ("mar", 3), ("apr", 4),
        ("jun", 6), ("jul", 7), ("aug", 8), ("sep", 9),
        ("oct", 10), ("nov", 11), ("dec", 12)
    ]

    static func longestMatch(in pieces: [String], from index: Int, used: [Bool], calendar: Calendar) -> Match? {
        let patterns: [(Int) -> Match?] = [
            { yearMonthDay(pieces, $0, used, calendar) },
            { dayMonthYear(pieces, $0, used, calendar) },
            { monthDayYear(pieces, $0, used, calendar) },
            { monthYear(pieces, $0, used, calendar) },
            { yearMonth(pieces, $0, used, calendar) },
            { yearOnly(pieces, $0, used, calendar) }
        ]
        for pattern in patterns {
            if let match = pattern(index) {
                return match
            }
        }
        return nil
    }

    static func intersect(_ ranges: [DateRange]) -> (range: DateRange?, impossible: Bool) {
        guard let first = ranges.first else { return (nil, false) }
        var start = first.start
        var end = first.end
        for range in ranges.dropFirst() {
            start = max(start, range.start)
            end = min(end, range.end)
        }
        if start >= end {
            return (nil, true)
        }
        return (DateRange(start: start, end: end), false)
    }

    static func day(containing date: Date, calendar: Calendar) -> DateRange {
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return DateRange(start: start, end: end)
    }

    private static func yearMonthDay(_ pieces: [String], _ index: Int, _ used: [Bool], _ calendar: Calendar) -> Match? {
        guard let year = year(pieces, index, used),
              let month = monthNumber(pieces, index + 1, used),
              let day = dayNumber(pieces, index + 2, used),
              let range = exactDay(year: year, month: month, day: day, calendar: calendar) else { return nil }
        return Match(indexes: [index, index + 1, index + 2], range: range)
    }

    private static func dayMonthYear(_ pieces: [String], _ index: Int, _ used: [Bool], _ calendar: Calendar) -> Match? {
        guard let day = dayNumber(pieces, index, used),
              let month = monthName(pieces, index + 1, used),
              let year = year(pieces, index + 2, used),
              let range = exactDay(year: year, month: month, day: day, calendar: calendar) else { return nil }
        return Match(indexes: [index, index + 1, index + 2], range: range)
    }

    private static func monthDayYear(_ pieces: [String], _ index: Int, _ used: [Bool], _ calendar: Calendar) -> Match? {
        guard let month = monthName(pieces, index, used),
              let day = dayNumber(pieces, index + 1, used),
              let year = year(pieces, index + 2, used),
              let range = exactDay(year: year, month: month, day: day, calendar: calendar) else { return nil }
        return Match(indexes: [index, index + 1, index + 2], range: range)
    }

    private static func monthYear(_ pieces: [String], _ index: Int, _ used: [Bool], _ calendar: Calendar) -> Match? {
        guard let month = monthName(pieces, index, used),
              let year = year(pieces, index + 1, used),
              let range = monthRange(year: year, month: month, calendar: calendar) else { return nil }
        return Match(indexes: [index, index + 1], range: range)
    }

    private static func yearMonth(_ pieces: [String], _ index: Int, _ used: [Bool], _ calendar: Calendar) -> Match? {
        guard let year = year(pieces, index, used),
              let month = monthName(pieces, index + 1, used),
              let range = monthRange(year: year, month: month, calendar: calendar) else { return nil }
        return Match(indexes: [index, index + 1], range: range)
    }

    private static func yearOnly(_ pieces: [String], _ index: Int, _ used: [Bool], _ calendar: Calendar) -> Match? {
        guard let year = year(pieces, index, used),
              let range = yearRange(year, calendar: calendar) else { return nil }
        return Match(indexes: [index], range: range)
    }

    private static func year(_ pieces: [String], _ index: Int, _ used: [Bool]) -> Int? {
        guard let piece = available(pieces, index, used), piece.count == 4, let value = Int(piece), (1900...2100).contains(value) else {
            return nil
        }
        return value
    }

    private static func monthNumber(_ pieces: [String], _ index: Int, _ used: [Bool]) -> Int? {
        guard let piece = available(pieces, index, used), piece.count <= 2, piece.allSatisfy(\.isNumber), let value = Int(piece), (1...12).contains(value) else {
            return nil
        }
        return value
    }

    private static func dayNumber(_ pieces: [String], _ index: Int, _ used: [Bool]) -> Int? {
        guard let piece = available(pieces, index, used), piece.count <= 2, piece.allSatisfy(\.isNumber), let value = Int(piece), (1...31).contains(value) else {
            return nil
        }
        return value
    }

    private static func monthName(_ pieces: [String], _ index: Int, _ used: [Bool]) -> Int? {
        guard let piece = available(pieces, index, used) else { return nil }
        return monthNames.first { $0.0 == piece }?.1
    }

    private static func available(_ pieces: [String], _ index: Int, _ used: [Bool]) -> String? {
        guard index >= 0, index < pieces.count, !used[index] else { return nil }
        return pieces[index]
    }

    private static func exactDay(year: Int, month: Int, day: Int, calendar: Calendar) -> DateRange? {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        guard let date = calendar.date(from: components) else { return nil }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        guard back.year == year, back.month == month, back.day == day else { return nil }
        return self.day(containing: date, calendar: calendar)
    }

    private static func monthRange(year: Int, month: Int, calendar: Calendar) -> DateRange? {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = 1
        guard let start = calendar.date(from: components),
              let end = calendar.date(byAdding: .month, value: 1, to: start) else { return nil }
        return DateRange(start: start, end: end)
    }

    private static func yearRange(_ year: Int, calendar: Calendar) -> DateRange? {
        var components = DateComponents()
        components.year = year
        components.month = 1
        components.day = 1
        guard let start = calendar.date(from: components),
              let end = calendar.date(byAdding: .year, value: 1, to: start) else { return nil }
        return DateRange(start: start, end: end)
    }
}

enum SearchDocument {
    static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    static let shortMonths = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    static func filename(path: String?) -> String {
        guard let path, !path.isEmpty else { return "" }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    static func dateText(for date: Date?, calendar: Calendar) -> String {
        guard let date else { return "" }
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day,
              (1...12).contains(month) else { return "" }
        let monthText = String(format: "%02d", month)
        let dayText = String(format: "%02d", day)
        return "\(year) \(monthText) \(dayText) \(months[month - 1]) \(shortMonths[month - 1]) \(year)-\(monthText) \(year)-\(monthText)-\(dayText)"
    }
}
