import Foundation

extension EnvelopeValidation {
    static func entry(_ value: EntryRef) throws {
        try identifier(value.key)
        guard value.kind != .unknown else { throw EnvelopeViolation.invalidValue }
    }

    static func chapter(_ value: ChapterRef) throws {
        try identifier(value.key)
        if let number = value.number, !number.isFinite { throw EnvelopeViolation.invalidValue }
    }

    static func optionalID(_ value: String?) throws {
        if let value { try identifier(value) }
    }

    static func categories(_ values: inout [RemoteCategory]) throws {
        try count(values.count, EnvelopeLimits.categories)
        try unique(values.map(\.id))
        for index in values.indices {
            try identifier(values[index].id)
            values[index].name = truncated(values[index].name, to: 120)
        }
    }

    static func target(_ value: ActionTarget) throws {
        switch value {
        case .source: break
        case .entry(let ref): try entry(ref)
        case .chapter(let ref, let unit): try entry(ref); try chapter(unit)
        case .chapters(let ref, let units):
            try entry(ref); try count(units.count, 200); try unique(units.map(\.key))
            for unit in units { try chapter(unit) }
        case .page(let id, let params): try identifier(id); try parameters(params)
        case .row(let pageID, let rowID, let params):
            try identifier(pageID); try identifier(rowID); try parameters(params)
        case .unknown: throw EnvelopeViolation.invalidValue
        }
    }

    public static func request(_ value: SyncPushRequest) throws {
        try version(value.v); try entry(value.entry)
        try count(value.events.count, EnvelopeLimits.events); try unique(value.events.map(\.id))
        for envelope in value.events {
            switch envelope.event {
            case .libraryAdded, .libraryRemoved: break
            case .categoriesChanged(let values, let managed):
                try count(values.count, EnvelopeLimits.categories)
                try unique(values.map(\.itoName))
                for category in values { try identifier(category.itoName); try optionalID(category.remoteId) }
                // Scoped pushes: every mapped desired id must be one the host manages (D ⊆ M).
                if let managed {
                    try count(managed.count, EnvelopeLimits.categories); try unique(managed)
                    for id in managed { try identifier(id) }
                    let domain = Set(managed)
                    guard values.compactMap(\.remoteId).allSatisfy(domain.contains) else {
                        throw EnvelopeViolation.unexpectedID
                    }
                }
            case .chapterRead(let unit, _, _, let origin):
                try chapter(unit)
                guard origin != .unknown else { throw EnvelopeViolation.invalidValue }
            case .pageProgress(let unit, let page, let total, _):
                try chapter(unit)
                guard value.entry.kind == .manga, total.map({ page <= $0 }) ?? true else {
                    throw EnvelopeViolation.invalidValue
                }
            case .bookmark(let unit, _, _): try chapter(unit)
            case .unknown: throw EnvelopeViolation.invalidValue
            }
        }
    }

    public static func request(_ value: SyncPullRequest) throws {
        try version(value.v)
        guard (1...200).contains(value.limit), value.scope != .unknown,
              !value.topics.contains(.unknown) else { throw EnvelopeViolation.invalidValue }
        if value.scope == .entry {
            guard let ref = value.entry else { throw EnvelopeViolation.invalidValue }
            try entry(ref)
        } else if let ref = value.entry { try entry(ref) }
        try count(value.topics.count, 5); try unique(value.topics)
        try optionalID(value.cursor); try optionalID(value.watermark)
    }

    public static func request(_ value: ActionsQuery) throws {
        try version(value.v); try target(value.target)
        if let ids = value.categoryIds {
            try count(ids.count, EnvelopeLimits.categories); try unique(ids)
            for id in ids { try identifier(id) }
        }
    }

    public static func request(_ value: ActionRequest) throws {
        try version(value.v); try target(value.target); try identifier(value.actionId)
        try optionalID(value.invocationId)
        try count(value.inputs.count, EnvelopeLimits.inputs)
        if let continuation = value.continuation {
            // A resumed invocation carries only the step result; inputs are never resubmitted.
            guard value.invocationId != nil, value.inputs.isEmpty else { throw EnvelopeViolation.invalidValue }
            try self.continuation(continuation)
        }
        for (key, input) in value.inputs {
            try identifier(key)
            switch input {
            case .text(let value): guard value.utf8.count <= 256 else { throw EnvelopeViolation.invalidValue }
            case .choice(let value): try identifier(value)
            case .toggle: break
            case .number(let value): guard value.isFinite else { throw EnvelopeViolation.invalidValue }
            case .secret(let value): try secret(value, maximum: EnvelopeLimits.secretBytes, allowEmpty: true)
            case .multiSelect(let values):
                // `[]` is an explicit empty selection.
                try count(values.count, EnvelopeLimits.actionOptions); try unique(values)
                for item in values { try identifier(item) }
            case .file(let file): try actionFile(file)
            case .unknown: throw EnvelopeViolation.unsupported
            }
        }
    }

    public static func request(_ value: PageRequest) throws {
        try version(value.v); try identifier(value.pageId)
        try parameters(value.params); try parameters(value.filters); try optionalID(value.cursor)
        guard (1...100).contains(value.limit), value.query.map({ $0.utf8.count <= 256 }) ?? true else {
            throw EnvelopeViolation.invalidValue
        }
    }

    /// Account controls a declaration names: unique, bounded control ids. The app checks that they
    /// exist and that the label control is ordinary non-secret text.
    private static func accountSettings(_ ids: [String], label: String?) throws {
        try count(ids.count, EnvelopeLimits.accountSettings); try unique(ids)
        for id in ids { try identifier(id) }
        try optionalID(label)
    }

    /// Unknown uses are dropped and counted; an unknown HTTP policy reads as `never`, which is
    /// stricter than anything the plugin may ask for.
    private static func originUses(_ uses: inout [OriginUse], http: inout HttpPolicy) throws -> Int {
        let ignored = uses.filter { $0 == .unknown }.count
        uses.removeAll { $0 == .unknown }
        try count(uses.count, 6); try unique(uses)
        if http == .unknown { http = .never }
        return ignored
    }

    /// At most one origin. A declaration naming both is ambiguous and rejected whole: a host must
    /// never choose between an editable server and the manifest's fixed one.
    static func normalize(_ value: inout SiteDeclaration) throws -> Int {
        try version(value.v)
        guard value.userOrigin == nil || value.manifestOrigin == nil else { throw EnvelopeViolation.invalidValue }
        var ignored = 0
        if var origin = value.userOrigin {
            try identifier(origin.settingId)
            origin.label = origin.label.map { truncated($0, to: 120) }
            try accountSettings(origin.accountSettingIds, label: origin.accountLabelSettingId)
            ignored += try originUses(&origin.uses, http: &origin.http)
            value.userOrigin = origin
        }
        if var origin = value.manifestOrigin {
            origin.label = origin.label.map { truncated($0, to: 120) }
            try accountSettings(origin.accountSettingIds, label: origin.accountLabelSettingId)
            ignored += try originUses(&origin.uses, http: &origin.http)
            value.manifestOrigin = origin
        }
        return ignored
    }

    /// A path below the approved server's base: empty for its home, otherwise slash-separated
    /// segments of ASCII unreserved characters with at most one trailing slash. Nothing is decoded
    /// or repaired; anything else rejects the whole page.
    static func serverRelativePath(_ value: String) throws {
        guard value.utf8.count <= 2048 else { throw EnvelopeViolation.unsafeURL }
        guard !value.isEmpty else { return }
        var segments = value.split(separator: "/", omittingEmptySubsequences: false)
        if segments.count > 1, segments.last?.isEmpty == true { segments.removeLast() }
        for segment in segments {
            guard !segment.isEmpty, segment != ".", segment != "..",
                  segment.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                      || "-._~".utf8.contains($0) }) else { throw EnvelopeViolation.unsafeURL }
        }
    }

    static func normalize(_ value: inout SyncInfo) throws -> Int {
        try version(value.v)
        let ignored = value.pushTopics.filter { $0 == .unknown }.count
            + value.pullTopics.filter { $0 == .unknown }.count
            + value.pullScopes.filter { $0 == .unknown }.count + value.kinds.filter { $0 == .unknown }.count
        value.pushTopics.removeAll { $0 == .unknown }; value.pullTopics.removeAll { $0 == .unknown }
        value.pullScopes.removeAll { $0 == .unknown }; value.kinds.removeAll { $0 == .unknown }
        try count(value.pushTopics.count, 5); try count(value.pullTopics.count, 5)
        try count(value.pullScopes.count, 2); try count(value.kinds.count, 3)
        try unique(value.pushTopics); try unique(value.pullTopics); try unique(value.pullScopes); try unique(value.kinds)
        if let maximum = value.maxEventsPerPush { value.maxEventsPerPush = max(1, min(64, maximum)) }
        return ignored
    }

    static func normalize(_ value: inout SyncPushResponse, request: SyncPushRequest) throws -> Int {
        try version(value.v); try count(value.results.count, 64); try unique(value.results.map(\.id))
        let expected = Set(request.events.map(\.id))
        guard value.results.allSatisfy({ expected.contains($0.id) }) else { throw EnvelopeViolation.unexpectedID }
        var ignored = 0
        for index in value.results.indices {
            try code(value.results[index].code)
            if value.results[index].outcome == .unknown {
                ignored += 1
                value.results[index].outcome = .error
                value.results[index].category = .other
                value.results[index].code = nil
            }
            if value.results[index].outcome == .error, value.results[index].category == nil
                || value.results[index].category == .unknown { value.results[index].category = .other }
        }
        let received = Set(value.results.map(\.id))
        for event in request.events where !received.contains(event.id) {
            value.results.append(SyncEventResult(id: event.id, outcome: .error, category: .other))
        }
        return ignored
    }

    static func normalize(_ value: inout SyncPullResponse, request: SyncPullRequest) throws -> Int {
        try version(value.v); try count(value.entries.count, min(200, Int(request.limit)))
        try optionalID(value.nextCursor); try optionalID(value.watermark)
        let ignored = value.entries.filter { $0.entry.kind == .unknown }.count
        value.entries.removeAll { $0.entry.kind == .unknown }
        try unique(value.entries.map { "\($0.entry.kind):\($0.entry.key)" })
        for index in value.entries.indices {
            try entry(value.entries[index].entry)
            if request.scope == .entry, value.entries[index].entry != request.entry { throw EnvelopeViolation.unexpectedID }
            try count(value.entries[index].chapters.count, EnvelopeLimits.chapters)
            try unique(value.entries[index].chapters.map(\.key))
            for unit in value.entries[index].chapters {
                try chapter(ChapterRef(key: unit.key, number: unit.number))
                if let page = unit.lastPage, let total = unit.pageCount, page > total { throw EnvelopeViolation.invalidValue }
            }
            if let ids = value.entries[index].categoryIds {
                try count(ids.count, 256); try unique(ids)
                for id in ids { try identifier(id) }
            }
            if var stub = value.entries[index].stub {
                stub.title = truncated(stub.title, to: 120)
                if let cover = stub.cover { try locator(cover) }
                value.entries[index].stub = stub
            }
        }
        if var values = value.categories { try categories(&values); value.categories = values }
        return ignored
    }

    static func normalize(_ value: inout SyncCategoriesResponse) throws -> Int {
        try version(value.v); try categories(&value.categories); return 0
    }

    static func choices(_ values: inout [ActionChoiceOption], maximum: Int = EnvelopeLimits.options) throws {
        try count(values.count, maximum); try unique(values.map(\.value))
        for index in values.indices {
            try identifier(values[index].value)
            values[index].label = truncated(values[index].label, to: 120)
        }
    }

    static func actions(_ values: inout [ActionDescriptor]) throws -> Int {
        try count(values.count, 12); try unique(values.map(\.id))
        for value in values { try count(value.inputs.count, 8) }
        // An input this host cannot render, or a credential of an unknown kind, would make it
        // submit an incomplete request: the whole response is rejected, as the SDK does.
        for value in values {
            for input in value.inputs {
                if input == .unknown { throw EnvelopeViolation.unsupported }
                if case .secret(_, _, .unknown, _) = input { throw EnvelopeViolation.unsupported }
            }
        }
        // An unknown risk cannot be confirmed truthfully, so that action alone is not offered.
        let ignored = values.filter { $0.risk == .unknown }.count
        values.removeAll { $0.risk == .unknown }
        for index in values.indices {
            try identifier(values[index].id)
            values[index].title = truncated(values[index].title, to: 120)
            values[index].subtitle = values[index].subtitle.map { truncated($0, to: 240) }
            values[index].disabledReason = values[index].disabledReason.map { truncated($0, to: 240) }
            if var confirmation = values[index].confirm {
                confirmation.title = truncated(confirmation.title, to: 120)
                confirmation.message = truncated(confirmation.message, to: 240)
                confirmation.confirmLabel = truncated(confirmation.confirmLabel, to: 120)
                values[index].confirm = confirmation
            }
            try count(values[index].inputs.count, 8)
            var ids = Set<String>()
            for inputIndex in values[index].inputs.indices {
                var input = values[index].inputs[inputIndex]
                let id: String
                switch input {
                case .text(let key, let title, let placeholder):
                    id = key
                    input = .text(id: key, title: truncated(title, to: 120), placeholder: placeholder.map { truncated($0, to: 240) })
                case .toggle(let key, let title, let defaultValue):
                    id = key; input = .toggle(id: key, title: truncated(title, to: 120), defaultValue: defaultValue)
                case .choice(let key, let title, var options, let defaultValue):
                    id = key; try choices(&options, maximum: EnvelopeLimits.actionOptions)
                    guard defaultValue.map({ selected in options.contains { $0.value == selected } }) ?? true else { throw EnvelopeViolation.invalidValue }
                    input = .choice(id: key, title: truncated(title, to: 120), options: options, defaultValue: defaultValue)
                case .multiSelect(let key, let title, var options, let defaults):
                    id = key; try choices(&options, maximum: EnvelopeLimits.actionOptions)
                    try unique(defaults)
                    let members = Set(options.map(\.value))
                    guard defaults.allSatisfy(members.contains) else { throw EnvelopeViolation.invalidValue }
                    input = .multiSelect(id: key, title: truncated(title, to: 120), options: options, defaultValue: defaults)
                case .secret(let key, let title, let kind, let required):
                    id = key; input = .secret(id: key, title: truncated(title, to: 120), kind: kind, required: required)
                case .file(let key, let title, var selection):
                    id = key; try fileSelection(&selection)
                    input = .file(id: key, title: truncated(title, to: 120), selection: selection)
                case .number(let key, let title, let minimum, let maximum, let step, let defaultValue):
                    id = key
                    guard [minimum, maximum, step, defaultValue].compactMap({ $0 }).allSatisfy(\.isFinite),
                          step.map({ $0 > 0 }) ?? true,
                          minimum.flatMap({ min in maximum.map { min <= $0 } }) ?? true,
                          defaultValue.flatMap({ val in minimum.map { val >= $0 } }) ?? true,
                          defaultValue.flatMap({ val in maximum.map { val <= $0 } }) ?? true else { throw EnvelopeViolation.invalidValue }
                    input = .number(id: key, title: truncated(title, to: 120), min: minimum, max: maximum, step: step, defaultValue: defaultValue)
                case .unknown:
                    throw EnvelopeViolation.unsupported
                }
                try identifier(id)
                guard ids.insert(id).inserted else { throw EnvelopeViolation.duplicateID }
                values[index].inputs[inputIndex] = input
            }
        }
        return ignored
    }

    static func normalize(_ value: inout ActionsResponse) throws -> Int {
        try version(value.v); return try actions(&value.actions)
    }

    static func normalize(_ value: inout ActionResult) throws -> Int {
        try version(value.v)
        value.message = value.message.map { truncated($0, to: 240) }
        var ignored = value.outcome == .unknown ? 1 : 0
        switch value.outcome {
        case .partial(_, let failed, let failures):
            try count(failures.count, 200); try unique(failures.map(\.id))
            guard failures.count <= Int(failed) else { throw EnvelopeViolation.invalidValue }
            for failure in failures { try identifier(failure.id); try code(failure.code) }
        case .needsHostStep(let token, var step):
            // A suspension, not success: the host runs the step, then resumes the invocation.
            try secret(token, maximum: EnvelopeLimits.tokenBytes)
            try hostStep(&step)
            value.outcome = .needsHostStep(token: token, step: step)
            // Effects belong to a finished invocation; a suspended one reports none.
            guard value.effects.isEmpty else { throw EnvelopeViolation.invalidValue }
        default: break
        }
        try count(value.effects.count, 64)
        ignored += value.effects.filter { $0 == .unknown }.count
        value.effects.removeAll { $0 == .unknown }
        for index in value.effects.indices {
            switch value.effects[index] {
            case .reloadPage(let pageID): try identifier(pageID)
            case .openPage(let pageID, let params): try identifier(pageID); try parameters(params)
            case .pullSync(var topics):
                ignored += topics.filter { $0 == .unknown }.count
                topics.removeAll { $0 == .unknown }; try count(topics.count, 5); try unique(topics)
                value.effects[index] = .pullSync(topics: topics)
            default: break
            }
        }
        return ignored
    }

    static func badge(_ value: inout Badge) { value.text = truncated(value.text, to: 24) }

    static func locator(_ value: String) throws {
        guard !value.isEmpty, value.utf8.count <= 2048,
              !value.contains(":"), !value.hasPrefix("//"),
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw EnvelopeViolation.unsafeURL }
    }

    static func normalize(_ value: inout ManagementIndex) throws -> Int {
        try version(value.v); try count(value.entries.count, 200); try unique(value.entries.map(\.id))
        for index in value.entries.indices {
            try identifier(value.entries[index].id)
            value.entries[index].title = truncated(value.entries[index].title, to: 120)
            value.entries[index].subtitle = value.entries[index].subtitle.map { truncated($0, to: 240) }
            if var item = value.entries[index].badge { badge(&item); value.entries[index].badge = item }
        }
        return 0
    }

    static func normalize(_ value: inout ManagementPage, request: PageRequest) throws -> Int {
        try version(value.v); try count(value.sections.count, 16); try unique(value.sections.map(\.id))
        try count(value.sections.reduce(0) { $0 + $1.rows.count }, min(200, Int(request.limit)))
        try optionalID(value.nextCursor)
        value.title = truncated(value.title, to: 120)
        value.subtitle = value.subtitle.map { truncated($0, to: 240) }
        value.footer = value.footer.map { truncated($0, to: 240) }
        if var empty = value.empty {
            empty.title = truncated(empty.title, to: 120); empty.message = empty.message.map { truncated($0, to: 240) }
            value.empty = empty
        }
        if var search = value.search { search.placeholder = truncated(search.placeholder, to: 120); value.search = search }
        if case .poll(let interval) = value.refresh { value.refresh = .poll(intervalS: max(2, min(300, interval))) }
        var ignored = try actions(&value.actions)
        try count(value.filters.count, 16)
        var filterIDs = Set<String>()
        for index in value.filters.indices {
            if case .choice(let id, let title, var options, let selected) = value.filters[index] {
                try identifier(id); try choices(&options)
                guard filterIDs.insert(id).inserted else { throw EnvelopeViolation.duplicateID }
                if let selected, !options.contains(where: { $0.value == selected }) { throw EnvelopeViolation.invalidValue }
                value.filters[index] = .choice(id: id, title: truncated(title, to: 120), options: options, selected: selected)
            }
        }
        ignored += value.filters.filter { $0 == .unknown }.count
        value.filters.removeAll { $0 == .unknown }
        var rowIDs = Set<String>()
        for sectionIndex in value.sections.indices {
            try identifier(value.sections[sectionIndex].id)
            value.sections[sectionIndex].title = value.sections[sectionIndex].title.map { truncated($0, to: 120) }
            value.sections[sectionIndex].footer = value.sections[sectionIndex].footer.map { truncated($0, to: 240) }
            ignored += try actions(&value.sections[sectionIndex].actions)
            for rowIndex in value.sections[sectionIndex].rows.indices {
                var row = value.sections[sectionIndex].rows[rowIndex]
                try identifier(row.id)
                guard rowIDs.insert(row.id).inserted else { throw EnvelopeViolation.duplicateID }
                row.title = truncated(row.title, to: 120); row.subtitle = row.subtitle.map { truncated($0, to: 240) }
                row.detail = row.detail.map { truncated($0, to: 240) }
                try count(row.badges.count, 4)
                for index in row.badges.indices { badge(&row.badges[index]) }
                if var progress = row.progress {
                    guard progress.value.map({ $0.isFinite && (0...1).contains($0) }) ?? true else { throw EnvelopeViolation.invalidValue }
                    progress.label = progress.label.map { truncated($0, to: 240) }; row.progress = progress
                }
                if case .locator(let image) = row.image { try locator(image) }
                if let primary = row.primaryAction, !row.actions.contains(where: { $0.id == primary }) { throw EnvelopeViolation.unexpectedID }
                if case .toggle(_, let actionID) = row.accessory, !row.actions.contains(where: { $0.id == actionID }) { throw EnvelopeViolation.unexpectedID }
                ignored += try actions(&row.actions)
                if let primary = row.primaryAction, !row.actions.contains(where: { $0.id == primary }) { row.primaryAction = nil }
                if case .toggle(_, let actionID) = row.accessory, !row.actions.contains(where: { $0.id == actionID }) { row.accessory = .none }
                if let navigation = row.navigation {
                    switch navigation {
                    case .page(let id, let params): try identifier(id); try parameters(params)
                    case .entry(let ref):
                        if ref.kind == .unknown { ignored += 1; row.navigation = nil } else { try entry(ref) }
                    case .externalLink(let url): try externalURL(url)
                    case .serverLink(let path): try serverRelativePath(path)
                    case .unknown: ignored += 1; row.navigation = nil
                    }
                }
                if row.image == .unknown { ignored += 1; row.image = nil }
                value.sections[sectionIndex].rows[rowIndex] = row
            }
        }
        return ignored
    }
}
