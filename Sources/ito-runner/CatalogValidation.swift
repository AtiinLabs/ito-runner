import Foundation

/// The limits of the chapter catalog contract, the same numbers the plugin SDK applies before it
/// encodes a response. Every length is in UTF-8 bytes.
public enum CatalogLimits {
    /// Chapters in one entry's list.
    public static let chapters = 20_000
    /// A chapter key is never empty.
    public static let keyBytes = 512
    public static let titleBytes = 1_024
    /// A scanlator name is never empty.
    public static let scanlatorNameBytes = 256
    /// A present scanlator or logical unit identifier is never empty.
    public static let idBytes = 256
    /// A present revision is never empty.
    public static let revisionBytes = 256
    public static let urlBytes = 4_096
    public static let langBytes = 35
    /// Largest magnitude of a volume or chapter number: finite as a `Float` and safe to convert
    /// to an `Int`.
    public static let maxAbsNumber = 1e9
    /// Largest magnitude of `dateUpdated`, in seconds since 1970-01-01 UTC.
    public static let maxAbsDate = 1e11
    /// Encoded size of a `get_media_update` or `handle_url` response.
    public static let responseBytes = 16 * 1024 * 1024

    // MARK: Featured home components

    /// Items in one featured component.
    public static let featuredItems = 20
    /// Chips on one featured item.
    public static let featuredChips = 6
    public static let taglineBytes = 256
    public static let summaryBytes = 2_048
    public static let badgeLabelBytes = 64
    public static let chipTextBytes = 64
    /// Largest rank a badge shows; ranks start at 1.
    public static let maxBadgeRank: Int32 = 999
    /// Bounds of a featured component's `autoAdvance`, in seconds.
    public static let minAutoAdvance: Float32 = 2
    public static let maxAutoAdvance: Float32 = 60
    /// Largest accent colour, `0xRRGGBB`.
    public static let maxAccent: UInt32 = 0xFF_FFFF
    /// Years a year chip may show.
    public static let minChipYear = 1_800.0
    public static let maxChipYear = 2_200.0
    /// Largest value of a rating chip on its normalized scale; the smallest is 0.
    public static let maxChipRating = 10.0
    /// Largest count a units chip may show.
    public static let maxChipUnits = 1_000_000.0

    public static let shelfItems = 50
    /// Most recent updates one shelf item may list.
    public static let shelfUpdates = 4
    public static let tiles = 40
    public static let shelfTextBytes = 64
    public static let shelfUpdateTitleBytes = 256
    public static let maxShelfUpdateNumber = 1_000_000.0
}

/// A broken chapter catalog rule. It names the rule only, never the offending value, and its
/// description is a fixed code for logs; hosts show their own text.
public struct CatalogContractViolation: Error, Equatable, Sendable, CustomStringConvertible {
    /// The rules by their fixed codes, in the order they are checked.
    public enum Rule: String, Sendable, CaseIterable {
        case catalogWithoutChapters = "catalog.without_chapters"
        case countChapters = "count.chapters"
        case lengthKey = "length.key"
        case lengthTitle = "length.title"
        case lengthScanlatorName = "length.scanlator_name"
        case lengthScanlatorID = "length.scanlator_id"
        case lengthLogicalUnitID = "length.logical_unit_id"
        case lengthRevision = "length.revision"
        case lengthURL = "length.url"
        case lengthLang = "length.lang"
        case numberRange = "number.range"
        case numberDate = "number.date"
        case duplicateKey = "duplicate.key"
        case scanlatorConflict = "scanlator.conflict"
        case responseTooLarge = "response.too_large"
        /// A chapter kind this runner doesn't know. Only hosts report it.
        case enumUnknown = "enum.unknown"
        /// A featured component has no items, or more than the limit.
        case countFeatured = "count.featured"
        case countChips = "count.chips"
        case countShelfItems = "count.shelf_items"
        /// A shelf item lists more recent updates than the limit.
        case countShelfUpdates = "count.shelf_updates"
        case countTiles = "count.tiles"
        case lengthText = "length.text"
        /// A banner or logo that isn't an `http` or `https` URL.
        case urlScheme = "url.scheme"
        case colorRange = "color.range"
        /// A plugin reported a violation under a code this runner doesn't list. The code is
        /// dropped, since it is plugin text.
        case unrecognized = "contract.unrecognized"
    }

    public let rule: Rule

    public init(_ rule: Rule) {
        self.rule = rule
    }

    /// The violation a plugin reported with `code`: the rule it names, or `.unrecognized` for any
    /// other text.
    init(reportedCode code: String) {
        self.rule = Rule(rawValue: code) ?? .unrecognized
    }

    public var description: String { rule.rawValue }
}

/// A string compared and hashed by its UTF-8 bytes alone, without the canonical equivalence Swift
/// gives `String`, and without copying the bytes out.
struct ExactBytes: Hashable {
    let value: String

    init(_ value: String) { self.value = value }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.value.utf8.elementsEqual(rhs.value.utf8) }

    func hash(into hasher: inout Hasher) {
        for byte in value.utf8 { hasher.combine(byte) }
    }
}

/// Validates the chapter lists a plugin returned, in the order the SDK checks them, so both
/// sides report the same first violation. Strings are compared as exact UTF-8 bytes, without the
/// canonical equivalence Swift applies to `String`.
enum CatalogValidation {
    private static func require(_ condition: Bool, _ rule: CatalogContractViolation.Rule) throws {
        if !condition { throw CatalogContractViolation(rule) }
    }

    private static func bytes(_ value: String?, _ range: ClosedRange<Int>, _ rule: CatalogContractViolation.Rule) throws {
        guard let value else { return }
        try require(range.contains(value.utf8.count), rule)
    }

    private static func number(_ value: Double?, limit: Double, _ rule: CatalogContractViolation.Rule) throws {
        guard let value else { return }
        try require(value.isFinite && abs(value) <= limit, rule)
    }

    /// One chapter on its own; the list-wide rules are in `chapters(_:)`.
    static func chapter(_ chapter: Chapter) throws {
        try bytes(chapter.key, 1...CatalogLimits.keyBytes, .lengthKey)
        try bytes(chapter.title, 0...CatalogLimits.titleBytes, .lengthTitle)
        try bytes(chapter.scanlator, 1...CatalogLimits.scanlatorNameBytes, .lengthScanlatorName)
        try bytes(chapter.scanlatorID, 1...CatalogLimits.idBytes, .lengthScanlatorID)
        try bytes(chapter.logicalUnitID, 1...CatalogLimits.idBytes, .lengthLogicalUnitID)
        try bytes(chapter.revision, 1...CatalogLimits.revisionBytes, .lengthRevision)
        try bytes(chapter.url, 0...CatalogLimits.urlBytes, .lengthURL)
        try bytes(chapter.lang, 0...CatalogLimits.langBytes, .lengthLang)
        try number(chapter.volume, limit: CatalogLimits.maxAbsNumber, .numberRange)
        try number(chapter.chapter, limit: CatalogLimits.maxAbsNumber, .numberRange)
        try number(chapter.dateUpdated, limit: CatalogLimits.maxAbsDate, .numberDate)
    }

    /// One chapter list: its size, each chapter, unique keys and consistent group names.
    /// Duplicate `readingOrder` values are valid: equal values mean the same reading position.
    static func chapters(_ chapters: [Chapter]) throws {
        try require(chapters.count <= CatalogLimits.chapters, .countChapters)
        for item in chapters { try chapter(item) }
        var keys = Set<ExactBytes>(minimumCapacity: chapters.count)
        for item in chapters {
            try require(keys.insert(ExactBytes(item.key)).inserted, .duplicateKey)
        }
        var groups: [ExactBytes: ExactBytes] = [:]
        for item in chapters {
            guard let id = item.scanlatorID, let name = item.scanlator else { continue }
            let identifier = ExactBytes(id), displayName = ExactBytes(name)
            if let known = groups[identifier] {
                try require(known == displayName, .scanlatorConflict)
            } else {
                groups[identifier] = displayName
            }
        }
    }

    private static func list(_ chapters: [Chapter]?, hasCatalog: Bool) throws {
        guard let chapters else {
            try require(!hasCatalog, .catalogWithoutChapters)
            return
        }
        try Self.chapters(chapters)
    }

    static func manga(_ manga: Manga) throws {
        try list(manga.chapters, hasCatalog: manga.catalog != nil)
    }

    static func novel(_ novel: Novel) throws {
        try list(novel.chapters, hasCatalog: novel.catalog != nil)
    }

    /// The chapter list an entry carries; anime has none.
    static func entry(_ entry: MediaEntry) throws {
        switch entry {
        case .manga(let manga): try Self.manga(manga)
        case .novel(let novel): try Self.novel(novel)
        case .anime: break
        }
    }

    static func entries(_ entries: [MediaEntry]) throws {
        for item in entries { try entry(item) }
    }

    /// Whether `url` begins with `http://` or `https://`, compared without regard to ASCII case:
    /// the only schemes hosts fetch artwork over directly.
    private static func isWebURL(_ url: String) -> Bool {
        ["http://", "https://"].contains { scheme in
            url.utf8.prefix(scheme.utf8.count).elementsEqual(scheme.utf8) { found, expected in
                (found >= 0x41 && found <= 0x5A ? found + 0x20 : found) == expected
            }
        }
    }

    private struct FeaturedIdentity: Hashable {
        let kind: MediaKind
        let key: ExactBytes
    }

    /// A featured component: its item count, `autoAdvance`, each item in order, then duplicate
    /// `(kind, key)` pairs.
    static func featured(_ component: FeaturedComponent) throws {
        try require((1...CatalogLimits.featuredItems).contains(component.items.count), .countFeatured)
        if let seconds = component.autoAdvance {
            try require((CatalogLimits.minAutoAdvance...CatalogLimits.maxAutoAdvance).contains(seconds), .numberRange)
        }
        for item in component.items { try featuredItem(item) }
        var identities = Set<FeaturedIdentity>(minimumCapacity: component.items.count)
        for item in component.items {
            let identity = FeaturedIdentity(kind: item.entry.kind, key: ExactBytes(item.entry.key))
            try require(identities.insert(identity).inserted, .duplicateKey)
        }
    }

    /// One featured item: its entry, both artwork lengths and then both schemes, tagline, summary,
    /// badge label and rank, chip count, each chip, accent.
    private static func featuredItem(_ item: FeaturedItem) throws {
        try entry(item.entry)
        let artwork = [item.banner, item.logo]
        for url in artwork { try bytes(url, 1...CatalogLimits.urlBytes, .lengthURL) }
        for url in artwork {
            if let url { try require(isWebURL(url), .urlScheme) }
        }
        try bytes(item.tagline, 1...CatalogLimits.taglineBytes, .lengthText)
        try bytes(item.summary, 1...CatalogLimits.summaryBytes, .lengthText)
        if let badge = item.badge {
            try bytes(badge.label, 1...CatalogLimits.badgeLabelBytes, .lengthText)
            if let rank = badge.rank { try require((1...CatalogLimits.maxBadgeRank).contains(rank), .numberRange) }
        }
        try require(item.chips.count <= CatalogLimits.featuredChips, .countChips)
        for chip in item.chips { try featuredChip(chip) }
        if let accent = item.accent { try require(accent <= CatalogLimits.maxAccent, .colorRange) }
    }

    /// A chip's text, then its number against the range of its kind. A kind this runner doesn't
    /// know gets the length check only.
    private static func featuredChip(_ chip: FeaturedChip) throws {
        try bytes(chip.text, 1...CatalogLimits.chipTextBytes, .lengthText)
        guard let number = chip.number else { return }
        let isInteger = number == number.rounded(.towardZero)
        switch chip.kind {
        case 1: try require(isInteger && (CatalogLimits.minChipYear...CatalogLimits.maxChipYear).contains(number), .numberRange)
        case 2: try require((0...CatalogLimits.maxChipRating).contains(number), .numberRange)
        case 3: try require(isInteger && (0...CatalogLimits.maxChipUnits).contains(number), .numberRange)
        default: break
        }
    }

    /// Shelf order matches the SDK: count, each entry and decoration, then identities.
    static func shelf(_ component: ShelfComponent) throws {
        try require((1...CatalogLimits.shelfItems).contains(component.items.count), .countShelfItems)
        for item in component.items {
            try entry(item.entry)
            try webURL(item.banner)
            try bytes(item.caption, 1...CatalogLimits.shelfTextBytes, .lengthText)
            if let rank = item.rank {
                try require((1...CatalogLimits.maxBadgeRank).contains(rank), .numberRange)
            }
            if let rating = item.rating {
                try require(rating.isFinite && (0...CatalogLimits.maxChipRating).contains(rating), .numberRange)
            }
            try require(item.updates.count <= CatalogLimits.shelfUpdates, .countShelfUpdates)
            for update in item.updates {
                if let number = update.number {
                    try require(number.isFinite && (0...CatalogLimits.maxShelfUpdateNumber).contains(number), .numberRange)
                }
                try bytes(update.title, 1...CatalogLimits.shelfUpdateTitleBytes, .lengthText)
                try number(update.date, limit: CatalogLimits.maxAbsDate, .numberDate)
                try require(update.number != nil || update.title != nil || update.date != nil, .numberRange)
            }
        }
        var identities = Set<FeaturedIdentity>(minimumCapacity: component.items.count)
        for item in component.items {
            let identity = FeaturedIdentity(kind: item.entry.kind, key: ExactBytes(item.entry.key))
            try require(identities.insert(identity).inserted, .duplicateKey)
        }
    }

    private static func webURL(_ url: String?) throws {
        try bytes(url, 1...CatalogLimits.urlBytes, .lengthURL)
        if let url { try require(isWebURL(url), .urlScheme) }
    }

    static func tiles(_ tiles: [Tile]) throws {
        try require((1...CatalogLimits.tiles).contains(tiles.count), .countTiles)
        for tile in tiles {
            try bytes(tile.title, 1...CatalogLimits.shelfTextBytes, .lengthText)
            try webURL(tile.image)
            if let accent = tile.accent { try require(accent <= CatalogLimits.maxAccent, .colorRange) }
            if case .url(let url) = tile.value {
                try webURL(url)
            } else {
                try link(tile.value)
            }
        }
    }

    static func link(_ link: LinkValue) throws {
        switch link {
        case .manga(let manga): try Self.manga(manga)
        case .novel(let novel): try Self.novel(novel)
        case .url, .anime, .listing: break
        }
    }

    /// Every entry and chapter a home layout carries.
    static func home(_ home: HomeLayout) throws {
        for component in home.components {
            switch component.value {
            case .scroller(let entries, _), .mangaList(_, _, let entries, _), .bigScroller(let entries, _):
                for item in entries { try manga(item) }
            case .novelScroller(let entries, _), .novelList(_, _, let entries, _), .novelBigScroller(let entries, _):
                for item in entries { try novel(item) }
            case .mangaChapterList(_, let items, _):
                for item in items {
                    try manga(item.manga)
                    try chapter(item.chapter)
                }
            case .novelChapterList(_, let items, _):
                for item in items {
                    try novel(item.novel)
                    try chapter(item.chapter)
                }
            case .mediaScroller(let entries, _), .mediaList(_, _, let entries, _), .mediaBigScroller(let entries, _):
                try Self.entries(entries)
            case .featured(let component):
                try featured(component)
            case .shelf(let component):
                try shelf(component)
            case .tiles(let items):
                try tiles(items)
            case .links(let links):
                for item in links {
                    if let value = item.value { try link(value) }
                }
            case .animeScroller, .animeList, .animeEpisodeList, .animeBigScroller, .filters:
                break
            }
        }
    }
}
