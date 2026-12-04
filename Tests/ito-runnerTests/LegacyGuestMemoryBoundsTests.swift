import Foundation
import Testing
import WAT
import WasmKit
@testable import ito_runner

/// Runs a blocking, synchronous test body on a dispatch queue. Bridge host calls wait on tasks of the
/// cooperative pool, so many such bodies running on the pool itself could leave those tasks no thread.
private func offPool<Subject: Sendable>(
    _ subject: Subject, _ body: @escaping @Sendable (Subject) throws -> Void
) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        DispatchQueue.global().async { continuation.resume(with: Result { try body(subject) }) }
    }
}

private final class DefaultsSpy: DefaultsModule, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [String] = []
    var requestedKeys: [String] { lock.withLock { keys } }
    func set(key: String, value: String) {}
    func setSecret(key: String, value: String) {}
    func get(key: String) -> String? {
        lock.withLock { keys.append(key) }
        return "value"
    }
    func remove(key: String) {}
}

private struct FixedWebview: WebviewModule {
    let result: String
    func loadUrl(request: WebviewRequest, context: NetworkOperationContext) async throws -> WebviewResponse {
        WebviewResponse(url: "https://example.test/", html: "")
    }
    func executeJs(script: String, context: NetworkOperationContext) async throws -> String { result }
}

private struct FixedNet: NetModule {
    func fetch(request: NetRequest, context: NetworkOperationContext) async throws -> NetResponse {
        NetResponse(status: 200, headers: [:], body: [1, 2, 3, 4, 5, 6, 7, 8])
    }
}

/// Every legacy import that reads or writes the plugin's memory validates the range first. WasmKit's
/// raw buffer accessor does not, so an unchecked import would copy into or out of host memory
/// around the plugin's linear memory. Each case runs on its own instance, so a trap in one cannot
/// affect the next.
@Suite("Legacy imports bound guest memory ranges", .timeLimit(.minutes(1)))
struct LegacyGuestMemoryBoundsTests {
    private static let pageSize = 65_536
    private static let wat = """
        (module
          (import "ito:core/html" "parse" (func $parse (param i32 i32) (result i32)))
          (import "ito:core/defaults" "get" (func $get (param i32 i32) (result i64)))
          (import "ito:core/webview" "webview_execute_js" (func $exec (param i32 i32) (result i32)))
          (import "ito:core/webview" "webview_read_result" (func $readResult (param i32)))
          (import "ito:core/net" "fetch" (func $fetch (param i32 i32) (result i32)))
          (import "ito:core/net" "fetch_read" (func $fetchRead (param i32)))
          (memory (export "memory") 1)
          (func (export "alloc") (param i32) (result i32) i32.const 1024)
          (func (export "dealloc") (param i32 i32))
          (func (export "parse") (param i32 i32) (result i32) local.get 0 local.get 1 call $parse)
          (func (export "get") (param i32 i32) (result i64) local.get 0 local.get 1 call $get)
          (func (export "exec") (param i32 i32) (result i32) local.get 0 local.get 1 call $exec)
          (func (export "readResult") (param i32) local.get 0 call $readResult)
          (func (export "fetch") (param i32 i32) (result i32) local.get 0 local.get 1 call $fetch)
          (func (export "fetchRead") (param i32) local.get 0 call $fetchRead))
        """

    private struct Guest {
        let bridge = WasmBridge()
        let instance: Instance
        let memory: Memory
        let defaults = DefaultsSpy()

        init(webviewResult: String = "0123456789") throws {
            bridge.activeCallToken = CallToken(context: .test)
            bridge.htmlModule = MockHtmlModule()
            bridge.defaultsModule = defaults
            bridge.webviewModule = FixedWebview(result: webviewResult)
            bridge.netModule = FixedNet()
            let store = Store(engine: Engine())
            let module = try parseWasm(bytes: wat2wasm(LegacyGuestMemoryBoundsTests.wat))
            instance = try module.instantiate(store: store, imports: bridge.buildImports(store: store))
            guard case .memory(let memory)? = instance.exports["memory"] else {
                throw ItoError.wasmTrap("missing memory")
            }
            self.memory = memory
        }

        func call(_ name: String, _ arguments: UInt32...) throws -> [Value] {
            let function = try #require(instance.exports[function: name])
            return try function(arguments.map { Value.i32($0) })
        }

        func write(_ bytes: [UInt8], at offset: Int) {
            memory.withUnsafeMutableBufferPointer(offset: UInt(offset), count: bytes.count) { buffer in
                bytes.withUnsafeBytes { buffer.copyMemory(from: $0) }
            }
        }

        func read(at offset: Int, count: Int) -> [UInt8] {
            memory.withUnsafeMutableBufferPointer(offset: UInt(offset), count: count) { Array($0) }
        }

        /// The whole page, to show a rejected call changed nothing.
        var snapshot: [UInt8] { read(at: 0, count: LegacyGuestMemoryBoundsTests.pageSize) }
    }

    private func expectRangeTrap(_ operation: () throws -> Void, _ label: String) {
        do {
            try operation()
            Issue.record("\(label) did not trap")
        } catch {
            #expect("\(error)".contains("Invalid guest memory range"), "\(label): \(error)")
        }
    }

    @Test func htmlParseTrapsOnAnOutOfRangeSource() async throws {
        try await offPool(self) { try $0.htmlParseTrapsOnAnOutOfRangeSourceBody() }
    }
    private func htmlParseTrapsOnAnOutOfRangeSourceBody() throws {
        for (pointer, length) in [(65_530, 100), (0xFFFF_FF00, 16), (65_537, 0), (0, 70_000)] as [(UInt32, UInt32)] {
            let guest = try Guest()
            let before = guest.snapshot
            expectRangeTrap({ _ = try guest.call("parse", pointer, length) }, "parse(\(pointer), \(length))")
            #expect(guest.snapshot == before)
        }
        // The same import with an in-range source works, so the traps above come from the range.
        #expect(try Guest().call("parse", 0, 0)[0].i32 == 0)
        #expect(try Guest().call("parse", UInt32(Self.pageSize), 0)[0].i32 == 0)
    }

    @Test func defaultsGetTrapsOnAnOutOfRangeKeyWithoutReachingTheModule() async throws {
        try await offPool(self) { try $0.defaultsGetTrapsOnAnOutOfRangeKeyWithoutReachingTheModuleBody() }
    }
    private func defaultsGetTrapsOnAnOutOfRangeKeyWithoutReachingTheModuleBody() throws {
        for (pointer, length) in [(65_535, 2), (0xFFFF_FF00, 16), (0, 65_537)] as [(UInt32, UInt32)] {
            let guest = try Guest()
            expectRangeTrap({ _ = try guest.call("get", pointer, length) }, "get(\(pointer), \(length))")
            #expect(guest.defaults.requestedKeys.isEmpty)
        }
        let guest = try Guest()
        guest.write(Array("k".utf8), at: 0)
        #expect(try guest.call("get", 0, 1).count == 1)
        #expect(guest.defaults.requestedKeys == ["k"])
    }

    @Test func webviewReadResultTrapsOnAnOutOfRangeDestinationAndWritesNothing() async throws {
        try await offPool(self) { try $0.webviewReadResultTrapsOnAnOutOfRangeDestinationAndWritesNothingBody() }
    }
    private func webviewReadResultTrapsOnAnOutOfRangeDestinationAndWritesNothingBody() throws {
        let page = Self.pageSize
        for destination in [UInt32(page - 9), UInt32(page - 1), UInt32(page + 1), 0xFFFF_FF00] {
            let guest = try Guest()
            guest.write(Array("s".utf8), at: 0)
            #expect(try guest.call("exec", 0, 1)[0].i32 == 10)
            let before = guest.snapshot
            expectRangeTrap({ _ = try guest.call("readResult", destination) }, "readResult(\(destination))")
            #expect(guest.snapshot == before)
        }
        // A destination that fits exactly is written, and the result is consumed.
        let guest = try Guest()
        guest.write(Array("s".utf8), at: 0)
        _ = try guest.call("exec", 0, 1)
        _ = try guest.call("readResult", UInt32(page - 10))
        #expect(guest.read(at: page - 10, count: 10) == Array("0123456789".utf8))
    }

    @Test func fetchReadTrapsOnAnOutOfRangeDestinationAndWritesNothing() async throws {
        try await offPool(self) { try $0.fetchReadTrapsOnAnOutOfRangeDestinationAndWritesNothingBody() }
    }
    private func fetchReadTrapsOnAnOutOfRangeDestinationAndWritesNothingBody() throws {
        let request = try ItoPostcardEncoder(abiVersion: 3).encode(
            NetRequest(url: "https://example.test/", method: "GET", headers: [:], body: nil))
        let page = Self.pageSize
        func prepared() throws -> (Guest, Int) {
            let guest = try Guest()
            guest.write(request, at: 0)
            let length = Int(try guest.call("fetch", 0, UInt32(request.count))[0].i32)
            #expect(length > 0)
            return (guest, length)
        }
        let length = try prepared().1
        for destination in [UInt32(page - length + 1), UInt32(page - 1), 0xFFFF_FF00, 0xFFFF_FFFF] {
            let (guest, _) = try prepared()
            let before = guest.snapshot
            expectRangeTrap({ _ = try guest.call("fetchRead", destination) }, "fetchRead(\(destination))")
            #expect(guest.snapshot == before)
        }
        let (guest, _) = try prepared()
        _ = try guest.call("fetchRead", UInt32(page - length))
        let decoded = try ItoPostcardDecoder(abiVersion: 3).decode(
            NetResponse.self, from: guest.read(at: page - length, count: length))
        #expect(decoded.status == 200 && decoded.body == [1, 2, 3, 4, 5, 6, 7, 8])
    }
}
