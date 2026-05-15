import Foundation
import Testing

@testable import Muxy

@Suite("MuxyPaneControl")
@MainActor
struct MuxyPaneControlTests {
    private let path = FileManager.default.temporaryDirectory.path

    @Test("create requires source pane id")
    func createRequiresSourcePaneID() throws {
        let payload: [String: Any] = [
            "type": "pane.create",
            "title": "Explorer",
            "command": "opencode attach http://127.0.0.1:4096 --session abc",
            "cwd": path,
        ]

        #expect(throws: MuxyPaneControlError.invalidPaneID) {
            _ = try MuxyPaneControlRequest.decode(jsonData(payload))
        }
    }

    @Test("create command tab beside source pane and close by pane id")
    func createAndCloseCommandTab() throws {
        let appState = makeAppState()
        let projectID = UUID()
        let worktreeID = UUID()
        let key = WorktreeKey(projectID: projectID, worktreeID: worktreeID)
        let area = TabArea(projectPath: path)
        let sourcePaneID = try #require(area.tabs[0].content.pane?.id)
        appState.activeProjectID = projectID
        appState.activeWorktreeID[projectID] = worktreeID
        appState.workspaceRoots[key] = .tabArea(area)
        appState.focusedAreaID[key] = area.id

        let create = try MuxyPaneCreateRequest(
            id: "create-1",
            sourcePaneID: sourcePaneID,
            title: "Explorer",
            command: "opencode attach http://127.0.0.1:4096 --session abc",
            cwd: path
        )
        let createResponse = appState.handlePaneControl(.create(create))
        let createdPaneID = try #require(createResponse.paneID)

        #expect(createResponse.ok)
        #expect(area.tabs.count == 2)
        #expect(area.activeTab?.content.pane?.id == createdPaneID)
        #expect(area.activeTab?.content.pane?.title == "Explorer")

        let close = try MuxyPaneCloseRequest(id: "close-1", paneID: createdPaneID)
        let closeResponse = appState.handlePaneControl(.close(close))

        #expect(closeResponse.ok)
        #expect(area.tabs.count == 1)
        #expect(appState.paneContext(for: createdPaneID) == nil)
    }

    @Test("close removes pane from inactive worktree")
    func closeRemovesPaneFromInactiveWorktree() throws {
        let appState = makeAppState()
        let projectID = UUID()
        let activeWorktreeID = UUID()
        let targetWorktreeID = UUID()
        let activeKey = WorktreeKey(projectID: projectID, worktreeID: activeWorktreeID)
        let targetKey = WorktreeKey(projectID: projectID, worktreeID: targetWorktreeID)
        let activeArea = TabArea(projectPath: path)
        let targetArea = TabArea(projectPath: path)
        targetArea.createCommandTab(name: "Explorer", command: "opencode attach")
        let targetPaneID = try #require(targetArea.activeTab?.content.pane?.id)
        appState.activeProjectID = projectID
        appState.activeWorktreeID[projectID] = activeWorktreeID
        appState.workspaceRoots[activeKey] = .tabArea(activeArea)
        appState.workspaceRoots[targetKey] = .tabArea(targetArea)
        appState.focusedAreaID[activeKey] = activeArea.id
        appState.focusedAreaID[targetKey] = targetArea.id

        let close = try MuxyPaneCloseRequest(id: "close-1", paneID: targetPaneID)
        let response = appState.handlePaneControl(.close(close))

        #expect(response.ok)
        #expect(appState.paneContext(for: targetPaneID) == nil)
    }

    private func makeAppState() -> AppState {
        AppState(
            selectionStore: SelectionStoreStub(),
            terminalViews: TerminalViewRemovingStub(),
            workspacePersistence: WorkspacePersistenceStub()
        )
    }

    private func jsonData(_ payload: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: payload)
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
