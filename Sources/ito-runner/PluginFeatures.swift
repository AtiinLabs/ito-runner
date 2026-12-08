import Foundation

/// The optional capabilities a plugin declares with its static `ito_features() -> i32` export,
/// one bit each. A plugin without the export, or whose export is not a constant, has none.
///
/// A plugin that exports a function is not thereby capable of it: an SDK-built plugin exports every
/// function and answers the ones it doesn't implement with Unsupported. A host calls a feature's
/// exports only when its bit is set.
public struct PluginFeatures: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) { self.rawValue = rawValue }

    /// `get_sync_info_v1` and `sync_push_v1`: the host can tell the plugin about local changes.
    public static let syncPush = PluginFeatures(rawValue: 1 << 0)
    /// `sync_pull_v1`, and `sync_categories_v1` when the sync info declares remote categories.
    public static let syncPull = PluginFeatures(rawValue: 1 << 1)
    /// `get_actions_v1` and `run_action_v1`.
    public static let actions = PluginFeatures(rawValue: 1 << 2)
    /// `get_management_v1` and `get_page_v1`.
    public static let pages = PluginFeatures(rawValue: 1 << 3)
    /// `get_site_declaration_v1`: the plugin's site is an address the user configures.
    public static let userOrigin = PluginFeatures(rawValue: 1 << 4)
    /// Actions may declare secret, multi-select and file inputs.
    public static let actionInputs = PluginFeatures(rawValue: 1 << 5)
    /// `run_action_v1` may suspend with `needs_host_step` and resume from a continuation.
    public static let actionHostSteps = PluginFeatures(rawValue: 1 << 6)
    /// `CategoriesChanged` pushes carry `managed_remote_ids` and remove only managed categories.
    public static let syncCategoriesScoped = PluginFeatures(rawValue: 1 << 7)

    /// Every feature this runner knows. Other bits are ignored by hosts and kept in `rawValue`.
    public static let known: PluginFeatures = [
        .syncPush, .syncPull, .actions, .pages, .userOrigin, .actionInputs, .actionHostSteps, .syncCategoriesScoped
    ]

    /// The manifest names of the known features in this set, in bit order.
    public var names: [String] {
        Self.namedFeatures.filter { contains($0.feature) }.map(\.name)
    }

    /// The features `names` lists. A name this runner doesn't know is ignored.
    public init(names: [String]) {
        self = Self.namedFeatures.reduce(into: []) { result, entry in
            if names.contains(entry.name) { result.insert(entry.feature) }
        }
    }

    /// This set without bits this runner doesn't know.
    public var knownOnly: PluginFeatures { intersection(.known) }

    private static let namedFeatures: [(feature: PluginFeatures, name: String)] = [
        (.syncPush, "sync_push"), (.syncPull, "sync_pull"), (.actions, "actions"),
        (.pages, "pages"), (.userOrigin, "user_origin"), (.actionInputs, "action_inputs"),
        (.actionHostSteps, "action_host_steps"), (.syncCategoriesScoped, "sync_categories_scoped")
    ]
}
