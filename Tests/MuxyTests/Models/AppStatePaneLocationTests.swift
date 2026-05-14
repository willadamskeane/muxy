import Foundation
import Testing

@testable import Muxy

@Suite("AppState pane location")
@MainActor
struct AppStatePaneLocationTests {
    @Test("locatePaneContext returns exact pane context")
    func locatePaneContext() {
        let appState = makeAppState()
        let activeProjectID = UUID()
        let activeWorktreeID = UUID()
        let inactiveProjectID = UUID()
        let inactiveWorktreeID = UUID()
        let activeKey = WorktreeKey(projectID: activeProjectID, worktreeID: activeWorktreeID)
        let inactiveKey = WorktreeKey(projectID: inactiveProjectID, worktreeID: inactiveWorktreeID)
        let activeArea = TabArea(projectPath: "/tmp/active")
        let inactiveArea = TabArea(projectPath: "/tmp/inactive")
        let inactivePane = inactiveArea.tabs[0].content.pane!
        appState.activeProjectID = activeProjectID
        appState.activeWorktreeID[activeProjectID] = activeWorktreeID
        appState.workspaceRoots[activeKey] = .tabArea(activeArea)
        appState.workspaceRoots[inactiveKey] = .tabArea(inactiveArea)

        let location = appState.locatePaneContext(paneID: inactivePane.id)

        #expect(location?.worktreeKey == inactiveKey)
        #expect(location?.areaID == inactiveArea.id)
        #expect(location?.tabID == inactiveArea.tabs[0].id)
        #expect(location?.pane.id == inactivePane.id)
    }

    @Test("locatePaneContext returns nil for unknown pane")
    func locatePaneContextUnknownPane() {
        let appState = makeAppState()

        #expect(appState.locatePaneContext(paneID: UUID()) == nil)
    }

    private func makeAppState() -> AppState {
        AppState(
            selectionStore: SelectionStoreStub(),
            terminalViews: TerminalViewRemovingStub(),
            workspacePersistence: WorkspacePersistenceStub()
        )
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
