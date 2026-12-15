import Foundation
import XCTest
@testable import SugarBalloon

final class ChromeSessionTests: XCTestCase {
    @MainActor
    func testNativeHostRoundTrip() async throws {
        let app = ChromeSession { _, _, _ in }
        app.open()
        defer { app.closeSession() }

        let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        let host = products.appendingPathComponent("SugarBalloonChromeHost")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: host.path))
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let origin = try String(contentsOf: project.appendingPathComponent("Sources/ChromeHost/Origin.h"), encoding: .utf8)
            .split(separator: "\"")[1]
        let bridge = Process()
        bridge.executableURL = host
        bridge.arguments = [String(origin)]
        let input = Pipe()
        let output = Pipe()
        bridge.standardInput = input
        bridge.standardOutput = output
        try bridge.run()
        defer {
            try? input.fileHandleForWriting.close()
            if bridge.isRunning { bridge.terminate() }
            bridge.waitUntilExit()
        }
        let request = expectation(description: "native host forwards list request")
        let result = expectation(description: "native host forwards discard request")
        let peer = NativePeer(input: input.fileHandleForWriting, output: output.fileHandleForReading)
        Task.detached {
            do {
                try peer.send(["type": "ready", "version": 1])
                let listing = try peer.receive()
                XCTAssertEqual(listing["type"] as? String, "list")
                try peer.send(["id": try XCTUnwrap(listing["id"]), "tabs": [["id": 2, "title": "Fixture", "window": 1]]])
                request.fulfill()
                let discard = try peer.receive()
                XCTAssertEqual(discard["type"] as? String, "discard")
                XCTAssertEqual(discard["tabs"] as? [Int], [2])
                try peer.send(["id": try XCTUnwrap(discard["id"]), "results": [["id": 2, "status": "discarded"]]])
                result.fulfill()
            } catch {
                XCTFail(error.localizedDescription)
            }
        }
        await fulfillment(of: [request], timeout: 5)
        try await until { app.tabs.map(\.id) == [2] }
        app.discard([2])
        await fulfillment(of: [result], timeout: 5)
        try await until { app.status == "已卸载 1 个标签，0 个未卸载。" }
        XCTAssertTrue(app.tabs.isEmpty)
    }

    @MainActor
    private func until(_ predicate: () -> Bool) async throws {
        for _ in 0..<50 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Chrome session update did not arrive")
    }
}

private struct NativePeer: Sendable {
    let input: FileHandle
    let output: FileHandle

    func send(_ object: [String: Any]) throws {
        let bytes = try JSONSerialization.data(withJSONObject: object)
        var length = UInt32(bytes.count).littleEndian
        let data = withUnsafeBytes(of: &length) { Data($0) } + bytes
        try input.write(contentsOf: data)
    }

    func receive() throws -> [String: Any] {
        let header = try XCTUnwrap(output.read(upToCount: 4))
        guard header.count == 4 else { throw CocoaError(.fileReadCorruptFile) }
        let size = header.withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self).littleEndian) }
        var payload = Data()
        while payload.count < size {
            guard let chunk = try output.read(upToCount: size - payload.count), !chunk.isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
            payload.append(chunk)
        }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: Any])
    }
}
