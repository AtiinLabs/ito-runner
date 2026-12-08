import Foundation
import Testing
@testable import ito_runner

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
}

private let secretText = "hunter2-secret-material"

private func step(_ json: String) -> String {
    #"{"v":1,"outcome":{"type":"needs_host_step","token":"tok-1","step":\#(json)},"message":null,"effects":[]}"#
}

private let request = #"{"url":"https://server.test/api/graphql","headers":{"Authorization":"Bearer x"}}"#

@Suite("Ito 1.9 action inputs, host steps and scoped categories")
struct Ito19AmendmentTests {
    private func normalized(_ json: String) throws -> ActionResult {
        var result = try decode(ActionResult.self, json)
        _ = try EnvelopeValidation.normalize(&result)
        return result
    }

    private func rejects(_ json: String, _ violation: EnvelopeViolation) throws {
        var result = try decode(ActionResult.self, json)
        #expect(throws: violation) { try EnvelopeValidation.normalize(&result) }
    }

    @Test func secretsAreTransparentOnTheWireAndRedactedEverywhereElse() throws {
        let continuation = ActionContinuation(
            step: 1, token: SecretValue(secretText), result: .oauthCallback(callbackUrl: SecretValue(secretText)))
        let value = ActionRequest(
            nowMs: 1, target: .source, actionId: "login",
            inputs: ["password": .secret(value: SecretValue(secretText)), "note": .text(value: secretText)],
            confirmed: true, invocationId: "inv-1", continuation: continuation)
        var dumped = ""
        dump(value, to: &dumped)
        for text in [String(describing: value), String(reflecting: value), "\(value)", dumped,
                     String(reflecting: continuation), String(reflecting: SecretValue(secretText)),
                     String(reflecting: InputValue.secret(value: SecretValue(secretText)))] {
            #expect(!text.contains(secretText))
        }
        let json = try #require(String(data: JSONEncoder().encode(value), encoding: .utf8))
        #expect(json.contains(#""value":"\#(secretText)""#))
        #expect(try JSONDecoder().decode(ActionRequest.self, from: Data(json.utf8)) == value)
    }

    @Test func continuationsCarryOnlyTheStepResult() throws {
        let continuation = ActionContinuation(step: 1, token: SecretValue("tok"), result: .confirmed)
        var value = ActionRequest(nowMs: 1, target: .source, actionId: "a", inputs: [:], confirmed: true,
                                  invocationId: "inv", continuation: continuation)
        try EnvelopeValidation.request(value)
        value.inputs = ["password": .secret(value: SecretValue("again"))]
        #expect(throws: EnvelopeViolation.invalidValue) { try EnvelopeValidation.request(value) }
        value.inputs = [:]; value.invocationId = nil
        #expect(throws: EnvelopeViolation.invalidValue) { try EnvelopeValidation.request(value) }
        value.invocationId = "inv"
        for bad in [ActionContinuation(step: 0, token: SecretValue("tok"), result: .confirmed),
                    ActionContinuation(step: 9, token: SecretValue("tok"), result: .confirmed),
                    ActionContinuation(step: 1, token: SecretValue(""), result: .confirmed)] {
            value.continuation = bad
            #expect(throws: EnvelopeViolation.invalidValue) { try EnvelopeValidation.request(value) }
        }
        value.continuation = ActionContinuation(step: 1, token: SecretValue("tok"), result: .unknown)
        #expect(throws: EnvelopeViolation.unsupported) { try EnvelopeValidation.request(value) }
        let oversized = String(repeating: "x", count: EnvelopeLimits.receiptBytes + 1)
        value.continuation = ActionContinuation(step: 1, token: SecretValue("tok"), result: .uploaded(
            receipt: HttpReceipt(status: 200, bodyUtf8: SecretValue(oversized))))
        #expect(throws: EnvelopeViolation.invalidValue) { try EnvelopeValidation.request(value) }
        value.continuation = ActionContinuation(step: 1, token: SecretValue("tok"), result: .failed(
            code: .unknown, httpStatus: nil, remote: .unknown))
        try EnvelopeValidation.request(value)
    }

    @Test func everyHostStepDecodesAndValidates() throws {
        let steps = [
            #"{"type":"pick_file","selection":{"extensions":["tachibk"],"media_types":["application/*"],"max_bytes":99999999999}}"#,
            #"{"type":"download","request":\#(request),"filename":"export.tachibk","max_bytes":10}"#,
            #"{"type":"multipart_upload","request":\#(request),"fields":[{"name":"operations","value":"{}"},{"name":"map","value":"{}"}],"file":{"name":"0","file_handle":"h1","filename":"export.tachibk","media_type":"application/octet-stream"}}"#,
            #"{"type":"share_file","file_handle":"h1"}"#,
            #"{"type":"oauth","request":{"authorization_url":"https://anilist.co/api/v2/oauth/authorize?client_id=1","callback":{"type":"custom_scheme","scheme":"ito","host":"oauth","path":"/anilist"},"expected_state":null}}"#,
            #"{"type":"confirm","confirmation":{"title":"Restore","message":"Replace server data?","confirm_label":"Restore"},"risk":{"type":"destructive"}}"#
        ]
        for json in steps {
            guard case .needsHostStep(_, let hostStep) = try normalized(step(json)).outcome else {
                Issue.record("not a host step"); continue
            }
            if case .pickFile(let selection) = hostStep { #expect(selection.maxBytes == EnvelopeLimits.fileBytes) }
        }
    }

    @Test func unsafeOrUnknownHostStepsAreRejectedNotGuessed() throws {
        try rejects(step(#"{"type":"teleport","extra":1}"#), .unsupported)
        try rejects(step(#"{"type":"confirm","confirmation":{"title":"t","message":"m","confirm_label":"c"},"risk":{"type":"future"}}"#), .unsupported)
        try rejects(step(#"{"type":"oauth","request":{"authorization_url":"https://p.test/a","callback":{"type":"future"},"expected_state":null}}"#), .unsupported)
        try rejects(step(#"{"type":"oauth","request":{"authorization_url":"https://p.test/a","callback":{"type":"custom_scheme","scheme":"https","host":null,"path":""},"expected_state":null}}"#), .unsafeURL)
        try rejects(step(#"{"type":"oauth","request":{"authorization_url":"https://p.test/a","callback":{"type":"https","origin":"https://ito.test/path","path":"/cb"},"expected_state":null}}"#), .unsafeURL)
        try rejects(step(#"{"type":"download","request":{"url":"https://user:pw@server.test/x","headers":{}},"filename":"a","max_bytes":1}"#), .unsafeURL)
        try rejects(step(#"{"type":"download","request":{"url":"https://server.test/x#frag","headers":{}},"filename":"a","max_bytes":1}"#), .unsafeURL)
        for header in [#"{"Content-Length":"1"}"#, #"{"Host":"evil.test"}"#, #"{"Cookie":"a=b"}"#, #"{"X-A":"a\r\nX-B: b"}"#, #"{"Bad Name":"v"}"#] {
            try rejects(step(#"{"type":"download","request":{"url":"https://server.test/x","headers":\#(header)},"filename":"a","max_bytes":1}"#), .invalidValue)
        }
        for name in ["../a", ".hidden", "a/b", ""] {
            try rejects(step(#"{"type":"download","request":{"url":"https://server.test/x","headers":{}},"filename":"\#(name)","max_bytes":1}"#), .invalidValue)
        }
        let fields = (0...16).map { #"{"name":"f\#($0)","value":""}"# }.joined(separator: ",")
        try rejects(step(#"{"type":"multipart_upload","request":\#(request),"fields":[\#(fields)],"file":{"name":"0","file_handle":"h","filename":"a.bin","media_type":"application/octet-stream"}}"#), .count)
        try rejects(step(#"{"type":"multipart_upload","request":\#(request),"fields":[{"name":"0","value":""}],"file":{"name":"0","file_handle":"h","filename":"a.bin","media_type":"application/octet-stream"}}"#), .duplicateID)
        try rejects(step(#"{"type":"pick_file","selection":{"extensions":["*.zip"],"media_types":[],"max_bytes":1}}"#), .invalidValue)
    }

    @Test func amendedInputsValidateAndUnknownCredentialKindsRejectTheWholeResponse() throws {
        let options = (0..<256).map { #"{"value":"o\#($0)","label":"O"}"# }.joined(separator: ",")
        let login = #"""
              {"id":"login","title":"Login","subtitle":null,"icon":null,"risk":{"type":"state_changing"},"confirm":null,"enabled":true,"disabled_reason":null,
               "inputs":[{"type":"secret","id":"user","title":"User","kind":{"type":"username"},"required":true},
                         {"type":"multi_select","id":"lang","title":"Languages","options":[\#(options)],"default":["o1"]},
                         {"type":"file","id":"backup","title":"Backup","selection":{"extensions":["tachibk"],"media_types":[],"max_bytes":5}}]}
            """#
        var future = try decode(ActionsResponse.self, #"""
            {"v":1,"actions":[\#(login),
              {"id":"future","title":"F","subtitle":null,"icon":null,"risk":{"type":"safe"},"confirm":null,"enabled":true,"disabled_reason":null,
               "inputs":[{"type":"secret","id":"k","title":"K","kind":{"type":"passkey"},"required":true}]}]}
            """#)
        #expect(throws: EnvelopeViolation.unsupported) { try EnvelopeValidation.normalize(&future) }
        var response = try decode(ActionsResponse.self, #"{"v":1,"actions":[\#(login)]}"#)
        #expect(try EnvelopeValidation.normalize(&response) == 0)
        #expect(response.actions.map(\.id) == ["login"])
        response.actions[0].inputs[1] = .multiSelect(id: "lang", title: "L", options: [.init(value: "a", label: "A")], defaultValue: ["b"])
        #expect(throws: EnvelopeViolation.invalidValue) { try EnvelopeValidation.normalize(&response) }
        response.actions[0].inputs[1] = .multiSelect(
            id: "lang", title: "L", options: (0...256).map { .init(value: "v\($0)", label: "V") }, defaultValue: [])
        #expect(throws: EnvelopeViolation.count) { try EnvelopeValidation.normalize(&response) }
        #expect(throws: DecodingError.self) {
            try decode(ActionInput.self, #"{"type":"multi_select","id":"a","title":"A","options":[]}"#)
        }
    }

    @Test func openPageEffectAndScopedCategories() throws {
        let result = try normalized(#"{"v":1,"outcome":{"type":"started"},"message":null,"effects":[{"type":"open_page","page_id":"restore","params":{"job":"j1"}}]}"#)
        #expect(result.effects == [.openPage(pageId: "restore", params: ["job": "j1"])])
        var push = SyncPushRequest(nowMs: 1, entry: EntryRef(kind: .manga, key: "m1"), events: [SyncEventEnvelope(
            id: 1, event: .categoriesChanged(categories: [EventCategory(itoName: "Reading", remoteId: "2")], managedRemoteIds: ["2", "3"]))])
        try EnvelopeValidation.request(push)
        push.events[0].event = .categoriesChanged(categories: [], managedRemoteIds: [])
        try EnvelopeValidation.request(push)
        push.events[0].event = .categoriesChanged(categories: [EventCategory(itoName: "R", remoteId: "9")], managedRemoteIds: ["2"])
        #expect(throws: EnvelopeViolation.unexpectedID) { try EnvelopeValidation.request(push) }
    }

    @Test func accountSettingsDefaultAndAreBounded() throws {
        var site = try decode(SiteDeclaration.self, #"{"v":1,"user_origin":{"setting_id":"server","label":null,"http":{"type":"never"},"uses":[]}}"#)
        #expect(site.userOrigin?.accountSettingIds == [])
        _ = try EnvelopeValidation.normalize(&site)
        site.userOrigin?.accountSettingIds = (0...8).map { "s\($0)" }
        #expect(throws: EnvelopeViolation.count) { try EnvelopeValidation.normalize(&site) }
    }
}
