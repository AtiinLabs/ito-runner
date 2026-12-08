import Foundation

/// Additive Ito 1.9 wire types. Unknown tags read as `unknown`; unknown fields are ignored.
public enum SystemIcon: Codable, Sendable, Hashable {
    case download
    case trash
    case refresh
    case folder
    case tray
    case bookmark
    case stop
    case play
    case pause
    case arrowUp
    case arrowDown
    case link
    case gear
    case plus
    case minus
    case checkmark
    case info
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "download": self = .download
        case "trash": self = .trash
        case "refresh": self = .refresh
        case "folder": self = .folder
        case "tray": self = .tray
        case "bookmark": self = .bookmark
        case "stop": self = .stop
        case "play": self = .play
        case "pause": self = .pause
        case "arrow_up": self = .arrowUp
        case "arrow_down": self = .arrowDown
        case "link": self = .link
        case "gear": self = .gear
        case "plus": self = .plus
        case "minus": self = .minus
        case "checkmark": self = .checkmark
        case "info": self = .info
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .download:
            try c.encode("download", forKey: .type)
        case .trash:
            try c.encode("trash", forKey: .type)
        case .refresh:
            try c.encode("refresh", forKey: .type)
        case .folder:
            try c.encode("folder", forKey: .type)
        case .tray:
            try c.encode("tray", forKey: .type)
        case .bookmark:
            try c.encode("bookmark", forKey: .type)
        case .stop:
            try c.encode("stop", forKey: .type)
        case .play:
            try c.encode("play", forKey: .type)
        case .pause:
            try c.encode("pause", forKey: .type)
        case .arrowUp:
            try c.encode("arrow_up", forKey: .type)
        case .arrowDown:
            try c.encode("arrow_down", forKey: .type)
        case .link:
            try c.encode("link", forKey: .type)
        case .gear:
            try c.encode("gear", forKey: .type)
        case .plus:
            try c.encode("plus", forKey: .type)
        case .minus:
            try c.encode("minus", forKey: .type)
        case .checkmark:
            try c.encode("checkmark", forKey: .type)
        case .info:
            try c.encode("info", forKey: .type)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum ActionRisk: Codable, Sendable, Hashable {
    case safe
    case stateChanging
    case destructive
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "safe": self = .safe
        case "state_changing": self = .stateChanging
        case "destructive": self = .destructive
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .safe:
            try c.encode("safe", forKey: .type)
        case .stateChanging:
            try c.encode("state_changing", forKey: .type)
        case .destructive:
            try c.encode("destructive", forKey: .type)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum CredentialKind: Codable, Sendable, Hashable {
    case username
    case password
    case token
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "username": self = .username
        case "password": self = .password
        case "token": self = .token
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .username:
            try c.encode("username", forKey: .type)
        case .password:
            try c.encode("password", forKey: .type)
        case .token:
            try c.encode("token", forKey: .type)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum HostFailureCode: Codable, Sendable, Hashable {
    case cancelled
    case expired
    case scopeChanged
    case policyDenied
    case sizeLimit
    case timeout
    case transport
    case invalidResponse
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "cancelled": self = .cancelled
        case "expired": self = .expired
        case "scope_changed": self = .scopeChanged
        case "policy_denied": self = .policyDenied
        case "size_limit": self = .sizeLimit
        case "timeout": self = .timeout
        case "transport": self = .transport
        case "invalid_response": self = .invalidResponse
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .cancelled:
            try c.encode("cancelled", forKey: .type)
        case .expired:
            try c.encode("expired", forKey: .type)
        case .scopeChanged:
            try c.encode("scope_changed", forKey: .type)
        case .policyDenied:
            try c.encode("policy_denied", forKey: .type)
        case .sizeLimit:
            try c.encode("size_limit", forKey: .type)
        case .timeout:
            try c.encode("timeout", forKey: .type)
        case .transport:
            try c.encode("transport", forKey: .type)
        case .invalidResponse:
            try c.encode("invalid_response", forKey: .type)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum RemoteDisposition: Codable, Sendable, Hashable {
    case notSent
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "not_sent": self = .notSent
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .notSent:
            try c.encode("not_sent", forKey: .type)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum ActionTarget: Codable, Sendable, Equatable {
    case source
    case entry(entry: EntryRef)
    case chapter(entry: EntryRef, chapter: ChapterRef)
    case chapters(entry: EntryRef, chapters: [ChapterRef])
    case page(pageId: String, params: [String:String])
    case row(pageId: String, rowId: String, params: [String:String])
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
        case chapter = "chapter"
        case chapters = "chapters"
        case entry = "entry"
        case pageId = "page_id"
        case params = "params"
        case rowId = "row_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "source": self = .source
        case "entry": self = .entry(entry: try c.decode(EntryRef.self, forKey: .entry))
        case "chapter": self = .chapter(entry: try c.decode(EntryRef.self, forKey: .entry), chapter: try c.decode(ChapterRef.self, forKey: .chapter))
        case "chapters": self = .chapters(entry: try c.decode(EntryRef.self, forKey: .entry), chapters: try c.decode([ChapterRef].self, forKey: .chapters))
        case "page": self = .page(pageId: try c.decode(String.self, forKey: .pageId), params: try c.decode([String:String].self, forKey: .params))
        case "row": self = .row(pageId: try c.decode(String.self, forKey: .pageId), rowId: try c.decode(String.self, forKey: .rowId), params: try c.decode([String:String].self, forKey: .params))
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .source:
            try c.encode("source", forKey: .type)
        case .entry(let entry):
            try c.encode("entry", forKey: .type)
            try c.encode(entry, forKey: .entry)
        case .chapter(let entry, let chapter):
            try c.encode("chapter", forKey: .type)
            try c.encode(entry, forKey: .entry)
            try c.encode(chapter, forKey: .chapter)
        case .chapters(let entry, let chapters):
            try c.encode("chapters", forKey: .type)
            try c.encode(entry, forKey: .entry)
            try c.encode(chapters, forKey: .chapters)
        case .page(let pageId, let params):
            try c.encode("page", forKey: .type)
            try c.encode(pageId, forKey: .pageId)
            try c.encode(params, forKey: .params)
        case .row(let pageId, let rowId, let params):
            try c.encode("row", forKey: .type)
            try c.encode(pageId, forKey: .pageId)
            try c.encode(rowId, forKey: .rowId)
            try c.encode(params, forKey: .params)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum ActionInput: Codable, Sendable, Equatable {
    case text(id: String, title: String, placeholder: String?)
    case toggle(id: String, title: String, defaultValue: Bool)
    case choice(id: String, title: String, options: [ActionChoiceOption], defaultValue: String?)
    case number(id: String, title: String, min: Double?, max: Double?, step: Double?, defaultValue: Double?)
    case secret(id: String, title: String, kind: CredentialKind, required: Bool)
    case multiSelect(id: String, title: String, options: [ActionChoiceOption], defaultValue: [String])
    case file(id: String, title: String, selection: FileSelection)
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
        case defaultValue = "default"
        case id = "id"
        case kind = "kind"
        case max = "max"
        case min = "min"
        case options = "options"
        case placeholder = "placeholder"
        case required = "required"
        case selection = "selection"
        case step = "step"
        case title = "title"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "text": self = .text(id: try c.decode(String.self, forKey: .id), title: try c.decode(String.self, forKey: .title), placeholder: try c.decodeIfPresent(String.self, forKey: .placeholder))
        case "toggle": self = .toggle(id: try c.decode(String.self, forKey: .id), title: try c.decode(String.self, forKey: .title), defaultValue: try c.decode(Bool.self, forKey: .defaultValue))
        case "choice": self = .choice(id: try c.decode(String.self, forKey: .id), title: try c.decode(String.self, forKey: .title), options: try c.decode([ActionChoiceOption].self, forKey: .options), defaultValue: try c.decodeIfPresent(String.self, forKey: .defaultValue))
        case "number": self = .number(id: try c.decode(String.self, forKey: .id), title: try c.decode(String.self, forKey: .title), min: try c.decodeIfPresent(Double.self, forKey: .min), max: try c.decodeIfPresent(Double.self, forKey: .max), step: try c.decodeIfPresent(Double.self, forKey: .step), defaultValue: try c.decodeIfPresent(Double.self, forKey: .defaultValue))
        case "secret": self = .secret(id: try c.decode(String.self, forKey: .id), title: try c.decode(String.self, forKey: .title), kind: try c.decode(CredentialKind.self, forKey: .kind), required: try c.decode(Bool.self, forKey: .required))
        case "multi_select": self = .multiSelect(id: try c.decode(String.self, forKey: .id), title: try c.decode(String.self, forKey: .title), options: try c.decode([ActionChoiceOption].self, forKey: .options), defaultValue: try c.decode([String].self, forKey: .defaultValue))
        case "file": self = .file(id: try c.decode(String.self, forKey: .id), title: try c.decode(String.self, forKey: .title), selection: try c.decode(FileSelection.self, forKey: .selection))
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let id, let title, let placeholder):
            try c.encode("text", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encode(title, forKey: .title)
            try c.encode(placeholder, forKey: .placeholder)
        case .toggle(let id, let title, let defaultValue):
            try c.encode("toggle", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encode(title, forKey: .title)
            try c.encode(defaultValue, forKey: .defaultValue)
        case .choice(let id, let title, let options, let defaultValue):
            try c.encode("choice", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encode(title, forKey: .title)
            try c.encode(options, forKey: .options)
            try c.encode(defaultValue, forKey: .defaultValue)
        case .number(let id, let title, let min, let max, let step, let defaultValue):
            try c.encode("number", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encode(title, forKey: .title)
            try c.encode(min, forKey: .min)
            try c.encode(max, forKey: .max)
            try c.encode(step, forKey: .step)
            try c.encode(defaultValue, forKey: .defaultValue)
        case .secret(let id, let title, let kind, let required):
            try c.encode("secret", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encode(title, forKey: .title)
            try c.encode(kind, forKey: .kind)
            try c.encode(required, forKey: .required)
        case .multiSelect(let id, let title, let options, let defaultValue):
            try c.encode("multi_select", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encode(title, forKey: .title)
            try c.encode(options, forKey: .options)
            try c.encode(defaultValue, forKey: .defaultValue)
        case .file(let id, let title, let selection):
            try c.encode("file", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encode(title, forKey: .title)
            try c.encode(selection, forKey: .selection)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum InputValue: Codable, Sendable, Equatable {
    case text(value: String)
    case toggle(value: Bool)
    case choice(value: String)
    case number(value: Double)
    case secret(value: SecretValue)
    case multiSelect(values: [String])
    case file(file: ActionFile)
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
        case file = "file"
        case value = "value"
        case values = "values"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "text": self = .text(value: try c.decode(String.self, forKey: .value))
        case "toggle": self = .toggle(value: try c.decode(Bool.self, forKey: .value))
        case "choice": self = .choice(value: try c.decode(String.self, forKey: .value))
        case "number": self = .number(value: try c.decode(Double.self, forKey: .value))
        case "secret": self = .secret(value: try c.decode(SecretValue.self, forKey: .value))
        case "multi_select": self = .multiSelect(values: try c.decode([String].self, forKey: .values))
        case "file": self = .file(file: try c.decode(ActionFile.self, forKey: .file))
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let value):
            try c.encode("text", forKey: .type)
            try c.encode(value, forKey: .value)
        case .toggle(let value):
            try c.encode("toggle", forKey: .type)
            try c.encode(value, forKey: .value)
        case .choice(let value):
            try c.encode("choice", forKey: .type)
            try c.encode(value, forKey: .value)
        case .number(let value):
            try c.encode("number", forKey: .type)
            try c.encode(value, forKey: .value)
        case .secret(let value):
            try c.encode("secret", forKey: .type)
            try c.encode(value, forKey: .value)
        case .multiSelect(let values):
            try c.encode("multi_select", forKey: .type)
            try c.encode(values, forKey: .values)
        case .file(let file):
            try c.encode("file", forKey: .type)
            try c.encode(file, forKey: .file)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum ActionOutcome: Codable, Sendable, Equatable {
    case done
    case noChange
    case started
    case partial(succeeded: UInt32, failed: UInt32, failures: [ItemFailure])
    case needsHostStep(token: SecretValue, step: HostStep)
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
        case failed = "failed"
        case failures = "failures"
        case step = "step"
        case succeeded = "succeeded"
        case token = "token"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "done": self = .done
        case "no_change": self = .noChange
        case "started": self = .started
        case "partial": self = .partial(succeeded: try c.decode(UInt32.self, forKey: .succeeded), failed: try c.decode(UInt32.self, forKey: .failed), failures: try c.decode([ItemFailure].self, forKey: .failures))
        case "needs_host_step": self = .needsHostStep(token: try c.decode(SecretValue.self, forKey: .token), step: try c.decode(HostStep.self, forKey: .step))
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .done:
            try c.encode("done", forKey: .type)
        case .noChange:
            try c.encode("no_change", forKey: .type)
        case .started:
            try c.encode("started", forKey: .type)
        case .partial(let succeeded, let failed, let failures):
            try c.encode("partial", forKey: .type)
            try c.encode(succeeded, forKey: .succeeded)
            try c.encode(failed, forKey: .failed)
            try c.encode(failures, forKey: .failures)
        case .needsHostStep(let token, let step):
            try c.encode("needs_host_step", forKey: .type)
            try c.encode(token, forKey: .token)
            try c.encode(step, forKey: .step)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum ActionEffect: Codable, Sendable, Equatable {
    case reloadEntry
    case reloadChapters
    case reloadPage(pageId: String)
    case reloadIndex
    case pullSync(topics: [SyncTopic])
    case openPage(pageId: String, params: [String:String])
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
        case pageId = "page_id"
        case params = "params"
        case topics = "topics"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "reload_entry": self = .reloadEntry
        case "reload_chapters": self = .reloadChapters
        case "reload_page": self = .reloadPage(pageId: try c.decode(String.self, forKey: .pageId))
        case "reload_index": self = .reloadIndex
        case "pull_sync": self = .pullSync(topics: try c.decode([SyncTopic].self, forKey: .topics))
        case "open_page": self = .openPage(pageId: try c.decode(String.self, forKey: .pageId), params: try c.decode([String:String].self, forKey: .params))
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .reloadEntry:
            try c.encode("reload_entry", forKey: .type)
        case .reloadChapters:
            try c.encode("reload_chapters", forKey: .type)
        case .reloadPage(let pageId):
            try c.encode("reload_page", forKey: .type)
            try c.encode(pageId, forKey: .pageId)
        case .reloadIndex:
            try c.encode("reload_index", forKey: .type)
        case .pullSync(let topics):
            try c.encode("pull_sync", forKey: .type)
            try c.encode(topics, forKey: .topics)
        case .openPage(let pageId, let params):
            try c.encode("open_page", forKey: .type)
            try c.encode(pageId, forKey: .pageId)
            try c.encode(params, forKey: .params)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum CallbackTarget: Codable, Sendable, Equatable {
    case https(origin: String, path: String)
    case customScheme(scheme: String, host: String?, path: String)
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
        case host = "host"
        case origin = "origin"
        case path = "path"
        case scheme = "scheme"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "https": self = .https(origin: try c.decode(String.self, forKey: .origin), path: try c.decode(String.self, forKey: .path))
        case "custom_scheme": self = .customScheme(scheme: try c.decode(String.self, forKey: .scheme), host: try c.decodeIfPresent(String.self, forKey: .host), path: try c.decode(String.self, forKey: .path))
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .https(let origin, let path):
            try c.encode("https", forKey: .type)
            try c.encode(origin, forKey: .origin)
            try c.encode(path, forKey: .path)
        case .customScheme(let scheme, let host, let path):
            try c.encode("custom_scheme", forKey: .type)
            try c.encode(scheme, forKey: .scheme)
            try c.encode(host, forKey: .host)
            try c.encode(path, forKey: .path)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum HostStep: Codable, Sendable, Equatable {
    case pickFile(selection: FileSelection)
    case download(request: ServerRequest, filename: String, maxBytes: UInt64)
    case multipartUpload(request: ServerRequest, fields: [MultipartField], file: MultipartFile)
    case shareFile(fileHandle: String)
    case oauth(request: OAuthRequest)
    case confirm(confirmation: Confirmation, risk: ActionRisk)
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
        case confirmation = "confirmation"
        case fields = "fields"
        case file = "file"
        case fileHandle = "file_handle"
        case filename = "filename"
        case maxBytes = "max_bytes"
        case request = "request"
        case risk = "risk"
        case selection = "selection"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "pick_file": self = .pickFile(selection: try c.decode(FileSelection.self, forKey: .selection))
        case "download": self = .download(request: try c.decode(ServerRequest.self, forKey: .request), filename: try c.decode(String.self, forKey: .filename), maxBytes: try c.decode(UInt64.self, forKey: .maxBytes))
        case "multipart_upload": self = .multipartUpload(request: try c.decode(ServerRequest.self, forKey: .request), fields: try c.decode([MultipartField].self, forKey: .fields), file: try c.decode(MultipartFile.self, forKey: .file))
        case "share_file": self = .shareFile(fileHandle: try c.decode(String.self, forKey: .fileHandle))
        case "oauth": self = .oauth(request: try c.decode(OAuthRequest.self, forKey: .request))
        case "confirm": self = .confirm(confirmation: try c.decode(Confirmation.self, forKey: .confirmation), risk: try c.decode(ActionRisk.self, forKey: .risk))
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .pickFile(let selection):
            try c.encode("pick_file", forKey: .type)
            try c.encode(selection, forKey: .selection)
        case .download(let request, let filename, let maxBytes):
            try c.encode("download", forKey: .type)
            try c.encode(request, forKey: .request)
            try c.encode(filename, forKey: .filename)
            try c.encode(maxBytes, forKey: .maxBytes)
        case .multipartUpload(let request, let fields, let file):
            try c.encode("multipart_upload", forKey: .type)
            try c.encode(request, forKey: .request)
            try c.encode(fields, forKey: .fields)
            try c.encode(file, forKey: .file)
        case .shareFile(let fileHandle):
            try c.encode("share_file", forKey: .type)
            try c.encode(fileHandle, forKey: .fileHandle)
        case .oauth(let request):
            try c.encode("oauth", forKey: .type)
            try c.encode(request, forKey: .request)
        case .confirm(let confirmation, let risk):
            try c.encode("confirm", forKey: .type)
            try c.encode(confirmation, forKey: .confirmation)
            try c.encode(risk, forKey: .risk)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum HostStepResult: Codable, Sendable, Equatable {
    case filePicked(file: ActionFile)
    case downloaded(file: ActionFile, status: UInt16)
    case uploaded(receipt: HttpReceipt)
    case shared
    case oauthCallback(callbackUrl: SecretValue)
    case confirmed
    case failed(code: HostFailureCode, httpStatus: UInt16?, remote: RemoteDisposition)
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
        case callbackUrl = "callback_url"
        case code = "code"
        case file = "file"
        case httpStatus = "http_status"
        case receipt = "receipt"
        case remote = "remote"
        case status = "status"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "file_picked": self = .filePicked(file: try c.decode(ActionFile.self, forKey: .file))
        case "downloaded": self = .downloaded(file: try c.decode(ActionFile.self, forKey: .file), status: try c.decode(UInt16.self, forKey: .status))
        case "uploaded": self = .uploaded(receipt: try c.decode(HttpReceipt.self, forKey: .receipt))
        case "shared": self = .shared
        case "oauth_callback": self = .oauthCallback(callbackUrl: try c.decode(SecretValue.self, forKey: .callbackUrl))
        case "confirmed": self = .confirmed
        case "failed": self = .failed(code: try c.decode(HostFailureCode.self, forKey: .code), httpStatus: try c.decodeIfPresent(UInt16.self, forKey: .httpStatus), remote: try c.decode(RemoteDisposition.self, forKey: .remote))
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .filePicked(let file):
            try c.encode("file_picked", forKey: .type)
            try c.encode(file, forKey: .file)
        case .downloaded(let file, let status):
            try c.encode("downloaded", forKey: .type)
            try c.encode(file, forKey: .file)
            try c.encode(status, forKey: .status)
        case .uploaded(let receipt):
            try c.encode("uploaded", forKey: .type)
            try c.encode(receipt, forKey: .receipt)
        case .shared:
            try c.encode("shared", forKey: .type)
        case .oauthCallback(let callbackUrl):
            try c.encode("oauth_callback", forKey: .type)
            try c.encode(callbackUrl, forKey: .callbackUrl)
        case .confirmed:
            try c.encode("confirmed", forKey: .type)
        case .failed(let code, let httpStatus, let remote):
            try c.encode("failed", forKey: .type)
            try c.encode(code, forKey: .code)
            try c.encode(httpStatus, forKey: .httpStatus)
            try c.encode(remote, forKey: .remote)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public struct ActionsQuery: Codable, Sendable, Equatable {
    public var v: UInt32
    public var target: ActionTarget
    public var inLibrary: Bool?
    public var categoryIds: [String]?

    public init(v: UInt32 = 1, target: ActionTarget, inLibrary: Bool? = nil, categoryIds: [String]? = nil) {
        self.v = v
        self.target = target
        self.inLibrary = inLibrary
        self.categoryIds = categoryIds
    }

    enum CodingKeys: String, CodingKey {
        case v = "v"
        case target = "target"
        case inLibrary = "in_library"
        case categoryIds = "category_ids"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decode(UInt32.self, forKey: .v)
        target = try c.decode(ActionTarget.self, forKey: .target)
        inLibrary = try c.decodeIfPresent(Bool.self, forKey: .inLibrary)
        categoryIds = try c.decodeIfPresent([String].self, forKey: .categoryIds)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(v, forKey: .v)
        try c.encode(target, forKey: .target)
        try c.encode(inLibrary, forKey: .inLibrary)
        try c.encode(categoryIds, forKey: .categoryIds)
    }
}

public struct ActionsResponse: Codable, Sendable, Equatable {
    public var v: UInt32
    public var actions: [ActionDescriptor]

    public init(v: UInt32 = 1, actions: [ActionDescriptor]) {
        self.v = v
        self.actions = actions
    }

    enum CodingKeys: String, CodingKey {
        case v = "v"
        case actions = "actions"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decode(UInt32.self, forKey: .v)
        actions = try c.decode([ActionDescriptor].self, forKey: .actions)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(v, forKey: .v)
        try c.encode(actions, forKey: .actions)
    }
}

public struct ActionDescriptor: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var icon: SystemIcon?
    public var risk: ActionRisk
    public var confirm: Confirmation?
    public var inputs: [ActionInput]
    public var enabled: Bool
    public var disabledReason: String?

    public init(id: String, title: String, subtitle: String? = nil, icon: SystemIcon? = nil, risk: ActionRisk, confirm: Confirmation? = nil, inputs: [ActionInput], enabled: Bool, disabledReason: String? = nil) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.risk = risk
        self.confirm = confirm
        self.inputs = inputs
        self.enabled = enabled
        self.disabledReason = disabledReason
    }

    enum CodingKeys: String, CodingKey {
        case id = "id"
        case title = "title"
        case subtitle = "subtitle"
        case icon = "icon"
        case risk = "risk"
        case confirm = "confirm"
        case inputs = "inputs"
        case enabled = "enabled"
        case disabledReason = "disabled_reason"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        icon = try c.decodeIfPresent(SystemIcon.self, forKey: .icon)
        risk = try c.decodeIfPresent(ActionRisk.self, forKey: .risk) ?? .stateChanging
        confirm = try c.decodeIfPresent(Confirmation.self, forKey: .confirm)
        inputs = try c.decode([ActionInput].self, forKey: .inputs)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        disabledReason = try c.decodeIfPresent(String.self, forKey: .disabledReason)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(subtitle, forKey: .subtitle)
        try c.encode(icon, forKey: .icon)
        try c.encode(risk, forKey: .risk)
        try c.encode(confirm, forKey: .confirm)
        try c.encode(inputs, forKey: .inputs)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(disabledReason, forKey: .disabledReason)
    }
}

public struct Confirmation: Codable, Sendable, Equatable {
    public var title: String
    public var message: String
    public var confirmLabel: String

    public init(title: String, message: String, confirmLabel: String) {
        self.title = title
        self.message = message
        self.confirmLabel = confirmLabel
    }

    enum CodingKeys: String, CodingKey {
        case title = "title"
        case message = "message"
        case confirmLabel = "confirm_label"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        message = try c.decode(String.self, forKey: .message)
        confirmLabel = try c.decode(String.self, forKey: .confirmLabel)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(title, forKey: .title)
        try c.encode(message, forKey: .message)
        try c.encode(confirmLabel, forKey: .confirmLabel)
    }
}

public struct ActionChoiceOption: Codable, Sendable, Equatable {
    public var value: String
    public var label: String

    public init(value: String, label: String) {
        self.value = value
        self.label = label
    }

    enum CodingKeys: String, CodingKey {
        case value = "value"
        case label = "label"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        value = try c.decode(String.self, forKey: .value)
        label = try c.decode(String.self, forKey: .label)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(value, forKey: .value)
        try c.encode(label, forKey: .label)
    }
}

public struct ActionRequest: Codable, Sendable, Equatable {
    public var v: UInt32
    public var nowMs: Int64
    public var target: ActionTarget
    public var actionId: String
    public var inputs: [String:InputValue]
    public var confirmed: Bool
    public var invocationId: String?
    public var continuation: ActionContinuation?

    public init(v: UInt32 = 1, nowMs: Int64, target: ActionTarget, actionId: String, inputs: [String:InputValue], confirmed: Bool, invocationId: String? = nil, continuation: ActionContinuation? = nil) {
        self.v = v
        self.nowMs = nowMs
        self.target = target
        self.actionId = actionId
        self.inputs = inputs
        self.confirmed = confirmed
        self.invocationId = invocationId
        self.continuation = continuation
    }

    enum CodingKeys: String, CodingKey {
        case v = "v"
        case nowMs = "now_ms"
        case target = "target"
        case actionId = "action_id"
        case inputs = "inputs"
        case confirmed = "confirmed"
        case invocationId = "invocation_id"
        case continuation = "continuation"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decode(UInt32.self, forKey: .v)
        nowMs = try c.decode(Int64.self, forKey: .nowMs)
        target = try c.decode(ActionTarget.self, forKey: .target)
        actionId = try c.decode(String.self, forKey: .actionId)
        inputs = try c.decode([String:InputValue].self, forKey: .inputs)
        confirmed = try c.decode(Bool.self, forKey: .confirmed)
        invocationId = try c.decodeIfPresent(String.self, forKey: .invocationId)
        continuation = try c.decodeIfPresent(ActionContinuation.self, forKey: .continuation)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(v, forKey: .v)
        try c.encode(nowMs, forKey: .nowMs)
        try c.encode(target, forKey: .target)
        try c.encode(actionId, forKey: .actionId)
        try c.encode(inputs, forKey: .inputs)
        try c.encode(confirmed, forKey: .confirmed)
        try c.encode(invocationId, forKey: .invocationId)
        try c.encode(continuation, forKey: .continuation)
    }
}

public struct ActionResult: Codable, Sendable, Equatable {
    public var v: UInt32
    public var outcome: ActionOutcome
    public var message: String?
    public var effects: [ActionEffect]

    public init(v: UInt32 = 1, outcome: ActionOutcome, message: String? = nil, effects: [ActionEffect]) {
        self.v = v
        self.outcome = outcome
        self.message = message
        self.effects = effects
    }

    enum CodingKeys: String, CodingKey {
        case v = "v"
        case outcome = "outcome"
        case message = "message"
        case effects = "effects"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decode(UInt32.self, forKey: .v)
        outcome = try c.decode(ActionOutcome.self, forKey: .outcome)
        message = try c.decodeIfPresent(String.self, forKey: .message)
        effects = try c.decode([ActionEffect].self, forKey: .effects)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(v, forKey: .v)
        try c.encode(outcome, forKey: .outcome)
        try c.encode(message, forKey: .message)
        try c.encode(effects, forKey: .effects)
    }
}

public struct ItemFailure: Codable, Sendable, Equatable {
    public var id: String
    public var code: String

    public init(id: String, code: String) {
        self.id = id
        self.code = code
    }

    enum CodingKeys: String, CodingKey {
        case id = "id"
        case code = "code"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        code = try c.decode(String.self, forKey: .code)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(code, forKey: .code)
    }
}

public struct FileSelection: Codable, Sendable, Equatable {
    public var extensions: [String]
    public var mediaTypes: [String]
    public var maxBytes: UInt64

    public init(extensions: [String], mediaTypes: [String], maxBytes: UInt64) {
        self.extensions = extensions
        self.mediaTypes = mediaTypes
        self.maxBytes = maxBytes
    }

    enum CodingKeys: String, CodingKey {
        case extensions = "extensions"
        case mediaTypes = "media_types"
        case maxBytes = "max_bytes"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        extensions = try c.decode([String].self, forKey: .extensions)
        mediaTypes = try c.decode([String].self, forKey: .mediaTypes)
        maxBytes = try c.decode(UInt64.self, forKey: .maxBytes)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(extensions, forKey: .extensions)
        try c.encode(mediaTypes, forKey: .mediaTypes)
        try c.encode(maxBytes, forKey: .maxBytes)
    }
}

public struct ActionFile: Codable, Sendable, Equatable {
    public var handle: String
    public var sizeBytes: UInt64
    public var mediaType: String?

    public init(handle: String, sizeBytes: UInt64, mediaType: String? = nil) {
        self.handle = handle
        self.sizeBytes = sizeBytes
        self.mediaType = mediaType
    }

    enum CodingKeys: String, CodingKey {
        case handle = "handle"
        case sizeBytes = "size_bytes"
        case mediaType = "media_type"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        handle = try c.decode(String.self, forKey: .handle)
        sizeBytes = try c.decode(UInt64.self, forKey: .sizeBytes)
        mediaType = try c.decodeIfPresent(String.self, forKey: .mediaType)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(handle, forKey: .handle)
        try c.encode(sizeBytes, forKey: .sizeBytes)
        try c.encode(mediaType, forKey: .mediaType)
    }
}

public struct ActionContinuation: Codable, Sendable, Equatable {
    public var step: UInt32
    public var token: SecretValue
    public var result: HostStepResult

    public init(step: UInt32, token: SecretValue, result: HostStepResult) {
        self.step = step
        self.token = token
        self.result = result
    }

    enum CodingKeys: String, CodingKey {
        case step = "step"
        case token = "token"
        case result = "result"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        step = try c.decode(UInt32.self, forKey: .step)
        token = try c.decode(SecretValue.self, forKey: .token)
        result = try c.decode(HostStepResult.self, forKey: .result)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(step, forKey: .step)
        try c.encode(token, forKey: .token)
        try c.encode(result, forKey: .result)
    }
}

public struct ServerRequest: Codable, Sendable, Equatable {
    public var url: SecretValue
    public var headers: [String:SecretValue]

    public init(url: SecretValue, headers: [String:SecretValue]) {
        self.url = url
        self.headers = headers
    }

    enum CodingKeys: String, CodingKey {
        case url = "url"
        case headers = "headers"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decode(SecretValue.self, forKey: .url)
        headers = try c.decode([String:SecretValue].self, forKey: .headers)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(url, forKey: .url)
        try c.encode(headers, forKey: .headers)
    }
}

public struct MultipartField: Codable, Sendable, Equatable {
    public var name: String
    public var value: SecretValue

    public init(name: String, value: SecretValue) {
        self.name = name
        self.value = value
    }

    enum CodingKeys: String, CodingKey {
        case name = "name"
        case value = "value"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        value = try c.decode(SecretValue.self, forKey: .value)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(value, forKey: .value)
    }
}

public struct MultipartFile: Codable, Sendable, Equatable {
    public var name: String
    public var fileHandle: String
    public var filename: String
    public var mediaType: String

    public init(name: String, fileHandle: String, filename: String, mediaType: String) {
        self.name = name
        self.fileHandle = fileHandle
        self.filename = filename
        self.mediaType = mediaType
    }

    enum CodingKeys: String, CodingKey {
        case name = "name"
        case fileHandle = "file_handle"
        case filename = "filename"
        case mediaType = "media_type"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        fileHandle = try c.decode(String.self, forKey: .fileHandle)
        filename = try c.decode(String.self, forKey: .filename)
        mediaType = try c.decode(String.self, forKey: .mediaType)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(fileHandle, forKey: .fileHandle)
        try c.encode(filename, forKey: .filename)
        try c.encode(mediaType, forKey: .mediaType)
    }
}

public struct HttpReceipt: Codable, Sendable, Equatable {
    public var status: UInt16
    public var contentType: String?
    public var bodyUtf8: SecretValue

    public init(status: UInt16, contentType: String? = nil, bodyUtf8: SecretValue) {
        self.status = status
        self.contentType = contentType
        self.bodyUtf8 = bodyUtf8
    }

    enum CodingKeys: String, CodingKey {
        case status = "status"
        case contentType = "content_type"
        case bodyUtf8 = "body_utf8"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decode(UInt16.self, forKey: .status)
        contentType = try c.decodeIfPresent(String.self, forKey: .contentType)
        bodyUtf8 = try c.decode(SecretValue.self, forKey: .bodyUtf8)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(status, forKey: .status)
        try c.encode(contentType, forKey: .contentType)
        try c.encode(bodyUtf8, forKey: .bodyUtf8)
    }
}

public struct OAuthRequest: Codable, Sendable, Equatable {
    public var authorizationUrl: SecretValue
    public var callback: CallbackTarget
    public var expectedState: SecretValue?

    public init(authorizationUrl: SecretValue, callback: CallbackTarget, expectedState: SecretValue? = nil) {
        self.authorizationUrl = authorizationUrl
        self.callback = callback
        self.expectedState = expectedState
    }

    enum CodingKeys: String, CodingKey {
        case authorizationUrl = "authorization_url"
        case callback = "callback"
        case expectedState = "expected_state"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        authorizationUrl = try c.decode(SecretValue.self, forKey: .authorizationUrl)
        callback = try c.decode(CallbackTarget.self, forKey: .callback)
        expectedState = try c.decodeIfPresent(SecretValue.self, forKey: .expectedState)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(authorizationUrl, forKey: .authorizationUrl)
        try c.encode(callback, forKey: .callback)
        try c.encode(expectedState, forKey: .expectedState)
    }
}

