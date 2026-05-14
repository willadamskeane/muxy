import Foundation
import Testing

@testable import Muxy

@Suite("TerminalControlService")
@MainActor
struct TerminalControlServiceTests {
    private let tempPath = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path

    private func makeAppState() -> AppState {
        try? FileManager.default.createDirectory(atPath: tempPath, withIntermediateDirectories: true)
        return AppState(
            selectionStore: SelectionStoreStub(),
            terminalViews: TerminalViewRemovingStub(),
            workspacePersistence: WorkspacePersistenceStub()
        )
    }

    private func makeService(appState: AppState) -> TerminalControlService {
        TerminalControlService(appState: appState)
    }

    private func makeCreateRequest(id: String? = nil, sourcePaneID: UUID? = nil, focus: Bool, closeOnExit: Bool = true) throws -> TerminalCreateRequest {
        try TerminalCreateRequest(
            id: id,
            title: "Control",
            command: "muxy ctl",
            cwd: tempPath,
            split: .right,
            focus: focus,
            closeOnExit: closeOnExit,
            sourcePaneID: sourcePaneID
        )
    }

    private func prepareActiveWorkspace(appState: AppState) -> (key: WorktreeKey, area: TabArea, paneID: UUID) {
        let projectID = UUID()
        let worktreeID = UUID()
        let key = WorktreeKey(projectID: projectID, worktreeID: worktreeID)
        let area = TabArea(projectPath: tempPath)
        let paneID = area.tabs[0].content.pane!.id
        appState.activeProjectID = projectID
        appState.activeWorktreeID[projectID] = worktreeID
        appState.workspaceRoots[key] = .tabArea(area)
        appState.focusedAreaID[key] = area.id
        return (key, area, paneID)
    }

    @Test("create with source pane returns ok and pane id")
    func createWithSourcePane() async throws {
        let appState = makeAppState()
        let service = makeService(appState: appState)
        let workspace = prepareActiveWorkspace(appState: appState)

        let response = await service.handle(.terminalCreate(try makeCreateRequest(id: "create-1", sourcePaneID: workspace.paneID, focus: false, closeOnExit: false)))

        #expect(response.ok)
        #expect(response.id == "create-1")
        #expect(response.paneID != nil)
        #expect(appState.locatePaneContext(paneID: response.paneID!) != nil)
    }

    @Test("create with missing source pane fails")
    func createWithMissingSourcePaneFails() async throws {
        let appState = makeAppState()
        let service = makeService(appState: appState)
        _ = prepareActiveWorkspace(appState: appState)

        let response = await service.handle(.terminalCreate(try makeCreateRequest(id: "create-2", sourcePaneID: UUID(), focus: false)))

        #expect(!response.ok)
        #expect(response.id == "create-2")
        #expect(response.paneID == nil)
        #expect(response.error == "routing error")
    }

    @Test("create without source pane falls back to active area")
    func createFallsBackToActiveArea() async throws {
        let appState = makeAppState()
        let service = makeService(appState: appState)
        let workspace = prepareActiveWorkspace(appState: appState)

        let response = await service.handle(.terminalCreate(try makeCreateRequest(id: "create-3", focus: false)))

        #expect(response.ok)
        #expect(response.id == "create-3")
        #expect(response.paneID != nil)
        #expect(appState.locatePaneContext(paneID: response.paneID!)?.worktreeKey == workspace.key)
    }

    @Test("closeOnExit is accepted without changing create behavior")
    func closeOnExitAccepted() async throws {
        let appState = makeAppState()
        let service = makeService(appState: appState)
        let workspace = prepareActiveWorkspace(appState: appState)

        let response = await service.handle(.terminalCreate(try makeCreateRequest(sourcePaneID: workspace.paneID, focus: false, closeOnExit: false)))

        #expect(response.ok)
        #expect(appState.locatePaneContext(paneID: response.paneID!) != nil)
    }

    @Test("focus false preserves previous focused area")
    func focusFalsePreservesFocus() async throws {
        let appState = makeAppState()
        let service = makeService(appState: appState)
        let workspace = prepareActiveWorkspace(appState: appState)

        let response = await service.handle(.terminalCreate(try makeCreateRequest(sourcePaneID: workspace.paneID, focus: false)))

        #expect(response.ok)
        #expect(appState.focusedAreaID[workspace.key] == workspace.area.id)
    }

    @Test("focus true focuses new area")
    func focusTrueFocusesNewArea() async throws {
        let appState = makeAppState()
        let service = makeService(appState: appState)
        let workspace = prepareActiveWorkspace(appState: appState)

        let response = await service.handle(.terminalCreate(try makeCreateRequest(sourcePaneID: workspace.paneID, focus: true)))

        #expect(response.ok)
        #expect(appState.focusedAreaID[workspace.key] != workspace.area.id)
    }

    @Test("close unknown pane returns ok")
    func closeUnknownPaneReturnsOk() async throws {
        let appState = makeAppState()
        let service = makeService(appState: appState)

        let response = await service.handle(.terminalClose(try TerminalCloseRequest(id: "close-1", paneID: UUID())))

        #expect(response.ok)
        #expect(response.id == "close-1")
    }

    @Test("close pane in inactive worktree removes exact tab")
    func closePaneInInactiveWorktreeRemovesExactTab() async throws {
        let appState = makeAppState()
        let service = makeService(appState: appState)
        let active = prepareActiveWorkspace(appState: appState)
        let inactiveKey = WorktreeKey(projectID: active.key.projectID, worktreeID: UUID())
        let inactiveArea = TabArea(projectPath: tempPath)
        let inactivePaneID = inactiveArea.tabs[0].content.pane!.id
        appState.workspaceRoots[inactiveKey] = .tabArea(inactiveArea)
        appState.focusedAreaID[inactiveKey] = inactiveArea.id

        let createResponse = await service.handle(.terminalCreate(try makeCreateRequest(id: "create-4", sourcePaneID: inactivePaneID, focus: false)))
        let createdPaneID = try #require(createResponse.paneID)

        let closeResponse = await service.handle(.terminalClose(try TerminalCloseRequest(id: "close-2", paneID: createdPaneID)))

        #expect(closeResponse.ok)
        #expect(closeResponse.id == "close-2")
        #expect(appState.locatePaneContext(paneID: createdPaneID) == nil)
    }

    @Test("close last tab cleans workspace without stale pane")
    func closeLastTabCleansWorkspace() async throws {
        let appState = makeAppState()
        let service = makeService(appState: appState)
        let workspace = prepareActiveWorkspace(appState: appState)

        let closeResponse = await service.handle(.terminalClose(try TerminalCloseRequest(id: "close-3", paneID: workspace.paneID)))

        #expect(closeResponse.ok)
        #expect(closeResponse.id == "close-3")
        #expect(appState.locatePaneContext(paneID: workspace.paneID) == nil)
        #expect(appState.workspaceRoots[workspace.key] == nil)
    }
}

private final class WorkspacePersistenceStub: WorkspacePersisting {
    private var snapshots: [WorkspaceSnapshot] = []

    func loadWorkspaces() throws -> [WorkspaceSnapshot] { snapshots }

    func saveWorkspaces(_ workspaces: [WorkspaceSnapshot]) throws { snapshots = workspaces }
}

private final class SelectionStoreStub: ActiveProjectSelectionStoring {
    private var activeProjectID: UUID?
    private var activeWorktreeIDs: [UUID: UUID] = [:]

    func loadActiveProjectID() -> UUID? { activeProjectID }

    func saveActiveProjectID(_ id: UUID?) { activeProjectID = id }

    func loadActiveWorktreeIDs() -> [UUID: UUID] { activeWorktreeIDs }

    func saveActiveWorktreeIDs(_ ids: [UUID: UUID]) { activeWorktreeIDs = ids }
}

private final class TerminalViewRemovingStub: TerminalViewRemoving {
    func removeView(for paneID: UUID) {}

    func needsConfirmQuit(for paneID: UUID) -> Bool { false }
}
