import Foundation

/// Structural checks of action continuations and native host steps. The runner does not know the
/// configured server: checking a URL against the canonical server origin and base path, and every
/// redirect against it, is the host's job before it presents or dispatches a step.
extension EnvelopeValidation {
    /// Headers a plugin may not set: framing, routing and connection control belong to the host's
    /// transport, and cookies to its scoped cookie store.
    static let forbiddenHeaders: Set<String> = [
        "host", "content-length", "content-type", "transfer-encoding", "connection", "upgrade",
        "te", "trailer", "expect", "keep-alive", "cookie", "proxy-authorization", "proxy-connection"
    ]

    static func secret(_ value: SecretValue, maximum: Int, allowEmpty: Bool = false) throws {
        let count = value.exposeSecret().utf8.count
        guard count <= maximum, allowEmpty || count > 0 else { throw EnvelopeViolation.invalidValue }
    }

    private static func isTokenCharacter(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
            || "!#$%&'*+-.^_`|~".utf8.contains(byte)
    }

    static func hasControlCharacters(_ value: String) -> Bool {
        value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// An absolute http(s) URL without userinfo or fragment. Its authority is checked by the host.
    static func transferURL(_ value: SecretValue) throws {
        let text = value.exposeSecret()
        guard !text.isEmpty, text.utf8.count <= EnvelopeLimits.transferURLBytes, !hasControlCharacters(text),
              let url = URLComponents(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.fragment == nil else { throw EnvelopeViolation.unsafeURL }
    }

    static func serverRequest(_ value: ServerRequest) throws {
        try transferURL(value.url)
        var total = 0
        for (name, header) in value.headers {
            let text = header.exposeSecret()
            guard !name.isEmpty, name.utf8.allSatisfy(isTokenCharacter),
                  !forbiddenHeaders.contains(name.lowercased()), !name.lowercased().hasPrefix("proxy-"),
                  !text.utf8.contains(where: { $0 == 0 || $0 == 10 || $0 == 13 }) else {
                throw EnvelopeViolation.invalidValue
            }
            total += name.utf8.count + text.utf8.count
        }
        try unique(value.headers.keys.map { $0.lowercased() })
        guard total <= EnvelopeLimits.headerBytes else { throw EnvelopeViolation.count }
    }

    /// A file name the host may create or present: one path component, never hidden or relative.
    static func basename(_ value: String) throws {
        guard !value.isEmpty, value.utf8.count <= 255, !value.hasPrefix("."), !hasControlCharacters(value),
              !value.contains(where: { "/\\:".contains($0) }) else { throw EnvelopeViolation.invalidValue }
    }

    static func mediaType(_ value: String, allowWildcardSubtype: Bool = false) throws {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        guard value.utf8.count <= 255, parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
              parts[0].utf8.allSatisfy(isTokenCharacter), parts[0] != "*",
              (allowWildcardSubtype && parts[1] == "*") || (parts[1] != "*" && parts[1].utf8.allSatisfy(isTokenCharacter))
        else { throw EnvelopeViolation.invalidValue }
    }

    /// Bare extensions and media types; a request above the host ceiling is lowered to it.
    static func fileSelection(_ value: inout FileSelection) throws {
        try count(value.extensions.count, 32); try count(value.mediaTypes.count, 32)
        try unique(value.extensions.map { $0.lowercased() }); try unique(value.mediaTypes.map { $0.lowercased() })
        for item in value.extensions {
            guard (1...16).contains(item.utf8.count),
                  item.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) })
            else { throw EnvelopeViolation.invalidValue }
        }
        for item in value.mediaTypes { try mediaType(item, allowWildcardSubtype: true) }
        guard value.maxBytes > 0 else { throw EnvelopeViolation.invalidValue }
        value.maxBytes = min(value.maxBytes, EnvelopeLimits.fileBytes)
    }

    static func actionFile(_ value: ActionFile) throws {
        try identifier(value.handle)
        guard value.sizeBytes <= EnvelopeLimits.fileBytes else { throw EnvelopeViolation.invalidValue }
        if let type = value.mediaType { try mediaType(type) }
    }

    static func httpStatus(_ value: UInt16) throws {
        guard (100...599).contains(value) else { throw EnvelopeViolation.invalidValue }
    }

    static func callback(_ value: CallbackTarget) throws {
        switch value {
        case .https(let origin, let path):
            guard let url = URLComponents(string: origin), url.scheme == "https", url.host?.isEmpty == false,
                  url.user == nil, url.password == nil, url.path.isEmpty, url.query == nil, url.fragment == nil,
                  origin.utf8.count <= 2048 else { throw EnvelopeViolation.unsafeURL }
            try callbackPath(path, requireSlash: true)
        case .customScheme(let scheme, let host, let path):
            let lowered = scheme.lowercased()
            guard let first = scheme.unicodeScalars.first, CharacterSet.letters.contains(first), scheme.utf8.count <= 64,
                  scheme.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || "+.-".utf8.contains($0) }),
                  !["http", "https", "file", "data", "javascript", "about", "blob", "ftp"].contains(lowered)
            else { throw EnvelopeViolation.unsafeURL }
            if let host {
                guard !host.isEmpty, host.utf8.count <= 255, !hasControlCharacters(host),
                      !host.contains(where: { "/?#@:".contains($0) }) else { throw EnvelopeViolation.unsafeURL }
            }
            try callbackPath(path, requireSlash: false)
        case .unknown:
            throw EnvelopeViolation.unsupported
        }
    }

    private static func callbackPath(_ path: String, requireSlash: Bool) throws {
        guard path.utf8.count <= 2048, !hasControlCharacters(path), !path.contains("?"), !path.contains("#"),
              !requireSlash || path.hasPrefix("/") else { throw EnvelopeViolation.unsafeURL }
    }

    /// A step the plugin asks the host to run. Unknown steps or security-relevant alternatives
    /// are rejected; size requests above the host ceiling are lowered to it.
    static func hostStep(_ value: inout HostStep) throws {
        switch value {
        case .pickFile(var selection):
            try fileSelection(&selection)
            value = .pickFile(selection: selection)
        case .download(let request, let filename, let maxBytes):
            try serverRequest(request); try basename(filename)
            guard maxBytes > 0 else { throw EnvelopeViolation.invalidValue }
            value = .download(request: request, filename: filename, maxBytes: min(maxBytes, EnvelopeLimits.fileBytes))
        case .multipartUpload(let request, let fields, let file):
            try serverRequest(request)
            try count(fields.count, EnvelopeLimits.multipartFields)
            var total = 0
            for field in fields {
                try multipartName(field.name)
                try secret(field.value, maximum: EnvelopeLimits.multipartBytes, allowEmpty: true)
                total += field.name.utf8.count + field.value.exposeSecret().utf8.count
            }
            guard total <= EnvelopeLimits.multipartBytes else { throw EnvelopeViolation.count }
            try multipartName(file.name); try identifier(file.fileHandle)
            try basename(file.filename); try mediaType(file.mediaType)
            try unique(fields.map(\.name) + [file.name])
        case .shareFile(let handle):
            try identifier(handle)
        case .oauth(let request):
            let url = request.authorizationUrl.exposeSecret()
            guard !url.isEmpty, url.utf8.count <= EnvelopeLimits.transferURLBytes, !hasControlCharacters(url),
                  let components = URLComponents(string: url), components.scheme?.lowercased() == "https",
                  components.host?.isEmpty == false, components.user == nil, components.password == nil
            else { throw EnvelopeViolation.unsafeURL }
            try callback(request.callback)
            if let state = request.expectedState { try secret(state, maximum: EnvelopeLimits.tokenBytes) }
        case .confirm(var confirmation, let risk):
            guard risk != .unknown else { throw EnvelopeViolation.unsupported }
            confirmation.title = truncated(confirmation.title, to: 120)
            confirmation.message = truncated(confirmation.message, to: 240)
            confirmation.confirmLabel = truncated(confirmation.confirmLabel, to: 120)
            value = .confirm(confirmation: confirmation, risk: risk)
        case .unknown:
            throw EnvelopeViolation.unsupported
        }
    }

    private static func multipartName(_ name: String) throws {
        guard (1...256).contains(name.utf8.count), !hasControlCharacters(name),
              !name.contains("\""), !name.contains("\\") else { throw EnvelopeViolation.invalidValue }
    }

    /// What the host reports back after running a step. The host builds it, so an unknown
    /// alternative is a host error, never forwarded.
    static func hostStepResult(_ value: HostStepResult) throws {
        switch value {
        case .filePicked(let file): try actionFile(file)
        case .downloaded(let file, let status): try actionFile(file); try httpStatus(status)
        case .uploaded(let receipt):
            try httpStatus(receipt.status)
            if let type = receipt.contentType {
                guard type.utf8.count <= 255, !hasControlCharacters(type) else { throw EnvelopeViolation.invalidValue }
            }
            try secret(receipt.bodyUtf8, maximum: EnvelopeLimits.receiptBytes, allowEmpty: true)
        case .shared, .confirmed: break
        case .oauthCallback(let url): try secret(url, maximum: EnvelopeLimits.secretBytes)
        case .failed(_, let status, _):
            // Unknown failure code and unknown remote disposition are the fail-closed values.
            if let status { try httpStatus(status) }
        case .unknown:
            throw EnvelopeViolation.unsupported
        }
    }

    static func continuation(_ value: ActionContinuation) throws {
        guard (1...EnvelopeLimits.hostSteps).contains(value.step) else { throw EnvelopeViolation.invalidValue }
        try secret(value.token, maximum: EnvelopeLimits.tokenBytes)
        try hostStepResult(value.result)
    }
}
