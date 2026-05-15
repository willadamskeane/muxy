import Foundation

enum MuxyPaneControlError: LocalizedError, Equatable {
    case invalidRequest
    case invalidType
    case invalidID
    case invalidPaneID
    case invalidTitle
    case invalidCommand
    case invalidCWD
    case routingError

    var errorDescription: String? {
        switch self {
        case .invalidRequest: "invalid request"
        case .invalidType: "invalid type"
        case .invalidID: "invalid id"
        case .invalidPaneID: "invalid pane id"
        case .invalidTitle: "invalid title"
        case .invalidCommand: "invalid command"
        case .invalidCWD: "invalid cwd"
        case .routingError: "routing error"
        }
    }
}

enum MuxyPaneControlRequest: Equatable {
    case create(MuxyPaneCreateRequest)
    case close(MuxyPaneCloseRequest)

    static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        do {
            let envelope = try decoder.decode(MuxyPaneControlEnvelope.self, from: data)
            switch envelope.type {
            case "pane.create":
                return try .create(decoder.decode(MuxyPaneCreateRequest.self, from: data))
            case "pane.close":
                return try .close(decoder.decode(MuxyPaneCloseRequest.self, from: data))
            default:
                throw MuxyPaneControlError.invalidType
            }
        } catch let error as MuxyPaneControlError {
            throw error
        } catch let error as DecodingError {
            throw Self.map(error)
        } catch {
            throw MuxyPaneControlError.invalidRequest
        }
    }

    private static func map(_ error: DecodingError) -> MuxyPaneControlError {
        switch error {
        case let .keyNotFound(key, _):
            switch key.stringValue {
            case "sourcePaneID",
                 "paneID": .invalidPaneID
            case "type": .invalidType
            default: .invalidRequest
            }
        case let .dataCorrupted(context),
             let .typeMismatch(_, context):
            switch context.codingPath.last?.stringValue {
            case "sourcePaneID",
                 "paneID": .invalidPaneID
            case "type": .invalidType
            default: .invalidRequest
            }
        case .valueNotFound:
            .invalidRequest
        @unknown default:
            .invalidRequest
        }
    }
}

struct MuxyPaneCreateRequest: Decodable, Equatable {
    let id: String?
    let sourcePaneID: UUID
    let title: String
    let command: String
    let cwd: String

    private enum CodingKeys: String, CodingKey {
        case id
        case sourcePaneID
        case title
        case command
        case cwd
    }

    init(id: String?, sourcePaneID: UUID, title: String, command: String, cwd: String) throws {
        self.id = try sanitizeID(id)
        self.sourcePaneID = sourcePaneID
        self.title = try sanitizeRequiredText(title, error: .invalidTitle, maxLength: 256)
        self.command = try sanitizeRequiredText(command, error: .invalidCommand, maxLength: 8192)
        self.cwd = try sanitizeCWD(cwd)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: container.decodeIfPresent(String.self, forKey: .id),
            sourcePaneID: container.decode(UUID.self, forKey: .sourcePaneID),
            title: container.decode(String.self, forKey: .title),
            command: container.decode(String.self, forKey: .command),
            cwd: container.decode(String.self, forKey: .cwd)
        )
    }
}

struct MuxyPaneCloseRequest: Decodable, Equatable {
    let id: String?
    let paneID: UUID

    private enum CodingKeys: String, CodingKey {
        case id
        case paneID
    }

    init(id: String?, paneID: UUID) throws {
        self.id = try sanitizeID(id)
        self.paneID = paneID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: container.decodeIfPresent(String.self, forKey: .id),
            paneID: container.decode(UUID.self, forKey: .paneID)
        )
    }
}

struct MuxyPaneControlResponse: Encodable, Equatable {
    let id: String?
    let ok: Bool
    let paneID: UUID?
    let error: String?

    static func success(id: String? = nil, paneID: UUID? = nil) -> Self {
        Self(id: id, ok: true, paneID: paneID, error: nil)
    }

    static func failure(id: String? = nil, error: MuxyPaneControlError) -> Self {
        Self(id: id, ok: false, paneID: nil, error: error.errorDescription)
    }
}

private struct MuxyPaneControlEnvelope: Decodable {
    let type: String
}

private func sanitizeID(_ value: String?) throws -> String? {
    guard let value else { return nil }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 128 else { throw MuxyPaneControlError.invalidID }
    return trimmed
}

private func sanitizeRequiredText(_ value: String, error: MuxyPaneControlError, maxLength: Int) throws -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= maxLength else { throw error }
    guard !trimmed.contains("\n"), !trimmed.contains("\r") else { throw error }
    return trimmed
}

private func sanitizeCWD(_ value: String) throws -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    var isDirectory: ObjCBool = false
    guard !trimmed.isEmpty,
          FileManager.default.fileExists(atPath: trimmed, isDirectory: &isDirectory),
          isDirectory.boolValue
    else { throw MuxyPaneControlError.invalidCWD }
    return URL(fileURLWithPath: trimmed).standardizedFileURL.path
}

@MainActor
extension AppState {
    struct PaneContext: Equatable {
        let worktreeKey: WorktreeKey
        let areaID: UUID
        let tabID: UUID
    }

    func paneContext(for paneID: UUID) -> PaneContext? {
        for (key, root) in workspaceRoots {
            for area in root.allAreas() {
                for tab in area.tabs where tab.content.pane?.id == paneID {
                    return PaneContext(worktreeKey: key, areaID: area.id, tabID: tab.id)
                }
            }
        }
        return nil
    }

    func handlePaneControl(_ request: MuxyPaneControlRequest) -> MuxyPaneControlResponse {
        switch request {
        case let .create(create):
            guard let context = paneContext(for: create.sourcePaneID) else {
                return .failure(id: create.id, error: .routingError)
            }
            dispatch(.createCommandTabInDirectory(AppState.CommandTabRequest(
                projectID: context.worktreeKey.projectID,
                areaID: context.areaID,
                name: create.title,
                command: create.command,
                directory: create.cwd
            )))
            guard let area = workspaceRoots[context.worktreeKey]?.findArea(id: context.areaID),
                  let paneID = area.activeTab?.content.pane?.id
            else { return .failure(id: create.id, error: .routingError) }
            return .success(id: create.id, paneID: paneID)
        case let .close(close):
            guard let context = paneContext(for: close.paneID) else { return .success(id: close.id) }
            dispatch(.closeTabInWorktree(key: context.worktreeKey, areaID: context.areaID, tabID: context.tabID))
            return .success(id: close.id)
        }
    }
}
