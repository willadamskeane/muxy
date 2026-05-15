import CoreGraphics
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
    let layout: PaneControlLayout
    let mainPaneSize: Int

    private enum CodingKeys: String, CodingKey {
        case id
        case sourcePaneID
        case title
        case command
        case cwd
        case layout
        case mainPaneSize
    }

    init(
        id: String?,
        sourcePaneID: UUID,
        title: String,
        command: String,
        cwd: String,
        layout: PaneControlLayout = .mainVertical,
        mainPaneSize: Int = 60
    ) throws {
        self.id = try sanitizeID(id)
        self.sourcePaneID = sourcePaneID
        self.title = try sanitizeRequiredText(title, error: .invalidTitle, maxLength: 256)
        self.command = try sanitizeRequiredText(command, error: .invalidCommand, maxLength: 8192)
        self.cwd = try sanitizeCWD(cwd)
        self.layout = layout
        self.mainPaneSize = min(max(mainPaneSize, 15), 85)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: container.decodeIfPresent(String.self, forKey: .id),
            sourcePaneID: container.decode(UUID.self, forKey: .sourcePaneID),
            title: container.decode(String.self, forKey: .title),
            command: container.decode(String.self, forKey: .command),
            cwd: container.decode(String.self, forKey: .cwd),
            layout: container.decodeIfPresent(PaneControlLayout.self, forKey: .layout) ?? .mainVertical,
            mainPaneSize: Self.decodeMainPaneSize(from: container)
        )
    }

    private static func decodeMainPaneSize(from container: KeyedDecodingContainer<CodingKeys>) -> Int {
        if let value = try? container.decodeIfPresent(Int.self, forKey: .mainPaneSize) {
            return value
        }
        if let raw = try? container.decodeIfPresent(String.self, forKey: .mainPaneSize),
           let value = Int(raw)
        {
            return value
        }
        return 60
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

enum PaneControlLayout: String, Decodable, Equatable {
    case mainHorizontal = "main-horizontal"
    case mainVertical = "main-vertical"
    case tiled
    case evenHorizontal = "even-horizontal"
    case evenVertical = "even-vertical"

    var isMainLayout: Bool {
        self == .mainHorizontal || self == .mainVertical
    }

    var primaryDirection: SplitDirection {
        switch self {
        case .mainHorizontal,
             .evenVertical:
            .vertical
        case .mainVertical,
             .evenHorizontal:
            .horizontal
        case .tiled:
            .horizontal
        }
    }

    var agentDirection: SplitDirection {
        switch self {
        case .mainHorizontal,
             .evenHorizontal:
            .horizontal
        case .mainVertical,
             .evenVertical:
            .vertical
        case .tiled:
            .vertical
        }
    }

    func splitRatio(mainPaneSize: Int) -> CGFloat {
        isMainLayout ? CGFloat(min(max(mainPaneSize, 15), 85)) / 100 : 0.5
    }
}

private struct PaneControlSplitPlan {
    let targetAreaID: UUID
    let direction: SplitDirection
    let ratio: CGFloat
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
            guard let paneID = createControlledPane(create, from: context) else {
                return .failure(id: create.id, error: .routingError)
            }
            return .success(id: create.id, paneID: paneID)
        case let .close(close):
            guard let context = paneContext(for: close.paneID) else { return .success(id: close.id) }
            dispatch(.closeTabInWorktree(key: context.worktreeKey, areaID: context.areaID, tabID: context.tabID))
            return .success(id: close.id)
        }
    }

    private func createControlledPane(_ create: MuxyPaneCreateRequest, from context: PaneContext) -> UUID? {
        guard let root = workspaceRoots[context.worktreeKey] else { return nil }

        let tab = TerminalTab(pane: TerminalPaneState(
            projectPath: create.cwd,
            title: create.title,
            startupCommand: create.command,
            startupCommandInteractive: true
        ))
        let plan = splitPlan(
            for: create.layout,
            mainPaneSize: create.mainPaneSize,
            root: root,
            sourceAreaID: context.areaID
        )
        let (newRoot, newAreaID) = root.splittingWithTab(
            areaID: plan.targetAreaID,
            direction: plan.direction,
            position: .second,
            tab: tab,
            ratio: plan.ratio
        )
        workspaceRoots[context.worktreeKey] = newRoot
        guard let newAreaID,
              let area = newRoot.findArea(id: newAreaID),
              let paneID = area.activeTab?.content.pane?.id
        else { return nil }
        focusedAreaID[context.worktreeKey] = newAreaID
        return paneID
    }

    private func splitPlan(
        for layout: PaneControlLayout,
        mainPaneSize: Int,
        root: SplitNode,
        sourceAreaID: UUID
    ) -> PaneControlSplitPlan {
        if layout.isMainLayout {
            if let secondary = root.mainLayoutSecondaryArea(
                sourceAreaID: sourceAreaID,
                direction: layout.primaryDirection
            ) {
                return PaneControlSplitPlan(targetAreaID: secondary.id, direction: layout.agentDirection, ratio: 0.5)
            }
            return PaneControlSplitPlan(
                targetAreaID: sourceAreaID,
                direction: layout.primaryDirection,
                ratio: layout.splitRatio(mainPaneSize: mainPaneSize)
            )
        }

        let targetAreaID = root.allAreas().last?.id ?? sourceAreaID
        if layout == .tiled {
            return PaneControlSplitPlan(
                targetAreaID: targetAreaID,
                direction: root.allAreas().count.isMultiple(of: 2) ? .vertical : .horizontal,
                ratio: 0.5
            )
        }
        return PaneControlSplitPlan(targetAreaID: targetAreaID, direction: layout.primaryDirection, ratio: 0.5)
    }
}

@MainActor
private extension SplitNode {
    func mainLayoutSecondaryArea(sourceAreaID: UUID, direction: SplitDirection) -> TabArea? {
        switch self {
        case .tabArea:
            return nil
        case let .split(branch):
            if branch.direction == direction, branch.first.containsArea(id: sourceAreaID) {
                return branch.second.allAreas().last
            }
            return branch.first.mainLayoutSecondaryArea(sourceAreaID: sourceAreaID, direction: direction)
                ?? branch.second.mainLayoutSecondaryArea(sourceAreaID: sourceAreaID, direction: direction)
        }
    }
}
