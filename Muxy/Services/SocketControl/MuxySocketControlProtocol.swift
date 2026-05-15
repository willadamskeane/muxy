import Foundation

enum MuxySocketControlRequestType: String, Codable, Equatable {
    case terminalCreate = "terminal.create"
    case terminalClose = "terminal.close"
}

enum TerminalControlSplit: String, Codable, Equatable {
    case right
    case left
    case down
    case up
}

struct TerminalCreateRequest: Decodable, Equatable {
    let id: String?
    let title: String
    let command: String
    let cwd: String
    let split: TerminalControlSplit
    let focus: Bool
    let closeOnExit: Bool
    let sourcePaneID: UUID?

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case command
        case cwd
        case split
        case focus
        case closeOnExit
        case sourcePaneID
    }

    init(
        id: String?,
        title: String,
        command: String,
        cwd: String,
        split: TerminalControlSplit,
        focus: Bool,
        closeOnExit: Bool,
        sourcePaneID: UUID?
    ) throws {
        self.id = try validateSocketControlID(id)
        self.title = try Self.sanitizeTitle(title)
        self.command = try Self.sanitizeCommand(command)
        self.cwd = try Self.sanitizeCWD(cwd)
        self.split = split
        self.focus = focus
        self.closeOnExit = closeOnExit
        self.sourcePaneID = sourcePaneID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decodeIfPresent(String.self, forKey: .id)
        let title = try container.decode(String.self, forKey: .title)
        let command = try container.decode(String.self, forKey: .command)
        let cwd = try container.decode(String.self, forKey: .cwd)
        let split = try container.decodeIfPresent(TerminalControlSplit.self, forKey: .split) ?? .right
        let focus = try container.decodeIfPresent(Bool.self, forKey: .focus) ?? false
        let closeOnExit = try container.decodeIfPresent(Bool.self, forKey: .closeOnExit) ?? true
        let sourcePaneID = try container.decodeIfPresent(UUID.self, forKey: .sourcePaneID)
        try self.init(
            id: id,
            title: title,
            command: command,
            cwd: cwd,
            split: split,
            focus: focus,
            closeOnExit: closeOnExit,
            sourcePaneID: sourcePaneID
        )
    }

    private static func sanitizeTitle(_ value: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MuxySocketControlError.invalidTitle }
        guard trimmed.count <= 256 else { throw MuxySocketControlError.invalidTitle }
        guard !trimmed.contains("\n"), !trimmed.contains("\r") else { throw MuxySocketControlError.invalidTitle }
        return trimmed
    }

    private static func sanitizeCommand(_ value: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MuxySocketControlError.invalidCommand }
        guard trimmed.count <= 8192 else { throw MuxySocketControlError.invalidCommand }
        return trimmed
    }

    private static func sanitizeCWD(_ value: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MuxySocketControlError.invalidCWD }
        let url = URL(fileURLWithPath: trimmed)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw MuxySocketControlError.invalidCWD
        }
        return url.standardizedFileURL.path
    }
}

struct TerminalCloseRequest: Decodable, Equatable {
    let id: String?
    let paneID: UUID

    private enum CodingKeys: String, CodingKey {
        case id
        case paneID
    }

    init(id: String?, paneID: UUID) throws {
        self.id = try validateSocketControlID(id)
        self.paneID = paneID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decodeIfPresent(String.self, forKey: .id)
        let paneID = try container.decode(UUID.self, forKey: .paneID)
        try self.init(id: id, paneID: paneID)
    }
}

enum MuxySocketControlRequest: Equatable {
    case terminalCreate(TerminalCreateRequest)
    case terminalClose(TerminalCloseRequest)
}

struct MuxySocketControlResponse: Encodable, Equatable {
    let id: String?
    let ok: Bool
    let paneID: UUID?
    let error: String?

    static func success(id: String? = nil, paneID: UUID? = nil) -> Self {
        Self(id: id, ok: true, paneID: paneID, error: nil)
    }

    static func failure(id: String? = nil, error: MuxySocketControlError) -> Self {
        Self(id: id, ok: false, paneID: nil, error: error.errorDescription)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ok
        case paneID
        case error
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(id, forKey: .id)
        try container.encode(ok, forKey: .ok)
        try container.encodeIfPresent(paneID, forKey: .paneID)
        try container.encodeIfPresent(error, forKey: .error)
    }
}

enum MuxySocketControlError: LocalizedError, Equatable {
    case invalidRequestType
    case invalidID
    case invalidTitle
    case invalidCommand
    case invalidCWD
    case invalidPaneID
    case routingError
    case decodingFailed

    var errorDescription: String? {
        switch self {
        case .invalidRequestType: "invalid request type"
        case .invalidID: "invalid id"
        case .invalidTitle: "invalid title"
        case .invalidCommand: "invalid command"
        case .invalidCWD: "invalid cwd"
        case .invalidPaneID: "invalid pane id"
        case .routingError: "routing error"
        case .decodingFailed: "invalid request"
        }
    }
}

enum MuxySocketControlProtocol {
    static func decode(_ data: Data) throws -> MuxySocketControlRequest {
        let decoder = JSONDecoder()
        do {
            let container = try decoder.decode(RequestTypeEnvelope.self, from: data)
            switch container.type {
            case .terminalCreate:
                return try .terminalCreate(decoder.decode(TerminalCreateRequest.self, from: data))
            case .terminalClose:
                return try .terminalClose(decoder.decode(TerminalCloseRequest.self, from: data))
            }
        } catch let error as MuxySocketControlError {
            throw error
        } catch let error as DecodingError {
            throw mapDecodingError(error)
        } catch {
            throw MuxySocketControlError.decodingFailed
        }
    }

    static func encodeResponse(_ response: MuxySocketControlResponse) throws -> Data {
        try JSONEncoder().encode(response)
    }
}

private extension MuxySocketControlProtocol {
    static func mapDecodingError(_ error: DecodingError) -> MuxySocketControlError {
        switch error {
        case let .dataCorrupted(context):
            if context.codingPath.last?.stringValue == "type" {
                return .invalidRequestType
            }
            if context.codingPath.last?.stringValue == "paneID" || context.codingPath.last?.stringValue == "sourcePaneID" {
                return .invalidPaneID
            }
            return .decodingFailed
        case let .keyNotFound(key, _):
            if key.stringValue == "paneID" {
                return .invalidPaneID
            }
            return .decodingFailed
        case let .typeMismatch(_, context):
            if context.codingPath.last?.stringValue == "paneID" || context.codingPath.last?.stringValue == "sourcePaneID" {
                return .invalidPaneID
            }
            return .decodingFailed
        case .valueNotFound:
            return .decodingFailed
        @unknown default:
            return .decodingFailed
        }
    }
}

private func validateSocketControlID(_ value: String?) throws -> String? {
    guard let value else { return nil }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 128 else { throw MuxySocketControlError.invalidID }
    return trimmed
}

private struct RequestTypeEnvelope: Decodable {
    let type: MuxySocketControlRequestType

    private enum CodingKeys: String, CodingKey {
        case type
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(MuxySocketControlRequestType.self, forKey: .type)
    }
}
