import Foundation

@MainActor
final class TerminalControlService {
    private let appState: AppState

    private struct RoutingContext {
        let worktreeKey: WorktreeKey
        let areaID: UUID
    }

    init(appState: AppState) {
        self.appState = appState
    }

    func handle(_ request: MuxySocketControlRequest) async -> MuxySocketControlResponse {
        switch request {
        case let .terminalCreate(create):
            return handleCreate(create)
        case let .terminalClose(close):
            return handleClose(close)
        }
    }

    private func handleCreate(_ request: TerminalCreateRequest) -> MuxySocketControlResponse {
        guard let context = resolveContext(for: request.sourcePaneID) else {
            return .failure(id: request.id, error: .routingError)
        }

        let split = mapSplit(request.split)
        let preserveFocus = !request.focus
        let tab = TabArea.terminalControlTab(title: request.title, command: request.command, cwd: request.cwd)
        guard let paneID = tab.content.pane?.id else {
            return .failure(id: request.id, error: .decodingFailed)
        }

        appState.dispatch(.terminalControlCreate(.init(
            worktreeKey: context.worktreeKey,
            sourceAreaID: context.areaID,
            split: split,
            tab: tab,
            preserveFocus: preserveFocus
        )))

        guard appState.locatePaneContext(paneID: paneID) != nil else {
            return .failure(id: request.id, error: .routingError)
        }

        return .success(id: request.id, paneID: paneID)
    }

    private func handleClose(_ request: TerminalCloseRequest) -> MuxySocketControlResponse {
        guard let context = appState.locatePaneContext(paneID: request.paneID) else {
            return .success(id: request.id)
        }

        appState.dispatch(.terminalControlClose(.init(
            worktreeKey: context.worktreeKey,
            areaID: context.areaID,
            tabID: context.tabID
        )))

        guard appState.locatePaneContext(paneID: request.paneID) == nil else {
            return .failure(id: request.id, error: .routingError)
        }

        return .success(id: request.id)
    }

    private func resolveContext(for sourcePaneID: UUID?) -> RoutingContext? {
        if let sourcePaneID {
            guard let context = appState.locatePaneContext(paneID: sourcePaneID) else { return nil }
            return .init(worktreeKey: context.worktreeKey, areaID: context.areaID)
        }

        guard let projectID = appState.activeProjectID,
              let worktreeKey = appState.activeWorktreeKey(for: projectID),
              let areaID = appState.focusedAreaID[worktreeKey]
        else {
            return nil
        }

        return .init(worktreeKey: worktreeKey, areaID: areaID)
    }

    private func mapSplit(_ split: TerminalControlSplit) -> AppState.TerminalControlSplitRequest {
        switch split {
        case .right:
            .init(direction: .vertical, position: .second)
        case .left:
            .init(direction: .vertical, position: .first)
        case .down:
            .init(direction: .horizontal, position: .second)
        case .up:
            .init(direction: .horizontal, position: .first)
        }
    }
}
