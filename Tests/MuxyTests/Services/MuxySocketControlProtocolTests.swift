import Foundation
import Testing

@testable import Muxy

@Suite("MuxySocketControlProtocol")
struct MuxySocketControlProtocolTests {
    private func jsonData(_ payload: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: payload)
    }

    private func assertThrows(_ expected: MuxySocketControlError, _ expression: () throws -> Void) {
        do {
            try expression()
            Issue.record("expected \(expected)")
        } catch let error as MuxySocketControlError {
            #expect(error == expected)
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test("valid create payload decodes and sanitizes values")
    func validCreatePayload() throws {
        let sourcePaneID = UUID()
        let cwd = FileManager.default.temporaryDirectory.path
        let payload: [String: Any] = [
            "type": "terminal.create",
            "id": "  req-1  ",
            "title": "  My Shell  ",
            "command": "  /bin/zsh -lc \"echo hi\"  ",
            "cwd": cwd,
            "split": "left",
            "focus": true,
            "closeOnExit": false,
            "sourcePaneID": sourcePaneID.uuidString,
        ]
        guard case let .terminalCreate(request) = try MuxySocketControlProtocol.decode(jsonData(payload)) else {
            Issue.record("expected terminalCreate request")
            return
        }

        #expect(request.id == "req-1")
        #expect(request.title == "My Shell")
        #expect(request.command == "/bin/zsh -lc \"echo hi\"")
        #expect(request.cwd == URL(fileURLWithPath: cwd).standardizedFileURL.path)
        #expect(request.split == .left)
        #expect(request.focus)
        #expect(!request.closeOnExit)
        #expect(request.sourcePaneID == sourcePaneID)
    }

    @Test("create payload defaults split focus and closeOnExit")
    func createDefaults() throws {
        let cwd = FileManager.default.temporaryDirectory.path
        let payload: [String: Any] = [
            "type": "terminal.create",
            "title": "Shell",
            "command": "zsh",
            "cwd": cwd,
        ]
        guard case let .terminalCreate(request) = try MuxySocketControlProtocol.decode(jsonData(payload)) else {
            Issue.record("expected terminalCreate request")
            return
        }

        #expect(request.split == .right)
        #expect(!request.focus)
        #expect(request.closeOnExit)
    }

    @Test("empty command is rejected")
    func emptyCommandRejected() {
        let cwd = FileManager.default.temporaryDirectory.path
        let payload: [String: Any] = [
            "type": "terminal.create",
            "title": "Shell",
            "command": "   ",
            "cwd": cwd,
        ]
        assertThrows(.invalidCommand) { _ = try MuxySocketControlProtocol.decode(jsonData(payload)) }
    }

    @Test("title with newline is rejected")
    func newlineTitleRejected() {
        let cwd = FileManager.default.temporaryDirectory.path
        let payload: [String: Any] = [
            "type": "terminal.create",
            "title": "bad\ntitle",
            "command": "zsh",
            "cwd": cwd,
        ]
        assertThrows(.invalidTitle) { _ = try MuxySocketControlProtocol.decode(jsonData(payload)) }
    }

    @Test("missing or non-directory cwd is rejected")
    func invalidCwdRejected() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        let missingPayload: [String: Any] = [
            "type": "terminal.create",
            "title": "Shell",
            "command": "zsh",
            "cwd": missing,
        ]
        assertThrows(.invalidCWD) { _ = try MuxySocketControlProtocol.decode(jsonData(missingPayload)) }

        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let filePayload: [String: Any] = [
            "type": "terminal.create",
            "title": "Shell",
            "command": "zsh",
            "cwd": file.path,
        ]
        assertThrows(.invalidCWD) { _ = try MuxySocketControlProtocol.decode(jsonData(filePayload)) }
    }

    @Test("valid close payload decodes paneID")
    func validClosePayload() throws {
        let paneID = UUID()
        let payload: [String: Any] = [
            "type": "terminal.close",
            "paneID": paneID.uuidString,
        ]
        guard case let .terminalClose(request) = try MuxySocketControlProtocol.decode(jsonData(payload)) else {
            Issue.record("expected terminalClose request")
            return
        }

        #expect(request.paneID == paneID)
    }

    @Test("unknown type is rejected")
    func unknownTypeRejected() {
        let payload: [String: Any] = ["type": "terminal.unknown"]
        assertThrows(.invalidRequestType) { _ = try MuxySocketControlProtocol.decode(jsonData(payload)) }
    }

    @Test("malformed JSON is rejected")
    func malformedJSONRejected() {
        assertThrows(.decodingFailed) { _ = try MuxySocketControlProtocol.decode(Data("{".utf8)) }
    }

    @Test("invalid UUIDs are rejected")
    func invalidUUIDRejected() {
        let cwd = FileManager.default.temporaryDirectory.path
        let createPayload: [String: Any] = [
            "type": "terminal.create",
            "title": "Shell",
            "command": "zsh",
            "cwd": cwd,
            "sourcePaneID": "not-a-uuid",
        ]
        assertThrows(.invalidPaneID) { _ = try MuxySocketControlProtocol.decode(jsonData(createPayload)) }

        let closePayload: [String: Any] = ["type": "terminal.close", "paneID": "not-a-uuid"]
        assertThrows(.invalidPaneID) { _ = try MuxySocketControlProtocol.decode(jsonData(closePayload)) }
    }

    @Test("response encoding includes fields")
    func responseEncoding() throws {
        let paneID = UUID()
        let successData = try MuxySocketControlProtocol.encodeResponse(.success(id: "r1", paneID: paneID))
        let success = try JSONSerialization.jsonObject(with: successData) as? [String: Any]
        #expect(success?["id"] as? String == "r1")
        #expect(success?["ok"] as? Bool == true)
        #expect(success?["paneID"] as? String == paneID.uuidString)
        #expect(success?["error"] == nil)

        let failureData = try MuxySocketControlProtocol.encodeResponse(.failure(id: "r2", error: .invalidCommand))
        let failure = try JSONSerialization.jsonObject(with: failureData) as? [String: Any]
        #expect(failure?["id"] as? String == "r2")
        #expect(failure?["ok"] as? Bool == false)
        #expect(failure?["paneID"] == nil)
        #expect(failure?["error"] as? String == "invalid command")
    }
}
