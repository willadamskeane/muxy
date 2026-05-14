import Foundation
import Testing

@testable import Muxy

@Suite("TerminalControlReducer")
@MainActor
struct TerminalControlReducerTests {
    private let testPath = "/tmp/test"

    private func makeAppState() -> AppState {
        AppState(
            selectionStore: SelectionStoreStub(),
            terminalViews: TerminalViewRemovingStub(),
            workspacePersistence: WorkspacePersistenceStub()
        )
    }

    @Test("create terminal control split creates one new area and one tab")
    func createSplit() {
        let appState = makeAppState()
        let projectID = UUID()
        let worktreeID = UUID()
        let key = WorktreeKey(projectID: projectID, worktreeID: worktreeID)
        let area = TabArea(projectPath: testPath)
        let sourceTabID = area.tabs[0].id
        appState.activeProjectID = projectID
        appState.activeWorktreeID[projectID] = worktreeID
        appState.workspaceRoots[key] = .tabArea(area)
        appState.focusedAreaID[key] = area.id

        let tab = TabArea.terminalControlTab(title: "Control", command: "muxy ctl", cwd: testPath)
        appState.dispatch(.terminalControlCreate(.init(
            worktreeKey: key,
            sourceAreaID: area.id,
            split: .init(direction: .horizontal, position: .second),
            tab: tab,
            preserveFocus: false
        )))

        guard let root = appState.workspaceRoots[key] else {
            Issue.record("Expected workspace root")
            return
        }
        #expect(root.allAreas().count == 2)
        guard let location = appState.locatePaneContext(paneID: tab.content.pane!.id) else {
            Issue.record("Expected pane location")
            return
        }
        #expect(location.worktreeKey == key)
        #expect(location.areaID != area.id)
        #expect(location.tabID == tab.id)
        #expect(location.pane.title == "Control")
        #expect(location.pane.startupCommand == "muxy ctl")
        #expect(location.pane.projectPath == testPath)
        #expect(location.pane.currentWorkingDirectory == testPath)
        #expect(location.pane.id == tab.content.pane?.id)
        #expect(root.allAreas().flatMap(\.tabs).count == 2)
        #expect(root.allAreas().contains(where: { $0.tabs.count == 1 }))
        #expect(root.allAreas().contains(where: { $0.tabs.first?.id == sourceTabID }))
        #expect(appState.focusedAreaID[key] == location.areaID)
    }

    @Test("create terminal control split preserves focus when requested")
    func createSplitPreserveFocus() {
        let appState = makeAppState()
        let projectID = UUID()
        let worktreeID = UUID()
        let key = WorktreeKey(projectID: projectID, worktreeID: worktreeID)
        let area = TabArea(projectPath: testPath)
        appState.activeProjectID = projectID
        appState.activeWorktreeID[projectID] = worktreeID
        appState.workspaceRoots[key] = .tabArea(area)
        appState.focusedAreaID[key] = area.id

        let tab = TabArea.terminalControlTab(title: "Control", command: "muxy ctl", cwd: testPath)
        appState.dispatch(.terminalControlCreate(.init(
            worktreeKey: key,
            sourceAreaID: area.id,
            split: .init(direction: .vertical, position: .first),
            tab: tab,
            preserveFocus: true
        )))

        #expect(appState.focusedAreaID[key] == area.id)
    }

    @Test("create terminal control split works for inactive worktree")
    func createSplitInactiveWorktree() {
        let appState = makeAppState()
        let projectID = UUID()
        let activeWorktreeID = UUID()
        let inactiveWorktreeID = UUID()
        let activeKey = WorktreeKey(projectID: projectID, worktreeID: activeWorktreeID)
        let inactiveKey = WorktreeKey(projectID: projectID, worktreeID: inactiveWorktreeID)
        appState.activeProjectID = projectID
        appState.activeWorktreeID[projectID] = activeWorktreeID
        let activeArea = TabArea(projectPath: "/tmp/active")
        let activeRootID = activeArea.id
        let inactiveArea = TabArea(projectPath: testPath)
        let inactiveRootID = inactiveArea.id
        appState.workspaceRoots[activeKey] = .tabArea(activeArea)
        appState.workspaceRoots[inactiveKey] = .tabArea(inactiveArea)
        appState.focusedAreaID[activeKey] = activeArea.id
        appState.focusedAreaID[inactiveKey] = inactiveArea.id

        let tab = TabArea.terminalControlTab(title: "Inactive", command: "muxy ctl", cwd: testPath)
        appState.dispatch(.terminalControlCreate(.init(
            worktreeKey: inactiveKey,
            sourceAreaID: inactiveArea.id,
            split: .init(direction: .horizontal, position: .second),
            tab: tab,
            preserveFocus: false
        )))

        #expect(appState.locatePaneContext(paneID: tab.content.pane!.id)?.worktreeKey == inactiveKey)
        #expect(appState.workspaceRoots[activeKey]?.id == activeRootID)
        #expect(appState.focusedAreaID[activeKey] == activeArea.id)
        #expect(appState.workspaceRoots[activeKey]?.allAreas().flatMap(\.tabs).count == 1)
        #expect(appState.workspaceRoots[inactiveKey]?.id != inactiveRootID)
    }

    @Test("force close terminal control tab removes exact pane")
    func forceCloseTab() {
        let appState = makeAppState()
        let projectID = UUID()
        let worktreeID = UUID()
        let key = WorktreeKey(projectID: projectID, worktreeID: worktreeID)
        let area = TabArea(projectPath: testPath)
        appState.activeProjectID = projectID
        appState.activeWorktreeID[projectID] = worktreeID
        appState.workspaceRoots[key] = .tabArea(area)
        appState.focusedAreaID[key] = area.id

        let tab = TabArea.terminalControlTab(title: "Control", command: "muxy ctl", cwd: testPath)
        appState.dispatch(.terminalControlCreate(.init(
            worktreeKey: key,
            sourceAreaID: area.id,
            split: .init(direction: .horizontal, position: .second),
            tab: tab,
            preserveFocus: false
        )))

        guard let location = appState.locatePaneContext(paneID: tab.content.pane!.id) else {
            Issue.record("Expected pane location")
            return
        }
        appState.dispatch(.terminalControlClose(.init(
            worktreeKey: key,
            areaID: location.areaID,
            tabID: location.tabID
        )))

        #expect(appState.locatePaneContext(paneID: tab.content.pane!.id) == nil)
    }

    @Test("force close last tab in last area clears workspace and project")
    func forceCloseLastTabClearsProject() {
        let appState = makeAppState()
        let projectID = UUID()
        let worktreeID = UUID()
        let key = WorktreeKey(projectID: projectID, worktreeID: worktreeID)
        let area = TabArea(projectPath: testPath)
        appState.activeProjectID = projectID
        appState.activeWorktreeID[projectID] = worktreeID
        appState.workspaceRoots[key] = .tabArea(area)
        appState.focusedAreaID[key] = area.id

        let tab = area.tabs[0]
        appState.dispatch(.terminalControlClose(.init(worktreeKey: key, areaID: area.id, tabID: tab.id)))

        #expect(appState.workspaceRoots[key] == nil)
        #expect(appState.activeProjectID == nil)
        #expect(appState.activeWorktreeID[projectID] == nil)
    }

    @Test("force close exact reducer records pane removal")
    func forceCloseRecordsPaneRemoval() {
        let projectID = UUID()
        let worktreeID = UUID()
        let key = WorktreeKey(projectID: projectID, worktreeID: worktreeID)
        let area = TabArea(projectPath: testPath)
        var state = WorkspaceState(
            activeProjectID: projectID,
            activeWorktreeID: [projectID: worktreeID],
            workspaceRoots: [key: .tabArea(area)],
            focusedAreaID: [key: area.id],
            focusHistory: [:]
        )

        let effects = WorkspaceReducer.reduce(action: .terminalControlClose(.init(
            worktreeKey: key,
            areaID: area.id,
            tabID: area.tabs[0].id
        )), state: &state)

        #expect(!effects.paneIDsToRemove.isEmpty)
        #expect(effects.projectIDsToRemove.contains(projectID))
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
