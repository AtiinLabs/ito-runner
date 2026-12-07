import Foundation

/// Additive Ito 1.9 wire types. Unknown tags read as `unknown`; unknown fields are ignored.
public enum MediaKindWire: Codable, Sendable, Hashable {
    case manga
    case anime
    case novel
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "manga": self = .manga
        case "anime": self = .anime
        case "novel": self = .novel
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .manga:
            try c.encode("manga", forKey: .type)
        case .anime:
            try c.encode("anime", forKey: .type)
        case .novel:
            try c.encode("novel", forKey: .type)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum SyncTopic: Codable, Sendable, Hashable {
    case library
    case categories
    case readState
    case pageProgress
    case bookmarks
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "library": self = .library
        case "categories": self = .categories
        case "read_state": self = .readState
        case "page_progress": self = .pageProgress
        case "bookmarks": self = .bookmarks
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .library:
            try c.encode("library", forKey: .type)
        case .categories:
            try c.encode("categories", forKey: .type)
        case .readState:
            try c.encode("read_state", forKey: .type)
        case .pageProgress:
            try c.encode("page_progress", forKey: .type)
        case .bookmarks:
            try c.encode("bookmarks", forKey: .type)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum PullScope: Codable, Sendable, Hashable {
    case entry
    case library
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "entry": self = .entry
        case "library": self = .library
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .entry:
            try c.encode("entry", forKey: .type)
        case .library:
            try c.encode("library", forKey: .type)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum CategoryModel: Codable, Sendable, Hashable {
    case none
    case remote
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "none": self = .none
        case "remote": self = .remote
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .none:
            try c.encode("none", forKey: .type)
        case .remote:
            try c.encode("remote", forKey: .type)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum ReadOrigin: Codable, Sendable, Hashable {
    case manual
    case markPrevious
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "manual": self = .manual
        case "mark_previous": self = .markPrevious
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .manual:
            try c.encode("manual", forKey: .type)
        case .markPrevious:
            try c.encode("mark_previous", forKey: .type)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum EventOutcome: Codable, Sendable, Hashable {
    case ok
    case alreadyApplied
    case unsupported
    case error
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "ok": self = .ok
        case "already_applied": self = .alreadyApplied
        case "unsupported": self = .unsupported
        case "error": self = .error
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .ok:
            try c.encode("ok", forKey: .type)
        case .alreadyApplied:
            try c.encode("already_applied", forKey: .type)
        case .unsupported:
            try c.encode("unsupported", forKey: .type)
        case .error:
            try c.encode("error", forKey: .type)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum ErrorCategoryWire: Codable, Sendable, Hashable {
    case needsSetup
    case unauthorized
    case network
    case server
    case notFound
    case other
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "needs_setup": self = .needsSetup
        case "unauthorized": self = .unauthorized
        case "network": self = .network
        case "server": self = .server
        case "not_found": self = .notFound
        case "other": self = .other
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .needsSetup:
            try c.encode("needs_setup", forKey: .type)
        case .unauthorized:
            try c.encode("unauthorized", forKey: .type)
        case .network:
            try c.encode("network", forKey: .type)
        case .server:
            try c.encode("server", forKey: .type)
        case .notFound:
            try c.encode("not_found", forKey: .type)
        case .other:
            try c.encode("other", forKey: .type)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum RemoteStatus: Codable, Sendable, Hashable {
    case ongoing
    case completed
    case hiatus
    case cancelled
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "ongoing": self = .ongoing
        case "completed": self = .completed
        case "hiatus": self = .hiatus
        case "cancelled": self = .cancelled
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .ongoing:
            try c.encode("ongoing", forKey: .type)
        case .completed:
            try c.encode("completed", forKey: .type)
        case .hiatus:
            try c.encode("hiatus", forKey: .type)
        case .cancelled:
            try c.encode("cancelled", forKey: .type)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public struct EntryRef: Codable, Sendable, Equatable {
    public var kind: MediaKindWire
    public var key: String

    public init(kind: MediaKindWire, key: String) {
        self.kind = kind
        self.key = key
    }

    enum CodingKeys: String, CodingKey {
        case kind = "kind"
        case key = "key"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(MediaKindWire.self, forKey: .kind)
        key = try c.decode(String.self, forKey: .key)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(key, forKey: .key)
    }
}

public struct ChapterRef: Codable, Sendable, Equatable {
    public var key: String
    public var number: Double?

    public init(key: String, number: Double? = nil) {
        self.key = key
        self.number = number
    }

    enum CodingKeys: String, CodingKey {
        case key = "key"
        case number = "number"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        number = try c.decodeIfPresent(Double.self, forKey: .number)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(key, forKey: .key)
        try c.encode(number, forKey: .number)
    }
}

public struct SyncInfo: Codable, Sendable, Equatable {
    public var v: UInt32
    public var pushTopics: [SyncTopic]
    public var pullTopics: [SyncTopic]
    public var pullScopes: [PullScope]
    public var kinds: [MediaKindWire]
    public var categories: CategoryModel
    public var maxEventsPerPush: UInt32?

    public init(v: UInt32 = 1, pushTopics: [SyncTopic], pullTopics: [SyncTopic], pullScopes: [PullScope], kinds: [MediaKindWire], categories: CategoryModel, maxEventsPerPush: UInt32? = nil) {
        self.v = v
        self.pushTopics = pushTopics
        self.pullTopics = pullTopics
        self.pullScopes = pullScopes
        self.kinds = kinds
        self.categories = categories
        self.maxEventsPerPush = maxEventsPerPush
    }

    enum CodingKeys: String, CodingKey {
        case v = "v"
        case pushTopics = "push_topics"
        case pullTopics = "pull_topics"
        case pullScopes = "pull_scopes"
        case kinds = "kinds"
        case categories = "categories"
        case maxEventsPerPush = "max_events_per_push"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decode(UInt32.self, forKey: .v)
        pushTopics = try c.decode([SyncTopic].self, forKey: .pushTopics)
        pullTopics = try c.decode([SyncTopic].self, forKey: .pullTopics)
        pullScopes = try c.decode([PullScope].self, forKey: .pullScopes)
        kinds = try c.decode([MediaKindWire].self, forKey: .kinds)
        categories = try c.decode(CategoryModel.self, forKey: .categories)
        maxEventsPerPush = try c.decodeIfPresent(UInt32.self, forKey: .maxEventsPerPush)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(v, forKey: .v)
        try c.encode(pushTopics, forKey: .pushTopics)
        try c.encode(pullTopics, forKey: .pullTopics)
        try c.encode(pullScopes, forKey: .pullScopes)
        try c.encode(kinds, forKey: .kinds)
        try c.encode(categories, forKey: .categories)
        try c.encode(maxEventsPerPush, forKey: .maxEventsPerPush)
    }
}

public struct SyncPushRequest: Codable, Sendable, Equatable {
    public var v: UInt32
    public var nowMs: Int64
    public var entry: EntryRef
    public var events: [SyncEventEnvelope]

    public init(v: UInt32 = 1, nowMs: Int64, entry: EntryRef, events: [SyncEventEnvelope]) {
        self.v = v
        self.nowMs = nowMs
        self.entry = entry
        self.events = events
    }

    enum CodingKeys: String, CodingKey {
        case v = "v"
        case nowMs = "now_ms"
        case entry = "entry"
        case events = "events"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decode(UInt32.self, forKey: .v)
        nowMs = try c.decode(Int64.self, forKey: .nowMs)
        entry = try c.decode(EntryRef.self, forKey: .entry)
        events = try c.decode([SyncEventEnvelope].self, forKey: .events)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(v, forKey: .v)
        try c.encode(nowMs, forKey: .nowMs)
        try c.encode(entry, forKey: .entry)
        try c.encode(events, forKey: .events)
    }
}

public struct SyncEventEnvelope: Codable, Sendable, Equatable {
    public var id: UInt64
    public var event: SyncEvent

    public init(id: UInt64, event: SyncEvent) {
        self.id = id
        self.event = event
    }

    enum CodingKeys: String, CodingKey {
        case id = "id"
        case event = "event"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UInt64.self, forKey: .id)
        event = try c.decode(SyncEvent.self, forKey: .event)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(event, forKey: .event)
    }
}

public struct EventCategory: Codable, Sendable, Equatable {
    public var itoName: String
    public var remoteId: String?

    public init(itoName: String, remoteId: String? = nil) {
        self.itoName = itoName
        self.remoteId = remoteId
    }

    enum CodingKeys: String, CodingKey {
        case itoName = "ito_name"
        case remoteId = "remote_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itoName = try c.decode(String.self, forKey: .itoName)
        remoteId = try c.decodeIfPresent(String.self, forKey: .remoteId)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(itoName, forKey: .itoName)
        try c.encode(remoteId, forKey: .remoteId)
    }
}

public struct SyncPushResponse: Codable, Sendable, Equatable {
    public var v: UInt32
    public var results: [SyncEventResult]

    public init(v: UInt32 = 1, results: [SyncEventResult]) {
        self.v = v
        self.results = results
    }

    enum CodingKeys: String, CodingKey {
        case v = "v"
        case results = "results"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decode(UInt32.self, forKey: .v)
        results = try c.decode([SyncEventResult].self, forKey: .results)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(v, forKey: .v)
        try c.encode(results, forKey: .results)
    }
}

public struct SyncEventResult: Codable, Sendable, Equatable {
    public var id: UInt64
    public var outcome: EventOutcome
    public var category: ErrorCategoryWire?
    public var code: String?

    public init(id: UInt64, outcome: EventOutcome, category: ErrorCategoryWire? = nil, code: String? = nil) {
        self.id = id
        self.outcome = outcome
        self.category = category
        self.code = code
    }

    enum CodingKeys: String, CodingKey {
        case id = "id"
        case outcome = "outcome"
        case category = "category"
        case code = "code"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UInt64.self, forKey: .id)
        outcome = try c.decode(EventOutcome.self, forKey: .outcome)
        category = try c.decodeIfPresent(ErrorCategoryWire.self, forKey: .category)
        code = try c.decodeIfPresent(String.self, forKey: .code)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(outcome, forKey: .outcome)
        try c.encode(category, forKey: .category)
        try c.encode(code, forKey: .code)
    }
}

public struct SyncPullRequest: Codable, Sendable, Equatable {
    public var v: UInt32
    public var nowMs: Int64
    public var scope: PullScope
    public var entry: EntryRef?
    public var topics: [SyncTopic]
    public var cursor: String?
    public var limit: UInt32
    public var watermark: String?

    public init(v: UInt32 = 1, nowMs: Int64, scope: PullScope, entry: EntryRef? = nil, topics: [SyncTopic], cursor: String? = nil, limit: UInt32, watermark: String? = nil) {
        self.v = v
        self.nowMs = nowMs
        self.scope = scope
        self.entry = entry
        self.topics = topics
        self.cursor = cursor
        self.limit = limit
        self.watermark = watermark
    }

    enum CodingKeys: String, CodingKey {
        case v = "v"
        case nowMs = "now_ms"
        case scope = "scope"
        case entry = "entry"
        case topics = "topics"
        case cursor = "cursor"
        case limit = "limit"
        case watermark = "watermark"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decode(UInt32.self, forKey: .v)
        nowMs = try c.decode(Int64.self, forKey: .nowMs)
        scope = try c.decode(PullScope.self, forKey: .scope)
        entry = try c.decodeIfPresent(EntryRef.self, forKey: .entry)
        topics = try c.decode([SyncTopic].self, forKey: .topics)
        cursor = try c.decodeIfPresent(String.self, forKey: .cursor)
        limit = try c.decode(UInt32.self, forKey: .limit)
        watermark = try c.decodeIfPresent(String.self, forKey: .watermark)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(v, forKey: .v)
        try c.encode(nowMs, forKey: .nowMs)
        try c.encode(scope, forKey: .scope)
        try c.encode(entry, forKey: .entry)
        try c.encode(topics, forKey: .topics)
        try c.encode(cursor, forKey: .cursor)
        try c.encode(limit, forKey: .limit)
        try c.encode(watermark, forKey: .watermark)
    }
}

public struct SyncPullResponse: Codable, Sendable, Equatable {
    public var v: UInt32
    public var entries: [RemoteEntryState]
    public var nextCursor: String?
    public var watermark: String?
    public var categories: [RemoteCategory]?

    public init(v: UInt32 = 1, entries: [RemoteEntryState], nextCursor: String? = nil, watermark: String? = nil, categories: [RemoteCategory]? = nil) {
        self.v = v
        self.entries = entries
        self.nextCursor = nextCursor
        self.watermark = watermark
        self.categories = categories
    }

    enum CodingKeys: String, CodingKey {
        case v = "v"
        case entries = "entries"
        case nextCursor = "next_cursor"
        case watermark = "watermark"
        case categories = "categories"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decode(UInt32.self, forKey: .v)
        entries = try c.decode([RemoteEntryState].self, forKey: .entries)
        nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor)
        watermark = try c.decodeIfPresent(String.self, forKey: .watermark)
        categories = try c.decodeIfPresent([RemoteCategory].self, forKey: .categories)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(v, forKey: .v)
        try c.encode(entries, forKey: .entries)
        try c.encode(nextCursor, forKey: .nextCursor)
        try c.encode(watermark, forKey: .watermark)
        try c.encode(categories, forKey: .categories)
    }
}

public struct RemoteEntryState: Codable, Sendable, Equatable {
    public var entry: EntryRef
    public var stub: RemoteEntryStub?
    public var inLibrary: Bool?
    public var libraryAddedAtMs: Int64?
    public var categoryIds: [String]?
    public var chapters: [RemoteChapterState]
    public var chaptersComplete: Bool

    public init(entry: EntryRef, stub: RemoteEntryStub? = nil, inLibrary: Bool? = nil, libraryAddedAtMs: Int64? = nil, categoryIds: [String]? = nil, chapters: [RemoteChapterState], chaptersComplete: Bool) {
        self.entry = entry
        self.stub = stub
        self.inLibrary = inLibrary
        self.libraryAddedAtMs = libraryAddedAtMs
        self.categoryIds = categoryIds
        self.chapters = chapters
        self.chaptersComplete = chaptersComplete
    }

    enum CodingKeys: String, CodingKey {
        case entry = "entry"
        case stub = "stub"
        case inLibrary = "in_library"
        case libraryAddedAtMs = "library_added_at_ms"
        case categoryIds = "category_ids"
        case chapters = "chapters"
        case chaptersComplete = "chapters_complete"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entry = try c.decode(EntryRef.self, forKey: .entry)
        stub = try c.decodeIfPresent(RemoteEntryStub.self, forKey: .stub)
        inLibrary = try c.decodeIfPresent(Bool.self, forKey: .inLibrary)
        libraryAddedAtMs = try c.decodeIfPresent(Int64.self, forKey: .libraryAddedAtMs)
        categoryIds = try c.decodeIfPresent([String].self, forKey: .categoryIds)
        chapters = try c.decode([RemoteChapterState].self, forKey: .chapters)
        chaptersComplete = try c.decode(Bool.self, forKey: .chaptersComplete)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(entry, forKey: .entry)
        try c.encode(stub, forKey: .stub)
        try c.encode(inLibrary, forKey: .inLibrary)
        try c.encode(libraryAddedAtMs, forKey: .libraryAddedAtMs)
        try c.encode(categoryIds, forKey: .categoryIds)
        try c.encode(chapters, forKey: .chapters)
        try c.encode(chaptersComplete, forKey: .chaptersComplete)
    }
}

public struct RemoteEntryStub: Codable, Sendable, Equatable {
    public var title: String
    public var cover: String?
    public var status: RemoteStatus

    public init(title: String, cover: String? = nil, status: RemoteStatus) {
        self.title = title
        self.cover = cover
        self.status = status
    }

    enum CodingKeys: String, CodingKey {
        case title = "title"
        case cover = "cover"
        case status = "status"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        cover = try c.decodeIfPresent(String.self, forKey: .cover)
        status = try c.decode(RemoteStatus.self, forKey: .status)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(title, forKey: .title)
        try c.encode(cover, forKey: .cover)
        try c.encode(status, forKey: .status)
    }
}

public struct RemoteChapterState: Codable, Sendable, Equatable {
    public var key: String
    public var number: Double?
    public var read: Bool?
    public var readAtMs: Int64?
    public var lastPage: UInt32?
    public var pageCount: UInt32?
    public var bookmarked: Bool?

    public init(key: String, number: Double? = nil, read: Bool? = nil, readAtMs: Int64? = nil, lastPage: UInt32? = nil, pageCount: UInt32? = nil, bookmarked: Bool? = nil) {
        self.key = key
        self.number = number
        self.read = read
        self.readAtMs = readAtMs
        self.lastPage = lastPage
        self.pageCount = pageCount
        self.bookmarked = bookmarked
    }

    enum CodingKeys: String, CodingKey {
        case key = "key"
        case number = "number"
        case read = "read"
        case readAtMs = "read_at_ms"
        case lastPage = "last_page"
        case pageCount = "page_count"
        case bookmarked = "bookmarked"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        number = try c.decodeIfPresent(Double.self, forKey: .number)
        read = try c.decodeIfPresent(Bool.self, forKey: .read)
        readAtMs = try c.decodeIfPresent(Int64.self, forKey: .readAtMs)
        lastPage = try c.decodeIfPresent(UInt32.self, forKey: .lastPage)
        pageCount = try c.decodeIfPresent(UInt32.self, forKey: .pageCount)
        bookmarked = try c.decodeIfPresent(Bool.self, forKey: .bookmarked)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(key, forKey: .key)
        try c.encode(number, forKey: .number)
        try c.encode(read, forKey: .read)
        try c.encode(readAtMs, forKey: .readAtMs)
        try c.encode(lastPage, forKey: .lastPage)
        try c.encode(pageCount, forKey: .pageCount)
        try c.encode(bookmarked, forKey: .bookmarked)
    }
}

public struct RemoteCategory: Codable, Sendable, Equatable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    enum CodingKeys: String, CodingKey {
        case id = "id"
        case name = "name"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
    }
}

public struct SyncCategoriesResponse: Codable, Sendable, Equatable {
    public var v: UInt32
    public var categories: [RemoteCategory]

    public init(v: UInt32 = 1, categories: [RemoteCategory]) {
        self.v = v
        self.categories = categories
    }

    enum CodingKeys: String, CodingKey {
        case v = "v"
        case categories = "categories"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decode(UInt32.self, forKey: .v)
        categories = try c.decode([RemoteCategory].self, forKey: .categories)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(v, forKey: .v)
        try c.encode(categories, forKey: .categories)
    }
}

public enum SyncEvent: Codable, Sendable, Equatable {
    case libraryAdded(atMs: Int64)
    case libraryRemoved(atMs: Int64)
    case categoriesChanged(categories: [EventCategory], managedRemoteIds: [String]?)
    case chapterRead(chapter: ChapterRef, read: Bool, atMs: Int64, origin: ReadOrigin)
    case pageProgress(chapter: ChapterRef, page: UInt32, pageCount: UInt32?, atMs: Int64)
    case bookmark(chapter: ChapterRef, bookmarked: Bool, atMs: Int64)
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
        case atMs = "at_ms"
        case bookmarked = "bookmarked"
        case categories = "categories"
        case chapter = "chapter"
        case managedRemoteIds = "managed_remote_ids"
        case origin = "origin"
        case page = "page"
        case pageCount = "page_count"
        case read = "read"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "library_added": self = .libraryAdded(atMs: try c.decode(Int64.self, forKey: .atMs))
        case "library_removed": self = .libraryRemoved(atMs: try c.decode(Int64.self, forKey: .atMs))
        case "categories_changed": self = .categoriesChanged(categories: try c.decode([EventCategory].self, forKey: .categories), managedRemoteIds: try c.decodeIfPresent([String].self, forKey: .managedRemoteIds))
        case "chapter_read": self = .chapterRead(chapter: try c.decode(ChapterRef.self, forKey: .chapter), read: try c.decode(Bool.self, forKey: .read), atMs: try c.decode(Int64.self, forKey: .atMs), origin: try c.decode(ReadOrigin.self, forKey: .origin))
        case "page_progress": self = .pageProgress(chapter: try c.decode(ChapterRef.self, forKey: .chapter), page: try c.decode(UInt32.self, forKey: .page), pageCount: try c.decodeIfPresent(UInt32.self, forKey: .pageCount), atMs: try c.decode(Int64.self, forKey: .atMs))
        case "bookmark": self = .bookmark(chapter: try c.decode(ChapterRef.self, forKey: .chapter), bookmarked: try c.decode(Bool.self, forKey: .bookmarked), atMs: try c.decode(Int64.self, forKey: .atMs))
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .libraryAdded(let atMs):
            try c.encode("library_added", forKey: .type)
            try c.encode(atMs, forKey: .atMs)
        case .libraryRemoved(let atMs):
            try c.encode("library_removed", forKey: .type)
            try c.encode(atMs, forKey: .atMs)
        case .categoriesChanged(let categories, let managedRemoteIds):
            try c.encode("categories_changed", forKey: .type)
            try c.encode(categories, forKey: .categories)
            try c.encode(managedRemoteIds, forKey: .managedRemoteIds)
        case .chapterRead(let chapter, let read, let atMs, let origin):
            try c.encode("chapter_read", forKey: .type)
            try c.encode(chapter, forKey: .chapter)
            try c.encode(read, forKey: .read)
            try c.encode(atMs, forKey: .atMs)
            try c.encode(origin, forKey: .origin)
        case .pageProgress(let chapter, let page, let pageCount, let atMs):
            try c.encode("page_progress", forKey: .type)
            try c.encode(chapter, forKey: .chapter)
            try c.encode(page, forKey: .page)
            try c.encode(pageCount, forKey: .pageCount)
            try c.encode(atMs, forKey: .atMs)
        case .bookmark(let chapter, let bookmarked, let atMs):
            try c.encode("bookmark", forKey: .type)
            try c.encode(chapter, forKey: .chapter)
            try c.encode(bookmarked, forKey: .bookmarked)
            try c.encode(atMs, forKey: .atMs)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

