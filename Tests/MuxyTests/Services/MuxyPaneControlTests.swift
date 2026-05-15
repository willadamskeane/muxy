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

    @Test("create command pane beside source pane and close by pane id")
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
            cwd: path,
            layout: .mainVertical,
            mainPaneSize: 60
        )
        let createResponse = appState.handlePaneControl(.create(create))
        let createdPaneID = try #require(createResponse.paneID)
        let createdContext = try #require(appState.paneContext(for: createdPaneID))
        let root = try #require(appState.workspaceRoots[key])
        let frames = root.areaFrames()

        #expect(createResponse.ok)
        #expect(area.tabs.count == 1)
        #expect(createdContext.areaID != area.id)
        let sourceFrame = try #require(frames[area.id])
        let createdFrame = try #require(frames[createdContext.areaID])
        #expect(sourceFrame.maxX <= createdFrame.minX)
        #expect(abs(sourceFrame.width - 0.6) < 0.001)
        #expect(appState.paneContext(for: createdPaneID)?.worktreeKey == key)

        let close = try MuxyPaneCloseRequest(id: "close-1", paneID: createdPaneID)
        let closeResponse = appState.handlePaneControl(.close(close))

        #expect(closeResponse.ok)
        #expect(appState.paneContext(for: createdPaneID) == nil)
    }

    @Test("main layouts keep the source pane primary and stack agent panes")
    func mainLayoutsStackAgents() throws {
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

        for index in 1 ... 2 {
            let create = try MuxyPaneCreateRequest(
                id: "create-\(index)",
                sourcePaneID: sourcePaneID,
                title: "Agent \(index)",
                command: "opencode attach http://127.0.0.1:4096 --session \(index)",
                cwd: path,
                layout: .mainVertical,
                mainPaneSize: 60
            )
            #expect(appState.handlePaneControl(.create(create)).ok)
        }

        let root = try #require(appState.workspaceRoots[key])
        let areas = root.allAreas()
        let frames = root.areaFrames()
        let sourceFrame = try #require(frames[area.id])
        let agentFrames = areas.filter { $0.id != area.id }.compactMap { frames[$0.id] }

        #expect(areas.count == 3)
        #expect(agentFrames.allSatisfy { $0.minX >= sourceFrame.maxX })
        #expect(Set(agentFrames.map(\.minY)).count == 2)
    }

    @Test("decodes every oh-my-opencode-slim layout value")
    func decodesAllMultiplexerLayouts() throws {
        for raw in ["main-horizontal", "main-vertical", "tiled", "even-horizontal", "even-vertical"] {
            let payload: [String: Any] = [
                "type": "pane.create",
                "title": "Explorer",
                "command": "opencode attach",
                "cwd": path,
                "sourcePaneID": UUID().uuidString,
                "layout": raw,
                "mainPaneSize": "60",
            ]

            guard case let .create(request) = try MuxyPaneControlRequest.decode(jsonData(payload)) else {
                Issue.record("expected create request")
                return
            }
            #expect(request.layout.rawValue == raw)
            #expect(request.mainPaneSize == 60)
        }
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
