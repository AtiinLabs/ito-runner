import Foundation

/// Additive Ito 1.9 wire types. Unknown tags read as `unknown`; unknown fields are ignored.
public enum Tone: Codable, Sendable, Hashable {
    case neutral
    case info
    case success
    case warning
    case error
    case accent
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "neutral": self = .neutral
        case "info": self = .info
        case "success": self = .success
        case "warning": self = .warning
        case "error": self = .error
        case "accent": self = .accent
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .neutral:
            try c.encode("neutral", forKey: .type)
        case .info:
            try c.encode("info", forKey: .type)
        case .success:
            try c.encode("success", forKey: .type)
        case .warning:
            try c.encode("warning", forKey: .type)
        case .error:
            try c.encode("error", forKey: .type)
        case .accent:
            try c.encode("accent", forKey: .type)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum Layout: Codable, Sendable, Hashable {
    case list
    case grid
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "list": self = .list
        case "grid": self = .grid
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .list:
            try c.encode("list", forKey: .type)
        case .grid:
            try c.encode("grid", forKey: .type)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum RowStatus: Codable, Sendable, Hashable {
    case normal
    case success
    case warning
    case error
    case disabled
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "normal": self = .normal
        case "success": self = .success
        case "warning": self = .warning
        case "error": self = .error
        case "disabled": self = .disabled
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .normal:
            try c.encode("normal", forKey: .type)
        case .success:
            try c.encode("success", forKey: .type)
        case .warning:
            try c.encode("warning", forKey: .type)
        case .error:
            try c.encode("error", forKey: .type)
        case .disabled:
            try c.encode("disabled", forKey: .type)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum ImageRef: Codable, Sendable, Equatable {
    case locator(locator: String)
    case systemIcon(icon: SystemIcon)
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
        case icon = "icon"
        case locator = "locator"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "locator": self = .locator(locator: try c.decode(String.self, forKey: .locator))
        case "system_icon": self = .systemIcon(icon: try c.decode(SystemIcon.self, forKey: .icon))
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .locator(let locator):
            try c.encode("locator", forKey: .type)
            try c.encode(locator, forKey: .locator)
        case .systemIcon(let icon):
            try c.encode("system_icon", forKey: .type)
            try c.encode(icon, forKey: .icon)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum Accessory: Codable, Sendable, Equatable {
    case none
    case chevron
    case checkmark
    case toggle(on: Bool, actionId: String)
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
        case actionId = "action_id"
        case on = "on"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "none": self = .none
        case "chevron": self = .chevron
        case "checkmark": self = .checkmark
        case "toggle": self = .toggle(on: try c.decode(Bool.self, forKey: .on), actionId: try c.decode(String.self, forKey: .actionId))
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .none:
            try c.encode("none", forKey: .type)
        case .chevron:
            try c.encode("chevron", forKey: .type)
        case .checkmark:
            try c.encode("checkmark", forKey: .type)
        case .toggle(let on, let actionId):
            try c.encode("toggle", forKey: .type)
            try c.encode(on, forKey: .on)
            try c.encode(actionId, forKey: .actionId)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum Navigation: Codable, Sendable, Equatable {
    case page(pageId: String, params: [String:String])
    case entry(entry: EntryRef)
    case externalLink(url: String)
    case serverLink(relativePath: String)
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
        case entry = "entry"
        case pageId = "page_id"
        case params = "params"
        case relativePath = "relative_path"
        case url = "url"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "page": self = .page(pageId: try c.decode(String.self, forKey: .pageId), params: try c.decode([String:String].self, forKey: .params))
        case "entry": self = .entry(entry: try c.decode(EntryRef.self, forKey: .entry))
        case "external_link": self = .externalLink(url: try c.decode(String.self, forKey: .url))
        case "server_link": self = .serverLink(relativePath: try c.decode(String.self, forKey: .relativePath))
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .page(let pageId, let params):
            try c.encode("page", forKey: .type)
            try c.encode(pageId, forKey: .pageId)
            try c.encode(params, forKey: .params)
        case .entry(let entry):
            try c.encode("entry", forKey: .type)
            try c.encode(entry, forKey: .entry)
        case .externalLink(let url):
            try c.encode("external_link", forKey: .type)
            try c.encode(url, forKey: .url)
        case .serverLink(let relativePath):
            try c.encode("server_link", forKey: .type)
            try c.encode(relativePath, forKey: .relativePath)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum RefreshPolicy: Codable, Sendable, Equatable {
    case manual
    case onAppear
    case poll(intervalS: UInt32)
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
        case intervalS = "interval_s"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "manual": self = .manual
        case "on_appear": self = .onAppear
        case "poll": self = .poll(intervalS: try c.decode(UInt32.self, forKey: .intervalS))
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .manual:
            try c.encode("manual", forKey: .type)
        case .onAppear:
            try c.encode("on_appear", forKey: .type)
        case .poll(let intervalS):
            try c.encode("poll", forKey: .type)
            try c.encode(intervalS, forKey: .intervalS)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum FilterSpec: Codable, Sendable, Equatable {
    case choice(id: String, title: String, options: [ActionChoiceOption], selected: String?)
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
        case id = "id"
        case options = "options"
        case selected = "selected"
        case title = "title"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "choice": self = .choice(id: try c.decode(String.self, forKey: .id), title: try c.decode(String.self, forKey: .title), options: try c.decode([ActionChoiceOption].self, forKey: .options), selected: try c.decodeIfPresent(String.self, forKey: .selected))
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .choice(let id, let title, let options, let selected):
            try c.encode("choice", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encode(title, forKey: .title)
            try c.encode(options, forKey: .options)
            try c.encode(selected, forKey: .selected)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public struct ManagementIndex: Codable, Sendable, Equatable {
    public var v: UInt32
    public var entries: [ManagementEntry]

    public init(v: UInt32 = 1, entries: [ManagementEntry]) {
        self.v = v
        self.entries = entries
    }

    enum CodingKeys: String, CodingKey {
        case v = "v"
        case entries = "entries"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decode(UInt32.self, forKey: .v)
        entries = try c.decode([ManagementEntry].self, forKey: .entries)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(v, forKey: .v)
        try c.encode(entries, forKey: .entries)
    }
}

public struct ManagementEntry: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var icon: SystemIcon?
    public var badge: Badge?

    public init(id: String, title: String, subtitle: String? = nil, icon: SystemIcon? = nil, badge: Badge? = nil) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.badge = badge
    }

    enum CodingKeys: String, CodingKey {
        case id = "id"
        case title = "title"
        case subtitle = "subtitle"
        case icon = "icon"
        case badge = "badge"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        icon = try c.decodeIfPresent(SystemIcon.self, forKey: .icon)
        badge = try c.decodeIfPresent(Badge.self, forKey: .badge)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(subtitle, forKey: .subtitle)
        try c.encode(icon, forKey: .icon)
        try c.encode(badge, forKey: .badge)
    }
}

public struct PageRequest: Codable, Sendable, Equatable {
    public var v: UInt32
    public var nowMs: Int64
    public var pageId: String
    public var params: [String:String]
    public var cursor: String?
    public var query: String?
    public var filters: [String:String]
    public var limit: UInt32

    public init(v: UInt32 = 1, nowMs: Int64, pageId: String, params: [String:String], cursor: String? = nil, query: String? = nil, filters: [String:String], limit: UInt32) {
        self.v = v
        self.nowMs = nowMs
        self.pageId = pageId
        self.params = params
        self.cursor = cursor
        self.query = query
        self.filters = filters
        self.limit = limit
    }

    enum CodingKeys: String, CodingKey {
        case v = "v"
        case nowMs = "now_ms"
        case pageId = "page_id"
        case params = "params"
        case cursor = "cursor"
        case query = "query"
        case filters = "filters"
        case limit = "limit"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decode(UInt32.self, forKey: .v)
        nowMs = try c.decode(Int64.self, forKey: .nowMs)
        pageId = try c.decode(String.self, forKey: .pageId)
        params = try c.decode([String:String].self, forKey: .params)
        cursor = try c.decodeIfPresent(String.self, forKey: .cursor)
        query = try c.decodeIfPresent(String.self, forKey: .query)
        filters = try c.decode([String:String].self, forKey: .filters)
        limit = try c.decode(UInt32.self, forKey: .limit)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(v, forKey: .v)
        try c.encode(nowMs, forKey: .nowMs)
        try c.encode(pageId, forKey: .pageId)
        try c.encode(params, forKey: .params)
        try c.encode(cursor, forKey: .cursor)
        try c.encode(query, forKey: .query)
        try c.encode(filters, forKey: .filters)
        try c.encode(limit, forKey: .limit)
    }
}

public struct ManagementPage: Codable, Sendable, Equatable {
    public var v: UInt32
    public var title: String
    public var subtitle: String?
    public var sections: [Section]
    public var search: SearchSpec?
    public var filters: [FilterSpec]
    public var actions: [ActionDescriptor]
    public var refresh: RefreshPolicy
    public var nextCursor: String?
    public var empty: EmptyState?
    public var footer: String?

    public init(v: UInt32 = 1, title: String, subtitle: String? = nil, sections: [Section], search: SearchSpec? = nil, filters: [FilterSpec], actions: [ActionDescriptor], refresh: RefreshPolicy, nextCursor: String? = nil, empty: EmptyState? = nil, footer: String? = nil) {
        self.v = v
        self.title = title
        self.subtitle = subtitle
        self.sections = sections
        self.search = search
        self.filters = filters
        self.actions = actions
        self.refresh = refresh
        self.nextCursor = nextCursor
        self.empty = empty
        self.footer = footer
    }

    enum CodingKeys: String, CodingKey {
        case v = "v"
        case title = "title"
        case subtitle = "subtitle"
        case sections = "sections"
        case search = "search"
        case filters = "filters"
        case actions = "actions"
        case refresh = "refresh"
        case nextCursor = "next_cursor"
        case empty = "empty"
        case footer = "footer"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decode(UInt32.self, forKey: .v)
        title = try c.decode(String.self, forKey: .title)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        sections = try c.decode([Section].self, forKey: .sections)
        search = try c.decodeIfPresent(SearchSpec.self, forKey: .search)
        filters = try c.decode([FilterSpec].self, forKey: .filters)
        actions = try c.decode([ActionDescriptor].self, forKey: .actions)
        refresh = try c.decode(RefreshPolicy.self, forKey: .refresh)
        nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor)
        empty = try c.decodeIfPresent(EmptyState.self, forKey: .empty)
        footer = try c.decodeIfPresent(String.self, forKey: .footer)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(v, forKey: .v)
        try c.encode(title, forKey: .title)
        try c.encode(subtitle, forKey: .subtitle)
        try c.encode(sections, forKey: .sections)
        try c.encode(search, forKey: .search)
        try c.encode(filters, forKey: .filters)
        try c.encode(actions, forKey: .actions)
        try c.encode(refresh, forKey: .refresh)
        try c.encode(nextCursor, forKey: .nextCursor)
        try c.encode(empty, forKey: .empty)
        try c.encode(footer, forKey: .footer)
    }
}

public struct Section: Codable, Sendable, Equatable {
    public var id: String
    public var title: String?
    public var footer: String?
    public var layout: Layout
    public var rows: [Row]
    public var actions: [ActionDescriptor]

    public init(id: String, title: String? = nil, footer: String? = nil, layout: Layout, rows: [Row], actions: [ActionDescriptor]) {
        self.id = id
        self.title = title
        self.footer = footer
        self.layout = layout
        self.rows = rows
        self.actions = actions
    }

    enum CodingKeys: String, CodingKey {
        case id = "id"
        case title = "title"
        case footer = "footer"
        case layout = "layout"
        case rows = "rows"
        case actions = "actions"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        footer = try c.decodeIfPresent(String.self, forKey: .footer)
        layout = try c.decode(Layout.self, forKey: .layout)
        rows = try c.decode([Row].self, forKey: .rows)
        actions = try c.decode([ActionDescriptor].self, forKey: .actions)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(footer, forKey: .footer)
        try c.encode(layout, forKey: .layout)
        try c.encode(rows, forKey: .rows)
        try c.encode(actions, forKey: .actions)
    }
}

public struct Row: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var detail: String?
    public var image: ImageRef?
    public var badges: [Badge]
    public var progress: Progress?
    public var status: RowStatus
    public var accessory: Accessory
    public var navigation: Navigation?
    public var primaryAction: String?
    public var actions: [ActionDescriptor]

    public init(id: String, title: String, subtitle: String? = nil, detail: String? = nil, image: ImageRef? = nil, badges: [Badge], progress: Progress? = nil, status: RowStatus, accessory: Accessory, navigation: Navigation? = nil, primaryAction: String? = nil, actions: [ActionDescriptor]) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.detail = detail
        self.image = image
        self.badges = badges
        self.progress = progress
        self.status = status
        self.accessory = accessory
        self.navigation = navigation
        self.primaryAction = primaryAction
        self.actions = actions
    }

    enum CodingKeys: String, CodingKey {
        case id = "id"
        case title = "title"
        case subtitle = "subtitle"
        case detail = "detail"
        case image = "image"
        case badges = "badges"
        case progress = "progress"
        case status = "status"
        case accessory = "accessory"
        case navigation = "navigation"
        case primaryAction = "primary_action"
        case actions = "actions"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        image = try c.decodeIfPresent(ImageRef.self, forKey: .image)
        badges = try c.decode([Badge].self, forKey: .badges)
        progress = try c.decodeIfPresent(Progress.self, forKey: .progress)
        status = try c.decode(RowStatus.self, forKey: .status)
        accessory = try c.decode(Accessory.self, forKey: .accessory)
        navigation = try c.decodeIfPresent(Navigation.self, forKey: .navigation)
        primaryAction = try c.decodeIfPresent(String.self, forKey: .primaryAction)
        actions = try c.decode([ActionDescriptor].self, forKey: .actions)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(subtitle, forKey: .subtitle)
        try c.encode(detail, forKey: .detail)
        try c.encode(image, forKey: .image)
        try c.encode(badges, forKey: .badges)
        try c.encode(progress, forKey: .progress)
        try c.encode(status, forKey: .status)
        try c.encode(accessory, forKey: .accessory)
        try c.encode(navigation, forKey: .navigation)
        try c.encode(primaryAction, forKey: .primaryAction)
        try c.encode(actions, forKey: .actions)
    }
}

public struct Badge: Codable, Sendable, Equatable {
    public var text: String
    public var tone: Tone

    public init(text: String, tone: Tone) {
        self.text = text
        self.tone = tone
    }

    enum CodingKeys: String, CodingKey {
        case text = "text"
        case tone = "tone"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        tone = try c.decode(Tone.self, forKey: .tone)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(text, forKey: .text)
        try c.encode(tone, forKey: .tone)
    }
}

public struct Progress: Codable, Sendable, Equatable {
    public var value: Float?
    public var label: String?

    public init(value: Float? = nil, label: String? = nil) {
        self.value = value
        self.label = label
    }

    enum CodingKeys: String, CodingKey {
        case value = "value"
        case label = "label"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        value = try c.decodeIfPresent(Float.self, forKey: .value)
        label = try c.decodeIfPresent(String.self, forKey: .label)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(value, forKey: .value)
        try c.encode(label, forKey: .label)
    }
}

public struct SearchSpec: Codable, Sendable, Equatable {
    public var placeholder: String
    public var minChars: UInt32

    public init(placeholder: String, minChars: UInt32) {
        self.placeholder = placeholder
        self.minChars = minChars
    }

    enum CodingKeys: String, CodingKey {
        case placeholder = "placeholder"
        case minChars = "min_chars"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        placeholder = try c.decode(String.self, forKey: .placeholder)
        minChars = try c.decode(UInt32.self, forKey: .minChars)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(placeholder, forKey: .placeholder)
        try c.encode(minChars, forKey: .minChars)
    }
}

public struct EmptyState: Codable, Sendable, Equatable {
    public var title: String
    public var message: String?
    public var icon: SystemIcon?

    public init(title: String, message: String? = nil, icon: SystemIcon? = nil) {
        self.title = title
        self.message = message
        self.icon = icon
    }

    enum CodingKeys: String, CodingKey {
        case title = "title"
        case message = "message"
        case icon = "icon"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        message = try c.decodeIfPresent(String.self, forKey: .message)
        icon = try c.decodeIfPresent(SystemIcon.self, forKey: .icon)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(title, forKey: .title)
        try c.encode(message, forKey: .message)
        try c.encode(icon, forKey: .icon)
    }
}

