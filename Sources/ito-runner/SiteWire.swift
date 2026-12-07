import Foundation

/// Additive Ito 1.9 wire types. Unknown tags read as `unknown`; unknown fields are ignored.
public enum HttpPolicy: Codable, Sendable, Hashable {
    case never
    case privateNetworkOnly
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "never": self = .never
        case "private_network_only": self = .privateNetworkOnly
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .never:
            try c.encode("never", forKey: .type)
        case .privateNetworkOnly:
            try c.encode("private_network_only", forKey: .type)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public enum OriginUse: Codable, Sendable, Hashable {
    case sync
    case pages
    case actions
    case images
    case linkHandling
    case signIn
    case unknown

    enum CodingKeys: String, CodingKey {
        case type
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "sync": self = .sync
        case "pages": self = .pages
        case "actions": self = .actions
        case "images": self = .images
        case "link_handling": self = .linkHandling
        case "sign_in": self = .signIn
        default: self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .sync:
            try c.encode("sync", forKey: .type)
        case .pages:
            try c.encode("pages", forKey: .type)
        case .actions:
            try c.encode("actions", forKey: .type)
        case .images:
            try c.encode("images", forKey: .type)
        case .linkHandling:
            try c.encode("link_handling", forKey: .type)
        case .signIn:
            try c.encode("sign_in", forKey: .type)
        case .unknown: try c.encode("unknown", forKey: .type)
        }
    }
}

public struct SiteDeclaration: Codable, Sendable, Equatable {
    public var v: UInt32
    public var userOrigin: UserOrigin?
    public var manifestOrigin: ManifestOrigin?

    public init(v: UInt32 = 1, userOrigin: UserOrigin? = nil, manifestOrigin: ManifestOrigin? = nil) {
        self.v = v
        self.userOrigin = userOrigin
        self.manifestOrigin = manifestOrigin
    }

    enum CodingKeys: String, CodingKey {
        case v = "v"
        case userOrigin = "user_origin"
        case manifestOrigin = "manifest_origin"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decode(UInt32.self, forKey: .v)
        userOrigin = try c.decodeIfPresent(UserOrigin.self, forKey: .userOrigin)
        manifestOrigin = try c.decodeIfPresent(ManifestOrigin.self, forKey: .manifestOrigin)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(v, forKey: .v)
        try c.encode(userOrigin, forKey: .userOrigin)
        try c.encode(manifestOrigin, forKey: .manifestOrigin)
    }
}

public struct ManifestOrigin: Codable, Sendable, Equatable {
    public var label: String?
    public var http: HttpPolicy
    public var uses: [OriginUse]
    public var accountSettingIds: [String]
    public var accountLabelSettingId: String?

    public init(label: String? = nil, http: HttpPolicy, uses: [OriginUse], accountSettingIds: [String] = [], accountLabelSettingId: String? = nil) {
        self.label = label
        self.http = http
        self.uses = uses
        self.accountSettingIds = accountSettingIds
        self.accountLabelSettingId = accountLabelSettingId
    }

    enum CodingKeys: String, CodingKey {
        case label = "label"
        case http = "http"
        case uses = "uses"
        case accountSettingIds = "account_setting_ids"
        case accountLabelSettingId = "account_label_setting_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        http = try c.decode(HttpPolicy.self, forKey: .http)
        uses = try c.decode([OriginUse].self, forKey: .uses)
        accountSettingIds = try c.decodeIfPresent([String].self, forKey: .accountSettingIds) ?? []
        accountLabelSettingId = try c.decodeIfPresent(String.self, forKey: .accountLabelSettingId)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(label, forKey: .label)
        try c.encode(http, forKey: .http)
        try c.encode(uses, forKey: .uses)
        try c.encode(accountSettingIds, forKey: .accountSettingIds)
        try c.encode(accountLabelSettingId, forKey: .accountLabelSettingId)
    }
}

public struct UserOrigin: Codable, Sendable, Equatable {
    public var settingId: String
    public var label: String?
    public var http: HttpPolicy
    public var uses: [OriginUse]
    public var accountSettingIds: [String]
    public var accountLabelSettingId: String?

    public init(settingId: String, label: String? = nil, http: HttpPolicy, uses: [OriginUse], accountSettingIds: [String] = [], accountLabelSettingId: String? = nil) {
        self.settingId = settingId
        self.label = label
        self.http = http
        self.uses = uses
        self.accountSettingIds = accountSettingIds
        self.accountLabelSettingId = accountLabelSettingId
    }

    enum CodingKeys: String, CodingKey {
        case settingId = "setting_id"
        case label = "label"
        case http = "http"
        case uses = "uses"
        case accountSettingIds = "account_setting_ids"
        case accountLabelSettingId = "account_label_setting_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        settingId = try c.decode(String.self, forKey: .settingId)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        http = try c.decode(HttpPolicy.self, forKey: .http)
        uses = try c.decode([OriginUse].self, forKey: .uses)
        accountSettingIds = try c.decodeIfPresent([String].self, forKey: .accountSettingIds) ?? []
        accountLabelSettingId = try c.decodeIfPresent(String.self, forKey: .accountLabelSettingId)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(settingId, forKey: .settingId)
        try c.encode(label, forKey: .label)
        try c.encode(http, forKey: .http)
        try c.encode(uses, forKey: .uses)
        try c.encode(accountSettingIds, forKey: .accountSettingIds)
        try c.encode(accountLabelSettingId, forKey: .accountLabelSettingId)
    }
}

